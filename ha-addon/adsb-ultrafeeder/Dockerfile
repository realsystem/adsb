ARG BUILD_FROM=ghcr.io/sdr-enthusiasts/docker-adsb-ultrafeeder:latest
FROM ${BUILD_FROM}

# jq reads the add-on options. The base image is Debian-based; skip if already present.
RUN command -v jq >/dev/null 2>&1 || \
    (apt-get update && apt-get install -y --no-install-recommends jq && rm -rf /var/lib/apt/lists/*)

# Same renderer the Pi nodes use (kept in sync by scripts/check-addon-sync.sh),
# so aggregator hosts and ports live in exactly one place.
COPY adsb-render.sh /usr/local/bin/adsb-render
COPY run-ha.sh /usr/local/bin/run-ha.sh
RUN chmod +x /usr/local/bin/adsb-render /usr/local/bin/run-ha.sh

# The base image uses s6-overlay as PID 1 (config.yaml sets init: false).
ENTRYPOINT ["/usr/local/bin/run-ha.sh"]
