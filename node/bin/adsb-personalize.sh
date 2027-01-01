#!/usr/bin/env bash
# First-boot personalisation for cloned nodes. Triggered by adsb-personalize.service
# when /boot/firmware/adsb-node.env (or /boot/adsb-node.env) exists on the card's
# FAT partition. Writes the node config, brings up the stack and Tailscale, then
# deletes the file so secrets do not linger on the card.
set -euo pipefail

SRC=""
for p in /boot/firmware/adsb-node.env /boot/adsb-node.env; do
  [[ -r "$p" ]] && { SRC="$p"; break; }
done
[[ -n "$SRC" ]] || { echo "no node env file found"; exit 0; }

log() { logger -t adsb-personalize "$*"; echo "$*"; }

# Load as data: only KEY=value lines. A comment starts at the beginning of a line or after a space, because a Wi-Fi
# password may contain "#". In double quotes everything belongs to the value.
declare -A C=()
quoted='^[[:space:]]*"(.*)"[[:space:]]*(#[^"]*)?$'
while IFS= read -r line || [[ -n "$line" ]]; do
  line="${line%$'\r'}"
  [[ "$line" == *=* && ! "$line" =~ ^[[:space:]]*# ]] || continue
  k="${line%%=*}"; v="${line#*=}"; k="${k//[[:space:]]/}"
  if [[ "$v" =~ $quoted ]]; then
    v="${BASH_REMATCH[1]}"
  else
    [[ "$v" != [[:space:]]#* ]] || v=""
    v="${v%%[[:space:]]#*}"; v="${v#"${v%%[![:space:]]*}"}"; v="${v%"${v##*[![:space:]]}"}"
  fi
  [[ "$k" =~ ^[A-Z0-9_]+$ ]] && C["$k"]="$v"
done < "$SRC"

NODE_NAME="${C[NODE_NAME]:-}"
[[ "$NODE_NAME" =~ ^[a-z0-9][a-z0-9-]{0,62}$ ]] || { log "NODE_NAME missing or invalid"; exit 1; }

log "setting identity: $NODE_NAME"
hostnamectl set-hostname "$NODE_NAME"
sed -i "s/^127\.0\.1\.1.*/127.0.1.1\t$NODE_NAME/" /etc/hosts || true
ssh-keygen -A                       # fresh host keys per clone
systemctl restart ssh || systemctl restart sshd || true

# Node config without the Tailscale key (that is single-use and used below).
umask 077
grep -v -E '^\s*(TS_AUTHKEY|WIFI_PSK)=' "$SRC" > /etc/adsb-node.conf

# Per-site Wi-Fi (the golden image carries no site credentials).
if [[ -n "${C[WIFI_SSID]:-}" ]]; then
  [[ -n "${C[WIFI_COUNTRY]:-}" ]] && raspi-config nonint do_wifi_country "${C[WIFI_COUNTRY]}" || true
  nmcli radio wifi on || true
  log "joining Wi-Fi ${C[WIFI_SSID]}"
  nmcli --wait 60 device wifi connect "${C[WIFI_SSID]}" password "${C[WIFI_PSK]:-}" \
    || log "Wi-Fi join failed; check SSID/PSK/country"
fi
nm-online -q -t 60 || log "no network after 60 s; continuing, docker pull may fail"

# FlightAware feeder id: generate on first run if enabled and not supplied.
if [[ "${C[ENABLE_PIAWARE]:-0}" == "1" && -z "${C[PIAWARE_FEEDER_ID]:-}" ]]; then
  log "requesting a PiAware feeder id (about 60 s)"
  id=$(timeout 60 docker run --rm -e LAT="${C[FEEDER_LAT]}" -e LONG="${C[FEEDER_LON]}" \
        ghcr.io/sdr-enthusiasts/docker-piaware:latest 2>&1 \
        | sed -n 's/.*my feeder ID is \([0-9a-f-]\{36\}\).*/\1/p' | head -1 || true)
  if [[ -n "$id" ]]; then
    sed -i '/^PIAWARE_FEEDER_ID=/d' /etc/adsb-node.conf
    echo "PIAWARE_FEEDER_ID=$id" >> /etc/adsb-node.conf
    log "PiAware feeder id $id : claim it at https://flightaware.com/adsb/piaware/claim"
  else
    log "could not read a PiAware feeder id; set PIAWARE_FEEDER_ID by hand later"
  fi
fi

/usr/local/sbin/adsb-render /etc/adsb-node.conf
(cd /opt/adsb && docker compose pull --quiet && docker compose up -d --remove-orphans)

if [[ -n "${C[TS_AUTHKEY]:-}" ]]; then
  log "joining tailnet"
  tailscale up --authkey "${C[TS_AUTHKEY]}" --hostname "$NODE_NAME" \
    --advertise-tags "${C[TS_TAGS]:-tag:adsb}" --ssh --accept-dns=false
fi

# Remove the secret-bearing file only after everything above succeeded.
rm -f "$SRC"
touch /var/lib/adsb-personalized
log "personalised; stack is up"
