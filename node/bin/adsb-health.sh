#!/usr/bin/env bash
# Layered self-heal, run every 5 minutes by adsb-health.timer.
#   1 fail  -> log only
#   3 fails -> restart the ultrafeeder stack
#   6 fails -> reboot (at most MAX_REBOOTS per 24 h, so a dead SDR or dead
#              uplink cannot cause a boot loop); never with ALLOW_REBOOT=0
# A healthy check resets the counter.
# On a shared host (SHARED_HOST=1) it only ever restarts the ADS-B stack, and a
# radio that is not plugged in is a normal state, not a failure.
set -uo pipefail

STATE_DIR="${STATE_DIR:-/var/lib/adsb-health}"
ADSB_DIR="${ADSB_DIR:-/opt/adsb}"
MAX_REBOOTS="${MAX_REBOOTS:-3}"
CONF="${CONF:-/etc/adsb-node.conf}"
conf() { sed -n "s/^$1=\([^#[:space:]]*\).*/\1/p" "$CONF" 2>/dev/null | tail -1; }
web_host="$(conf WEB_BIND)"; [[ -z "$web_host" || "$web_host" == 0.0.0.0 ]] && web_host=127.0.0.1
web_port="$(conf WEB_PORT)"
URL="${URL:-http://${web_host}:${web_port:-8080}/data/aircraft.json}"
SHARED="$(conf SHARED_HOST)"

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
  # Shared host: the uplink is somebody else's job, and restarting this stack would not fix it.
  [[ "$SHARED" == 1 ]] && return 0
  # a working uplink (any one of two independent anchors)
  ping -c1 -W3 1.1.1.1 >/dev/null 2>&1 || ping -c1 -W3 9.9.9.9 >/dev/null 2>&1 || { log "no uplink"; return 1; }
  return 0
}

if [[ "$SHARED" == 1 && -z "$(conf NETWORK_SOURCE)" ]]; then
  # Plugged in, moved or unplugged without a udev event: bring the stack in line.
  want=$(adsb-radio find 2>/dev/null) || want=""
  have=$(sed -n 's/^USB_DEVICE=//p' "$ADSB_DIR/.env" 2>/dev/null)
  if [[ "$want" != "$have" ]]; then
    log "radio changed (${have:-none} -> ${want:-none})"
    adsb-radio apply || log "could not apply the radio change"
    exit 0
  fi
  if [[ -z "$want" && "$(docker inspect -f '{{.State.Running}}' ultrafeeder 2>/dev/null)" == "true" ]]; then
    echo "waiting for the radio (adsb-radio find: not plugged in)"
    echo 0 > "$STATE_DIR/fails"
    exit 0
  fi
fi

if check; then
  echo 0 > "$STATE_DIR/fails"
  exit 0
fi

fails=$((fails + 1))
echo "$fails" > "$STATE_DIR/fails"
log "failure count $fails"

if [[ "$SHARED" == 1 ]]; then
  # After 15 minutes, then every 6 hours: a quiet sky must not cause constant restarts.
  if (( fails % 72 == 3 )); then
    log "restarting the ADS-B stack"
    adsb-radio apply && (cd "$ADSB_DIR" && docker compose restart) || log "restart failed"
  fi
elif (( fails == 3 )); then
  log "restarting stack"
  (cd "$ADSB_DIR" && docker compose restart) || true
elif (( fails >= 6 )) && grep -qi microsoft /proc/version 2>/dev/null; then
  # WSL: a reboot here would only stop the distro. The Windows watcher
  # (windows/adsb-watch.ps1) owns USB re-attach and WSL restarts.
  log "still failing under WSL; leaving recovery to the Windows watcher"
elif (( fails >= 6 )) && [[ "$(conf ALLOW_REBOOT)" == 0 ]]; then
  log "still failing; ALLOW_REBOOT=0, not rebooting"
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
