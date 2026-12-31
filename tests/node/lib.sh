# shellcheck shell=bash
# Test machines for the role: systemd containers of our own, reached over SSH like real ones.
# They never see the USB devices of the host, publish no port, and feed no aggregator.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
P="${TEST_PREFIX:-orch-adsb}"
WORK="$(mktemp -d)"
MACHINES=()
SUT=""

cleanup() {
  local rc=$?
  if [[ $rc != 0 && -s "$WORK/last" ]]; then echo "--- last output"; tail -60 "$WORK/last"; fi
  if [[ "${KEEP:-0}" == 1 ]]; then echo "kept: ${MACHINES[*]} $WORK"; return; fi
  [[ ${#MACHINES[@]} == 0 ]] || docker rm -fv "${MACHINES[@]}" >/dev/null 2>&1 || true
  docker network rm "$P-net" >/dev/null 2>&1 || true
  rm -rf "$WORK"
}
trap cleanup EXIT

step() { printf '\n== %s\n' "$*"; }
ok()   { printf 'ok    %s\n' "$*"; }
die()  { printf 'FAIL  %s\n' "$*"; exit 1; }
on()   { docker exec -i "$SUT" "$@"; }

machine() { # name with_docker
  SUT="$P-$1"
  docker build -q --build-arg "WITH_DOCKER=$2" -t "$P-image:$2" "$HERE" >/dev/null
  docker network inspect "$P-net" >/dev/null 2>&1 || docker network create "$P-net" >/dev/null
  docker rm -fv "$SUT" >/dev/null 2>&1 || true
  MACHINES+=("$SUT")
  # Empty /dev/bus/usb and /sys/bus/usb/devices: a real stick on this computer stays out of reach.
  docker run -d --name "$SUT" --hostname "$1" --network "$P-net" --privileged --cgroupns private \
    --tmpfs /run --tmpfs /tmp --mount type=tmpfs,destination=/sys/bus/usb/devices \
    -v /var/lib/docker -v /var/lib/containerd "$P-image:$2" >/dev/null
  on mkdir -p /dev/bus/usb
  on mount -t tmpfs none /dev/bus/usb      # over the device nodes a privileged container is given
  [[ -z "$(on find /dev/bus/usb /sys/bus/usb/devices/ -mindepth 1)" ]] || die "the test machine sees USB devices"
  for _ in $(seq 60); do on systemctl is-active -q ssh.socket ssh.service 2>/dev/null && break; sleep 1; done
  [[ -s "$WORK/key" ]] || ssh-keygen -q -t ed25519 -N '' -f "$WORK/key"
  on sh -c 'install -d -m 700 -o tester -g tester /home/tester/.ssh; cat > /home/tester/.ssh/authorized_keys; chown tester /home/tester/.ssh/authorized_keys' < "$WORK/key.pub"
  # The software under test: this commit, as a bare repository on the machine.
  git -C "$REPO" bundle create -q "$WORK/repo.bundle" HEAD
  docker cp -q "$WORK/repo.bundle" "$SUT:/root/repo.bundle"
  docker cp -q "$HERE/beast-source.py" "$SUT:/root/beast-source.py"
}

# git is what the role has to install, so the bare repository is made on the test runner.
publish_repo() {
  git clone -q --bare "$WORK/repo.bundle" "$WORK/adsb.git" 2>/dev/null || true
  git -C "$WORK/adsb.git" update-ref refs/heads/main "$(git -C "$REPO" rev-parse HEAD)"
  on mkdir -p /srv/test
  docker cp -q "$WORK/adsb.git" "$SUT:/srv/test/"
  on chown -R root:root /srv/test
}

address() { docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "$1"; }

fake_usb() { # dir vendor product serial bus dev
  # shellcheck disable=SC2016
  on sh -c 'd=/sys/bus/usb/devices/$1; mkdir -p "$d"; echo "$2" >$d/idVendor; echo "$3" >$d/idProduct; echo "$4" >$d/serial; echo "$5" >$d/busnum; echo "$6" >$d/devnum
    n=$(printf "/dev/bus/usb/%03d/%03d" "$5" "$6"); mkdir -p "$(dirname "$n")"; [ -e "$n" ] || mknod "$n" c 1 3' _ "$@"
}

ssh_args() { echo "-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o IdentitiesOnly=yes -i $WORK/key"; }
