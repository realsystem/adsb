# 6. Windows PC with an RTL-SDR

You have an RTL-SDR plugged into a Windows PC. This path runs the **same feeder stack as the Pi nodes** (ultrafeeder, MLAT, the three open aggregators, optional PiAware and FR24) inside WSL2, with the dongle passed through by usbipd-win.

**Status, stated plainly.** Written and reviewed, not yet run on a real Windows machine. The one piece of shell I changed (the WSL profile in `node/provision.sh`) passes `bash -n` and shellcheck. The PowerShell scripts in `windows/` could **not** be run through a PowerShell parser in my environment, so they have had a careful read-through only. Expect to fix a typo or two on first run, and check them with the one-liner in section 6.7 first.

## 6.1 Where this fits

A PC is a good **prototype bench** (docs/04) and a fine **home site** if it is on all day. It is a poor **remote or off-grid site**: a desktop draws tens of watts against the Pi's 3 W, sleeps, and reboots for updates. For those, use the Pi nodes.

## 6.2 Design and the options I rejected

```
Windows 11/10 PC
 |- usbipd-win ......... shares the dongle over USB/IP (bind is persistent, attach is not)
 |- WSL2 VM (Ubuntu, systemd on)
 |    |- vhci USB ...... the dongle appears as a normal USB device
 |    '- Docker Engine -> the same compose stack as the Pi nodes
 |         ultrafeeder (readsb + tar1090 + MLAT) -> adsb.fi, airplanes.live, adsb.lol
 '- Scheduled task "ADSB-Feeder" runs adsb-watch.ps1 at logon:
      keeps the VM alive, keeps the dongle attached, restarts things when messages stop
```

| Option | Verdict |
|---|---|
| **WSL2 + usbipd-win + this repo's stack** (chosen) | One config format and one renderer for every site. Microsoft documents the USB path. A Flightradar24 forum thread shows others feeding from Windows this way |
| Native Windows decoder (dump1090 builds, ADSB#) | I could not find a maintained route to the same MLAT clients and aggregator set, and every aggregator would need separate Windows software |
| `rtl_tcp` on Windows, decoder in WSL | The older RTL-SDR guide used it because WSL had no USB; usbipd makes it unnecessary, and a TCP hop adds jitter and sample loss. I could not confirm ultrafeeder supports an `rtl_tcp` source |
| Docker Desktop | Containers live in its own hidden distro, so USB and boot behaviour are harder to reason about. Docker Engine inside an ordinary distro is simpler (my judgement; I did not test Docker Desktop) |
| A full Hyper-V or VirtualBox VM | Heavier, and a Flightaware forum report shows the same dongle problems appear in desktop VMs anyway |

## 6.3 Requirements

- Windows 11 (build 22000 or later) is the documented target; Windows 10 is possible. x64 or ARM64 only (usbipd-win does not support 32-bit x86).
- WSL kernel 5.10.60.1 or later (`wsl --update` gets it).
- An RTL2832U dongle with a good antenna. Same advice as docs/01; on HAOS-style kernels the Blog V4 had trouble, so if yours is a V4, check `rtl_test` in step 5 of section 6.4 before blaming anything else.
- A USB 2.0 or 3.0 port **directly on the PC**, not through a hub, with a short cable.

## 6.4 Install

1. Plug the dongle in. Close SDR# or any other program that has it open.
2. Open **PowerShell as Administrator** in the `windows` folder of this repo:

```powershell
Copy-Item node.conf.example node.conf
notepad node.conf          # MLAT_USER, FEEDER_LAT, FEEDER_LON, FEEDER_ALT_M (above sea level, metres), FEEDER_TZ
Set-ExecutionPolicy -Scope Process Bypass
.\install.ps1                      # add -DisableSleep, and -MirroredNetworking on Windows 11 22H2+
```

3. If it says WSL or usbipd-win needs a reboot, reboot and run it again. It is safe to re-run.
4. Open http://localhost:8080 (tar1090). Allow a few minutes for the first image pull.
5. Verify, using the same script as the Pi bench:

```powershell
wsl -d Ubuntu-24.04 -u root /opt/adsb-repo/scripts/bench-check.sh --rtl-test
```

What the installer does: installs usbipd-win with winget, makes sure WSL2 and the distro exist with systemd enabled, `usbipd bind`s the dongle (this survives reboots), clones this repo inside WSL, writes your config to `/etc/adsb-node.conf`, runs `node/provision.sh` (which detects WSL and skips Pi-only steps: DVB blacklist, zram, hardware watchdog, auto-reboots, Tailscale), then registers the logon task.

## 6.5 How it behaves, and what is different from a Pi

- **Attach is not persistent.** Microsoft/usbipd-win: sharing survives reboots, but attaching must be redone after a reboot or when the device resets or is replugged. The watcher runs `usbipd attach --wsl --hardware-id ... --auto-attach` for you. `usbipd attach` needs no administrator rights from version 5.0.0.
- **WSL must be running** for attach to work, and Microsoft's own guide says to keep a WSL command line open to hold the VM up. The watcher starts a hidden `sleep infinity` inside WSL for exactly that reason.
- **While attached, Windows cannot use the dongle.** To use SDR# again, run `uninstall.ps1` (or `usbipd detach`).
- **Recovery ladder (Windows side)**, since a reboot inside WSL would only stop the distro: no new messages for 5 checks restarts ultrafeeder; 10 detaches and re-attaches the dongle; 15 restarts the WSL VM. Everything is logged to `%LOCALAPPDATA%\adsb-feeder\watch.log`. The Linux-side health timer still restarts the stack at 3 failures but never reboots under WSL.
- **It runs while you are logged on.** Enable automatic sign-in if this PC should come back after a Windows Update reboot, and use `-DisableSleep` (or set Power options yourself): a sleeping PC leaves gaps in coverage.
- **Remote access.** By default the map is on `localhost` only. `-MirroredNetworking` (Windows 11 22H2+) makes WSL share the PC's network, which the WSL docs say gives LAN access, but it edits the global `~\.wslconfig` (a backup is saved as `.wslconfig.adsb-backup`) and affects every WSL distro you run. For off-LAN access install the normal Windows Tailscale app; I have not verified how tailnet traffic reaches a WSL-hosted port, so test it before relying on it.

### The risk to test first: dropped samples

The USB data now crosses USB/IP, and RTL-SDRs at 2.4 Msps are sensitive to loss. Check this before anything else:

```powershell
wsl -d Ubuntu-24.04 -u root bash -c "curl -s localhost:8080/data/stats.json | jq '.last5min.local.samples_dropped'"
```

It must be `0` after an hour of traffic. If not: use a different port (ideally a motherboard port on its own controller), shorter cable, no hub, close CPU-heavy programs, and rerun. If it will not hold at zero the PC is not a good host, and MLAT sync will suffer even if ADS-B still looks fine. In that case buy the Pi node; you will have learned that cheaply.

## 6.6 Mapping the prototype test plan (docs/04) to Windows

Run every Linux command through `wsl -d Ubuntu-24.04 -u root <command>`.

| docs/04 step | On Windows |
|---|---|
| 1 USB recognition | `usbipd list` (Windows) shows state `Attached`; `lsusb` inside WSL shows `0bda:2838`. Ignore `vcgencmd` and DVB module checks |
| 2-5 first light, rate, gain, PPM | Unchanged. `rtl_test` works once the dongle is attached and the container is stopped |
| 6-7 aggregators and MLAT | Unchanged |
| 9 soak | Skip power, temperature, SD writes and RAM (not meaningful for a PC). Keep message rate, dropped samples and bandwidth |
| 10 fire drills | Unplug and replug the dongle, and `wsl --shutdown`, and watch `watch.log` recover it |

## 6.7 Validate the scripts before you run them

From any PowerShell (no admin needed), this only parses and does not execute:

```powershell
foreach ($f in 'install.ps1','adsb-watch.ps1','uninstall.ps1') {
  $e = $null; $t = $null
  [void][System.Management.Automation.Language.Parser]::ParseFile((Resolve-Path $f), [ref]$t, [ref]$e)
  if ($e.Count) { $e | ForEach-Object { "$f line $($_.Extent.StartLineNumber): $($_.Message)" } } else { "$f OK" }
}
```

## 6.8 Troubleshooting

| Symptom | Likely cause | Fix |
|---|---|---|
| `usbipd list` shows `Not shared` | Bind did not run | `usbipd bind --hardware-id 0bda:2838` as admin |
| Shows `Shared` but not `Attached` | WSL not running, or watcher not started | `Start-ScheduledTask ADSB-Feeder`; check `watch.log` |
| `lsusb` sees it, ultrafeeder cannot open it | Container started before attach | `wsl -d Ubuntu-24.04 -u root docker restart ultrafeeder` (the watcher normally does this) |
| Map empty after a Windows restart | You are not logged on, so the task did not start | Sign in, or enable auto sign-in |
| Works, then stops overnight | PC slept | `-DisableSleep` |
| `samples_dropped` above 0 | USB/IP loss | Section 6.5 |
| Install stops after WSL install | A reboot is needed | Reboot, rerun `install.ps1` |

## 6.9 Uninstall

```powershell
.\uninstall.ps1                # remove the task, unshare the dongle
.\uninstall.ps1 -RemoveStack   # also stop the containers and delete /opt/adsb inside WSL
```

## Sources

- Microsoft, "Connect USB devices" (WSL): https://learn.microsoft.com/en-us/windows/wsl/connect-usb
- usbipd-win README and WSL wiki: https://github.com/dorssel/usbipd-win and https://github.com/dorssel/usbipd-win/wiki/WSL-support
- usbipd-win release notes (`--hardware-id`, `--auto-attach`): github.com/dorssel/usbipd-win/releases
- WSL configuration (systemd, mirrored networking): https://learn.microsoft.com/windows/wsl/wsl-config and the WSL September 2023 update post
- Flightradar24 forum, "How to set up a feeder on Windows 10/11 using Windows Subsystem for Linux"
- rtl-sdr.com, "Using Windows Subsystem For Linux (WSL) to Run Linux SDR Programs on Windows 10"
- FlightAware forum, "dump1090-fa loads and connects but no recent data seen with RTLSDR V4 Blog" (VM report)
