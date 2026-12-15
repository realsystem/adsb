#Requires -Version 5.1
<#
.SYNOPSIS
  Installs the ADS-B feeder stack on a Windows PC with an RTL-SDR, using WSL2 + usbipd-win.
.DESCRIPTION
  Run from an elevated PowerShell prompt in this folder, after copying node.conf.example to node.conf
  and editing it. Safe to re-run. See docs/06-windows.md.
#>
[CmdletBinding()]
param(
  [string]$Distro = 'Ubuntu-24.04',
  [string]$ConfigPath = (Join-Path $PSScriptRoot 'node.conf'),
  [string]$Repo = 'https://github.com/realsystem/adsb.git',
  [string]$Branch = 'main',
  [switch]$MirroredNetworking,   # Windows 11 22H2+: map reachable from the LAN / tailnet (edits ~\.wslconfig)
  [switch]$DisableSleep          # never sleep or hibernate on AC power
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

function Write-Step([string]$m) { Write-Host "`n==> $m" -ForegroundColor Cyan }

function Invoke-Wsl([string]$Command) {
  & wsl.exe -d $Distro -u root -e bash -c $Command
  if ($LASTEXITCODE -ne 0) { throw "In WSL, failed (exit $LASTEXITCODE): $Command" }
}

function Get-WslDistros {
  $old = [Console]::OutputEncoding
  try {
    [Console]::OutputEncoding = [System.Text.Encoding]::Unicode
    $raw = & cmd.exe /c 'wsl.exe --list --quiet 2>nul'
  } finally { [Console]::OutputEncoding = $old }
  @($raw | ForEach-Object { ($_ -replace "`0", '').Trim() } | Where-Object { $_ })
}

function Read-NodeConfig([string]$Path) {
  $h = @{}
  foreach ($line in Get-Content -LiteralPath $Path) {
    $l = ($line -replace '#.*$', '').Trim()
    if ($l -match '^([A-Z0-9_]+)=(.*)$') { $h[$Matches[1]] = $Matches[2].Trim() }
  }
  $h
}

# ---------------------------------------------------------------- preflight
Write-Step 'Preflight'
$principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
  throw 'Run this script from an elevated (Administrator) PowerShell.'
}
$build = [Environment]::OSVersion.Version.Build
if ($build -lt 19044) { throw "Windows build $build is too old for WSL2 + usbipd-win (need Windows 10 21H2 or later)." }
if ($env:PROCESSOR_ARCHITECTURE -notin @('AMD64', 'ARM64')) { throw 'usbipd-win needs an x64 or ARM64 PC.' }
if ($MirroredNetworking -and $build -lt 22621) { throw 'Mirrored networking needs Windows 11 22H2 (build 22621) or later.' }

if (-not (Test-Path -LiteralPath $ConfigPath)) {
  Copy-Item (Join-Path $PSScriptRoot 'node.conf.example') $ConfigPath
  throw "Created $ConfigPath. Edit it (coordinates, altitude, MLAT_USER) and run this script again."
}
$cfg = Read-NodeConfig $ConfigPath
foreach ($k in 'MLAT_USER', 'FEEDER_LAT', 'FEEDER_LON', 'FEEDER_ALT_M', 'FEEDER_TZ') {
  if (-not $cfg.ContainsKey($k) -or [string]::IsNullOrWhiteSpace($cfg[$k])) { throw "$k is missing in $ConfigPath" }
}
if ($cfg['MLAT_USER'] -notmatch '^[A-Za-z0-9_-]+$') { throw 'MLAT_USER may only contain letters, digits, - and _' }
if ([double]$cfg['FEEDER_LAT'] -eq 0 -and [double]$cfg['FEEDER_LON'] -eq 0) {
  throw 'FEEDER_LAT/FEEDER_LON are still 0. MLAT needs your real antenna position.'
}

# ---------------------------------------------------------------- usbipd-win
Write-Step 'usbipd-win'
function Find-Usbipd {
  $c = Get-Command usbipd -ErrorAction SilentlyContinue
  if ($c) { return $c.Source }
  $p = Join-Path $env:ProgramFiles 'usbipd-win\usbipd.exe'
  if (Test-Path -LiteralPath $p) { return $p }
  $null
}
$usbipd = Find-Usbipd
if (-not $usbipd) {
  & winget.exe install --exact --id dorssel.usbipd-win --accept-package-agreements --accept-source-agreements
  $usbipd = Find-Usbipd
  if (-not $usbipd) { throw 'usbipd-win was installed but is not available yet. Reboot, then run this script again.' }
}
Write-Host "using $usbipd"

# ---------------------------------------------------------------- WSL
Write-Step "WSL2 and $Distro"
& cmd.exe /c 'wsl.exe --version >nul 2>&1'
if ($LASTEXITCODE -ne 0) {
  & wsl.exe --install --no-distribution
  throw 'WSL was installed. Reboot Windows, then run this script again.'
}
& wsl.exe --update
if ((Get-WslDistros) -notcontains $Distro) {
  & wsl.exe --install -d $Distro --no-launch
  if ((Get-WslDistros) -notcontains $Distro) { throw "$Distro is not registered yet. Reboot if Windows asks, then run this script again." }
}

$wslConf = (& wsl.exe -d $Distro -u root -e bash -c 'cat /etc/wsl.conf 2>/dev/null || true') -join "`n"
if ($wslConf -notmatch 'systemd\s*=\s*true') {
  Invoke-Wsl 'printf "\n[boot]\nsystemd=true\n" >> /etc/wsl.conf'
  & wsl.exe --terminate $Distro
  Start-Sleep -Seconds 3
}
Invoke-Wsl 'systemctl is-system-running --wait >/dev/null 2>&1 || true'

if ($MirroredNetworking) {
  Write-Step 'Mirrored networking (~\.wslconfig)'
  $wc = Join-Path $env:USERPROFILE '.wslconfig'
  if (Test-Path -LiteralPath $wc) { Copy-Item $wc "$wc.adsb-backup" -Force }
  $text = if (Test-Path -LiteralPath $wc) { Get-Content -LiteralPath $wc -Raw } else { '' }
  if ($text -match '(?im)^\s*networkingMode\s*=') {
    $text = $text -replace '(?im)^\s*networkingMode\s*=.*$', 'networkingMode=mirrored'
  } elseif ($text -match '(?im)^\[wsl2\]\s*$') {
    $text = $text -replace '(?im)^\[wsl2\]\s*$', "[wsl2]`r`nnetworkingMode=mirrored"
  } else {
    $text = $text.TrimEnd() + "`r`n[wsl2]`r`nnetworkingMode=mirrored`r`n"
  }
  Set-Content -LiteralPath $wc -Value $text -Encoding ASCII
  & wsl.exe --shutdown
  Start-Sleep -Seconds 3
}

# ---------------------------------------------------------------- the dongle
Write-Step 'RTL-SDR: share it with WSL'
$list = (& $usbipd list) -join "`n"
$m = [regex]::Match($list, '(?m)^\s*(\d+-\d+(?:\.\d+)*)\s+(0bda:28(?:32|38))\s')
if (-not $m.Success) {
  Write-Host $list
  throw 'No RTL2832U dongle (0bda:2832 or 0bda:2838) found. Plug it in and run this script again.'
}
$busId = $m.Groups[1].Value
$hw = $m.Groups[2].Value
Write-Host "found $hw at bus id $busId"
& $usbipd bind --hardware-id $hw
if ($LASTEXITCODE -ne 0) { & $usbipd bind --busid $busId }
if ($LASTEXITCODE -ne 0) { throw 'usbipd bind failed (see the message above).' }

# ---------------------------------------------------------------- Linux side
Write-Step 'Install the feeder stack inside WSL'
Invoke-Wsl 'apt-get update -qq && apt-get install -y -qq git ca-certificates >/dev/null'
Invoke-Wsl "if [ -d /opt/adsb-repo/.git ]; then git -C /opt/adsb-repo pull --ff-only; else git clone --depth 1 --branch $Branch $Repo /opt/adsb-repo; fi"
Get-Content -LiteralPath $ConfigPath -Raw |
  & wsl.exe -d $Distro -u root -e bash -c "tr -d '\r' > /etc/adsb-node.conf && chmod 600 /etc/adsb-node.conf"
if ($LASTEXITCODE -ne 0) { throw 'Could not write /etc/adsb-node.conf in WSL.' }
Invoke-Wsl '/opt/adsb-repo/node/provision.sh'

# ---------------------------------------------------------------- watcher
Write-Step 'Install the Windows watcher (scheduled task at logon)'
$dir = Join-Path $env:LOCALAPPDATA 'adsb-feeder'
New-Item -ItemType Directory -Force -Path $dir | Out-Null
$watch = Join-Path $dir 'adsb-watch.ps1'
Copy-Item (Join-Path $PSScriptRoot 'adsb-watch.ps1') $watch -Force

$me = "$env:USERDOMAIN\$env:USERNAME"
$arg = "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$watch`" -Distro `"$Distro`" -HardwareId $hw"
$action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument $arg
$trigger = New-ScheduledTaskTrigger -AtLogOn -User $me
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable `
  -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1) -ExecutionTimeLimit ([TimeSpan]::Zero)
$principal = New-ScheduledTaskPrincipal -UserId $me -LogonType Interactive -RunLevel Limited
Register-ScheduledTask -TaskName 'ADSB-Feeder' -Action $action -Trigger $trigger -Settings $settings -Principal $principal -Force | Out-Null
Start-ScheduledTask -TaskName 'ADSB-Feeder'

if ($DisableSleep) {
  Write-Step 'Power: never sleep or hibernate on AC'
  & powercfg.exe /change standby-timeout-ac 0
  & powercfg.exe /change hibernate-timeout-ac 0
}

Write-Host "`nDone. Give it a minute, then open http://localhost:8080 (tar1090)." -ForegroundColor Green
Write-Host "Watcher log: $dir\watch.log"
Write-Host "Checks:      wsl -d $Distro -u root /opt/adsb-repo/scripts/bench-check.sh"
Write-Host 'Reminder:    the watcher runs while you are logged on. Enable automatic sign-in if this PC should recover from reboots unattended.'
