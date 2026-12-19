#Requires -Version 5.1
<#
  sb.ps1 — sing-box 本机管理脚本（Windows）
  说明:
    脚本默认以自身所在目录作为 sing-box 运行目录，可用 -Dir 覆盖；
    网卡名默认 WLAN，可用 -Iface 覆盖（有线网卡通常是 以太网 / Ethernet）。
  用法:
    .\sb.ps1 status -Iface '以太网'
    .\sb.ps1 start -Dir 'D:\apps\sing-box'
    .\sb.ps1 status            查看内核/代理/DNS/节点状态
    .\sb.ps1 start|stop|restart
    .\sb.ps1 proxy on|off      系统代理 127.0.0.1:5330
    .\sb.ps1 dns on|off        系统 DNS 接管 127.0.0.2 / ::1，还原为 DHCP
    .\sb.ps1 all on|off        代理 + DNS 一起开关
    .\sb.ps1 tun on|off        TUN 全局接管开关（覆盖 WSL2/安卓模拟器），需管理员
    .\sb.ps1 autostart         开机自启入口：等待网络 -> 启动内核 -> 代理 + DNS
    .\sb.ps1 node [名称]       查看/切换 IPv4 出口节点 (sg01|sg02|hk01|hk02)
    .\sb.ps1 node6 [名称]      查看/切换 IPv6 出口节点 (默认 hk01|hk02)
    .\sb.ps1 trace             查看出口 IP 与线路
    .\sb.ps1 log [行数]        查看日志
#>
param(
  [string]$Action = 'status',
  [string]$Node,
  [string]$Dir,
  [string]$Iface,
  [Parameter(ValueFromRemainingArguments = $true)][string[]]$Rest
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$dir     = if ($Dir) { (Resolve-Path -LiteralPath $Dir).Path } elseif ($PSScriptRoot) { $PSScriptRoot } else { throw '无法确定 sing-box 目录，请使用 -Dir 显式指定' }
$exe     = Join-Path $dir 'sing-box.exe'
$cfg     = Join-Path $dir 'config.json'
$logPath = Join-Path $dir 'sing-box.log'
$iface   = if ($Iface) { $Iface } else { 'WLAN' }
$proxyAddr = '127.0.0.1:5330'
$dnsV4   = '127.0.0.2'
$dnsV6   = '::1'
$apiAddr = '127.0.0.1:9091'
$cfgTunOn  = Join-Path $dir 'config.tun-on.json'
$cfgTunOff = Join-Path $dir 'config.tun-off.json'
$tunName   = 'tun0'

function Write-Step($msg) { Write-Host "==> $msg" -ForegroundColor Cyan }

function Get-SbProcess { Get-Process sing-box -ErrorAction SilentlyContinue }

function Test-Admin {
  $id = [Security.Principal.WindowsIdentity]::GetCurrent()
  (New-Object Security.Principal.WindowsPrincipal $id).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

# 执行 sing-box check，返回退出码与输出。
# 必须临时把 ErrorActionPreference 切回 Continue：否则 stderr 会被 PowerShell 当
# NativeCommandError 直接抛出，掩盖掉下面更清晰的失败提示。
function Invoke-CheckCfg([string]$path) {
  $old = $ErrorActionPreference
  $ErrorActionPreference = 'Continue'
  try {
    $out = & $exe check -c $path 2>&1
    return [pscustomobject]@{ Code = $LASTEXITCODE; Out = @($out) }
  }
  finally { $ErrorActionPreference = $old }
}

function Rotate-Log([long]$limitBytes = 20971520, [int]$keep = 5) {
  if (-not (Test-Path $logPath)) { return }
  $f = Get-Item $logPath -ErrorAction SilentlyContinue
  if (-not $f -or $f.Length -le $limitBytes) { return }
  $sizeMB = [math]::Round($f.Length / 1MB, 2)
  $arc = Join-Path $dir ('sing-box.{0}.log' -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
  Move-Item $logPath $arc -Force
  Write-Host ('日志已归档: {0} ({1} MB)' -f (Split-Path $arc -Leaf), $sizeMB) -ForegroundColor Cyan
  $old = @(Get-ChildItem $dir -Filter 'sing-box.*.log' -File -ErrorAction SilentlyContinue |
      Sort-Object LastWriteTime -Descending | Select-Object -Skip $keep)
  if ($old.Count -gt 0) {
    $old | ForEach-Object {
      Write-Host ('  清理旧归档: {0} ({1} MB)' -f $_.Name, [math]::Round($_.Length / 1MB, 2)) -ForegroundColor DarkGray
    }
    $old | Remove-Item -Force -ErrorAction SilentlyContinue
  }
}

function Start-Sb {
  if (Get-SbProcess) { Write-Host 'sing-box 已在运行' -ForegroundColor Yellow; return }
  Rotate-Log
  $r = Invoke-CheckCfg $cfg
  if ($r.Code -ne 0) {
    $r.Out | ForEach-Object { Write-Host "  $_" -ForegroundColor Red }
    throw 'config.json 校验失败，已中止启动'
  }
  Start-Process -FilePath $exe -ArgumentList 'run','-c',$cfg -WorkingDirectory $dir -WindowStyle Hidden
  Start-Sleep -Seconds 3
  if (Get-SbProcess) { Write-Host 'sing-box 已启动' -ForegroundColor Green } else { throw '启动失败，请查看日志' }
}

function Stop-Sb {
  $p = Get-SbProcess
  if (-not $p) { Write-Host 'sing-box 未在运行' -ForegroundColor Yellow; return }
  $p | ForEach-Object { $_.Kill() }
  $sw = [Diagnostics.Stopwatch]::StartNew()
  while ((Get-SbProcess) -and $sw.Elapsed.TotalSeconds -lt 10) { Start-Sleep -Milliseconds 300 }
  if (Get-SbProcess) { throw 'sing-box 进程 10 秒内未退出，请手动结束后再试' }
  Write-Host 'sing-box 已停止' -ForegroundColor Yellow
}

function Wait-Network([int]$timeoutSec = 60) {
  $sw = [Diagnostics.Stopwatch]::StartNew()
  while ($sw.Elapsed.TotalSeconds -lt $timeoutSec) {
    $a = Get-NetAdapter -Name $iface -ErrorAction SilentlyContinue
    if ($a -and $a.Status -eq 'Up') { return $true }
    Start-Sleep -Seconds 2
  }
  return $false
}

function Get-TunAdapter { Get-NetAdapter -Name $tunName -IncludeHidden -ErrorAction SilentlyContinue }

function Show-Tun {
  $t = Get-TunAdapter
  if ($t -and $t.Status -eq 'Up') {
    $idx = $t.ifIndex
    $routes = @(Get-NetRoute -InterfaceIndex $idx -AddressFamily IPv4 -ErrorAction SilentlyContinue)
    $cap = @($routes | Where-Object { $_.DestinationPrefix -eq '0.0.0.0/5' -or $_.DestinationPrefix -eq '128.0.0.0/3' }).Count -gt 0
    Write-Host ("TUN       : {0} 已就绪 (ifIndex {1})，全局路由接管: {2}" -f $tunName, $idx, $(if ($cap) { '是' } else { '否' })) -ForegroundColor Green
  }
  else {
    Write-Host ("TUN       : 未启用（仅代理端口生效，WSL2/模拟器不走代理）") -ForegroundColor Yellow
  }
}

function Set-Tun([string]$mode) {
  if (-not (Test-Admin)) { throw '切换 TUN 需要管理员权限，请用管理员 PowerShell 运行' }
  $src = if ($mode -eq 'on') { $cfgTunOn } else { $cfgTunOff }
  if (-not (Test-Path $src)) { throw "缺少模板配置: $src" }

  # 1) 先校验模板：模板不合法绝不覆盖 config.json
  $r = Invoke-CheckCfg $src
  if ($r.Code -ne 0) {
    $r.Out | ForEach-Object { Write-Host "  $_" -ForegroundColor Red }
    throw ('模板校验失败，未覆盖 config.json: ' + (Split-Path $src -Leaf))
  }
  Write-Host ('模板校验通过: ' + (Split-Path $src -Leaf)) -ForegroundColor Green

  # 2) 覆盖前快照当前 config.json
  $bak = $null
  if (Test-Path $cfg) {
    $bak = Join-Path $dir ('config.json.auto-{0}' -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
    Copy-Item $cfg $bak -Force
    Write-Host ('已快照当前配置 -> ' + (Split-Path $bak -Leaf)) -ForegroundColor Cyan
  }

  Copy-Item $src $cfg -Force
  Write-Host ("已切换为 TUN {0} 配置，重启内核..." -f $mode) -ForegroundColor Cyan

  # 3) 重启失败自动回滚
  try {
    Stop-Sb
    Start-Sb
  }
  catch {
    Write-Host ('启动失败: ' + $_.Exception.Message) -ForegroundColor Red
    if ($bak) {
      Write-Host ('正在回滚到 ' + (Split-Path $bak -Leaf)) -ForegroundColor Yellow
      Copy-Item $bak $cfg -Force
      try {
        Start-Sb
        Write-Host '已回滚，内核恢复为切换前配置' -ForegroundColor Yellow
      }
      catch {
        Write-Host '回滚后仍无法启动，请手动检查 config.json 与日志' -ForegroundColor Red
      }
    }
    throw
  }
  Start-Sleep -Seconds 3
  Show-Tun
}

function Get-SysProxy {
  Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings' |
    Select-Object ProxyEnable, ProxyServer, ProxyOverride
}

function Set-ProxyOn {
  $k = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings'
  Set-ItemProperty $k -Name ProxyEnable  -Value 1 -Type DWord
  Set-ItemProperty $k -Name ProxyServer  -Value $proxyAddr
  Set-ItemProperty $k -Name ProxyOverride -Value '<local>;127.*;10.*;172.16.*;172.17.*;172.18.*;172.19.*;172.20.*;172.21.*;172.22.*;172.23.*;172.24.*;172.25.*;172.26.*;172.27.*;172.28.*;172.29.*;172.30.*;172.31.*;192.168.*;*.local'
  Write-Host "系统代理已开启 -> $proxyAddr" -ForegroundColor Green
}

function Set-ProxyOff {
  Set-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings' -Name ProxyEnable -Value 0 -Type DWord
  Write-Host '系统代理已关闭' -ForegroundColor Yellow
}

function Set-DnsOn {
  if (-not (Test-Admin)) { throw '切换系统 DNS 需要管理员权限，请用管理员 PowerShell 运行' }
  netsh interface ipv4 set dnsservers name="$iface" source=static address=$dnsV4 register=primary validate=no | Out-Null
  netsh interface ipv4 add dnsservers name="$iface" address=223.5.5.5 index=2 validate=no | Out-Null
  netsh interface ipv6 set dnsservers name="$iface" source=static address=$dnsV6 register=primary validate=no | Out-Null
  Clear-DnsClientCache
  Write-Host "系统 DNS 已接管 -> $dnsV4 (v4) / $dnsV6 (v6)" -ForegroundColor Green
}

function Set-DnsOff {
  if (-not (Test-Admin)) { throw '还原系统 DNS 需要管理员权限，请用管理员 PowerShell 运行' }
  netsh interface ipv4 set dnsservers name="$iface" source=dhcp | Out-Null
  netsh interface ipv6 set dnsservers name="$iface" source=dhcp | Out-Null
  Clear-DnsClientCache
  Write-Host '系统 DNS 已还原为自动获取' -ForegroundColor Yellow
}

function Show-Status {
  $p = Get-SbProcess
  if ($p) { Write-Host ("内核      : 运行中 (PID {0})" -f $p.Id) -ForegroundColor Green }
  else    { Write-Host '内核      : 未运行' -ForegroundColor Red }

  $ports = Get-NetUDPEndpoint -ErrorAction SilentlyContinue | Where-Object { $_.LocalPort -in 5330,5333,53 }
  $mixed = (Get-NetTCPConnection -LocalPort 5330 -State Listen -ErrorAction SilentlyContinue) -ne $null
  $api   = (Get-NetTCPConnection -LocalPort 9091 -State Listen -ErrorAction SilentlyContinue) -ne $null
  $d53v4 = ($ports | Where-Object { $_.LocalAddress -eq $dnsV4 -and $_.LocalPort -eq 53 }) -ne $null
  $d53v6 = ($ports | Where-Object { $_.LocalAddress -eq $dnsV6 -and $_.LocalPort -eq 53 }) -ne $null
  Write-Host ("代理端口  : 5330 {0}" -f $(if($mixed){'监听中'}else{'未监听'}))
  Write-Host ("clash_api : 9091 {0}" -f $(if($api){'监听中'}else{'未监听'}))
  Write-Host ("DNS 入站  : {0}:53 {1} / {2}:53 {3}" -f $dnsV4,$(if($d53v4){'监听中'}else{'未监听'}),$dnsV6,$(if($d53v6){'监听中'}else{'未监听'}))
  Show-Tun

  $sp = Get-SysProxy
  Write-Host ("系统代理  : {0}" -f $(if($sp.ProxyEnable -eq 1){"已开启 -> $($sp.ProxyServer)"}else{'已关闭'}))
  $v4 = (Get-DnsClientServerAddress -InterfaceAlias $iface -AddressFamily IPv4).ServerAddresses -join ','
  $v6 = (Get-DnsClientServerAddress -InterfaceAlias $iface -AddressFamily IPv6).ServerAddresses -join ','
  Write-Host ("系统 DNS  : v4=[{0}] v6=[{1}]" -f $v4,$v6)

  if ($api) {
    try {
      $now = Invoke-RestMethod -Uri "http://$apiAddr/proxies/proxy" -TimeoutSec 5
      Write-Host ("当前节点  : {0}" -f $now.now) -ForegroundColor Green
    } catch { Write-Host '当前节点  : 查询失败' -ForegroundColor Yellow }
  }
}

function Get-Selector([string]$sel) {
  try { Invoke-RestMethod -Uri "http://$apiAddr/proxies/$sel" -TimeoutSec 5 } catch { $null }
}

function Show-Node {
  $any = $false
  foreach ($sel in @('proxy', 'proxy6')) {
    $r = Get-Selector $sel
    if ($r) {
      $any = $true
      $label = if ($sel -eq 'proxy6') { 'v6 节点 (proxy6)' } else { 'v4 节点 (proxy) ' }
      Write-Host ("{0}: {1}" -f $label, $r.now) -ForegroundColor Green
      Write-Host ("  可选: {0}" -f ($r.all -join ', '))
    }
  }
  if (-not $any) { Write-Host '无法连接 clash_api，确认内核已启动' -ForegroundColor Red }
}

function Switch-Node([string]$name, [string]$sel = 'proxy') {
  $r = Get-Selector $sel
  if (-not $r) { Write-Host '无法连接 clash_api，确认内核已启动' -ForegroundColor Red; return }
  if ($r.all -notcontains $name) {
    Write-Host ("{0} 的成员不含 {1}，可选: {2}" -f $sel, $name, ($r.all -join ', ')) -ForegroundColor Yellow
    return
  }
  try {
    Invoke-RestMethod -Uri "http://$apiAddr/proxies/$sel" -Method Put -ContentType 'application/json' -Body (@{ name = $name } | ConvertTo-Json) -TimeoutSec 5 | Out-Null
    Start-Sleep -Milliseconds 800
    Write-Host ("已切换 {0} -> {1}" -f $sel, $name) -ForegroundColor Green
  } catch { Write-Host "切换失败: $($_.Exception.Message)" -ForegroundColor Red }
}

function Show-Trace {
  try {
    $r = Invoke-RestMethod -Uri 'https://api.ip.sb/geoip' -Proxy "http://$proxyAddr" -TimeoutSec 20
    Write-Host ("出口 IP : {0}  地区: {1}/{2}" -f $r.ip, $r.country_code, $r.city)
  } catch { Write-Host "出口查询失败: $($_.Exception.Message)" -ForegroundColor Red }
}

switch ($Action.ToLower()) {
  'start'   { Start-Sb }
  'stop'    { Stop-Sb }
  'restart' { Stop-Sb; Start-Sb }
  'status'  { Show-Status }
  'trace'   { Show-Trace }
  'node'    { if ($Node) { Switch-Node $Node 'proxy' } else { Show-Node } }
  'node6'   { if ($Node) { Switch-Node $Node 'proxy6' } else { Show-Node } }
  'proxy'   { if ($Node -eq 'on') { Set-ProxyOn } elseif ($Node -eq 'off') { Set-ProxyOff } else { Get-SysProxy | Format-List } }
  'dns'     { if ($Node -eq 'on') { Set-DnsOn } elseif ($Node -eq 'off') { Set-DnsOff } else { Get-DnsClientServerAddress -InterfaceAlias $iface | Format-Table AddressFamily,ServerAddresses -AutoSize } }
  'all'     { if ($Node -eq 'on') { Set-ProxyOn; Set-DnsOn } elseif ($Node -eq 'off') { Set-ProxyOff; Set-DnsOff } }
  'tun'     { if ($Node -eq 'on') { Set-Tun 'on' } elseif ($Node -eq 'off') { Set-Tun 'off' } else { Show-Tun } }
  'autostart' {
    Write-Host '== sing-box 开机自启 ==' -ForegroundColor Cyan
    if (-not (Wait-Network 60)) { Write-Host '网络未在 60s 内就绪，仍尝试启动' -ForegroundColor Yellow }
    try { Start-Sb } catch { Write-Host ("内核启动失败: {0}" -f $_.Exception.Message) -ForegroundColor Red; exit 1 }
    Set-ProxyOn
    if (Test-Admin) { Set-DnsOn } else { Write-Host '非管理员运行，跳过系统 DNS 接管' -ForegroundColor Yellow }
    Start-Sleep -Seconds 3
    Show-Status
  }
  'log'     { $n = if ($Node) { [int]$Node } else { 30 }; Get-Content $logPath -Tail $n }
  default   { Write-Host '未知动作，可用: status|start|stop|restart|proxy|dns|all|tun|autostart|node|node6|trace|log' -ForegroundColor Yellow }
}
