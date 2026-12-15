#Requires -Version 5.1
<#
.SYNOPSIS
  Removes the watcher task and stops sharing the RTL-SDR with WSL. Leaves WSL and usbipd-win installed.
  -RemoveStack also stops the containers and deletes /opt/adsb and the config inside the distro.
#>
[CmdletBinding()]
param(
  [string]$Distro = 'Ubuntu-24.04',
  [string]$HardwareId = '0bda:2838',
  [switch]$RemoveStack
)
$ErrorActionPreference = 'Continue'

Unregister-ScheduledTask -TaskName 'ADSB-Feeder' -Confirm:$false -ErrorAction SilentlyContinue
Get-CimInstance Win32_Process |
  Where-Object { $_.CommandLine -like '*adsb-watch.ps1*' } |
  ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }

$usbipd = (Get-Command usbipd -ErrorAction SilentlyContinue).Source
if (-not $usbipd) { $usbipd = Join-Path $env:ProgramFiles 'usbipd-win\usbipd.exe' }
if (Test-Path -LiteralPath $usbipd) {
  & $usbipd detach --hardware-id $HardwareId 2>&1 | Out-Null
  & $usbipd unbind --hardware-id $HardwareId 2>&1 | Out-Null
}

if ($RemoveStack) {
  & wsl.exe -d $Distro -u root -e bash -c 'cd /opt/adsb && docker compose down; systemctl disable --now adsb-health.timer adsb-update.timer; rm -rf /opt/adsb /opt/adsb-repo /etc/adsb-node.conf'
}
Write-Host 'Removed. The dongle is back under Windows control (replug it if it does not show up).'
