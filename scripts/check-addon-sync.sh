#!/usr/bin/env bash
# The HA add-on bundles a copy of the node renderer (add-on builds cannot read
# files outside their folder). Fail if the copy has drifted.
set -euo pipefail
cd "$(dirname "$0")/.."
diff -u node/bin/adsb-render.sh ha-addon/adsb-ultrafeeder/adsb-render.sh \
  && echo "add-on renderer is in sync"
