#Requires -Version 5.1
<#
  install.ps1 — 把本仓库的配置、规则集与脚本部署到本机 sing-box 运行目录
  用法:
    .\install.ps1                          # 部署到 %LOCALAPPDATA%\sing-box
    .\install.ps1 -Dest 'D:\apps\sing-box' # 自定义目录
    .\install.ps1 -Force                   # 覆盖已存在的同名文件（会先备份）
  说明:
    本脚本不下载 sing-box 本体，请自行把 sing-box.exe 与 wintun.dll 放到目标目录。
#>
param(
  [string]$Dest = (Join-Path $env:LOCALAPPDATA 'sing-box'),
  [switch]$Force
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot

function Write-Step($m) { Write-Host "==> $m" -ForegroundColor Cyan }

Write-Step "目标目录: $Dest"
if (-not (Test-Path $Dest)) { New-Item -ItemType Directory -Path $Dest -Force | Out-Null }

$stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
$map = @(
  @{ From = (Join-Path $root 'configs\config.tun-on.json');  To = (Join-Path $Dest 'config.tun-on.json') },
  @{ From = (Join-Path $root 'configs\config.tun-on.fakeip.json'); To = (Join-Path $Dest 'config.tun-on.fakeip.json') },
  @{ From = (Join-Path $root 'configs\config.tun-off.json'); To = (Join-Path $Dest 'config.tun-off.json') },
  @{ From = (Join-Path $root 'rulesets\geosite-cn.srs');     To = (Join-Path $Dest 'geosite-cn.srs') },
  @{ From = (Join-Path $root 'rulesets\geoip-cn.srs');       To = (Join-Path $Dest 'geoip-cn.srs') },
  @{ From = (Join-Path $root 'scripts\sb.ps1');              To = (Join-Path $Dest 'sb.ps1') },
  @{ From = (Join-Path $root 'scripts\sb-fakeip.ps1');       To = (Join-Path $Dest 'sb-fakeip.ps1') }
)

foreach ($item in $map) {
  if (-not (Test-Path $item.From)) { throw "仓库文件缺失: $($item.From)" }
  if ((Test-Path $item.To) -and -not $Force) {
    Write-Host ("跳过（已存在）: {0}" -f (Split-Path -Leaf $item.To)) -ForegroundColor Yellow
    continue
  }
  if (Test-Path $item.To) { Copy-Item $item.To "$($item.To).bak-$stamp" -Force }
  Copy-Item $item.From $item.To -Force
  Write-Host ("已部署: {0}" -f (Split-Path -Leaf $item.To)) -ForegroundColor Green
}

$cfg = Join-Path $Dest 'config.json'
if (-not (Test-Path $cfg) -or $Force) {
  Copy-Item (Join-Path $Dest 'config.tun-on.json') $cfg -Force
  Write-Host '已生成 config.json（默认 TUN 开启档）' -ForegroundColor Green
}

$exe = Join-Path $Dest 'sing-box.exe'
if (Test-Path $exe) {
  Write-Step '校验配置'
  & $exe check -c $cfg
  if ($LASTEXITCODE -ne 0) { throw '配置校验失败，请检查 config.json' }
} else {
  Write-Host ("缺少 sing-box.exe，请放入 {0} 后执行: .\sb.ps1 start" -f $Dest) -ForegroundColor Yellow
}

Write-Step '后续手动操作'
Write-Host '1) 编辑 config.json，把 outbounds 中的 203.0.113.x / hk01.example.com 换成你自己的代理服务器'
Write-Host "2) 确认网卡名（当前: $((Get-NetAdapter | Where-Object Status -eq 'Up' | Select-Object -ExpandProperty Name) -join ', ')），与脚本 -Iface 保持一致"
Write-Host '3) 管理员 PowerShell 执行: .\sb.ps1 all on'
