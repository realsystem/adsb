# adsb: standardised low-power ADS-B feeder fleet

A blueprint and the tooling to build identical, low-maintenance 1090 MHz feeder nodes for several physical sites, including off-grid ones. One RTL-SDR per node feeds the open aggregators (adsb.fi, airplanes.live, adsb.lol) and, on a hub node, FlightAware and Flightradar24.

## The decisions in one screen

| Question | Answer | Why |
|---|---|---|
| Board | Pi Zero 2 W for remote nodes, one Pi 4 as hub | 0.6 W idle; MLAT timing comes from the SDR clock, not the board. Commercial feeders need RAM, and free tiers are per account, so only one hub needs them |
| Power | Design for 3 W at 5 V (about 0.28 A at 12 V, 80 Wh/day) | Measure the SDR draw on your bench; the uplink often costs more than the node |
| RF | Radio at the antenna, 12 V up the cable; TCXO + SAW filter + LNA dongle | Removes coax loss; TCXO keeps MLAT sync stable |
| Software | Raspberry Pi OS Lite + the sdr-enthusiasts stack from this repo, not adsb.im | A node is a text file; scales through git, Ansible and one golden image |
| Resilience | Hardware watchdog, health timer with capped reboots, tmpfs logs, zram, endurance SD, weekly container refresh | All in `node/provision.sh` |
| Remote access | Tailscale with tagged single-use keys, no port forwarding | Works behind LTE and satellite NAT |
| Bandwidth | 0.3 GB/month (satellite-lean) to 15-25 GB/month (full open-data) | Biggest lever: `BEAST_REDUCE_INTERVAL`. Estimates; measure on the bench |

## Read in this order

1. [`docs/01-bom-and-power.md`](docs/01-bom-and-power.md): board choice, power and solar sizing, antenna, coax loss, SDR upgrade path, thermals, SD wear
2. [`docs/02-software-architecture.md`](docs/02-software-architecture.md): adsb.im vs this stack, multi-aggregator feeding, commercial free tiers, bandwidth
3. [`docs/03-fleet-management.md`](docs/03-fleet-management.md): golden image, Ansible, resilience layers, Tailscale
4. [`docs/04-prototype-test-plan.md`](docs/04-prototype-test-plan.md): exact bench commands, pass criteria, go/no-go
5. [`docs/05-home-assistant-os.md`](docs/05-home-assistant-os.md): existing Home Assistant OS boxes (add-on, or a separate node that HA reads)
6. [`docs/06-windows.md`](docs/06-windows.md): an RTL-SDR on a Windows PC (WSL2 + usbipd-win; also a handy prototype bench)

## Layout

```
node/
  docker-compose.yml     ultrafeeder (+ optional piaware, fr24 via profiles)
  node.env.example       the only file you edit per node
  provision.sh           idempotent node setup; GOLDEN=1 builds a template
  bin/                   adsb-render, adsb-health, adsb-update, adsb-personalize, adsb-sanitize
  systemd/               health + update timers, first-boot personalisation
ansible/                 fleet converge playbook, inventory example, collection realsystem.adsb (role node)
ha-addon/                Home Assistant OS add-on (experimental, untested on HAOS)
windows/                 Windows PC installer, watcher, uninstaller (WSL2 + usbipd-win; scripts not parser-checked)
scripts/bench-check.sh   automated bench verification
tests/node/              tests of the role on throwaway machines (containers) with a simulated receiver
```

## Quick start (prototype)

```bash
git clone https://github.com/realsystem/adsb.git && cd adsb
sudo cp node/node.env.example /etc/adsb-node.conf    # fill in coordinates; feeds off for hour one
sudo ./node/provision.sh && sudo reboot
./scripts/bench-check.sh
```

## Beside other software (camera server, home server)

`provision.sh` normally takes the whole machine over. With `SHARED_HOST=1` in `/etc/adsb-node.conf` it installs only the receiver: no change to Docker, the firewall, kernel modules or updates, no reboot, and only the one USB stick is passed to the container. The easy way is the Ansible role: [`ansible/collection/roles/node`](ansible/collection/roles/node/README.md).

## Status

The role and `provision.sh` were tested in containers (Ubuntu 26.04) with a simulated receiver, as a shared host and as a dedicated node. Not tested there: a real radio, the udev rule on a real plug event, a reboot, Debian 13.

Validated here: shell syntax, shellcheck, yamllint, `ansible-playbook --syntax-check`, `docker compose config`, and the config renderer against sample input. The HA add-on's option translation was run against sample options. The Windows PowerShell scripts have only been read through, not parsed or run. **Not yet run on real hardware** (including HAOS); the bench test plan is how that happens. Numbers marked *estimate* in the docs are mine, not measurements.

## License

Apache License 2.0, see [LICENSE](LICENSE).
