# realsystem.adsb.node

Installs an ADS-B receiver ([ultrafeeder](https://github.com/sdr-enthusiasts/docker-adsb-ultrafeeder): readsb, the tar1090 map, feeds to the open
aggregators) and checks that it receives. It wraps `node/provision.sh` of this repository. Targets: Ubuntu 26.04, Debian 13.

## Minimal example

```yaml
- hosts: adsb                    # for example camera-server, ansible_host: 192.0.2.51
  become: true
  roles:
    - role: realsystem.adsb.node
      vars:
        adsb_version: 0123456789abcdef0123456789abcdef01234567
        adsb_sdr_serial: "00001090"
        adsb_require_radio: false                 # true once the radio is in place
        adsb_latitude: "{{ vault_latitude }}"
        adsb_longitude: "{{ vault_longitude }}"
        adsb_altitude_m: "{{ vault_altitude_m }}"
```

All options: [`meta/argument_specs.yml`](meta/argument_specs.yml).

## Shared host (default) or dedicated node

| | `adsb_shared_host: true` | `adsb_shared_host: false` |
|---|---|---|
| Docker | must be there with compose 2.24.4 or newer; never installed, configured or restarted | installed, `daemon.json` replaced |
| System | `git`, `curl`, `jq` if missing, one udev rule, `adsb-*` timers | also Tailscale, zram, volatile journal, unattended upgrades, driver blacklist |
| Reboots | never | only with `adsb_allow_reboot: true` |
| USB | the one stick with `adsb_sdr_serial`, no other device | the whole USB bus |
| Limits | 1 core, low CPU weight, 768 MB, 30 MB of logs | the same, unless changed |

The role never touches a firewall. **Docker publishes ports past UFW**: a UFW rule neither opens nor closes the web port. Limit it in the
`DOCKER-USER` chain, or with `adsb_bind_address`. The map shows the exact antenna position to everyone who can open it.

## What it does

- `validate` (alone with `tasks_from: validate`): input, ports, names, radio. Changes nothing, needs no checkout. Docker may still be missing.
- `main`: runs `validate`, and the installer only if the version, the settings or the health call for it. `--check` tells why it would run.
- `verify` (alone with `tasks_from: verify`): container, image and limits, timers, web port through the machine's own address, moving message counter.
- `adsb_report` afterwards: `status` (`receiving`, `no messages`, `waiting for the radio`), `address`, `ports`.
- The last good run is recorded in `/var/lib/realsystem/adsb.json`, without private values.

With `adsb_require_radio: false`, a missing radio or silence is only reported. A stick that is there but cannot be used is always an error.
Plug the stick in later and it is used at once (udev), at the latest after 5 minutes (health timer).

Position, feeder id and sharing key never appear in the output. On the node they are in root-only files and, as with any container, in `docker inspect`.

Everything stays pinned until you change `adsb_version` or the images. `adsb_auto_update` only refreshes images that have no digest.
