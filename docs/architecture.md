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
              │                         │                          │
          direct 出站              proxy (selector)              direct
                                        │
                            sg01 / sg02 / hk01 / hk02
```

三种入口最终都汇到同一套 `route.rules`，因此无论用系统代理还是 TUN，分流判定保持一致。

## 2. DNS 处理流程

```
查询 example.com
   │
   ├─ rule 1: 命中 geosite-cn ? ── 是 ──► dns-direct (223.5.5.5, UDP 直连)
   │                              └ 否
   ├─ rule 2: query_type = AAAA ? ── 是 ──► predefined：返回 NOERROR 空应答（不返回任何 AAAA）
   │                                 └ 否
   └─ final: dns-proxy (1.1.1.1 DoH, detour=proxy，经代理出站)
```

设计要点：

- **国内域名不进境外 DoH**，避免解析绕远和被污染。
- **AAAA 统一空应答**，让客户端不再尝试解析境外 IPv6；国内域名需要确切的 IPv6 时，应用通常直接连 IPv6 字面量或走 `geoip-cn` 直连路径，不受影响。
- **`default_domain_resolver: dns-direct`** 用于解析出站服务器自身域名（如 `hk01.example.com`），避免"解析代理域名又需要代理"的循环依赖。

## 3. IPv6 策略

| 场景 | 行为 | 原因 |
| --- | --- | --- |
| 国内域名 AAAA | 空应答 | 统一入口，避免客户端拿 v6 走代理 |
| 国内 v6 直连 | 放行（`geoip-cn` → direct） | 百度 / 阿里等 v6 直连延迟低于代理 |
| 境外 v6 | `reject`（不属 `geoip-cn` 且 `ip_version=6`） | 多数机场不支持 v6 落地，强行 v6 会超时后再回落，体验差 |
| 内网 v6 | 放行（`ip_is_private` → direct） | 局域网设备互通 |

注意第 6 条规则写在 `route.rules` 里，顺序在 `geoip-cn → direct` 之后，因此国内 v6 不会被误杀。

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

# 4) 境外 AAAA 是否被清空
Resolve-DnsName www.google.com -Type AAAA -Server 127.0.0.2

# 5) 国内 v6 直连
ping -6 www.qq.com

# 6) 代理端口连通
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
