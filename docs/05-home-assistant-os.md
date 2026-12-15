# 5. Existing Home Assistant OS (HAOS) deployments

Scope and honesty: the add-on in `ha-addon/` is **new and untested on a real HAOS box**. What was verified here: the option-to-config translation (run against sample options, output checked), YAML validity, shellcheck, and that its copy of the renderer matches the Pi nodes'. What was not verified: the image build, USB access from inside the add-on, and the s6 start-up. Treat the first install as a bench test (section 5.5).

## 5.1 Why the Pi-node tooling does not apply

HAOS is an appliance. It has no `apt`, you do not edit its systemd units, and Docker is managed by the Supervisor. So `node/provision.sh`, the golden image and the Ansible playbook do not apply. Things HAOS already does for you: OS and add-on updates, a watchdog for add-ons, and backups.

Hardware reality for HAOS sites:

- HAOS runs on Pi 2, 3, 4 and 5 (the Raspberry Pi integration lists them); the Pi Zero is not a supported target, and Home Assistant's own guide says to choose a model with at least 2 GB of RAM. These are "hub-class" boards in this blueprint: plenty of RAM for the full feeder stack, but a Pi 4 idles near 3 W, so **HAOS sites are for mains power, not off-grid**.
- A forum report found the RTL-SDR Blog V4 failing on Home Assistant Green with the ADS-B add-ons (tuner fails to initialise, which the poster attributes to the locked-down HAOS kernel). It is one report, but test any V4 on your HAOS box before standardising on it. The same thread's other users were running R820T2-class sticks, including a "blue" TCXO model.

## 5.2 Three ways to support an existing HAOS site

| Option | What you do | Pick it when |
|---|---|---|
| **1. Add-on on the HA box** (`ha-addon/`) | Add this repo as an add-on repository, set the options, start | The HA box is near a good antenna spot and you want the least new hardware |
| **2. Separate Pi Zero 2 W node at the antenna**, HA reads it | Build a normal node (docs 01-04); add REST sensors in HA | The HA box is indoors in a closet: antenna placement beats everything else (docs/01 section 1.3), and HA stays untouched. This is the best RF choice and keeps HAOS free of SDR conflicts |
| **3. Existing community add-on** (ADS-B Multi-Portal Feeder) | Install from its repository | You only want FlightRadar24 and FlightAware. It does not feed the open aggregators |

Do not run options 1 and 3 together on one dongle: a single SDR can be opened by one program. To combine the open aggregators with FR24/FlightAware on a HAOS box you would need the second add-on to read this add-on's Beast output (set the `30005/tcp` host port in the add-on's Network section). Whether the community add-on can take a remote Beast source is something I did not verify; its support thread shows users asking about remote hosts, so check its options first.

## 5.3 Option 1: install the add-on

1. In Home Assistant: Settings, Add-ons, Add-on store, three-dot menu, **Repositories**, add `https://github.com/realsystem/adsb`.
2. Install **ADS-B Ultrafeeder (fleet)**. The build step compiles locally on the Pi from the sdr-enthusiasts image, so the first install pulls a few hundred MB.
3. Open the Configuration tab (YAML mode) and paste `ha-addon/example-options.yaml` with your values. Altitude is metres above mean sea level.
4. Start it and press **Open Web UI** for tar1090 (host port 8080).

Options map one-to-one to `node.env` (same renderer, same aggregator hosts and ports), including `beast_reduce_interval` for metered links. Bandwidth figures in docs/02 apply unchanged.

### Remote access

Use the community **Tailscale** add-on on the HA box (or the Tailscale app you already run) so the map and HA itself are reachable without port forwarding. Tag the device the same way as the Pi nodes if you use the ACL in docs/03.

### Putting data into Home Assistant

The tar1090 `aircraft.json` is easy to poll with a REST sensor (a pattern community posts use for this):

```yaml
rest:
  - resource: http://homeassistant.local:8080/data/aircraft.json
    scan_interval: 30
    sensor:
      - name: ADS-B aircraft tracked
        value_template: "{{ value_json.aircraft | length }}"
      - name: ADS-B messages total
        value_template: "{{ value_json.messages }}"
```

For option 2, point `resource` at the node's tailnet name instead.

## 5.4 What you give up on HAOS

- No `adsb-health` reboot ladder. The add-on's `watchdog:` URL lets the Supervisor restart it if the web endpoint dies, but it cannot detect a wedged SDR that still serves a page. HA itself can: alert if `ADS-B messages total` stops increasing for 10 minutes.
- No per-container tmpfs. Add-ons cannot declare several tmpfs mounts, so graphs1090 data and tar1090 history are written to the HA storage. On an SD card that adds a little wear on top of Home Assistant's own database; an SSD avoids the question.
- No Ansible. Replicate a site by copying the options YAML; back up with Home Assistant's normal backups.
- Commercial feeders: see 5.2.

## 5.5 Bench checklist for the add-on (do before rolling out)

1. Install and start; the add-on log should end with `run-ha: starting ultrafeeder for <name> (feeds: ...)` followed by readsb start-up lines.
2. `Open Web UI` shows tar1090 and aircraft appear within 10 minutes. If the log says the SDR cannot be opened, check that no other add-on holds it and that `usb: true` really exposes the device (this is the least certain piece of the add-on).
3. Run the checks from docs/04 steps 3, 4 and 7 against `http://<ha-host>:8080` (the `curl .../data/stats.json` commands work as written when the host is substituted; `docker exec` forms do not apply).
4. If the build fails on the `jq` install, the base image has changed its package manager; edit the Dockerfile.
5. Let it soak 24 h and watch HA's own CPU and memory graphs.

## Sources

- HAOS board support: https://www.home-assistant.io/integrations/raspberry_pi/ and https://home-assistant.io/getting-started/installation-raspberry-pi-image/
- Zero 2 W and HAOS discussion: community.home-assistant.io, "How to setup on Pi Zero 2 W headless"
- RTL-SDR V4 on HA Green: community.home-assistant.io, "RTL-SDR Blog V4 Not Working on Home Assistant Green"
- Existing community add-on: community.home-assistant.io, "Home Assistant Add-on: ADS-B Multi-Portal Feeder (Flightradar24 and FlightAware)"; repository github.com/MaxWinterstein/homeassistant-addons
- REST sensor pattern: community "Tracking Flights in Home Assistant" and a public gist feeding tar1090 aircraft.json into a sensor
