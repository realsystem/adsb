#!/usr/bin/env bash
# Layered self-heal, run every 5 minutes by adsb-health.timer.
#   1 fail  -> log only
#   3 fails -> restart the ultrafeeder stack
#   6 fails -> reboot (at most MAX_REBOOTS per 24 h, so a dead SDR or dead
#              uplink cannot cause a boot loop)
# A healthy check resets the counter.
set -uo pipefail

STATE_DIR="${STATE_DIR:-/var/lib/adsb-health}"
ADSB_DIR="${ADSB_DIR:-/opt/adsb}"
MAX_REBOOTS="${MAX_REBOOTS:-3}"
URL="${URL:-http://127.0.0.1:8080/data/aircraft.json}"

mkdir -p "$STATE_DIR"
fails=$(cat "$STATE_DIR/fails" 2>/dev/null || echo 0)

log() { logger -t adsb-health "$*"; echo "$*"; }

check() {
  # container up
  [[ "$(docker inspect -f '{{.State.Running}}' ultrafeeder 2>/dev/null)" == "true" ]] || { log "ultrafeeder not running"; return 1; }
  # messages counter must advance over 10 s (an unplugged or hung SDR stops it)
  local m1 m2
  m1=$(curl -fsS --max-time 5 "$URL" | jq -r '.messages' 2>/dev/null) || { log "aircraft.json unreadable"; return 1; }
  sleep 10
  m2=$(curl -fsS --max-time 5 "$URL" | jq -r '.messages' 2>/dev/null) || { log "aircraft.json unreadable"; return 1; }
  [[ "$m1" =~ ^[0-9]+$ && "$m2" =~ ^[0-9]+$ && "$m2" -gt "$m1" ]] || { log "no new messages ($m1 -> $m2)"; return 1; }
  # a working uplink (any one of two independent anchors)
  ping -c1 -W3 1.1.1.1 >/dev/null 2>&1 || ping -c1 -W3 9.9.9.9 >/dev/null 2>&1 || { log "no uplink"; return 1; }
  return 0
}

if check; then
  echo 0 > "$STATE_DIR/fails"
  exit 0
fi

fails=$((fails + 1))
echo "$fails" > "$STATE_DIR/fails"
log "failure count $fails"

if (( fails == 3 )); then
  log "restarting stack"
  (cd "$ADSB_DIR" && docker compose restart) || true
elif (( fails >= 6 )) && grep -qi microsoft /proc/version 2>/dev/null; then
  # WSL: a reboot here would only stop the distro. The Windows watcher
  # (windows/adsb-watch.ps1) owns USB re-attach and WSL restarts.
  log "still failing under WSL; leaving recovery to the Windows watcher"
elif (( fails >= 6 )); then
  now=$(date +%s)
  # keep only reboot timestamps from the last 24 h
  touch "$STATE_DIR/reboots"
  awk -v n="$now" 'n - $1 < 86400' "$STATE_DIR/reboots" > "$STATE_DIR/reboots.tmp" || true
  mv "$STATE_DIR/reboots.tmp" "$STATE_DIR/reboots"
  if (( $(wc -l < "$STATE_DIR/reboots") < MAX_REBOOTS )); then
    echo "$now" >> "$STATE_DIR/reboots"
    echo 0 > "$STATE_DIR/fails"
    log "rebooting"
    systemctl reboot
  else
    log "reboot budget used ($MAX_REBOOTS/24h); staying up for remote diagnosis"
  fi
fi
exit 0
