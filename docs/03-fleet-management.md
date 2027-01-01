# 3. Zero-touch fleet management and remote access

Honest scope: the scripts in `node/` and `ansible/` pass `bash -n`, shellcheck (only the harmless SC2015 style note remains), yamllint and `ansible-playbook --syntax-check`, and `adsb-render.sh` plus `docker compose config` were exercised with sample input. **They have not yet run on a real Pi.** The prototype in `docs/04` is where that happens; expect to fix small things.

## 3.1 Three ways to add a node

| Path | When | Time |
|---|---|---|
| **A. Golden image** (recommended) | Nodes 2 to N | About 5 min flashing, then first boot self-configures |
| **B. Ansible** | Drift correction, config changes, rolling updates for the whole fleet | Seconds per node, over the tailnet |
| **C. Manual provision** | The prototype and the golden node itself | About 10-15 min |

### Path C: manual provision (prototype and golden node)

1. Flash Raspberry Pi OS Lite 64-bit with Raspberry Pi Imager. Under OS customisation set hostname, user, your SSH public key and Wi-Fi.
2. SSH in, then:

```bash
sudo apt-get install -y git
git clone https://github.com/realsystem/adsb.git && cd adsb
sudo cp node/node.env.example /etc/adsb-node.conf && sudo nano /etc/adsb-node.conf
sudo chmod 600 /etc/adsb-node.conf
sudo ./node/provision.sh
```

3. Join the tailnet (once): `sudo tailscale up --ssh --hostname adsb-proto --accept-dns=false`.
4. Reboot once (`sudo reboot`) so the DVB driver blacklist, zram and the watchdog settings are all active.

`provision.sh` is idempotent; running it again repairs drift.

### Path A: golden image, then one file per card

Build the template once:

```bash
# on a freshly flashed, small (8 GB) card on a working node:
sudo GOLDEN=1 ./node/provision.sh   # installs everything, pre-pulls images, configures nothing per node
sudo adsb-sanitize                  # wipes SSH host keys, machine-id, tailnet login, node config; powers off
```

Then on your workstation, image and shrink it (PiShrink also arranges filesystem expansion on first boot):

```bash
sudo dd if=/dev/sdX of=adsb-golden.img bs=4M status=progress
sudo pishrink.sh -z adsb-golden.img      # from github.com/Drewsif/PiShrink
```

Per new node:

1. Flash `adsb-golden.img.gz` to a 32 GB high-endurance card.
2. Mount the card's small FAT boot partition and drop one file on it, `adsb-node.env`, filled in from `node/node.env.example` (identity, coordinates, Wi-Fi, a single-use Tailscale key).
3. Put the card in the Pi and power it on.

On first boot `adsb-personalize.service` sees the file, then: sets the hostname, regenerates SSH host keys, joins the site Wi-Fi, renders the config, starts the containers, joins Tailscale, and **deletes the env file**. It only runs when that file exists, so a re-flashed or rebooted node never re-personalises itself.

Secrets on the card: the Tailscale key and Wi-Fi PSK sit on a FAT partition until first boot. Mitigate it by generating a **single-use, one-day, pre-tagged** auth key per node, so a lost card holds nothing reusable.

### Path B: Ansible

```bash
cd ansible
cp inventory.example.ini inventory.ini          # hosts are tailnet MagicDNS names
ansible-playbook site.yml --limit canary        # try changes on the hub first
ansible-playbook site.yml                       # then the fleet, one node at a time
```

The playbook uses the role in `ansible/collection/roles/node` ([options](../ansible/collection/roles/node/README.md)). It pulls the repo to each node, renders `/etc/adsb-node.conf` from inventory variables, re-runs `provision.sh` only when something changed, then waits for readsb's message counter to move. A second run changes nothing. Local changes in `/opt/adsb-repo` stop the run instead of being discarded. `serial: 1` with `max_fail_percentage: 0` halts the rollout at the first node that fails to come back. Keep secrets (FR24 key, FlightAware id) in an `ansible-vault` file.

Fleet snapshot in one command:

```bash
ansible adsb -m shell -a 'echo -n "$(hostname) "; curl -s localhost:8080/data/stats.json | jq -c "{msgs:.last5min.messages, max_nm:(.last5min.max_distance/1852|floor)}"'
```

## 3.2 Unattended resilience, layer by layer

| Failure | Defence | Where |
|---|---|---|
| Kernel hang | Hardware watchdog fed by systemd (`RuntimeWatchdogSec=15`): a hung system resets itself | `provision.sh` |
| Container crash | `restart: unless-stopped` | `docker-compose.yml` |
| SDR wedged, container "up" but no data, uplink gone | `adsb-health.timer` every 5 min: message counter must advance and the internet must answer. 3 failures restart the stack; 6 reboot, capped at 3 reboots per 24 h so a dead dongle cannot cause a boot loop | `adsb-health.sh` |
| SD wear | tmpfs for logs, `/tmp`, tar1090 history; volatile journal; Docker logs to the journal; zram not swapfile; noatime; endurance card | `provision.sh`, compose |
| Stale software | OS security patches via unattended-upgrades (reboot 04:30 if needed); containers refreshed weekly, spread over 6 hours so one bad upstream image does not hit every site at once; `AUTO_UPDATE=0` to opt out | `provision.sh`, `adsb-update.timer` |
| Power glitches | Brown-outs corrupt SD cards; a supply with headroom and a short thick power lead matter more than any software | `docs/01` |
| Total lock-up where even the watchdog fails | Optional: a smart relay or watchdog-controlled power switch on the 12 V feed (not included) | BOM |

### Read-only root: when is it worth it?

Not the default. An overlay root filesystem fights with unattended updates, and Docker cannot run on an overlay root, so you must first split out a writable `/data` partition for `/var/lib/docker` and `/opt/adsb`. Consider it only for a site you expect to touch once a year. Procedure outline: create `/data` (ext4, `noatime,commit=600`), set `"data-root": "/data/docker"` in `/etc/docker/daemon.json`, move `/opt/adsb` there, and then enable **Performance Options, Overlay File System** in `raspi-config`. Test it on a spare card first.

## 3.3 Remote access with Tailscale

Why: LTE, satellite and many fixed-wireless providers use carrier-grade NAT, so port forwarding is impossible. Tailscale (WireGuard underneath) makes outbound-only connections and punches through. No inbound ports, no dynamic DNS.

One-time setup in the Tailscale admin console:

1. **Tag and ACL.** Nodes get `tag:adsb`; only you can reach them, and they cannot reach each other or you.

```json
{
  "tagOwners": { "tag:adsb": ["autogroup:admin"] },
  "acls": [
    { "action": "accept", "src": ["autogroup:admin"], "dst": ["tag:adsb:22,8080,8081,8754"] }
  ],
  "ssh": [
    { "action": "accept", "src": ["autogroup:admin"], "dst": ["tag:adsb"], "users": ["autogroup:nonroot", "root"] }
  ]
}
```

2. **Auth keys.** Settings, Keys, generate **single-use, pre-approved, tagged `tag:adsb`**, one-day expiry, one per node. Tagged devices do not have node-key expiry, so a remote node does not silently fall off the tailnet after 180 days.

Using it:

```bash
ssh pi@adsb-site01                 # Tailscale SSH, no keys or ports to manage
# tar1090 map and graphs1090, from any device on your tailnet:
http://adsb-site01:8080            # PiAware status on :8081, FR24 status on :8754 (hub only)
```

Optional HTTPS on the tailnet: `sudo tailscale serve --bg http://127.0.0.1:8080`.

`--accept-dns=false` in the provisioner stops Tailscale rewriting a remote site's DNS, which can break a cellular router's local resolution.

**Plain WireGuard instead?** It works, but you need a public endpoint (a small VPS as hub) and you manage keys and routes yourself. Tailscale is the lower-maintenance choice for a fleet; the trade is trusting its coordination service.

## 3.4 Security notes

- Keep the repo public and secret-free: the `.gitignore` excludes `*.env` files except the example.
- Leave SSH password login off (Imager's SSH-key option does this) and rely on Tailscale SSH plus the tag ACL.
- `curl | sh` is used for the Docker and Tailscale installers (their official routes). If that is not acceptable for your threat model, pin and verify their apt repositories instead.
