---
AIGC:
    Label: "1"
    ContentProducer: 001191440300708461136T1XGW3
    ProduceID: 09f8934c4e2b37dbc283faae4b8c58a5_eab6b412fb3d11f195495254007c7a16
    ReservedCode1: /E7ckbvBaer2qe0nl7V3PWyOjnNDsuhtOlvwdrqUPuJI0dHQsndr7TfbV3Iyp6EAZ0w+J0addIstYWNG3ZE58tnDsOTJuvuwDYRD+RSoBLtYXYkIQZlVE9z+0+Ry+YtZZehfq3JxDG6vqffG694lPjwS7+Y7uUwYEvXTNsnUr/SU+uZVRulvauMjLGc=
    ContentPropagator: 001191440300708461136T1XGW3
    PropagateID: 09f8934c4e2b37dbc283faae4b8c58a5_eab6b412fb3d11f195495254007c7a16
    ReservedCode2: /E7ckbvBaer2qe0nl7V3PWyOjnNDsuhtOlvwdrqUPuJI0dHQsndr7TfbV3Iyp6EAZ0w+J0addIstYWNG3ZE58tnDsOTJuvuwDYRD+RSoBLtYXYkIQZlVE9z+0+Ry+YtZZehfq3JxDG6vqffG694lPjwS7+Y7uUwYEvXTNsnUr/SU+uZVRulvauMjLGc=
---

# 游戏流量分流模板（sing-box）

状态：已写入 `config.json` / `config.tun-on.json` / `config.tun-on.fakeip.json`，三份 **MD5 一致**，`sing-box check` **ExitCode=0**，**已于 2026-12-19 08:26 重载生效**（内核 PID 50072）。
当前 `game` 出口为 `direct` 占位，**行为等于直连，无副作用**；拿到支持 UDP 的节点后按第 3 节替换即可。

---

## 1. 出口占位（outbounds 末尾，`direct` 之前）

```json
{
  "type": "direct",
  "tag": "game"
}
```

## 2. 分流规则及最终顺序（共 11 条，2026-12-19 实测修订）

| # | 匹配条件 | 动作 → 出口 | 作用 |
|---|---|---|---|
| 1 | 全部 | `sniff` | 嗅探协议 / 域名 |
| 2 | `protocol: dns` | `hijack-dns` | TUN 内 DNS 劫持 |
| 3 | `network: udp` + `port: 443` | route → **game** | 原为 `reject`，现放下给游戏节点（覆盖 QUIC 类游戏） |
| 4 | `domain_suffix`（14 个游戏域） | route → **game** | 插在 fakeip 之前，域名型游戏不会被假地址抢走 |
| 5 | `port_range`（7 组） | route → **game** | 游戏端口段（TCP + UDP 通吃） |
| 6 | `network: udp` | route → **direct** | **所有剩余 UDP 无条件直连**——http 节点不支持 UDP，任何 UDP 落到 `final=proxy` 都会刷报错 |
| 7 | `ip_cidr: 198.18.0.0/15` | route → proxy | fakeip v4 段（到这里只剩 TCP） |
| 8 | `ip_cidr: fc00::/18` | route → proxy6 | fakeip v6 段（到这里只剩 TCP） |
| 9 | `ip_is_private: true` | route → direct | 局域网联机不走代理 |
| 10 | `rule_set: geosite-cn, geoip-cn` | route → direct | 国内流量直连 |
| 11 | `ip_cidr: ::/0` | route → proxy6 | 剩余 IPv6 |
| — | `final` | → proxy | 剩余 IPv4（经规则 6 拦截后，此处只可能是 TCP） |

### 2.1 游戏域名（规则 4）

```
steampowered.com  steamcommunity.com  steamcontent.com
ea.com  blizzard.com  battle.net  epicgames.com
ubisoft.com  riotgames.com  playstation.net
xboxlive.com  nintendo.net  minecraft.net  mojang.com
```

### 2.2 游戏端口（规则 9）

| 端口段 | 覆盖 |
|---|---|
| `27000:27100` | Steam 游戏服务器 / CM（TCP+UDP） |
| `3074:3074` | Xbox Live |
| `3478:3480` | PSN / Xbox NAT 穿透 |
| `4379:4380` | Xbox 语音 |
| `25565:25565` | Minecraft Java |
| `19132:19133` | Minecraft Bedrock |
| `9987:9987` | TeamSpeak |

> `port_range` 单端口必须写 `start:start`（`3074:3074`），写 `"3074"` 会报 `bad port range`。

### 2.3 顺序设计要点（含 2026-12-19 排障结论）

- **规则 6（UDP 兜底）是整套规则的关键**：`sg01/sg02/hk01/hk02` 全是 http 类型，不支持 UDP。此前 UDP 目标落到 `final=proxy`，日志持续刷 `router: UDP is not supported by outbound: sg01`（旧日志峰值 4339 条 / 20.8 万行）。加上无条件 `network: udp → direct` 后，重载后 75 秒采样该报错为 **0**。
- **`ip_version` 实测不可靠，已弃用**：内核 1.14.10 下 `{"network":"udp","ip_version":4,...}` 规则不生效——`198.18.0.3:123`、`198.18.0.4:123`、`[fc00::4]:123` 这些 UDP 仍落到 `final=proxy`。改用无条件 `network: udp` 兜底才真正生效，不要再用 `ip_version` 做 UDP 分流。
- **规则 3、4 必须在 7 之前**：否则 UDP 443 被 reject、fakeip 段被 proxy 抢先，游戏永远接不到。
- **规则 5（端口段）从原来的第 9 位上移到第 5 位**：`port_range` 对 TCP/UDP 都生效，必须排在 UDP 兜底（规则 6）之前，否则游戏 UDP 会先被直连吃掉。
- **规则 7、8 不再需要 `network: tcp` 限定**：UDP 已在规则 6 全部截走，fakeip 段规则自然只处理 TCP。早前试过加 `network: tcp` 来绕过 UDP 报错，**无效**（说明报错流量根本没走到这两条规则）。
- **DNS 层给时间同步域名开了直连解析**：`time.windows.com`、`time.cloudflare.com` 等 8 个域名在 `dns.rules` 第 2 条走 `dns-direct`，拿真实 IP 而非 fakeip 假地址，避免 NTP（UDP 123）打到假地址失败。

---

## 3. 填节点：把 `game` 换成真节点

### 3.1 hysteria2（推荐，原生 UDP + 全端口 + 抗丢包）

```json
{
  "type": "hysteria2",
  "tag": "game",
  "server": "节点域名或IP",
  "server_port": 443,
  "password": "密码",
  "tls": { "enabled": true, "server_name": "节点域名", "insecure": true }
}
```

### 3.2 shadowsocks 2022

```json
{
  "type": "shadowsocks",
  "tag": "game",
  "server": "节点域名或IP",
  "server_port": 8388,
  "method": "2022-blake3-aes-128-gcm",
  "password": "base64密钥"
}
```

### 3.3 tuic v5

```json
{
  "type": "tuic",
  "tag": "game",
  "server": "节点域名或IP",
  "server_port": 443,
  "uuid": "UUID",
  "password": "密码",
  "congestion_control": "bbr",
  "tls": { "enabled": true, "server_name": "节点域名", "insecure": true }
}
```

替换后必须校验：

```powershell
cd $env:LOCALAPPDATA\sing-box
.\sing-box.exe check -c .\config.json
```

---

## 4. 生效与回滚

```powershell
# 生效（会短暂断网）
cd $env:LOCALAPPDATA\sing-box
.\sb.ps1 tun on

# 回滚到「补 IPv6 UDP 规则前」版本
Copy-Item .\backup-20261219-game-v3\config.json.bak .\config.json -Force
Copy-Item .\backup-20261219-game-v3\config.tun-on.json.bak .\config.tun-on.json -Force

# 回滚到「仅预留模板」版本
Copy-Item .\backup-20261219-game-v2\config.json.bak .\config.json -Force
Copy-Item .\backup-20261219-game-v2\config.tun-on.json.bak .\config.tun-on.json -Force

# 回滚到「未做任何游戏分流」版本
Copy-Item .\backup-20261219-game\config.json.bak .\config.json -Force
Copy-Item .\backup-20261219-game\config.tun-on.json.bak .\config.tun-on.json -Force
```

---

## 5. 剩余注意事项

1. **`network: udp → direct` 兜底条范围大**：目前所有非游戏 UDP 都直连（含网页 QUIC、视频、语音）。拿到支持 UDP 的节点后，若想让它们走代理，把规则 6 的 `direct` 改成 `game`，但要确认该节点真的支持 UDP 与全端口。
2. **http 节点不支持 UDP 是根本约束**：`sg01/sg02/hk01/hk02` 均为 http 类型。203 字形报错（`UDP is not supported by outbound`）已由规则 6 根治，但代价是这些 UDP 不再经代理。
3. **hk01 域名解析依赖 `dns-direct`（223.5.5.5）**：`hk01.example.com` 若被污染，节点直接不可达。建议后续换 IP 或单独指定解析器。
4. **日志轮转已实现**：`sb.ps1` 的 `Rotate-Log` 在内核启动前检查，超过 **20 MB** 自动归档为 `sing-box.{yyyyMMdd-HHmmss}.log`，保留最近 **5 份**。2026-12-19 08:17 已归档一份 23.6 MB。
5. **`sb.ps1 tun on/off` 已带防呆**：先 `check` 模板，失败则**不覆盖** `config.json`；覆盖前自动快照 `config.json.auto-{时间戳}`；`Stop-Sb`/`Start-Sb` 失败会自动回滚快照并重启。两条路径均已实测（非法模板 / 端口冲突启动失败）。
6. **TUN 参数**：`mtu: 9000`、`strict_route: false` 为既有设计，`route_exclude_address` 的 `172.16.0.0/12` 覆盖了 tun 自身 `172.19.0.1/30`，若本机存在 172.19.x.x 实网需注意。
*（内容由AI生成，仅供参考）*
