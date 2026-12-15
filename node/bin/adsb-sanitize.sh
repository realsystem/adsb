#!/usr/bin/env bash
# Strip every per-node identity from a golden node, then power off so the card
# can be imaged. Run ONLY on the golden/template node.
set -euo pipefail
[[ $EUID -eq 0 ]] || { echo "run as root" >&2; exit 1; }

read -r -p "This erases node identity (SSH host keys, tailnet login, config) and powers off. Type YES: " ans
[[ "$ans" == "YES" ]] || { echo "aborted"; exit 1; }

(cd /opt/adsb && docker compose down) 2>/dev/null || true
tailscale logout 2>/dev/null || true
systemctl stop tailscaled
rm -f /var/lib/tailscale/tailscaled.state

rm -f /etc/ssh/ssh_host_*
: > /etc/machine-id                                # systemd regenerates it on next boot
rm -f /var/lib/dbus/machine-id
rm -f /etc/adsb-node.conf /opt/adsb/.env /opt/adsb/ultrafeeder.env
rm -rf /opt/adsb/ultrafeeder /var/lib/adsb-health /var/lib/adsb-personalized
rm -f /home/*/.bash_history /root/.bash_history

docker image prune -f >/dev/null 2>&1 || true     # keep pulled images: faster first boot
journalctl --vacuum-time=1s >/dev/null 2>&1 || true
apt-get clean
fstrim -av || true
sync
echo "sanitised. Powering off; image the card, then add adsb-node.env per clone."
systemctl poweroff
