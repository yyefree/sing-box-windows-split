---
AIGC:
    Label: "1"
    ContentProducer: 001191440300708461136T1XGW3
    ProduceID: 09f8934c4e2b37dbc283faae4b8c58a5_5df1f116faea11f1afe0525400d738b0
    ReservedCode1: 1XSRmpKp0M7UPMlP7i2oa7gcjHiJ9i0hXOo1/JHjnjBiLcBKr9C6xl/kR8YFHEymFNV8Ia2Pzk7biMkDw1sKITBrK0RT/8z3kPioh+eX+mXEpc72fD0aG2CZQ2ayl9u7e1Wz3sSJWP0UU7OeETAEtv8PeaLn1lRFABP2BVpRTEtndz/JmNVwiCgauxU=
    ContentPropagator: 001191440300708461136T1XGW3
    PropagateID: 09f8934c4e2b37dbc283faae4b8c58a5_5df1f116faea11f1afe0525400d738b0
    ReservedCode2: 1XSRmpKp0M7UPMlP7i2oa7gcjHiJ9i0hXOo1/JHjnjBiLcBKr9C6xl/kR8YFHEymFNV8Ia2Pzk7biMkDw1sKITBrK0RT/8z3kPioh+eX+mXEpc72fD0aG2CZQ2ayl9u7e1Wz3sSJWP0UU7OeETAEtv8PeaLn1lRFABP2BVpRTEtndz/JmNVwiCgauxU=
---

# 架构与排错

## 1. 整体链路

```
应用 / 系统
   │
   ├── 系统代理 (HKCU ProxyEnable=1 → 127.0.0.1:5330) ──► mixed-in
   ├── 系统 DNS (网卡 DNS → 127.0.0.2 / ::1) ──────────► dns-in-sys / dns-in-sys6
   └── TUN (172.19.0.1/30, auto_route) ────────────────► tun-in
                                        │
                                    route.rules
                                        │
              ┌─────────────────────────┼──────────────────────────┐
              ▼                         ▼                          ▼
          geosite/geoip-cn          境外域名 / IP            私网地址
              │                    ┌────┴─────┐                    │
              │                  IPv4       IPv6                  │
              ▼                    │          │                    ▼
          direct 出站          proxy      proxy6                direct
                                   │          │
                          sg01 / sg02   hk01 / hk02
```

境外流量按地址族二次分流：IPv4 走 `proxy`，IPv6 走 `proxy6`。两组的成员可以不同，因为并非所有落地都提供 IPv6 出口。

三种入口最终都汇到同一套 `route.rules`，因此无论用系统代理还是 TUN，分流判定保持一致。

## 2. DNS 处理流程

```
查询 example.com
   │
   ├─ rule 1: 命中 geosite-cn ? ──────── 是 ──► dns-direct (223.5.5.5, UDP 直连)
   ├─ rule 2: 命中时间同步白名单 ? ──── 是 ──► dns-direct
   ├─ rule 3: query_type ∈ {A, AAAA} ? ─ 是 ──► fakeip (198.18.0.0/15 / fc00::/18)
   │                                             │
   │                       route.rules 7/8 命中 198.18.0.0/15 或 fc00::/18
   │                                             └──► proxy / proxy6
   └─ final: dns-proxy (1.1.1.1 DoH, detour=proxy，经代理出站)
```

设计要点：

- **国内域名不进境外 DoH**，避免解析绕远和被污染。
- **境外域名走 fakeip**：客户端拿到的是 `198.18.0.0/15` / `fc00::/18` 内的假地址，真正的解析发生在代理服务端，本机不再拿到可能被污染的境外真实 IP。假地址在 `route.rules` 里被无条件转交给 `proxy`（v4）/ `proxy6`（v6），不依赖 `geoip` 判定。
- **`route.rules` 第 7、8 条是 fakeip 的兜底**：漏掉这两条，假地址会落到 `final: proxy` 之外或被 `ip_is_private` 误判为内网而直连，表现为"域名能解析但打不开"。
- **HTTPS / SVCB 查询不再 reject**。早期版本用 `query_type: HTTPS/SVCB → reject` 压制 ECH，但 1.14 下浏览器与部分 App 会因查询被拒而重试甚至握手失败，实测删除后 QUIC/HTTP3 恢复正常，故改为放行到 `final: dns-proxy`。
- **AAAA 全量放行**。国内域名由 `dns-direct` 返回运营商 AAAA 并直连；境外域名由 fakeip 返回假 v6，连接时按 `ip_cidr: fc00::/18` 转交 `proxy6`。
- **`default_domain_resolver: dns-direct`** 用于解析出站服务器自身域名（如 `hk01.example.com`），避免"解析代理域名又需要代理"的循环依赖。

## 3. IPv6 策略

目标：国内与境外的 IPv6 都可用，且境外 v6 不被送到不具备 v6 出口的节点上。

| 场景 | 行为 | 原因 |
| --- | --- | --- |
| 国内域名 AAAA | `dns-direct` 返回真实 AAAA | 运营商 v6 直连延迟远低于代理 |
| 国内 v6 连接 | 放行（`geoip-cn` → direct） | 实测 www.taobao.com v6 直连 0.09s |
| 境外域名 AAAA | `dns-proxy` 返回真实 AAAA | 客户端可用 v6 |
| 境外 v6 连接 | `ip_cidr: ::/0` → `proxy6` | 需要 v6 出口的落地承载 |
| 内网 v6 | 放行（`ip_is_private` → direct） | 局域网设备互通 |

完整规则顺序（`route.rules`，自上而下首个命中生效）：

| # | 规则 | 动作 | 目的 |
| --- | --- | --- | --- |
| 1 | `sniff` | - | TUN 下补全域名，后续域名类规则才能生效 |
| 2 | `protocol: dns` | `hijack-dns` | 把 53 端口查询拉进内建 DNS |
| 3 | `network: udp` + `port: 443` | `game` | 游戏语音 / QUIC 类 UDP，避免落到不支持 UDP 的节点 |
| 4 | `domain_suffix:` 游戏平台域名 | `game` | Steam / EA / Battle.net / Epic 等商店与联机域名 |
| 5 | `port_range:` 游戏端口段 | `game` | 27000-27100、3074、3478-3480、25565、19132-19133、9987 |
| 6 | `network: udp` | `direct` | **兜底**：其余 UDP 一律直连，规避 `http` 出站不支持 UDP 的报错 |
| 7 | `ip_cidr: 198.18.0.0/15` | `proxy` | fakeip v4 假地址 → 代理 |
| 8 | `ip_cidr: fc00::/18` | `proxy6` | fakeip v6 假地址 → 代理 |
| 9 | `ip_is_private: true` | `direct` | 内网 / 局域网设备互通 |
| 10 | `geosite-cn` / `geoip-cn` | `direct` | 国内域名与 IP 直连（国内 v6 在此被放行） |
| 11 | `ip_cidr: ["::/0"]` | `proxy6` | 剩下的 IPv6 必然是非国内目标 |
| - | `final: proxy` | `proxy` | IPv4 境外兜底 |

因此国内 v6 不会被误送到代理；境外 v6 也不会落到只支持 IPv4 的节点上。

> `game` 出口默认为 `direct` 占位，即游戏流量直连。若所在网络直连游戏商店不可达（实测 `store.steampowered.com` 解析到 Akamai 日本节点后直连 5s 超时），把 `game` 换成具备 UDP 能力的节点即可，详见 `docs/game-split-template.md`。

### 为什么需要独立的 proxy6

并非所有节点都能出 IPv6。同一份 `curl -6` 测试在不同节点上的结果：

| 节点 | `curl -6 https://ipv6.icanhazip.com` | 结论 |
| --- | --- | --- |
| sg01 / sg02 | http=000（连接失败） | 纯 IPv4 落地，不可用于 v6 |
| hk01 / hk02 | `2001:db8:c03:1::71`，http=200 | 具备 v6 出口 |

`proxy6` 的成员因此只放 hk 节点，`sb.ps1 node6` 用于切换。若你的节点全部支持 v6，也可以把 `proxy6` 的成员改成与 `proxy` 相同，或直接删掉该规则让 v6 汇入 `final: proxy`。

## 4. 验证方法

```powershell
# 0) 配置语法
.\sing-box.exe check -c .\config.json

# 1) 内核与端口
.\sb.ps1 status

# 2) 出口 IP
.\sb.ps1 trace

# 3) DNS 分流
nslookup www.qq.com 127.0.0.2      # 期望：返回 A 记录，可能含 AAAA 空
nslookup www.google.com 127.0.0.2  # 期望：经代理解析成功

# 4) 境外 AAAA 是否拿到真实记录
Resolve-DnsName www.google.com -Type AAAA -Server 127.0.0.2

# 5) 国内 v6 直连
curl.exe -6 https://www.taobao.com -o NUL -w "%{http_code} %{remote_ip} %{time_total}s"

# 6) 境外 v6 出口（应返回 hk 节点地址）
curl.exe -6 https://ipv6.icanhazip.com

# 7) 单节点 v6 能力排查：逐个切节点后重复第 6 步
.\sb.ps1 node sg01; .\sb.ps1 node6 hk01

# 8) 代理端口连通与 v4 出口
curl.exe -x http://127.0.0.1:5330 https://api.ip.sb/geoip
```

## 5. 排错清单

| 现象 | 排查顺序 |
| --- | --- |
| 内核起不来 | `.\sb.ps1 log 100`；确认 `sing-box check` 通过；确认端口 5330/5333/9091/53 未被占用 |
| TUN 起不来 | 是否管理员；`wintun.dll` 是否在位；`auto_route` 是否被安全软件拦截 |
| 系统代理不生效 | `Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings'` 检查 `ProxyEnable`；部分应用不读系统代理，需改用 TUN |
| DNS 仍是运营商结果 | `Get-DnsClientServerAddress -InterfaceAlias 'WLAN'`；`ipconfig /flushdns`；确认网卡名与 `-Iface` 一致 |
| 国内网站变慢 | 确认 `geosite-cn` / `geoip-cn` 规则集文件存在且路径正确（相对运行目录） |
| 境外网站超时 | 检查 `selector` 当前节点（`.\sb.ps1 node`）；`tls.insecure` 与 `server_name` 是否与服务器证书匹配 |
| 开机后不自动恢复 | `Get-ScheduledTask -TaskName 'sing-box Autostart'` 看 `LastTaskResult`；确认计划任务是最高权限 + 交互式登录 |
| 配置改了不生效 | 配置文件带 BOM 会导致解析异常，用 `Format-Hex` 看前 3 字节是否为 `EF BB BF` |

## 6. 文件布局约定

`sb.ps1` 以 **脚本所在目录** 作为 sing-box 运行目录，`config.json` 中的 `log.output`、`rule_set.path` 都使用**相对路径**，因此只要把 `install.ps1` 部署后的文件放在同一目录即可，不依赖绝对路径和用户名：

```
%LOCALAPPDATA%\sing-box\
├── sing-box.exe
├── wintun.dll
├── config.json            # 当前生效配置
├── config.tun-on.json     # TUN 开档模板
├── config.tun-off.json    # TUN 关档模板
├── geosite-cn.srs
├── geoip-cn.srs
├── sb.ps1
└── sing-box.log
```

## 7. WSL2 与安卓模拟器

- `networkingMode=mirrored` 时 WSL2 会镜像宿主网卡，TUN 开启后流量自动进入 `tun-in`；`dnsTunneling=true` 时 WSL2 的 DNS 也由 Windows 侧转发。
- 安卓模拟器（如 MuMu）若使用独立虚拟网卡且不在 `route_exclude_address` 内，同样被 TUN 接管；若需要模拟器直连，把其网段加入 `route_exclude_address`。
- 只开系统代理（TUN 关闭）时，上述两类环境**不会**走代理，这是设计上的取舍。
*（内容由AI生成，仅供参考）*
