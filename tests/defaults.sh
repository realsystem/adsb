#!/usr/bin/env bash
# A node config without any of the newer options must give the containers recorded in tests/defaults.json.
# After a wanted change of the defaults: tests/defaults.sh --update
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
cp node/docker-compose*.yml "$work"
sed 's/^\(ENABLE_PIAWARE\|ENABLE_FR24\)=0/\1=1/' node/node.env.example > "$work/node.conf"
ADSB_DIR="$work" node/bin/adsb-render.sh "$work/node.conf" > /dev/null
# JSON and sorted keys, so that the version of docker compose does not matter.
now=$(docker compose --project-directory "$work" --profile piaware --profile fr24 config --format json \
  | jq -S 'del(.networks) | .services | map_values({image, container_name, restart, ports: [.ports[] | "\(.published):\(.target) \(.host_ip // "")"],
      environment, volumes: [(.volumes // [])[] | "\(.source | sub("^'"$work"'"; ".")):\(.target)"], tmpfs, device_cgroup_rules,
      devices, limits: [.cpus // 0, .cpu_shares // 0, (.mem_limit // "0" | tostring)]})')
if [[ "${1:-}" == --update ]]; then echo "$now" > tests/defaults.json; exit; fi
diff -u tests/defaults.json <(echo "$now") && echo "defaults unchanged"
