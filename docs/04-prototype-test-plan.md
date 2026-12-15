# 4. Prototype test plan (bench, using your current RTL-SDR)

Goal: decide, with numbers, whether to order the fleet hardware. Using a Windows PC as the bench instead? See docs/06 section 6.6 for the mapping. Do the steps in order; each has a pass criterion. `scripts/bench-check.sh` automates the checks marked **(auto)**.

**What the bench can and cannot prove.** On a Pi Zero 2 W it validates everything: RAM, power, thermals, USB, MLAT. On a different board (a Pi 4, a laptop) the RF, gain, MLAT and bandwidth results still hold, but the RAM, power and temperature numbers do not, so rerun steps 8-9 on a Zero 2 W before you order in bulk. Thresholds below are my starting points; tune them to your local traffic.

## Step 0: set up the node

Follow "Path C" in `docs/03-fleet-management.md`. For the **first hour, feed nobody**, so you isolate RF performance from networking. In `/etc/adsb-node.conf` set:

```
FEED_ADSBFI=0
FEED_AIRPLANESLIVE=0
FEED_ADSBLOL=0
MLAT_ENABLE=0
SDR_GAIN=auto
SDR_PPM=
```

Find your coordinates and altitude: latitude and longitude from any map; altitude is **ground elevation above sea level plus antenna height above ground**, in metres (an online elevation finder gives the ground part). Then:

```bash
sudo ./node/provision.sh
sudo reboot
```

Put the dongle on its short USB extension, with the antenna as high as you can get it, ideally at a window with a clear sky view. An indoor antenna will work but will see far less and will be a poor MLAT test.

## Step 1: USB recognition (auto)

```bash
lsusb | grep -i -E '0bda:28(32|38)'
# expect: ID 0bda:2838 Realtek Semiconductor Corp. RTL2838 DVB-T   (2832 on some sticks)
lsmod | grep -E 'dvb_usb_rtl28xxu|rtl2832'       # expect NO output
dmesg | grep -i -E 'usb|rtl|dvb' | tail -20       # no repeated disconnect or reset lines
vcgencmd get_throttled                            # expect throttled=0x0
```

Pass: device listed, no DVB module, `0x0`. A value such as `0x50005` means undervoltage: fix the supply and cable before anything else, because under-voltage looks like every other problem.

Tune check with the container paused (only one program can hold the dongle):

```bash
cd /opt/adsb && docker compose stop ultrafeeder
rtl_test -t                  # expect "Found 1 device(s)", an R820T/R820T2 tuner, a 29-entry gain list ending 49.6
rtl_test -p                  # leave 10 min after a 5 min warm-up; Ctrl-C; note "cumulative PPM"
docker compose start ultrafeeder
```

`bench-check.sh --rtl-test` does the pause/test/resume for you. Pass: no "usb_claim_interface" or "PLL not locked" errors. Record the PPM figure only as a baseline: step 5 explains why it rarely needs correcting.

## Step 2: first light (auto)

```bash
docker ps --format '{{.Names}} {{.Status}}'       # ultrafeeder Up
docker logs ultrafeeder 2>&1 | tail -30           # readsb started, rtlsdr device opened
curl -s localhost:8080/data/aircraft.json | jq '{msgs:.messages, ac:(.aircraft|length)}'
```

Open `http://<hostname>.local:8080` (or the tailnet name) for the tar1090 map. Pass within 10 minutes: at least one aircraft decoded. If you see none, go to the troubleshooting table.

## Step 3: message rate (auto)

```bash
a=$(curl -s localhost:8080/data/aircraft.json | jq .messages); sleep 30
b=$(curl -s localhost:8080/data/aircraft.json | jq .messages); echo "$(( (b-a)/30 )) msg/s"
```

Pass (window antenna, suburbs): at least 20 msg/s, and positions for several aircraft after 30 minutes. A good outdoor antenna in a busy area is typically in the hundreds of msg/s; there is no universal target, so compare against step 4 rather than an absolute number.

## Step 4: gain and autogain

`READSB_GAIN=auto` enables readsb's built-in autogain. It adapts over the first hours, so judge it after 1-2 hours of traffic, then compare against fixed gains.

```bash
docker logs ultrafeeder 2>&1 | grep -i gain | tail                    # what autogain chose and when
curl -s localhost:8080/data/stats.json | jq '.last5min | {
   msgs: .messages, max_nm: ((.max_distance // 0)/1852|floor),
   signal: .local.signal, noise: .local.noise, strong: .local.strong_signals,
   accepted: (.local.accepted|add), dropped: .local.samples_dropped, gain_db: .local.gain_db }'
```

If a field is `null`, run `curl -s localhost:8080/data/stats.json | jq '.last5min.local | keys'` to see this readsb version's field names.

Manual sweep, to confirm autogain is not leaving range on the table. For each of `43.9`, `38.6`, `33.8`, `auto` (the R820T gain table: 49.6 max), wait 15 minutes of similar traffic and record the jq output above:

```bash
sudo sed -i 's/^SDR_GAIN=.*/SDR_GAIN=38.6/' /etc/adsb-node.conf
sudo adsb-render /etc/adsb-node.conf && (cd /opt/adsb && docker compose up -d)
```

Pick the setting with the best `max_nm` and accepted-message count while `strong` stays under about 5 % of accepted messages (a common rule of thumb; too much gain overloads the front end and the ratio climbs). Pass: autogain within about 10 % of the best manual setting, and `dropped` is **0**. Non-zero `samples_dropped` means a USB or CPU problem, not an RF one.

If strong signals stay high at low gain, you are being overloaded: add the SAW filter (docs/01 stage 1) and retest. That result decides whether your fleet BOM needs the filter and LNA dongle.

## Step 5: PPM (decide, don't chase)

- `rtl_test -p` from step 1 gives your dongle's frequency error. Tens of ppm barely affect Mode S demodulation, and MLAT calibrates a constant offset against reference aircraft.
- What matters for MLAT is stability while the box heats and cools. Watch for it in the soak test: sync quality that degrades as temperature swings points to a cheap crystal, which a TCXO dongle fixes.
- Set `SDR_PPM` only if the error is large and sample drops or low message rates correlate with it. Otherwise leave it empty.

## Step 6: turn on the open aggregators and MLAT

```bash
sudo sed -i 's/^FEED_ADSBFI=.*/FEED_ADSBFI=1/; s/^FEED_AIRPLANESLIVE=.*/FEED_AIRPLANESLIVE=1/; s/^FEED_ADSBLOL=.*/FEED_ADSBLOL=1/; s/^MLAT_ENABLE=.*/MLAT_ENABLE=1/' /etc/adsb-node.conf
sudo adsb-render /etc/adsb-node.conf && (cd /opt/adsb && docker compose up -d)
cat /opt/adsb/ultrafeeder.env | grep ULTRAFEEDER_CONFIG
```

Verify each feed is connected. Container traffic does not appear in the host's `ss`, so use one of:

```bash
docker exec ultrafeeder sh -c 'ss -tn 2>/dev/null || netstat -tn' | grep -E ':30004|:31090'    # ESTABLISHED to each aggregator
sudo apt-get install -y conntrack && sudo conntrack -L 2>/dev/null | grep -E 'dport=(30004|31090)'
```

(I could not run these here; whichever works on your image, the pass condition is the same: an established connection per aggregator on both 30004 and 31090.) Then check each aggregator's own feeder-status page for your `MLAT_USER` or IP; the links are in each project's feeding docs.

## Step 7: verify MLAT sync

MLAT needs time and neighbours. Expect 10-30 minutes to first sync, and it can legitimately take longer or never happen in sparse regions.

```bash
docker logs --since 60m ultrafeeder 2>&1 | grep -i -E 'synchronized with|Receiver status|Server status' | tail -20
```

Pass criteria, after an hour:
- A line like `Server status: synchronized with N nearby receivers`, with N of at least a few, for each aggregator.
- On tar1090, filter to MLAT-sourced aircraft and see some, usually low-flying or non-ADS-B traffic.
- Public MLAT sync viewers (for example the community MLAT maps run by some aggregators) show your station with peers.

If N stays 0: (1) recheck `FEEDER_LAT/LON` and especially `FEEDER_ALT_M` (above mean sea level); (2) confirm `samples_dropped` is 0; (3) look at a coverage map. In a rural spot with no nearby feeders, zero peers is not a hardware fault, and it is exactly the information you need before deploying a remote site there: such a site contributes ADS-B but not MLAT, so set `MLAT_ENABLE=0` to save bandwidth.

## Step 8: optional, the commercial feeders (hub prototype)

Only if the prototype will become your hub.

- **FlightAware:** `ENABLE_PIAWARE=1`, leave `PIAWARE_FEEDER_ID` empty, run `sudo adsb-render /etc/adsb-node.conf`, then get the id as in docs/02 and add it to the config. Claim it at https://flightaware.com/adsb/piaware/claim and set exact lat, lon and altitude on the site page.
- **FR24:** run the container's `--signup` (answers in docs/02), put the key in `FR24_SHARING_KEY`, set `ENABLE_FR24=1`. **Do not start a paid trial.**
- Check RAM with `free -m` and `docker stats --no-stream` after 30 minutes: if swap use is climbing and free memory is under about 40 MB on a 512 MB board, that board is the wrong size for the commercial feeders.

## Step 9: 24-72 h soak, with measurements

Run this logger, and take the before/after readings:

```bash
# one line every 5 minutes
while sleep 300; do echo "$(date -Is) $(vcgencmd measure_temp) $(vcgencmd get_throttled) used=$(free -m | awk '/Mem:/{print $3}')MB swap=$(free -m | awk '/Swap:/{print $3}')MB"; done | tee ~/soak.log

# SD writes: run at start and end
awk '{printf "%.1f MB written to SD\n", $7*512/1e6}' /sys/block/mmcblk0/stat
# network: start and end
ip -s link show wlan0 | awk '/RX:|TX:/{getline; print $1" bytes"}'     # RX then TX
vnstat -i wlan0 -d                                                      # after a day
docker stats --no-stream --format '{{.Name}}: net {{.NetIO}}  mem {{.MemUsage}}'
# tmpfs headroom (history or logs must not fill their tmpfs)
docker exec ultrafeeder df -h /var/globe_history /tmp /run /var/log
```

Also put a **USB power meter** inline and record watts at idle boot and at steady state. Then compare against `docs/01`.

| Measurement | Pass | If it fails |
|---|---|---|
| Power at 5 V, steady | within the 2.0-3.2 W estimate; use the real number to resize the buck and battery | Resize `docs/01` section 1.2 |
| `get_throttled` | stays `0x0` | Supply, cable or heat |
| Temperature | under about 70 C at the worst hour of the day (throttling begins around 80 C) | Better enclosure, shade |
| Free RAM, swap | no steady swap growth | Move commercial feeders off this board |
| SD writes | under about 500 MB/day | Find the writer with `iotop -oa`; check the graphs1090 volume |
| tmpfs usage | below 80 % after 24 h | Increase the tmpfs size or lower `MAX_GLOBE_HISTORY` |
| Bandwidth | within a factor of 2 of the docs/02 model for your config | **Replace the model with your measurement** and re-plan metered sites |

## Step 10: fire drills (do these before you trust the fleet to this design)

1. **Pull the SDR.** Run `sudo systemctl start adsb-health.service` six times, a minute apart (or wait 30 min). Failure 3 restarts the stack; failure 6 reboots. Replug the dongle after the restart and before the reboot to see it recover without one. `journalctl -t adsb-health` shows each step. **Caution:** this will reboot the Pi.
2. **Pull power**, three times at random moments. Pass: clean boot each time, containers up in a few minutes, no filesystem repair messages.
3. **Kernel crash.** `sudo sh -c 'echo 1 > /proc/sys/kernel/sysrq; echo c > /proc/sysrq-trigger'` and walk away. Pass: the hardware watchdog resets the Pi within about a minute. **This crashes the system immediately.**
4. **Uplink loss.** Disable Wi-Fi at the router for 40 minutes. Expect up to one reboot (rebooting cannot restore an uplink that is genuinely down, but the 3-per-day cap stops a loop), then recovery on reconnect. Confirm Tailscale returns on its own.
5. **Clone drill.** Run the golden-image path (docs/03 Path A) onto a second card and time it from flashing to a working map. If the second node is not feeding in under 20 minutes without SSH, fix the personalisation script before you build ten.

## Troubleshooting

| Symptom | Likely cause | Check or fix |
|---|---|---|
| No `0bda:2838` in `lsusb` | Cable, OTG adapter, port power | Different cable and adapter; powered hub as a test |
| Device present but "usb_claim_interface error -6" | DVB kernel driver grabbed it, or another process holds it | `lsmod | grep dvb`; `docker ps`; reboot after provisioning |
| Container restarts repeatedly | SDR busy or missing, bad env value | `docker logs ultrafeeder`; check `/opt/adsb/ultrafeeder.env` |
| Very low message rate | Antenna placement, loose connector, gain too low | Move antenna; run the sweep |
| High `strong` ratio, odd ghost aircraft | Gain too high or out-of-band overload | Lower gain; add the SAW filter |
| `samples_dropped` above 0 | Bad USB cable or hub, CPU starvation, undervoltage | `get_throttled`; shorten the lead; check `top` |
| No MLAT sync | Wrong altitude or position, no neighbours, dropped samples | Step 7 |
| `get_throttled` not 0x0 | Weak supply or thin cable | Better supply; shorter, thicker lead |
| Health script rebooting a lot | Genuine fault, or the 10 s counter check is too tight for a quiet site | `journalctl -t adsb-health`; at a very quiet site raise the check window in `adsb-health.sh` |

## Go / no-go for ordering hardware

Order the fleet BOM when all of these hold:

- [ ] Steps 1-4 pass with `samples_dropped` at 0 and no undervoltage.
- [ ] MLAT syncs on the bench, **or** you know why not and have set `MLAT_ENABLE=0` for sparse sites.
- [ ] Measured watts fit the budget, and the power numbers in docs/01 are updated.
- [ ] A 24 h soak shows stable temperature, RAM and SD writes.
- [ ] Fire drills 1-3 recover on their own.
- [ ] Measured bandwidth is plugged into the docs/02 profiles for every metered site.
- [ ] The golden-image clone worked once, end to end.
