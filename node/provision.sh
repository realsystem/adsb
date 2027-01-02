#!/usr/bin/env bash
# Idempotent node provisioning for Raspberry Pi OS Lite (Bookworm, 64-bit
# recommended) or any Debian-based system.
#
#   sudo ./node/provision.sh                 configure this box as a node
#                                            (uses /etc/adsb-node.conf if present)
#   sudo GOLDEN=1 ./node/provision.sh        build a golden image: install
#                                            everything, configure nothing
#                                            per-node, arm first-boot personalise
#
# With SHARED_HOST=1 in /etc/adsb-node.conf the machine belongs to other software:
# only the receiver is installed (see shared_host below). No system settings, no
# Docker install, configuration or restart, no firewall, no reboot, no pruning.
#
# Safe to re-run; Ansible runs it for fleet-wide convergence.
set -euo pipefail

[[ $EUID -eq 0 ]] || { echo "run as root (sudo)" >&2; exit 1; }
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ADSB_DIR=/opt/adsb
GOLDEN="${GOLDEN:-0}"
# WSL2 profile (Windows PC, see docs/06): no hardware watchdog, zram, kernel
# module blacklist, auto-reboots or Tailscale (use the Windows Tailscale app).
WSL=0
grep -qi microsoft /proc/version 2>/dev/null && WSL=1
export DEBIAN_FRONTEND=noninteractive
conf() { sed -n "s/^$1=\([^#[:space:]]*\).*/\1/p" /etc/adsb-node.conf 2>/dev/null | tail -1; }
say() { printf '\n==> %s\n' "$*"; }

install_units() { # name...
  local u
  for u in "$@"; do install -m 0644 "$REPO_DIR/node/systemd/$u" "/etc/systemd/system/$u"; done
  systemctl daemon-reload
}

flight_log() { # FLIGHT_LOG=1: save the aircraft seen to CSV files in /var/lib/adsb-flightlog
  if [[ "$(conf FLIGHT_LOG)" == 1 ]]; then
    say "flight log"
    command -v python3 >/dev/null || apt-get install -y -qq --no-install-recommends python3 >/dev/null
    install -m 0755 "$REPO_DIR/node/bin/adsb-flightlog.py" /usr/local/sbin/adsb-flightlog
    install_units adsb-flightlog.service
    systemctl enable adsb-flightlog.service
    systemctl restart adsb-flightlog.service      # reads its settings at the start
  elif [[ -e /etc/systemd/system/adsb-flightlog.service ]]; then
    say "flight log off (its files stay)"
    systemctl disable --now adsb-flightlog.service
  fi
}

shared_host() {
  local missing=() p f v
  [[ "$GOLDEN" != 1 ]] || { echo "GOLDEN=1 and SHARED_HOST=1 exclude each other" >&2; exit 1; }
  docker info >/dev/null 2>&1 || { echo "shared host: Docker is not running here, and this installer does not install it" >&2; exit 1; }
  v=$(docker compose version --short 2>/dev/null) || { echo "shared host: the docker compose plugin is missing" >&2; exit 1; }
  v=${v#v}
  [[ "$(printf '%s\n' 2.24.4 "$v" | sort -V | head -1)" == 2.24.4 ]] \
    || { echo "shared host: docker compose $v is too old, 2.24.4 or newer is needed" >&2; exit 1; }

  say "shared host: missing tools only"
  for p in curl jq; do command -v "$p" >/dev/null || missing+=("$p"); done
  if (( ${#missing[@]} )); then
    export NEEDRESTART_SUSPEND=1      # Ubuntu would otherwise restart services after apt
    apt-get update -qq
    apt-get install -y -qq --no-install-recommends --no-upgrade "${missing[@]}" >/dev/null
  fi

  say "shared host: node files"
  install -d "$ADSB_DIR"
  for f in docker-compose.yml docker-compose.shared.yml docker-compose.radio.yml; do
    install -m 0644 "$REPO_DIR/node/$f" "$ADSB_DIR/$f"
  done
  for f in adsb-render adsb-radio adsb-health adsb-update; do
    install -m 0755 "$REPO_DIR/node/bin/$f.sh" "/usr/local/sbin/$f"
  done
  install -D -m 0644 "$REPO_DIR/node/udev/85-adsb-radio.rules" /etc/udev/rules.d/85-adsb-radio.rules
  udevadm control --reload-rules 2>/dev/null || true
  install_units adsb-radio.service adsb-health.service adsb-health.timer adsb-update.service adsb-update.timer
  systemctl enable adsb-radio.service

  say "shared host: start the stack"
  /usr/local/sbin/adsb-radio apply --pull
  systemctl enable --now adsb-health.timer
  if [[ "$(conf AUTO_UPDATE)" == 0 ]]; then
    systemctl disable --now adsb-update.timer
  else
    systemctl enable --now adsb-update.timer
  fi

  flight_log

  for f in /etc/systemd/system.conf.d/watchdog.conf /etc/apt/apt.conf.d/52adsb-unattended \
           /etc/modprobe.d/blacklist-rtlsdr.conf /etc/systemd/journald.conf.d/adsb.conf; do
    [[ ! -e "$f" ]] || echo "note: $f is left from an earlier dedicated setup; remove it if this host should not have it"
  done
  say "done"
}

if [[ "$(conf SHARED_HOST)" == 1 ]]; then shared_host; exit 0; fi
ALLOW_REBOOT="$(conf ALLOW_REBOOT)"; ALLOW_REBOOT="${ALLOW_REBOOT:-1}"

say "packages"
apt-get update -qq
apt-get install -y -qq ca-certificates curl jq git rtl-sdr vnstat usbutils >/dev/null
if [[ "$WSL" != 1 ]]; then
  apt-get install -y -qq unattended-upgrades zram-tools >/dev/null
fi

if [[ "$WSL" != 1 ]]; then
say "RTL-SDR: keep the kernel DVB drivers off the dongle, allow non-root USB access"
cat > /etc/modprobe.d/blacklist-rtlsdr.conf <<'EOF'
blacklist dvb_usb_rtl28xxu
blacklist rtl2832
blacklist rtl2830
blacklist rtl2832_sdr
blacklist r820t
blacklist dvb_usb_v2
blacklist dvb_core
EOF
cat > /etc/udev/rules.d/20-rtlsdr.rules <<'EOF'
SUBSYSTEM=="usb", ATTRS{idVendor}=="0bda", ATTRS{idProduct}=="2832", MODE="0666", GROUP="plugdev"
SUBSYSTEM=="usb", ATTRS{idVendor}=="0bda", ATTRS{idProduct}=="2838", MODE="0666", GROUP="plugdev"
EOF
udevadm control --reload-rules || true
for m in dvb_usb_rtl28xxu rtl2832 rtl2832_sdr r820t; do modprobe -r "$m" 2>/dev/null || true; done

say "write minimisation: volatile journal, zram swap instead of an SD swapfile, noatime"
install -d /etc/systemd/journald.conf.d
cat > /etc/systemd/journald.conf.d/adsb.conf <<'EOF'
[Journal]
Storage=volatile
RuntimeMaxUse=32M
EOF
systemctl restart systemd-journald || true
if systemctl list-unit-files dphys-swapfile.service >/dev/null 2>&1; then
  systemctl disable --now dphys-swapfile 2>/dev/null || true
fi
cat > /etc/default/zramswap <<'EOF'
ALGO=zstd
PERCENT=60
PRIORITY=100
EOF
systemctl enable --now zramswap 2>/dev/null || true
sed -i -E '/\sext4\s/ { /noatime/! s/(\sext4\s+)(\S+)/\1\2,noatime/ }' /etc/fstab

if [[ "$ALLOW_REBOOT" == 1 ]]; then
say "hardware watchdog via systemd (Pi SoC watchdog max is ~15 s)"
install -d /etc/systemd/system.conf.d
cat > /etc/systemd/system.conf.d/watchdog.conf <<'EOF'
[Manager]
RuntimeWatchdogSec=15
RebootWatchdogSec=5min
ShutdownWatchdogSec=5min
EOF
else
  rm -f /etc/systemd/system.conf.d/watchdog.conf
fi

say "unattended OS security updates (containers are refreshed by adsb-update.timer)"
auto_reboot=true; [[ "$ALLOW_REBOOT" == 1 ]] || auto_reboot=false
cat > /etc/apt/apt.conf.d/52adsb-unattended <<EOF
Unattended-Upgrade::Automatic-Reboot "$auto_reboot";
Unattended-Upgrade::Automatic-Reboot-WithUsers "true";
Unattended-Upgrade::Automatic-Reboot-Time "04:30";
Unattended-Upgrade::Remove-Unused-Dependencies "true";
EOF
cat > /etc/apt/apt.conf.d/20auto-upgrades <<'EOF'
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
EOF
fi

say "Docker (logs go to the volatile journal, not the SD card)"
if ! command -v docker >/dev/null; then
  curl -fsSL https://get.docker.com | sh
fi
install -d /etc/docker
cat > /etc/docker/daemon.json.new <<'EOF'
{
  "log-driver": "journald"
}
EOF
systemctl enable --now docker
if cmp -s /etc/docker/daemon.json.new /etc/docker/daemon.json; then
  rm -f /etc/docker/daemon.json.new
else
  mv /etc/docker/daemon.json.new /etc/docker/daemon.json
  systemctl restart docker
fi

if [[ "$WSL" != 1 ]]; then
say "Tailscale"
if ! command -v tailscale >/dev/null; then
  curl -fsSL https://tailscale.com/install.sh | sh
fi
systemctl enable --now tailscaled
fi

say "install node files"
install -d "$ADSB_DIR"
install -m 0644 "$REPO_DIR/node/docker-compose.yml" "$ADSB_DIR/docker-compose.yml"
for f in adsb-render adsb-radio adsb-health adsb-update adsb-personalize adsb-sanitize; do
  install -m 0755 "$REPO_DIR/node/bin/$f.sh" "/usr/local/sbin/$f"
done
install_units adsb-health.service adsb-health.timer adsb-update.service adsb-update.timer adsb-personalize.service
systemctl enable adsb-health.timer adsb-update.timer
if [[ "$WSL" != 1 ]]; then
  systemctl enable adsb-personalize.service   # no-op at boot unless a node env file is present on the boot partition
fi

if [[ "$GOLDEN" == "1" ]]; then
  say "pre-pulling every image so first boot of each clone only fetches deltas"
  touch "$ADSB_DIR/.env" "$ADSB_DIR/ultrafeeder.env"
  (cd "$ADSB_DIR" && COMPOSE_PROFILES=piaware,fr24 docker compose pull --quiet)
  say "golden image prepared. Next: sudo adsb-sanitize   (powers the Pi off), then image the card."
  exit 0
fi

if [[ -r /etc/adsb-node.conf ]]; then
  say "render config and start the stack"
  /usr/local/sbin/adsb-render /etc/adsb-node.conf
  (cd "$ADSB_DIR" && docker compose pull --quiet && docker compose up -d --remove-orphans)
  systemctl start adsb-health.timer adsb-update.timer   # enabled above; without this they wait for a reboot
  flight_log
else
  say "no /etc/adsb-node.conf yet: copy node/node.env.example there, fill it in, re-run"
fi
say "done"
