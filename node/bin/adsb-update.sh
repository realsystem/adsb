#!/usr/bin/env bash
# Weekly container refresh (adsb-update.timer). Pulls new images, recreates only
# what changed, then prunes old layers. Rolls nothing back automatically: if the
# health check fails afterwards, adsb-health restarts/reboots and you still have
# remote access over Tailscale to pin an older tag.
set -euo pipefail
ADSB_DIR="${ADSB_DIR:-/opt/adsb}"
# Metered links: set AUTO_UPDATE=0 in the node config and update by hand
# (a full image refresh can be several hundred MB).
if grep -qE '^AUTO_UPDATE=0' /etc/adsb-node.conf 2>/dev/null; then
  logger -t adsb-update "AUTO_UPDATE=0, skipping"
  exit 0
fi
cd "$ADSB_DIR"
docker compose pull --quiet
docker compose up -d --remove-orphans
docker image prune -f >/dev/null
logger -t adsb-update "containers refreshed"
