---
AIGC:
    Label: "1"
    ContentProducer: 001191440300708461136T1XGW3
    ProduceID: 09f8934c4e2b37dbc283faae4b8c58a5_5d1b5d60faea11f1a94f525400de85a5
    ReservedCode1: rp8c8Hk7cQiEwA3P+Q+TyH8UonWZW+Zglj/mAugedCLqjOZXj6Ci0lvZUkMasWNovMJtZqDOfdilqJTq1haQ1t7VB9ZysL2SGYUadzPQvNrmo0pTSIZJtRMGF6z4ayemGXMo36pHZU3uYKLQSoHBLO3kmPkcni1+ivPh77TED4XbfZFl2ZcN9KiU1aM=
    ContentPropagator: 001191440300708461136T1XGW3
    PropagateID: 09f8934c4e2b37dbc283faae4b8c58a5_5d1b5d60faea11f1a94f525400de85a5
    ReservedCode2: rp8c8Hk7cQiEwA3P+Q+TyH8UonWZW+Zglj/mAugedCLqjOZXj6Ci0lvZUkMasWNovMJtZqDOfdilqJTq1haQ1t7VB9ZysL2SGYUadzPQvNrmo0pTSIZJtRMGF6z4ayemGXMo36pHZU3uYKLQSoHBLO3kmPkcni1+ivPh77TED4XbfZFl2ZcN9KiU1aM=
---

# sing-box Windows 分流方案

一套在 **Windows 11** 上开箱可用的 [sing-box](https://github.com/SagerNet/sing-box) 本机分流配置与 PowerShell 管理脚本。

核心目标：**DNS 去污染 + 境内直连 / 境外走代理 + 国内外全双栈 IPv6**，同时提供系统代理与 TUN 两种接管模式，以及一个命令管理启停、节点切换、状态自检的脚本。

> 仓库内所有代理服务器地址均已脱敏为文档保留网段（`203.0.113.0/24`），IPv6 出口示例脱敏为 `2001:db8::/32`，使用前必须替换为你自己的节点。

## 特性

| 能力 | 实现方式 |
| --- | --- |
| DNS 去污染 | 分流 DNS：`geosite-cn` 与时间同步域名走阿里 `223.5.5.5`；境外 A/AAAA 走 `fakeip` 假地址，真实解析在代理侧完成 |
| 按域名/地域分流 | `geosite-cn` + `geoip-cn` 规则集命中即 `direct`，其余 `final: proxy` |
| 国内 IPv6 可用 | 保留国内 AAAA 解析结果，v6 按 `geoip-cn` 直连，不经代理 |
| 境外 IPv6 可用 | 规则 `ip_cidr: ::/0` → `proxy6` 选择器，由具备 v6 出口的节点承载 |
| v6 出口节点独立 | `proxy6` 默认 hk 节点；v4 仍走 `proxy`（sg 节点），互不影响 |
| 双接管模式 | `config.tun-on.json` 全局接管（覆盖 WSL2 / 安卓模拟器）；`config.tun-off.json` 仅代理端口 |
| 系统级接管自动化 | 一键写注册表系统代理、`netsh` 切换系统 DNS 并可在关闭时还原 DHCP |
| 节点热切换 | 内置 `selector` 出站，通过 `clash_api`（127.0.0.1:9091）查询与切换 |
| 开机自启 | 计划任务 + `sb.ps1 autostart`，等待网络就绪后依次恢复内核、代理、DNS |
| 游戏分流 | `game` 独立出站承载 Steam / EA / Battle.net 等 14 个平台域名与 7 组 UDP 端口段，可整体替换为支持 UDP 的节点 |

## 目录结构

```
sing-box-windows-split/
├── configs/
│   ├── config.tun-on.json     # TUN 全局接管配置（推荐，含 fakeip 与游戏分流）
│   └── config.tun-off.json    # 关闭 TUN，仅保留 mixed / dns 端口
├── rulesets/
│   ├── geosite-cn.srs         # 域名规则集（binary 格式）
│   └── geoip-cn.srs           # IP 规则集（binary 格式）
├── scripts/
│   ├── sb.ps1                 # 主管理脚本（切换前校验 + 失败自动回滚）
│   ├── sb-fakeip.ps1          # fakeip 开关与 DNS 模式切换
│   ├── install.ps1            # 部署配置与规则集到运行目录
│   └── register-autostart.ps1 # 注册/删除开机自启计划任务
├── docs/
│   ├── architecture.md        # 分流链路、验证方法与排错
│   ├── verification.md        # 双栈连通性验证报告
│   └── game-split-template.md # 游戏分流模板与节点填法
├── .gitignore
├── LICENSE
└── README.md
```
```

## 快速开始

### 1. 前置条件

- Windows 10 / 11，管理员权限（切换 TUN 与系统 DNS 需要）
- PowerShell 5.1 及以上
- sing-box **1.14.x**（配置语法与该版本对齐，低版本部分字段不兼容）
- `wintun.dll`（TUN 模式必需，从 [Wintun](https://www.wintun.net/) 获取）

### 2. 获取并部署

```powershell
git clone https://github.com/yyefree/sing-box-windows-split.git
cd sing-box-windows-split

# 把 sing-box.exe 与 wintun.dll 放到目标运行目录（示例用默认目录）
$dest = "$env:LOCALAPPDATA\sing-box"
New-Item -ItemType Directory -Path $dest -Force | Out-Null
Copy-Item .\sing-box.exe, .\wintun.dll $dest

# 部署配置、规则集与脚本
.\scripts\install.ps1 -Dest $dest -Force
```

### 3. 填入自己的节点

编辑 `<运行目录>\config.json` 的 `outbounds`，把 `203.0.113.10` 这类占位地址替换为你的服务器：

```json
{
  "type": "http",
  "tag": "sg01",
  "server": "203.0.113.10",
  "server_port": 443,
  "tls": { "enabled": true, "insecure": true }
}
```

同时按需调整 `proxy` 选择器的 `outbounds` 列表与 `default`。

### 4. 校准网卡名

脚本默认网卡名为 `WLAN`（无线）。有线环境通常是 `以太网` / `Ethernet`，用参数覆盖即可：

```powershell
.\sb.ps1 all on -Iface '以太网'
```

### 5. 启动

```powershell
# 管理员 PowerShell
.\sb.ps1 status          # 先看当前状态
.\sb.ps1 all on          # 启动内核 + 系统代理 + 系统 DNS
.\sb.ps1 trace           # 验证出口 IP
```

### 6. 开机自启（可选）

```powershell
.\scripts\register-autostart.ps1 -DelaySeconds 20 -Iface 'WLAN'
```

## 配置说明

### DNS

| tag | 类型 | 地址 | 用途 |
| --- | --- | --- | --- |
| `fakeip` | fakeip | `198.18.0.0/15`、`fc00::/18` | 境外域名返回假地址，真实解析在代理侧完成 |
| `dns-direct` | udp | `223.5.5.5` | 国内域名直连解析，同时作为 `default_domain_resolver` |
| `dns-proxy` | https | `1.1.1.1` | 兜底 DoH，`detour: proxy` 经代理出站 |

DNS 规则按顺序生效：

1. `rule_set: geosite-cn` → `dns-direct`（国内域名不下发到境外 DoH）
2. 时间同步白名单（`time.windows.com`、`pool.ntp.org` 等 8 个域名）→ `dns-direct`，避免代理未就绪时系统对时失败
3. `query_type: [A, AAAA]` → `fakeip`，其余域名的 v4 / v6 一律返回假地址
4. 其余查询（含 `HTTPS` / `SVCB`）→ `final: dns-proxy`

fakeip 返回的 `198.18.0.0/15` / `fc00::/18` 由 `route.rules` 第 7、8 条接住并转给 `proxy` / `proxy6`，因此本机不再持有可能被污染的境外真实 IP。`strategy: prefer_ipv4` 只影响双栈域名在**连接**时的地址族偏好，改成 `prefer_ipv6` 即让双栈域名优先走 v6。

### 路由

| 顺序 | 规则 | 动作 |
| --- | --- | --- |
| 1 | `action: sniff` | 嗅探域名 / 协议 |
| 2 | `protocol: dns` | `hijack-dns`，接管 53 端口查询 |
| 3 | `network: udp, port: 443` | `game`，QUIC / 语音类 UDP 交给游戏出口 |
| 4 | `domain_suffix:` 游戏平台域名 | `game`，Steam / EA / Battle.net / Epic / Riot / PS / Xbox / 任天堂 / MC |
| 5 | `port_range: 27000:27100 …` | `game`，游戏联机端口段 |
| 6 | `network: udp` | `direct`，其余 UDP 兜底，避免 `http` 出站不支持 UDP |
| 7 | `ip_cidr: 198.18.0.0/15` | `proxy`，fakeip v4 假地址 |
| 8 | `ip_cidr: fc00::/18` | `proxy6`，fakeip v6 假地址 |
| 9 | `ip_is_private: true` | `direct`，内网地址不走代理 |
| 10 | `geosite-cn` 或 `geoip-cn` | `direct` |
| 11 | `ip_cidr: ["::/0"]`（此前的规则已放行国内 v6，故剩下均为境外 v6） | `proxy6` |
| — | `final` | `proxy` |

`proxy6` 是独立的 `selector`，成员仅放具备 IPv6 出口的节点（默认 `hk01`/`hk02`）。IPv4 与境外 IPv6 因此可以走不同落地：`sb.ps1 node` 切 v4 节点，`sb.ps1 node6` 切 v6 节点。

`game` 是独立出站，默认 `direct` 占位。若所在网络直连游戏商店不可达（实测 `store.steampowered.com` 解析到 Akamai 日本节点后直连 5s 超时），按 [docs/game-split-template.md](docs/game-split-template.md) 把它换成具备 UDP 能力的节点。

### 入站端口

| tag | 类型 | 监听 | 说明 |
| --- | --- | --- | --- |
| `tun-in` | tun | `172.19.0.1/30`、`fdfe:dcba:9876::1/126` | MTU 9000，gvisor 栈，`auto_route`，排除私网段；仅 TUN 开启档存在 |
| `mixed-in` | mixed | `127.0.0.1:5330` | HTTP / SOCKS 混合端口，供系统代理使用 |
| `dns-in` | direct | `127.0.0.1:5333` | 本地 DNS 测试入口 |
| `dns-in-sys` | direct | `127.0.0.2:53` | 系统 DNS 接管（IPv4） |
| `dns-in-sys6` | direct | `::1:53` | 系统 DNS 接管（IPv6） |

`clash_api` 监听 `127.0.0.1:9091`，仅本机可达。

## 脚本命令

```powershell
.\sb.ps1 status              # 内核 / 端口 / TUN / 系统代理 / 系统 DNS / 当前节点
.\sb.ps1 start|stop|restart  # 内核启停
.\sb.ps1 proxy on|off        # 系统代理开关（HKCU Internet Settings）
.\sb.ps1 dns on|off          # 系统 DNS 接管 / 还原为 DHCP
.\sb.ps1 all on|off          # 代理 + DNS 一起操作
.\sb.ps1 tun on|off          # 切换 TUN 配置档并重启内核
.\sb.ps1 node [名称]         # 查看或切换出口节点
.\sb.ps1 trace               # 查询出口 IP 与地区
.\sb.ps1 log [行数]          # 查看日志尾部
.\sb.ps1 autostart           # 自启流程：等网络 → 内核 → 代理 → DNS
```

通用参数：`-Dir` 指定 sing-box 运行目录（默认脚本所在目录）、`-Iface` 指定网卡名（默认 `WLAN`）。

`sb-fakeip.ps1` 负责 fakeip 模式的切换，只改模板、不重启内核：

```powershell
.\sb-fakeip.ps1 status     # 查看当前 DNS 模式与配置规则数
.\sb-fakeip.ps1 apply      # 用 fakeip 版覆盖 config.tun-on.json（覆盖前自动快照）
.\sb-fakeip.ps1 revert     # 还原 apply 之前的 config.tun-on.json
.\sb.ps1 tun on            # apply / revert 之后需执行一次才会生效
```

> `apply` 会用 `config.tun-on.fakeip.json` 覆盖 `config.tun-on.json`，两份模板必须保持规则集一致，否则下次 `tun on` 会丢失游戏分流规则。

## TUN 模式切换

`sb.ps1 tun on` 会把 `config.tun-on.json` 复制为 `config.json` 并重启内核，`tun off` 反之。差异仅在于 `tun-in` 入站是否存在：

- **TUN 开启**：全局接管，WSL2、安卓模拟器、不读系统代理的程序都会走分流。
- **TUN 关闭**：只有 `127.0.0.1:5330` 与 DNS 端口生效，依赖程序自行读取系统代理。

## 已验证效果

在 Windows 11 + sing-box 1.14.10 实测：

| 项目 | 结果 |
| --- | --- |
| `sing-box check` 三份配置 | 全部 rc=0 |
| 境外域名 AAAA | 真实 AAAA（如 www.google.com → 2001:4860:482a:7700::） |
| 国内域名 AAAA | 保留 AAAA，可直连 |
| 国内 IPv6 直连延迟 | 0.09–0.11s（www.taobao.com） |
| 境外 IPv6 出口 | `2001:db8:c03:1::71`（hk 节点），ipv6.icanhazip.com HTTP 200 |
| 境外 IPv6 网站 | www.google.com `curl -6` → 302，总耗时 0.93s |
| npm registry 联通 | 5/5 请求 200 |
| 出口 IP | 与 selector 当前节点一致 |
| fakeip 生效 | `nslookup www.google.com 127.0.0.1` 返回 `198.18.x.x` 假地址，`route.rules` 转 `proxy` |
| HTTPS / SVCB 放行 | 删除 reject 规则后，`UDP is not supported` 报错计数归零，HTTPS/SVCB 查询全部 NOERROR |
| 游戏分流命中 | 14 个平台域名 + 7 组端口段命中 `game` 出口（默认为 `direct` 占位） |
| 三份配置一致性 | `config.json` / `config.tun-on.json` / `config.tun-on.fakeip.json` MD5 一致，`check` 全部 rc=0 |

## 坑与版本差异（sing-box 1.14）

1. **`route` 层的 `ip_version` 已废弃**，IPv6 判定要写进 `route.rules` 的 `logical` 子规则里；若只想"除国内外全走某个出口"，直接用 `ip_cidr: ["::/0"]` 排在 `geoip-cn → direct` 之后更简单。
2. **并非所有节点都能出 IPv6**。同一份配置在纯 IPv4 落地（sg）上 `curl -6` 会连接失败（http=000），必须用 `proxy6` 选择器把 v6 流量引到具备 v6 出口的节点。判定方法：
   ```powershell
   curl.exe -6 -x http://127.0.0.1:5330 https://ipv6.icanhazip.com
   ```
   有 IPv6 地址返回才算可用。
3. **`http` 类型出站不支持 UDP 与 ICMP**。早期用 `network: udp, port: 443 → reject` 硬挡 QUIC，副作用是游戏语音、联机 UDP 全部失效；现改为 `udp/443 → game`、其余 `network: udp → direct` 兜底，`ping` 对境外地址仍不可作为连通性判据，以 `curl` 的 HTTP 状态码为准。
4. **fakeip 必须由 `route.rules` 接住**。`198.18.0.0/15` / `fc00::/18` 的规则要排在 `ip_is_private → direct` **之前**，否则假地址被判定为内网而直连，表现为"能解析、打不开"。`sb.ps1 switch` 前的 `sing-box check` 能拦住语法错误，但拦不住规则顺序错误。
5. **`HTTPS` / `SVCB` 查询不要 reject**。1.14 下 `query_type: [HTTPS, SVCB] → reject` 会让浏览器与部分 App 反复重试甚至握手失败，实测删除后 `UDP is not supported` 报错归零、HTTP/3 恢复正常。
6. **`sb-fakeip.ps1 apply` 会覆盖 `config.tun-on.json`**。fakeip 模板若不含游戏分流规则，apply 后下次 `sb.ps1 tun on` 会把规则数从 11 条退回更少版本；改模板时必须与主配置保持同步。
7. **`response_answer` 在 1.14 中是 `[]option.DNSRecordOptions`**，不接受字符串或字符串数组；`respond` 动作也不支持 `rcode` 字段。
8. **`dns` 入站类型在 1.14.10 中不存在**，本地 DNS 监听需用 `direct` 入站 + `hijack-dns` 路由规则实现。
9. **PowerShell 5.1 的 `Set-Content` / `Out-File` 写 UTF-8 会带 BOM**，JSON 带 BOM 会让 sing-box 解析失败。改配置请用无 BOM 的方式（`[IO.File]::WriteAllText` 或 Python `encoding='utf-8', newline='\n'`）。
10. **`.ps1` 含中文时请保存为 UTF-8 with BOM**，否则 PowerShell 5.1 按 ANSI 解码会乱码。
11. **`auto_route` 需要管理员权限**，非管理员运行时 TUN 会起不来，脚本对此有显式检查。
12. **`Stop-Process` 后立即重启会端口占用**，脚本改为先等进程退出再重新监听；日志超过 20 MB 自动轮转，保留 5 份。

## 安全提示

- 本仓库**不包含** `sing-box.exe`、`wintun.dll` 等二进制文件，也不包含任何真实服务器地址与凭据。
- 配置中 `tls.insecure: true` 仅用于自签证书场景，若你的节点有正规证书，请改为 `false` 并配置 `server_name`。
- `clash_api` 无鉴权，已限制在 `127.0.0.1`，请勿改为对外监听。
- 系统 DNS / 代理的修改均作用于当前用户与指定网卡，`sb.ps1 dns off` / `proxy off` 可还原。

## 排错

见 [docs/architecture.md](docs/architecture.md)。常见入口：

```powershell
.\sb.ps1 status
.\sb.ps1 log 100
nslookup example.com 127.0.0.1         # 走 sing-box DNS
nslookup example.com 127.0.0.2         # 系统 DNS 接管入口
```

## License

[MIT](LICENSE)。`rulesets/` 下的 `.srs` 规则集源自 [sing-box](https://github.com/SagerNet/sing-box) 生态的 geosite / geoip 数据，遵循其上游许可。
*（内容由AI生成，仅供参考）*
