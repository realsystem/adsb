#!/usr/bin/env bash
# ansible/site.yml on two dedicated machines without Docker: canary first, one node at a time, stop at a sick node.
# Under WSL provision.sh uses its WSL profile (no watchdog, zram, Tailscale); on a normal kernel it runs in full.
# shellcheck source=tests/node/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

for m in canary rest; do
  machine "$m" 0
  publish_repo
  on systemd-run -q --unit beast-source python3 /root/beast-source.py
done
A="$(address "$P-canary")" B="$(address "$P-rest")"

cat > "$WORK/inventory.ini" <<I
[adsb:children]
canary
rest
[canary]
adsb-home ansible_host=$A network_source=$A:30005 beast_reduce_interval=1
[rest]
adsb-site01 ansible_host=$B network_source=$B:30005 beast_reduce_interval=2.5 mlat_enable=0
[adsb:vars]
ansible_user=tester
ansible_become_password=made-up-password
ansible_ssh_common_args=$(ssh_args)
feeder_lat=0.0
feeder_lon=0.0
feeder_alt_m=0
feeder_tz=America/Los_Angeles
feed_adsbfi=0
feed_airplaneslive=0
feed_adsblol=0
adsb_verify_retries=6
adsb_verify_delay=5
I
site() { (cd "$REPO/ansible" && ansible-playbook -i "$WORK/inventory.ini" site.yml -e repo_url=file:///srv/test/adsb.git "$@") > "$WORK/last" 2>&1; }
changed() { sed -n "s/^$1 .*changed=\([0-9]*\).*/\1/p" "$WORK/last"; }

step "canary only"
site --limit canary || die "canary"
ok "canary converged (changed=$(changed adsb-home))"
! grep -q '^adsb-site01 ' "$WORK/last" || die "the other node was touched"
grep -q "ADS-B node: receiving" "$WORK/last" || die "not receiving"

step "the whole fleet, one node at a time"
site || die "fleet"
[[ "$(changed adsb-home)" == 0 && "$(changed adsb-site01)" -gt 0 ]] || die "wrong nodes changed"
[[ "$(grep -c '^PLAY \[Converge' "$WORK/last")" == 2 ]] || die "not serial"
ok "adsb-home changed=0, adsb-site01 changed=$(changed adsb-site01), two batches"
site || die "second run"
[[ "$(changed adsb-home)" == 0 && "$(changed adsb-site01)" == 0 ]] || die "not idempotent"
ok "second run changes nothing"
site -e force_provision=true --limit canary || die "force_provision"
[[ "$(changed adsb-home)" -gt 0 ]] || die "force_provision ignored"
ok "force_provision runs the installer"

step "a dedicated node keeps what it always got"
SUT="$P-canary"
[[ "$(on docker inspect -f '{{.Config.Image}} {{.HostConfig.Memory}} {{.HostConfig.NanoCpus}}' ultrafeeder)" == "ghcr.io/sdr-enthusiasts/docker-adsb-ultrafeeder:latest 0 0" ]] || die "image or limits"
on grep -q journald /etc/docker/daemon.json || die "daemon.json"
on systemctl is-active adsb-health.timer adsb-update.timer
on docker inspect -f '{{json .HostConfig.Binds}}' ultrafeeder | grep -q /dev/bus/usb || die "USB"
ok "newest image, no limits, USB bus, weekly refresh"
BASE=http://127.0.0.1:8080 on /opt/adsb-repo/scripts/bench-check.sh > "$WORK/bench" 2>&1 || true
grep -E 'ultrafeeder running|msg/s|decoding' "$WORK/bench"
grep -q 'PASS  ultrafeeder running' "$WORK/bench" || die "bench-check.sh"
ok "bench-check.sh works"

step "no radio, and none required"
site --limit canary -e adsb_network_source= -e adsb_require_radio=false || die "a missing radio is an error although none is required"
grep -q "ADS-B node: waiting for the radio" "$WORK/last" || die "no report"
site --limit canary -e adsb_network_source= -e adsb_require_radio=false || die "the same again"
[[ "$(changed adsb-home)" == 0 ]] || die "without a radio the installer runs each time"
if site --limit canary -e adsb_network_source= -e adsb_require_radio=true; then die "a required radio is missing, but it passed"; fi
ok "a missing radio is reported, or refused when it is required"
site --limit canary || die "back to the network source"

step "the rollout stops at a sick node"
on systemctl stop beast-source
if site -e adsb_verify_retries=2 -e adsb_verify_delay=1; then die "a silent node passed"; fi
grep -q "No messages arrive" "$WORK/last" || die "other error"
! grep -q '^adsb-site01 ' "$WORK/last" || die "the rollout went on"
ok "canary failed, the other node was not touched"
echo; echo "all passed"
