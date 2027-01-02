#!/usr/bin/env bash
# The role on a machine that already runs other containers with its own Docker configuration.
#   tests/node/shared.sh          KEEP=1 leaves the machine running
# Needs Docker, ansible-playbook and the committed state of this repository (HEAD is what gets installed).
# shellcheck source=tests/node/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

LAT=12.345678 LON=-98.765432 KEY=madeupsharingkey77      # made up; must never show up in any output
VERSION="$(git -C "$REPO" rev-parse HEAD)"
machine shared 1
publish_repo

cat > "$WORK/play.yml" <<Y
- hosts: all
  become: true
  tasks:
    - ansible.builtin.include_role:
        name: $REPO/ansible/collection/roles/node
        tasks_from: "{{ entry | default('main') }}"
Y
cat > "$WORK/inventory.yml" <<Y
all:
  hosts:
    shared:
      ansible_host: $(address "$SUT")
      ansible_user: tester
      ansible_become_password: made-up-password
      ansible_ssh_common_args: "$(ssh_args)"
      adsb_version: "$VERSION"
      adsb_repo_url: file:///srv/test/adsb.git
      adsb_require_radio: false
      adsb_latitude: "$LAT"
      adsb_longitude: "$LON"
      adsb_altitude_m: "4321.5"
      adsb_fr24_sharing_key: $KEY
      # No made-up data to the real aggregators.
      adsb_feed_adsbfi: false
      adsb_feed_airplaneslive: false
      adsb_feed_adsblol: false
      adsb_mlat_enable: false
      adsb_verify_retries: 6
      adsb_verify_delay: 5
Y

play() { ansible-playbook -i "$WORK/inventory.yml" "$WORK/play.yml" --diff "$@" > "$WORK/last" 2>&1; }
run() { # description, args...
  local d=$1 rc=0; shift
  play "$@" || rc=$?
  cat "$WORK/last" >> "$WORK/all"
  [[ $rc == 0 ]] || die "$d"
  ok "$d ($(grep -o 'changed=[0-9]*' "$WORK/last"))"
}
refuse() { # description, expected message, args...
  local d=$1 want=$2; shift 2
  if play "$@"; then die "$d: was accepted"; fi
  cat "$WORK/last" >> "$WORK/all"
  tr -s ' \n' ' ' < "$WORK/last" | grep -qF "$want" || die "$d: other message than '$want'"
  ok "$d: refused"
}
unchanged() { grep -q 'changed=0 ' "$WORK/last" || die "expected changed=0"; }
says() { grep -qF "$1" "$WORK/last" || die "output lacks '$1'"; ok "says '$1'"; }
started() { on docker inspect -f '{{.Id}} {{.State.StartedAt}}' ultrafeeder; }

step "the machine belongs to other software"
echo '{ "log-level": "warn", "labels": ["owner=somebody-else"], "live-restore": false }' | on tee /etc/docker/daemon.json >/dev/null
on systemctl restart docker
on docker run -q -d --name neighbour-one --restart unless-stopped -p 9000:9000 alpine sleep infinity >/dev/null
on docker run -q -d --name neighbour-two alpine sleep infinity >/dev/null
tar -cT /dev/null | on docker import - >/dev/null         # an unused image: a prune would delete it
on iptables -A INPUT -p tcp --dport 9999 -j DROP          # stands for the firewall of another role
# Everything the role must leave alone, in one text.
others() {
  on sh -c '
    docker inspect -f "{{.Name}} {{.Id}} {{.State.StartedAt}} {{.State.Pid}} {{.RestartCount}}" neighbour-one neighbour-two
    sha256sum /etc/docker/daemon.json; stat -c "%Y %a %U" /etc/docker/daemon.json
    systemctl show -p MainPID -p ActiveEnterTimestamp docker containerd
    iptables -S INPUT; docker images -q alpine; docker images -q --filter dangling=true
    systemctl list-unit-files --state=enabled --no-legend | grep -v "adsb-" | sort
    find /etc -type f ! -name "adsb-*" ! -path "*/85-adsb-radio.rules" ! -name ld.so.cache ! -path "/etc/ssl/*" ! -path "/etc/ca-certificates*" -exec sha256sum {} + | sort -k2
    cut -d. -f1 /proc/sys/kernel/random/boot_id'
}
others > "$WORK/before"

step "nothing is changed by checks and bad input"
new_files() { on sh -c 'find /etc /opt /var/lib/realsystem /usr/local -newer /root/repo.bundle -type f 2>/dev/null | sort'; }
new_files > "$WORK/files"
run "validate alone" -e entry=validate; unchanged
refuse "radio required but missing" "The radio is not plugged in" -e adsb_require_radio=true
refuse "port of another container" "Port 9000 is already in use" -e adsb_port=9000
refuse "port of another program" "Port 22 is already in use" -e adsb_port=22
refuse "branch name" "full commit id" -e adsb_version=main
refuse "reboot on a shared host" "never rebooted" -e adsb_allow_reboot=true
refuse "bad latitude" "adsb_latitude must be decimal degrees" -vvv -e adsb_latitude=91.234567
refuse "bad address" "adsb_bind_address must be an IPv4 address" -e adsb_bind_address=300.1.1.1
refuse "bad memory" "adsb_memory must look like" -e adsb_memory=lots
run "check mode on a new machine" --check
says "would run: no successful run is recorded"
new_files | diff "$WORK/files" - || die "files changed"
ok "no file changed so far"

step "deploy without the radio"
run "first run"
says "waiting for the radio"
first=$(started)
run "second run"; unchanged
[[ "$(started)" == "$first" ]] || die "the container was restarted"
ok "container not restarted"
run "verify alone" -e entry=verify; unchanged
on sh -c 'docker inspect -f "{{json .HostConfig.Devices}} {{json .HostConfig.Binds}} {{json .HostConfig.DeviceCgroupRules}}" ultrafeeder' | tee "$WORK/usb"
! grep -q "bus/usb" "$WORK/usb" || die "USB is visible without a radio"
on /usr/local/sbin/adsb-health | grep -q "waiting for the radio" || die "health check does not wait"
ok "health check waits for the radio"
on udevadm verify /etc/udev/rules.d/85-adsb-radio.rules > "$WORK/udev" 2>&1 || { cat "$WORK/udev"; die "udev rule"; }
ok "udev rule is valid"

step "a radio appears next to a Zigbee stick and a second RTL-SDR"
fake_usb 1-1 10c4 ea60 zigbee 1 4
fake_usb 1-2 0bda 2838 00000042 1 5
fake_usb 1-3 0bda 2838 00001090 1 6
refuse "two sticks, no serial" "Several RTL-SDR sticks match"
refuse "serial that is not there" "serial 00009999" -e adsb_sdr_serial=00009999 -e adsb_require_radio=true
# The made-up stick is no radio, so the receiver program cannot open it: an error, whether a radio is required or not.
FAST=(-e adsb_verify_retries=2 -e adsb_verify_delay=1)
refuse "stick that cannot be opened" "the receiver program does not run" -e adsb_sdr_serial=00001090 "${FAST[@]}"
[[ "$(on docker inspect -f '{{range .HostConfig.Devices}}{{.PathOnHost}} {{end}}' ultrafeeder)" == "/dev/bus/usb/001/006 " ]] || die "wrong devices"
[[ "$(on docker exec ultrafeeder find /dev/bus/usb -type c)" == /dev/bus/usb/001/006 ]] || die "other USB devices are visible inside"
ok "only /dev/bus/usb/001/006 is in the container"
refuse "the same, radio required" "the receiver program does not run" -e adsb_sdr_serial=00001090 -e adsb_require_radio=true "${FAST[@]}"
on sh -c 'echo 7 > /sys/bus/usb/devices/1-3/devnum; mknod /dev/bus/usb/001/007 c 1 3; rm /dev/bus/usb/001/006'
on /usr/local/sbin/adsb-health | grep "radio changed"
[[ "$(on docker inspect -f '{{range .HostConfig.Devices}}{{.PathOnHost}}{{end}}' ultrafeeder)" == /dev/bus/usb/001/007 ]] || die "replug not followed"
ok "replugged stick with a new number is followed"
on sh -c 'rm -r /sys/bus/usb/devices/* /dev/bus/usb/001'
on /usr/local/sbin/adsb-health | grep "radio changed"
on /usr/local/sbin/adsb-health | grep -q "waiting for the radio" || die "unplugged radio not noticed"
ok "unplugged stick: back to waiting"

step "receive, from a simulated receiver on the network"
SRC=(-e "adsb_network_source=$(address "$SUT"):30005" -e adsb_require_radio=true)
refuse "silent source, messages required" "No messages arrive" "${SRC[@]}" "${FAST[@]}"
run "silent source, messages not required" "${SRC[@]}" -e adsb_require_radio=false "${FAST[@]}"
says "ADS-B node: no messages"
on systemd-run -q --unit beast-source python3 /root/beast-source.py
run "check mode shows the change" --check --diff "${SRC[@]}" -e adsb_mlat_user=other
says "would run: settings MLAT_USER: shared -> other"
run "network source" "${SRC[@]}"
says "ADS-B node: receiving"
now=$(started)
run "second run" "${SRC[@]}"; unchanged
[[ "$(started)" == "$now" ]] || die "the container was restarted"
on docker exec ultrafeeder curl -s localhost/data/aircraft.json | python3 -c 'import json,sys; a=json.load(sys.stdin); print(a["messages"], sorted(x["hex"] for x in a["aircraft"]))'
on /usr/local/sbin/adsb-health
[[ "$(on cat /var/lib/adsb-health/fails)" == 0 ]] || die "health check fails while receiving"
ok "health check passes"

step "flight log"
LOGGED=("${SRC[@]}" -e adsb_flight_log=true -e adsb_flight_log_days=30)
run "switched on" "${LOGGED[@]}"
says "FLIGHT_LOG: 0 -> 1"
[[ "$(started)" == "$now" ]] || die "the container was restarted"
# shellcheck disable=SC2016
on sh -c 'for _ in $(seq 20); do cat /var/lib/adsb-flightlog/track_*.csv 2>/dev/null | grep -q ",[0-9a-f]\{6\}," && exit 0; sleep 1; done; journalctl -u adsb-flightlog --no-pager; exit 1' || die "no aircraft in the flight log"
ok "aircraft are written"
run "second run" "${LOGGED[@]}"; unchanged
on systemctl stop adsb-flightlog
on sh -c 'grep -qE "^[0-9a-f]{6}," /var/lib/adsb-flightlog/aircraft_*.csv' || die "no summary when it stops"
ok "the day's summary is written when it stops"
refuse "verify notices that it does not run" "The flight log does not run" -e entry=verify "${LOGGED[@]}"
run "the next run starts it" "${LOGGED[@]}"
says "the flight log does not run"
# shellcheck disable=SC2016
[[ "$(on sh -c 'stat -c %u /proc/$(systemctl show -p MainPID --value adsb-flightlog)')" != 0 ]] || die "runs as root"
run "switched off" "${SRC[@]}"
! on systemctl is-active -q adsb-flightlog || die "still runs"
on sh -c 'ls /var/lib/adsb-flightlog/track_*.csv' >/dev/null || die "its files are gone"
ok "switched off, its files stay"

step "settings change"
CHG=("${SRC[@]}" -e adsb_port=8090 -e adsb_memory=512m -e adsb_cpus=0.5)
run "port and limits" "${CHG[@]}"
says "WEB_PORT: 8080 -> 8090"
[[ "$(on docker inspect -f '{{.HostConfig.Memory}} {{.HostConfig.NanoCpus}} {{.HostConfig.CpuShares}}' ultrafeeder)" == "536870912 500000000 256" ]] || die "limits"
curl -fsS -o /dev/null --max-time 5 "http://$(address "$SUT"):8090/" || die "map not reachable from another machine"
! curl -fsS -o /dev/null --max-time 5 "http://$(address "$SUT"):8080/" 2>/dev/null || die "old port still open"
ok "limits set, map answers a client on 8090, 8080 closed"
run "private change" "${CHG[@]}" -e adsb_altitude_m=4322
says "private settings changed"
run "back" "${CHG[@]}"

step "failure and recovery"
now=$(started)
BAD=ghcr.io/sdr-enthusiasts/docker-adsb-ultrafeeder@sha256:0000000000000000000000000000000000000000000000000000000000000000
refuse "image that does not exist" "non-zero return code" "${CHG[@]}" -e "adsb_image=$BAD"
[[ "$(started)" == "$now" ]] || die "the old container did not survive"
curl -fsS -o /dev/null --max-time 5 "http://$(address "$SUT"):8090/" || die "old service gone"
ok "the old container still runs"
run "next good run" "${CHG[@]}"
[[ "$(started)" == "$now" ]] || die "restarted without need"
run "and quiet again" "${CHG[@]}"; unchanged
run "weekly refresh on" "${CHG[@]}" -e adsb_auto_update=true
on systemctl is-active -q adsb-update.timer || die "refresh timer"
now=$(started)
on /usr/local/sbin/adsb-update >/dev/null 2>&1 || die "adsb-update"
[[ "$(started)" == "$now" ]] || die "refresh restarted an unchanged container"
run "weekly refresh off" "${CHG[@]}"
! on systemctl is-active -q adsb-update.timer || die "refresh timer still runs"
ok "refresh works and leaves a pinned image alone"
on docker stop ultrafeeder >/dev/null
run "stopped container is started" "${CHG[@]}"
says "the container does not run"
on sh -c 'echo "{ broken" > /var/lib/realsystem/adsb.json'
run "broken state file" "${CHG[@]}"
on sh -c 'grep -q broken /var/lib/realsystem/adsb.json.unreadable-*' || die "broken state file not kept"
ok "broken state file kept aside"
on sh -c 'echo "# local" >> /opt/realsystem/adsb/README.md'
refuse "local changes in the checkout" "ocal modifications exist" "${CHG[@]}" -e "adsb_version=$(git -C "$REPO" rev-parse HEAD~1)"
on git -C /opt/realsystem/adsb checkout -q README.md

step "nothing private in the output, nothing touched that is not ours"
play "${CHG[@]}" -vvv -e adsb_altitude_m=4323.5 || die "verbose run"
cat "$WORK/last" >> "$WORK/all"
for s in "$LAT" "$LON" "$KEY" 4321.5 4323.5 91.234567; do ! grep -qF -- "$s" "$WORK/all" || { grep -nF -- "$s" "$WORK/all" | cut -c1-300 | head -5; die "'$s' was printed"; }; done
on sh -c "! grep -E '$LAT|$KEY' /var/lib/realsystem/adsb.json" || die "private values in the state file"
[[ "$(on stat -c %a /etc/adsb-node.conf /opt/adsb/.env /opt/adsb/ultrafeeder.env /var/lib/realsystem/adsb.json | sort -u)" == 600 ]] || die "file modes"
ok "no private value printed (all runs, --diff, one with -vvv)"
others > "$WORK/after"
grep -E '^/neighbour|daemon.json' "$WORK/after"
diff "$WORK/before" "$WORK/after" > "$WORK/diff" || true
# The one accepted difference: new files in /etc that belong to the packages installed for git, curl and jq.
grep '^>' "$WORK/diff" | while read -r _ _ file; do
  [[ "$file" == /etc/* ]] && on dpkg -S "$file" < /dev/null || { cat "$WORK/diff"; die "changed or added: ${file:-see above}"; }
done
! grep '^<' "$WORK/diff" || die "something else on the machine changed"
ok "other containers (same start time and process), daemon.json (same hash), Docker process, firewall, units and /etc are untouched"
echo; echo "all passed"
