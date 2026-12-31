#!/usr/bin/env bash
# Bench verification for the prototype node. Prints PASS / WARN / FAIL per check.
# Run on the Pi:  ./scripts/bench-check.sh            (stack must be running)
#                 ./scripts/bench-check.sh --rtl-test (briefly stops ultrafeeder to run rtl_test)
# Thresholds are starting points; tune them to your local traffic.
set -uo pipefail

port=$(sed -n 's/^WEB_PORT=\([0-9]*\).*/\1/p' /etc/adsb-node.conf 2>/dev/null | tail -1)
BASE="${BASE:-http://127.0.0.1:${port:-8080}}"
pass=0; warn=0; fail=0
ok()   { printf 'PASS  %s\n' "$*"; pass=$((pass+1)); }
wrn()  { printf 'WARN  %s\n' "$*"; warn=$((warn+1)); }
bad()  { printf 'FAIL  %s\n' "$*"; fail=$((fail+1)); }

echo "== 1. USB and drivers"
if lsusb | grep -qiE '0bda:28(32|38)'; then ok "RTL2832U dongle present: $(lsusb | grep -iE '0bda:28(32|38)' | head -1)"; else bad "no RTL2832U on USB (try another cable or port; check power)"; fi
if lsmod | grep -qE 'dvb_usb_rtl28xxu|rtl2832'; then bad "kernel DVB driver loaded and will block the SDR; re-run provision.sh and reboot"; else ok "no conflicting DVB kernel driver"; fi

if [[ "${1:-}" == "--rtl-test" ]]; then
  echo "== 1b. rtl_test (stack paused)"
  (cd /opt/adsb && docker compose stop ultrafeeder >/dev/null)
  out=$(timeout 15 rtl_test -t 2>&1 || true)
  echo "$out" | grep -E 'Found|Using|tuner|Supported gain' | sed 's/^/      /'
  echo "$out" | grep -q 'Found 1 device' && ok "rtl_test sees the device" || bad "rtl_test cannot open the device"
  (cd /opt/adsb && docker compose start ultrafeeder >/dev/null)
  sleep 20
fi

echo "== 2. Pi health"
if command -v vcgencmd >/dev/null; then
  t=$(vcgencmd get_throttled | cut -d= -f2)
  [[ "$t" == "0x0" ]] && ok "no undervoltage or throttling since boot ($t)" || bad "throttled flags $t (0x50005 = undervoltage now/past); fix the supply or cable"
  echo "      temp: $(vcgencmd measure_temp)"
fi
[[ -e /dev/watchdog || -e /dev/watchdog0 ]] && ok "hardware watchdog device present" || wrn "no /dev/watchdog"
echo "      memory: $(free -m | awk '/Mem:/{printf "%s MB used / %s MB total, ", $3, $2} /Swap:/{printf "swap %s MB used", $3}')"

echo "== 3. Receiver"
[[ "$(docker inspect -f '{{.State.Running}}' ultrafeeder 2>/dev/null)" == "true" ]] && ok "ultrafeeder running" || { bad "ultrafeeder not running"; exit 1; }
m1=$(curl -fsS "$BASE/data/aircraft.json" | jq '.messages'); sleep 30
a=$(curl -fsS "$BASE/data/aircraft.json")
m2=$(echo "$a" | jq '.messages')
rate=$(( (m2 - m1) / 30 ))
ac=$(echo "$a" | jq '.aircraft | length')
pos=$(echo "$a" | jq '[.aircraft[] | select(.lat != null)] | length')
echo "      ${rate} msg/s, ${ac} aircraft tracked, ${pos} with position"
(( rate >= 20 )) && ok "message rate >= 20/s" || wrn "message rate ${rate}/s is low: check antenna placement, gain, USB cable"
(( pos >= 1 ))   && ok "decoding positions" || wrn "no positions yet (give it a few minutes)"

s=$(curl -fsS "$BASE/data/stats.json" | jq '.last5min')
dropped=$(echo "$s" | jq '.local.samples_dropped // 0')
strong=$(echo "$s" | jq '.local.strong_signals // 0')
acc=$(echo "$s" | jq '(.local.accepted // [0]) | add')
echo "      gain_db=$(echo "$s" | jq '.local.gain_db // "n/a"') signal=$(echo "$s" | jq '.local.signal // "n/a"') noise=$(echo "$s" | jq '.local.noise // "n/a"') max_distance_m=$(echo "$s" | jq '.max_distance // "n/a"')"
(( dropped == 0 )) && ok "no dropped samples (USB path healthy)" || bad "samples_dropped=$dropped: USB bandwidth or CPU starvation"
if (( acc > 0 )); then
  pct=$(( 100 * strong / acc ))
  (( pct <= 5 )) && ok "strong signals ${pct}% of accepted messages (rule of thumb: keep under ~5%)" || wrn "strong signals ${pct}%: gain probably too high"
fi

echo "== 4. MLAT (needs 10-30 min after first start and nearby MLAT receivers)"
logs=$(docker logs --since 30m ultrafeeder 2>&1 | grep -i mlat | tail -40)
echo "$logs" | grep -qi 'synchronized with' \
  && ok "MLAT: $(echo "$logs" | grep -i 'synchronized with' | tail -1 | sed 's/^.*\(Server status\)/\1/')" \
  || wrn "no 'synchronized with' line yet; confirm lat/lon/alt, wait longer, then check the aggregator status page"

echo; echo "summary: $pass pass, $warn warn, $fail fail"
exit $(( fail > 0 ))
