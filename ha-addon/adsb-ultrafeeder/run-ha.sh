#!/usr/bin/env bash
# Translate Home Assistant add-on options into ultrafeeder settings, then hand
# over to the image's own init. OPTS and INIT are overridable for testing.
set -euo pipefail

OPTS="${OPTS:-/data/options.json}"
INIT="${INIT:-/init}"
WORK="${WORK:-/tmp/adsb}"

[[ -r "$OPTS" ]] || { echo "run-ha: $OPTS not found" >&2; exit 1; }
o() { jq -r --arg k "$1" '.[$k] // empty' "$OPTS"; }                          # strings, numbers
b() { jq -r --arg k "$1" 'if .[$k] == true then 1 else 0 end' "$OPTS"; }      # booleans

mkdir -p "$WORK"
cat > "$WORK/node.conf" <<CONF
MLAT_USER=$(o mlat_user)
FEEDER_TZ=$(o timezone)
FEEDER_LAT=$(o latitude)
FEEDER_LON=$(o longitude)
FEEDER_ALT_M=$(o altitude_m)
SDR_GAIN=$(o gain)
SDR_PPM=$(o ppm)
SDR_BIASTEE=$([[ "$(b bias_tee)" == 1 ]] && echo true || echo false)
FEED_ADSBFI=$(b feed_adsbfi)
FEED_AIRPLANESLIVE=$(b feed_airplaneslive)
FEED_ADSBLOL=$(b feed_adsblol)
MLAT_ENABLE=$(b mlat)
BEAST_REDUCE_INTERVAL=$(o beast_reduce_interval)
ENABLE_PIAWARE=0
ENABLE_FR24=0
CONF

ADSB_DIR="$WORK/out" /usr/local/bin/adsb-render "$WORK/node.conf"

# Export KEY=VALUE lines as data (values contain ';' so they must not be sourced).
while IFS='=' read -r k v; do
  [[ "$k" =~ ^[A-Z0-9_]+$ ]] && export "$k=$v"
done < "$WORK/out/ultrafeeder.env"

TZ="$(o timezone)"
export TZ
export READSB_DEVICE_TYPE=rtlsdr
export READSB_RX_LOCATION_ACCURACY=2
export READSB_STATS_RANGE=true
export UPDATE_TAR1090=true
export TAR1090_DISABLEIPV6=true
export MAX_GLOBE_HISTORY=1

echo "run-ha: starting ultrafeeder for ${MLAT_USER} (feeds: $(grep -o 'adsb,[^,]*' "$WORK/out/ultrafeeder.env" | cut -d, -f2 | tr '\n' ' '))"
exec "$INIT"
