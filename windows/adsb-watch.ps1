<#
.SYNOPSIS
  Keeps the WSL VM alive, the RTL-SDR attached to it, and the feeder producing data.
  Started at logon by the ADSB-Feeder scheduled task (see install.ps1).
#>
[CmdletBinding()]
param(
  [string]$Distro = 'Ubuntu-24.04',
  [string]$HardwareId = '0bda:2838',
  [string]$Url = 'http://localhost:8080/data/aircraft.json',
  [int]$IntervalSec = 60,
  [int]$StaleChecks = 5          # consecutive checks with no new messages before escalating
)
$ErrorActionPreference = 'Continue'

$dir = Join-Path $env:LOCALAPPDATA 'adsb-feeder'
New-Item -ItemType Directory -Force -Path $dir | Out-Null
$logFile = Join-Path $dir 'watch.log'

function Write-WatchLog([string]$Message) {
  if ((Test-Path -LiteralPath $logFile) -and ((Get-Item -LiteralPath $logFile).Length -gt 1MB)) {
    Move-Item -LiteralPath $logFile "$logFile.old" -Force
  }
  Add-Content -LiteralPath $logFile -Value ("{0} {1}" -f (Get-Date -Format 's'), $Message)
}

$usbipd = (Get-Command usbipd -ErrorAction SilentlyContinue).Source
if (-not $usbipd) { $usbipd = Join-Path $env:ProgramFiles 'usbipd-win\usbipd.exe' }
if (-not (Test-Path -LiteralPath $usbipd)) { Write-WatchLog "usbipd not found at $usbipd; exiting"; exit 1 }

function Invoke-WslRoot([string]$Command) {
  (& wsl.exe -d $Distro -u root -e bash -c $Command 2>&1) -join "`n"
}

function Test-Alive($proc) { $null -ne $proc -and -not $proc.HasExited }

$keepalive = $null   # a long-running process inside WSL keeps the VM from idling out
$attach = $null      # 'usbipd attach --auto-attach' re-attaches after unplug or WSL restart
$wasPresent = $false
$lastMessages = $null
$stale = 0

Write-WatchLog "watcher started (distro $Distro, device $HardwareId)"

while ($true) {
  if (-not (Test-Alive $keepalive)) {
    $keepalive = Start-Process -FilePath 'wsl.exe' -ArgumentList @('-d', $Distro, '-u', 'root', '-e', 'sleep', 'infinity') `
      -WindowStyle Hidden -PassThru
    Write-WatchLog 'started WSL keepalive'
    Start-Sleep -Seconds 5
  }
  if (-not (Test-Alive $attach)) {
    $attach = Start-Process -FilePath $usbipd -ArgumentList @('attach', '--wsl', '--hardware-id', $HardwareId, '--auto-attach') `
      -WindowStyle Hidden -PassThru
    Write-WatchLog 'started usbipd auto-attach'
  }

  # When the dongle shows up inside WSL (first attach or after a re-attach), restart the decoder
  # so it opens the device cleanly.
  $count = Invoke-WslRoot "lsusb 2>/dev/null | grep -ci '$HardwareId'"
  $present = ($count.Trim() -match '^[1-9]')
  if ($present -and -not $wasPresent) {
    Write-WatchLog 'dongle visible in WSL; restarting ultrafeeder'
    Invoke-WslRoot 'docker restart ultrafeeder' | Out-Null
    $stale = 0
  } elseif (-not $present -and $wasPresent) {
    Write-WatchLog 'dongle no longer visible in WSL'
  }
  $wasPresent = $present

  # Health: the message counter must keep changing (it resets to a lower number on a restart,
  # which also counts as activity).
  $messages = $null
  try { $messages = (Invoke-RestMethod -Uri $Url -TimeoutSec 5).messages } catch { $messages = $null }
  if ($null -ne $messages -and $messages -ne $lastMessages) { $stale = 0 } else { $stale++ }
  $lastMessages = $messages

  if ($stale -gt 0 -and $stale % $StaleChecks -eq 0) {
    $level = [int]($stale / $StaleChecks)
    if ($level -eq 1) {
      Write-WatchLog "no new messages for $stale checks; restarting ultrafeeder"
      Invoke-WslRoot 'docker restart ultrafeeder' | Out-Null
    } elseif ($level -eq 2) {
      Write-WatchLog 'still stale; detaching and re-attaching the dongle'
      if (Test-Alive $attach) { Stop-Process -Id $attach.Id -Force -ErrorAction SilentlyContinue }
      & $usbipd detach --hardware-id $HardwareId 2>&1 | Out-Null
      $attach = $null
      $wasPresent = $false
    } else {
      Write-WatchLog 'still stale; restarting the WSL VM'
      & wsl.exe --terminate $Distro 2>&1 | Out-Null
      if (Test-Alive $keepalive) { Stop-Process -Id $keepalive.Id -Force -ErrorAction SilentlyContinue }
      $keepalive = $null
      $wasPresent = $false
      $stale = 0
    }
  }
  Start-Sleep -Seconds $IntervalSec
}
