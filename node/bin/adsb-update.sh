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
if grep -qE '^SHARED_HOST=1' /etc/adsb-node.conf 2>/dev/null; then
  # Shared host: remove only the images this stack replaced, never prune.
  before=$(docker compose images -q | sort -u)
  docker compose pull --quiet
  adsb-radio apply
  after=$(docker compose images -q | sort -u)
  comm -23 <(echo "$before") <(echo "$after") | while read -r id; do
    [[ -n "$id" ]] && docker image rm "$id" >/dev/null 2>&1 || true   # still in use elsewhere: keep
  done
  logger -t adsb-update "containers refreshed"
  exit 0
fi
docker compose pull --quiet
docker compose up -d --remove-orphans
docker image prune -f >/dev/null
logger -t adsb-update "containers refreshed"
