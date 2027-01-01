#!/usr/bin/env bash
# First-boot setup of a cloned node (node/bin/adsb-personalize.sh) in a throwaway container. The commands that would change
# the machine only write down how they were called.   usage: tests/personalize.sh
set -euo pipefail
cd "$(dirname "$0")/.."
docker run --rm -i --hostname golden -v "$PWD:/repo:ro" debian:13-slim bash -s <<'IN'
set -euo pipefail
mkdir -p /boot/firmware /stub /opt/adsb
for c in hostnamectl nmcli nm-online raspi-config systemctl ssh-keygen docker tailscale logger; do
  printf '#!/bin/bash\n{ printf %%s "${0##*/}"; printf " [%%s]" "$@"; echo; } >> /calls\n[[ "${0##*/} $1" != "docker run" ]] || echo "my feeder ID is 11111111-2222-3333-4444-555555555555"\n[[ "${0##*/}" != tailscale || ! -e /no-tailnet ]] || exit 1\n' > /stub/$c; chmod +x /stub/$c
done
install -m 755 /repo/node/bin/adsb-render.sh /usr/local/sbin/adsb-render
export PATH=/stub:$PATH
fail() { echo "FAIL  $*"; echo "--- calls"; cat /calls; exit 1; }
called() { grep -qF -- "$1" /calls || fail "not called: $1"; }
env_file() { # PSK
  sed -e 's/^NODE_NAME=.*/NODE_NAME=adsb-test1   # the name/' -e 's/^WIFI_SSID=.*/WIFI_SSID=My Net/' -e 's/^ENABLE_PIAWARE=.*/ENABLE_PIAWARE=1/' \
    -e 's/^TS_AUTHKEY=.*/TS_AUTHKEY=tskey-made-up/' /repo/node/node.env.example | grep -v '^WIFI_PSK=' > /boot/firmware/adsb-node.env
  printf 'WIFI_PSK=%s\n' "$1" >> /boot/firmware/adsb-node.env
}
run() { : > /calls; bash /repo/node/bin/adsb-personalize.sh > /out 2>&1; }

env_file 'pa#ss#word'; touch /no-tailnet
if run; then fail "a failed Tailscale login was not reported"; fi
[[ -s /boot/firmware/adsb-node.env ]] || fail "the file is gone although the setup did not finish"
rm /no-tailnet
run || { cat /out; fail "the second try does not work"; }
called 'hostnamectl [set-hostname] [adsb-test1]'
called '[connect] [My Net] [password] [pa#ss#word]'
called 'tailscale [up] [--authkey] [tskey-made-up]'
called 'docker [compose] [up] [-d] [--remove-orphans]'
[[ ! -e /boot/firmware/adsb-node.env && -e /var/lib/adsb-personalized ]] || fail "the file with the secrets is still on the card"
grep -qE 'WIFI_PSK|TS_AUTHKEY|tskey|pa#ss' /etc/adsb-node.conf && fail "a secret is in /etc/adsb-node.conf"
[[ $(stat -c %a /etc/adsb-node.conf) == 600 ]] || fail "/etc/adsb-node.conf is readable by others"
grep -q '^PIAWARE_FEEDER_ID=11111111-2222-3333-4444-555555555555$' /etc/adsb-node.conf || fail "no feeder id"
grep -q 'adsb-test1' /out || fail "no log"

env_file 'plain-password            # a comment'; run || { cat /out; fail "plain password"; }
called '[password] [plain-password]'
env_file '"two # parts"'; run || { cat /out; fail "quoted password"; }
called '[password] [two # parts]'
env_file x; sed -i 's/^NODE_NAME=.*/NODE_NAME=Bad Name/' /boot/firmware/adsb-node.env
if run; then fail "a bad name was accepted"; fi
[[ ! -s /calls || $(grep -c hostnamectl /calls) == 0 ]] || fail "the name was set"
echo "ok: first boot, second try, secrets removed, passwords with #"
IN
