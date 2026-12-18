#Requires -Version 5.1
<#
  register-autostart.ps1 — 注册/删除开机自启计划任务
  用法:
    .\register-autostart.ps1                       # 注册（延迟 20 秒，最高权限）
    .\register-autostart.ps1 -DelaySeconds 30
    .\register-autostart.ps1 -Remove               # 删除任务
  说明:
    任务以最高权限运行，登录后触发 sb.ps1 autostart：等待网络 -> 启动内核 -> 系统代理 -> DNS 接管 -> 打印状态。
#>
param(
  [string]$TaskName = 'sing-box Autostart',
  [int]$DelaySeconds = 20,
  [string]$Dir,
  [string]$Iface,
  [switch]$Remove
)

$ErrorActionPreference = 'Stop'

if ($Remove) {
  Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue
  Write-Host "已删除计划任务: $TaskName" -ForegroundColor Yellow
  return
}

$sbPath = Join-Path $PSScriptRoot 'sb.ps1'
if (-not (Test-Path $sbPath)) { throw "未找到 sb.ps1: $sbPath" }
if ($Dir) { $sbPath = $sbPath; $argDir = " -Dir '$Dir'" } else { $argDir = '' }
if ($Iface) { $argIface = " -Iface '$Iface'" } else { $argIface = '' }

$arg = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$sbPath`" autostart$argDir$argIface"
$action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument $arg
$trigger = New-ScheduledTaskTrigger -AtLogOn -User $env:USERNAME
$trigger.Delay = "PT${DelaySeconds}S"
$principal = New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" -LogonType Interactive -RunLevel Highest
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -ExecutionTimeLimit ([TimeSpan]::Zero)

Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Force | Out-Null
Write-Host "已注册计划任务: $TaskName（延迟 ${DelaySeconds}s，最高权限）" -ForegroundColor Green
Get-ScheduledTask -TaskName $TaskName | Select-Object TaskName, State | Format-Table -AutoSize
