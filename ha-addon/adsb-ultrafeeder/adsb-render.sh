#!/usr/bin/env bash
# Render /opt/adsb/.env and /opt/adsb/ultrafeeder.env from a node config file.
# Usage: adsb-render.sh [/path/to/node.conf]   (default /etc/adsb-node.conf)
set -euo pipefail

CONF="${1:-/etc/adsb-node.conf}"
ADSB_DIR="${ADSB_DIR:-/opt/adsb}"

[[ -r "$CONF" ]] || { echo "adsb-render: cannot read $CONF" >&2; exit 1; }

# Values are read as data, never executed.
declare -A C=()
while IFS= read -r line || [[ -n "$line" ]]; do
  line="${line%%#*}"                      # strip comments
  line="${line%"${line##*[![:space:]]}"}" # rtrim
  [[ "$line" == *=* ]] || continue
  key="${line%%=*}"; val="${line#*=}"
  key="${key//[[:space:]]/}"
  val="${val#"${val%%[![:space:]]*}"}"    # ltrim
  val="${val%\"}"; val="${val#\"}"
  [[ "$key" =~ ^[A-Z0-9_]+$ ]] && C["$key"]="$val"
done < "$CONF"

get() { printf '%s' "${C[$1]:-${2:-}}"; }
need() { [[ -n "$(get "$1")" ]] || { echo "adsb-render: $1 is required" >&2; exit 1; }; }
flag() { [[ "$(get "$1" "${2:-0}")" == "1" ]]; }

for k in MLAT_USER FEEDER_LAT FEEDER_LON FEEDER_ALT_M FEEDER_TZ; do need "$k"; done
[[ "$(get MLAT_USER)" =~ ^[A-Za-z0-9_-]+$ ]] || { echo "adsb-render: MLAT_USER has illegal characters" >&2; exit 1; }
[[ "$(get FEEDER_LAT)" =~ ^-?[0-9]+(\.[0-9]+)?$ && "$(get FEEDER_LON)" =~ ^-?[0-9]+(\.[0-9]+)?$ ]] \
  || { echo "adsb-render: FEEDER_LAT/LON must be decimal degrees" >&2; exit 1; }
[[ "$(get FEEDER_ALT_M)" =~ ^-?[0-9]+(\.[0-9]+)?$ ]] || { echo "adsb-render: FEEDER_ALT_M must be a number" >&2; exit 1; }

# ---- ULTRAFEEDER_CONFIG ------------------------------------------------------
cfg=""
mlat_port=39000
add_target() { # name host adsb_port mlat_port
  cfg+="adsb,$2,$3,beast_reduce_plus_out;"
  if flag MLAT_ENABLE 1; then
    cfg+="mlat,$2,$4,${mlat_port};"
    mlat_port=$((mlat_port + 1))
  fi
}
flag FEED_ADSBFI 1         && add_target adsbfi        feed.adsb.fi        30004 31090
flag FEED_AIRPLANESLIVE 1  && add_target airplaneslive feed.airplanes.live 30004 31090
flag FEED_ADSBLOL 1        && add_target adsblol       in.adsb.lol         30004 31090

profiles=()
if flag ENABLE_PIAWARE; then cfg+="mlathub,piaware,30105,beast_in;"; profiles+=(piaware); fi
if flag ENABLE_FR24;    then profiles+=(fr24); fi
# Beast data from a receiver elsewhere (host:port) instead of a USB radio here.
source="$(get NETWORK_SOURCE)"
if [[ -n "$source" ]]; then
  [[ "$source" =~ ^[A-Za-z0-9.-]+:[0-9]+$ ]] || { echo "adsb-render: NETWORK_SOURCE must be host:port" >&2; exit 1; }
  cfg+="adsb,${source%:*},${source##*:},beast_in;"
fi
cfg="${cfg%;}"

install -d -m 0755 "$ADSB_DIR" "$ADSB_DIR/ultrafeeder/graphs1090"

# ---- .env (compose variables) -----------------------------------------------
umask 077
{
  echo "FEEDER_TZ=$(get FEEDER_TZ)"
  echo "COMPOSE_PROFILES=$(IFS=,; echo "${profiles[*]:-}")"
  echo "PIAWARE_FEEDER_ID=$(get PIAWARE_FEEDER_ID)"
  echo "FR24_SHARING_KEY=$(get FR24_SHARING_KEY)"
  # Optional overrides: written only when set, docker-compose.yml has the defaults.
  for k in ULTRAFEEDER_IMAGE PIAWARE_IMAGE FR24_IMAGE WEB_BIND WEB_PORT PIAWARE_PORT FR24_PORT \
           CPU_LIMIT CPU_SHARES MEMORY_LIMIT UPDATE_TAR1090; do
    if [[ -n "$(get "$k")" ]]; then echo "$k=$(get "$k")"; fi
  done
  # Shared host: adsb-radio looks the radio up and passes its device in USB_DEVICE.
  if flag SHARED_HOST; then
    if [[ -n "${USB_DEVICE:-}" && -z "$source" ]]; then
      echo "COMPOSE_FILE=docker-compose.yml:docker-compose.shared.yml:docker-compose.radio.yml"
      echo "USB_DEVICE=$USB_DEVICE"
    else
      echo "COMPOSE_FILE=docker-compose.yml:docker-compose.shared.yml"
      echo "RADIO_TYPE="
    fi
  elif [[ -n "$source" ]]; then
    echo "RADIO_TYPE="
  fi
} > "$ADSB_DIR/.env.new"
mv "$ADSB_DIR/.env.new" "$ADSB_DIR/.env"

# ---- ultrafeeder.env (only set values) ----------------------------------------
{
  echo "READSB_LAT=$(get FEEDER_LAT)"
  echo "READSB_LON=$(get FEEDER_LON)"
  echo "READSB_ALT=$(get FEEDER_ALT_M)m"
  echo "MLAT_USER=$(get MLAT_USER)"
  echo "READSB_GAIN=$(get SDR_GAIN auto)"
  echo "READSB_NET_BEAST_REDUCE_INTERVAL=$(get BEAST_REDUCE_INTERVAL 0.5)"
  if [[ -n "$(get SDR_PPM)" ]]; then echo "READSB_RTLSDR_PPM=$(get SDR_PPM)"; fi
  if [[ -n "$(get SDR_SERIAL)" ]]; then echo "READSB_RTLSDR_DEVICE=$(get SDR_SERIAL)"; fi
  if [[ "$(get SDR_BIASTEE false)" == "true" ]]; then echo "READSB_ENABLE_BIASTEE=true"; fi
  if [[ -n "$cfg" ]]; then echo "ULTRAFEEDER_CONFIG=$cfg"; fi
} > "$ADSB_DIR/ultrafeeder.env.new"
mv "$ADSB_DIR/ultrafeeder.env.new" "$ADSB_DIR/ultrafeeder.env"

echo "adsb-render: wrote $ADSB_DIR/.env and $ADSB_DIR/ultrafeeder.env (profiles: ${profiles[*]:-none})"
