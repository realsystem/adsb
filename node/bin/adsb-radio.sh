#!/usr/bin/env bash
# Shared host: find this node's RTL-SDR and give the container that device only.
#   adsb-radio find            print the device node; exit 1 = not plugged in, 2 = ambiguous
#   adsb-radio apply [--pull]  render the config for the current radio and start the stack
#                              (recreates the container only when something changed)
# Without a radio the stack runs with the map only and waits for one.
set -euo pipefail

CONF="${CONF:-/etc/adsb-node.conf}"
ADSB_DIR="${ADSB_DIR:-/opt/adsb}"
SYSFS="${USB_SYSFS:-/sys/bus/usb/devices}"
conf() { sed -n "s/^$1=\([^#[:space:]]*\).*/\1/p" "$CONF" 2>/dev/null | tail -1; }

# Prints the sysfs directory of the radio. Only reads; other USB devices are never opened.
find_radio() {
  local serial d found=()
  serial="$(conf SDR_SERIAL)"
  for d in "$SYSFS"/*; do
    [[ -r "$d/idVendor" && "$(<"$d/idVendor")" == 0bda ]] || continue
    [[ "$(<"$d/idProduct")" =~ ^(2832|2838)$ ]] || continue
    [[ -z "$serial" || "$(cat "$d/serial" 2>/dev/null)" == "$serial" ]] || continue
    found+=("$d")
  done
  case ${#found[@]} in
    0) echo "adsb-radio: no RTL-SDR${serial:+ with serial $serial} is plugged in" >&2; return 1 ;;
    1) echo "${found[0]}" ;;
    *) echo "adsb-radio: ${#found[@]} RTL-SDR sticks match; set SDR_SERIAL to a unique serial (rtl_eeprom -s)" >&2; return 2 ;;
  esac
}

device_of() { printf '/dev/bus/usb/%03d/%03d\n' "$((10#$(<"$1/busnum")))" "$((10#$(<"$1/devnum")))"; }

# Take the stick away from the kernel's TV driver: this device only, no module blacklist.
release_tv_driver() {
  local i
  for i in "$1"/*:*; do
    [[ "$(basename "$(readlink "$i/driver" 2>/dev/null || true)")" == dvb_usb_rtl28xxu ]] || continue
    basename "$i" > "$i/driver/unbind" || echo "adsb-radio: could not release the TV driver" >&2
  done
}

case "${1:-}" in
  find)
    dir="$(find_radio)" || exit $?
    device_of "$dir"
    ;;
  apply)
    exec 9> /run/lock/adsb-radio.lock
    flock -w 300 9 || { echo "adsb-radio: another run is still busy" >&2; exit 1; }
    USB_DEVICE=""
    if [[ -z "$(conf NETWORK_SOURCE)" ]] && dir="$(find_radio)"; then
      USB_DEVICE="$(device_of "$dir")"
      release_tv_driver "$dir"
    fi
    export USB_DEVICE
    /usr/local/sbin/adsb-render "$CONF"
    # Pulled before anything stops, so a failed download leaves the running container alone.
    # With AUTO_UPDATE=0 compose fetches an image only when it is not here yet.
    cd "$ADSB_DIR"
    unset USB_DEVICE                 # from here on .env is the only source
    if [[ "${2:-}" == --pull && "$(conf AUTO_UPDATE)" != 0 ]]; then docker compose pull --quiet; fi
    docker compose up -d --remove-orphans --quiet-pull
    ;;
  *) echo "usage: adsb-radio find | apply [--pull]" >&2; exit 64 ;;
esac
