<#
  sb-fakeip.ps1 - FakeIP 配置切换助手（不改动 sb.ps1）
  用法：
    .\sb-fakeip.ps1 status    查看当前状态
    .\sb-fakeip.ps1 apply     用 fakeip 版覆盖 config.tun-on.json（仅覆盖模板，不重启内核）
    .\sb-fakeip.ps1 revert    恢复覆盖前的 config.tun-on.json
  生效方式：apply 之后执行  .\sb.ps1 tun on
#>
param(
  [ValidateSet('status', 'apply', 'revert')]
  [string]$Action = 'status',
  [switch]$Force
)

$ErrorActionPreference = 'Stop'

$dir = if ($PSScriptRoot) { $PSScriptRoot } else { Join-Path $env:LOCALAPPDATA 'sing-box' }
$exe     = Join-Path $dir 'sing-box.exe'
$fake    = Join-Path $dir 'config.tun-on.fakeip.json'
$tpl     = Join-Path $dir 'config.tun-on.json'
$preBak  = Join-Path $dir 'config.tun-on.pre-fakeip.json'

function Get-CfgStats([string]$path) {
  if (-not (Test-Path $path)) { return $null }
  $o = Get-Content $path -Raw -Encoding UTF8 | ConvertFrom-Json
  $tags = @($o.outbounds | ForEach-Object { $_.tag })
  [pscustomobject]@{
    Name      = (Split-Path $path -Leaf)
    RuleCount = @($o.route.rules).Count
    HasGame   = ($tags -contains 'game')
    Tags      = ($tags -join ',')
  }
}

function Show-Status {
  $cur = if (Test-Path $tpl) { Get-Content $tpl -Raw -Encoding UTF8 } else { '' }
  $isFake = $cur -match '"type"\s*:\s*"fakeip"'
  Write-Host ("模板 config.tun-on.json : " + $(if ($isFake) { '已启用 FakeIP' } else { '未启用 FakeIP' })) -ForegroundColor $(if ($isFake) { 'Green' } else { 'Yellow' })
  $s = Get-CfgStats $tpl
  if ($s) { Write-Host ('  规则 {0} 条 | game 出口: {1}' -f $s.RuleCount, $(if ($s.HasGame) { '有' } else { '无' })) }
  $sf = Get-CfgStats $fake
  if ($sf) { Write-Host ('fakeip 配置文件        : 存在（规则 {0} 条，game: {1}）' -f $sf.RuleCount, $(if ($sf.HasGame) { '有' } else { '无' })) }
  else { Write-Host 'fakeip 配置文件        : 缺失' }
  $sp = Get-CfgStats $preBak
  if ($sp) { Write-Host ('覆盖前备份             : 存在（规则 {0} 条，game: {1}）' -f $sp.RuleCount, $(if ($sp.HasGame) { '有' } else { '无' })) }
  else { Write-Host '覆盖前备份             : 无' }
  $p = Get-Process sing-box -ErrorAction SilentlyContinue
  Write-Host ("内核进程               : " + $(if ($p) { ($p.Id -join ',') } else { '未运行' }))
}

function Invoke-Check([string]$path) {
  $old = $ErrorActionPreference
  $ErrorActionPreference = 'Continue'
  try {
    $out = & $exe check -c $path 2>&1
    $code = $LASTEXITCODE
  }
  finally { $ErrorActionPreference = $old }
  if ($code -ne 0) {
    $out | ForEach-Object { Write-Host "  $_" -ForegroundColor Red }
    throw "校验失败: $(Split-Path $path -Leaf)"
  }
  Write-Host "校验通过: $(Split-Path $path -Leaf)" -ForegroundColor Green
}

# 防呆：目标模板规则变少或丢失 game 出口时，必须显式 -Force 才放行
function Assert-NoRegression([string]$newPath, [string]$curPath, [string]$op) {
  $n = Get-CfgStats $newPath
  $c = Get-CfgStats $curPath
  if (-not $n -or -not $c) { return }
  $warn = @()
  if ($n.RuleCount -lt $c.RuleCount) { $warn += ('规则条数将从 {0} 减少到 {1}' -f $c.RuleCount, $n.RuleCount) }
  if ($c.HasGame -and -not $n.HasGame) { $warn += '目标模板缺少 game 出口，游戏分流将丢失' }
  if ($warn.Count -eq 0) { return }
  Write-Host ('[{0}] 目标: {1}（{2} 条）  当前: {3}（{4} 条）' -f $op, $n.Name, $n.RuleCount, $c.Name, $c.RuleCount) -ForegroundColor Yellow
  $warn | ForEach-Object { Write-Host ('  ! ' + $_) -ForegroundColor Red }
  if (-not $Force) {
    throw ('检测到降级覆盖，已阻止。确认要执行请加 -Force:  .\sb-fakeip.ps1 {0} -Force' -f $op)
  }
  Write-Host '  -Force 已指定，继续执行' -ForegroundColor Yellow
}

switch ($Action) {
  'status' { Show-Status }

  'apply' {
    if (-not (Test-Path $fake)) { throw "缺少 $fake" }
    Invoke-Check $fake
    Assert-NoRegression $fake $tpl 'apply'
    if (Test-Path $tpl) {
      $snap = Join-Path $dir ('config.tun-on.before-fakeip-{0}.json' -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
      Copy-Item $tpl $snap -Force
      Write-Host ('已快照当前模板 -> ' + (Split-Path $snap -Leaf)) -ForegroundColor Cyan
      if (-not (Test-Path $preBak)) {
        Copy-Item $tpl $preBak -Force
        Write-Host ('已备份原模板 -> ' + (Split-Path $preBak -Leaf)) -ForegroundColor Cyan
      }
    }
    Copy-Item $fake $tpl -Force
    Write-Host 'config.tun-on.json 已替换为 FakeIP 版（内核尚未重启）' -ForegroundColor Green
    Write-Host '生效请执行:  .\sb.ps1 tun on' -ForegroundColor Cyan
  }

  'revert' {
    if (-not (Test-Path $preBak)) { throw '没有可恢复的备份（未执行过 apply）' }
    Invoke-Check $preBak
    Assert-NoRegression $preBak $tpl 'revert'
    Copy-Item $preBak $tpl -Force
    Write-Host 'config.tun-on.json 已恢复为覆盖前版本（内核尚未重启）' -ForegroundColor Yellow
    Write-Host '生效请执行:  .\sb.ps1 tun on' -ForegroundColor Cyan
  }
}
