# 1. Bill of materials and power budget

Status legend used throughout: **[sourced]** = from a cited source, **[estimate]** = my engineering estimate, **measure it** = confirm on your bench before ordering in bulk (the prototype plan in `04` tells you how).

## 1.1 Single-board computer

MLAT timing does **not** come from the SBC. The decoder timestamps messages by counting samples from the SDR's own clock, so MLAT quality is set by (a) the SDR oscillator's stability and (b) not dropping samples on the USB path. The SBC only has to keep up at 2.4 Msps without starving. That is why a $15 Pi Zero 2 W is a legitimate choice, and why `samples_dropped` in `stats.json` is the number to watch.

| Board | RAM | Idle power | Fit | Notes |
|---|---|---|---|---|
| **Pi Zero 2 W** (default node) | 512 MB | 0.6 W measured idle at 5 V / 120 mA [sourced: CNX Software]; Raspberry Pi lists 0.6-1.2 W minimum [sourced]; 2.3 W at 4-core stress [sourced: Jeff Geerling] | Open-data feeding (ultrafeeder only), or ultrafeeder plus one commercial client with zram | One USB data port (the SDR takes it), Wi-Fi only, no Ethernet. RAM is the limit, not CPU |
| Pi 3A+ | 512 MB | Not found in sources I checked; Pi 3B is 2.5-3 W minimum [sourced], 3A+ should be lower, about 1-1.5 W [estimate] | Same RAM as the Zero 2 W, so no real gain | Full-size USB-A port (no OTG adapter) and 5 GHz Wi-Fi are its only advantages |
| **Pi 4, 1-2 GB** (hub node) | 1-2 GB | 2.9 W idle (4 GB model) [sourced: raspberry.tips]; 3-4 W minimum [sourced: Raspberry Pi] | Everything at once: ultrafeeder, PiAware, FR24, graphs, local history | Roughly 5x the Zero 2 W's idle draw; use only where mains power exists |
| Orange Pi Zero 3 | 1-4 GB | Not verified | Unproven | I found no MLAT-reliability reports and no measured power; check adsb.im's supported-hardware list before betting a fleet on it |

**Recommendation.** Use the Pi Zero 2 W for every remote node and one Pi 4 as a "hub" at a mains-powered site that carries the commercial feeders. Rationale: FlightAware and Flightradar24 give you the free account tier once per account, not once per site (FR24 allows 3 receivers per account), so only one or two nodes need the heavy commercial containers. Everything else feeds the three open aggregators only, which fits in 512 MB.

RAM sanity check (my estimate, measure it): Docker daemon 50-80 MB, ultrafeeder 150-250 MB, Tailscale 30-50 MB leaves 100-250 MB free on a 512 MB board. Adding PiAware (about 50 MB) and FR24 (50-100 MB) is possible but tight, which is why the provisioner enables zram swap rather than an SD swapfile.

Use **Raspberry Pi OS Lite 64-bit (Bookworm)**. The sdr-enthusiasts `docker-install` script documents Bookworm support; I did not verify the newer Debian release, so test it on the prototype before standardising.

## 1.2 Power budget

Measured/published anchors: Zero 2 W idle 0.6 W, stress 2.3 W [sourced]. The remaining numbers are estimates until you put a USB power meter in line (step 9 of the test plan).

| Item | Typical draw @5 V | Basis |
|---|---|---|
| Pi Zero 2 W, running readsb at 2.4 Msps, Wi-Fi on | 1.0-1.4 W | [estimate] between measured idle and stress |
| RTL-SDR dongle (RTL2832U + R820T2) | 0.9-1.5 W (180-300 mA) | [estimate] varies by dongle; **measure it** |
| Bias-tee LNA | 0.1-0.3 W | [estimate] |
| **Node total** | **2.0-3.2 W, design value 3 W** | 0.4-0.65 A at 5 V |

Size the 5 V supply for **1 A continuous (2 A buck for headroom)**: boot and USB enumeration spike above the average.

### From a 12 V source

A 90 %-efficient synchronous buck turns 3 W at 5 V into 3.3 W at 12 V, so about **0.28 A at 12 V**, or **80 Wh/day**. Buck selection:

- Synchronous, 12 V to 5 V, at least 2 A, efficient at 0.3-0.6 A (many cheap modules fall to about 75 % at light load).
- Low output ripple. A noisy switcher puts spurs into the SDR; keep it away from the antenna and add a ferrite on the USB lead.
- Example class: Pololu D24V22F5 (5 V, 2.5 A). Check the datasheet's light-load efficiency curve; I have not bench-tested it.

### Off-grid sizing (formula and two worked cases)

`panel_W = Wh_per_day / (peak_sun_hours x 0.7)` and `battery_Ah = Wh_per_day x days_autonomy / (0.8 x 12.8)`. I assumed 2.5 peak sun hours (a poor winter day at mid-latitudes), 0.7 system derate, 3 days without sun, and LiFePO4 at 80 % depth of discharge. Replace 2.5 with your site's winter figure.

| Case | Load @12 V | Wh/day | Min panel | Practical panel | 3-day battery |
|---|---|---|---|---|---|
| Node only | 3.3 W | 80 | 46 W | 100 W (margin to recover after cloud) | 30 Ah LiFePO4 |
| Node plus cellular router (about 3 W) | 6.7 W | 160 | 91 W | 150-200 W | 50 Ah LiFePO4 |

Two things dominate real off-grid designs:

1. **The uplink usually costs more power than the node.** A cellular router at 2-4 W doubles the budget. A satellite terminal is tens of watts, a different power design entirely; rate it separately before promising an off-grid site.
2. **Cold.** LiFePO4 must not charge below 0 C; buy a battery with a low-temperature charge cutoff, or use sealed lead-acid in freezing climates.

## 1.3 Antenna, coax and RF front end

### Antenna

- **Standard:** outdoor 1090 MHz-tuned fiberglass collinear, roughly 5-6 dBi class (for example FlightAware's 66 cm 1090 MHz antenna; confirm gain and connector on the datasheet). Mount as high and clear as possible; height and line of sight matter more than anything else you can buy.
- **Zero-cost fallback:** quarter-wave ground plane. At 1090 MHz the wavelength is 27.5 cm, so each element is about **6.9 cm** (trim 2-4 % for velocity factor). Good for the bench and for proving a site.

### Coax: put the radio at the antenna if you can

Approximate loss at 1090 MHz per 10 m. Values are typical datasheet figures, so verify against your exact cable.

| Cable | Loss per 10 m |
|---|---|
| RG-174 | about 8-9 dB |
| RG-58 | about 6-7 dB |
| RG-6 (75 ohm) | about 2-2.5 dB |
| LMR-240 class | about 2.5 dB |
| RG-213 | about 1.6 dB |
| LMR-400 class | about 1.3-1.4 dB |

Every 3 dB of loss before the first amplifier roughly halves the signal power you decode. Three ways to avoid it, best first:

1. **Radio at the antenna.** Put the Pi and SDR in a small weatherproof box on the mast with a short (under 1 m) jumper, and run **12 V up the cable** to a buck converter in the box. Cable loss at 1090 MHz disappears from the design. Fleet default for permanent sites.
2. **Filter and LNA at the antenna**, bias-tee powered, then any coax down to the SDR. The LNA's gain is spent before the cable loss, so the cable barely affects system noise figure.
3. **Short run of low-loss coax** (LMR-400 or RG-213) with nothing else in the path.

Use as few connectors as possible, N-type outdoors, and weatherproof every joint (self-amalgamating tape). If you add a lightning arrestor, pick a **DC-pass** type or it will block the bias-tee.

### SDR upgrade path

| Stage | Hardware | Why |
|---|---|---|
| 0, now | Your generic RTL-SDR | Proves the software, RF path and MLAT sync. Most generic sticks have no 1090 filter and no TCXO |
| 1 | Add an inline 1090 MHz SAW bandpass filter | Cuts cellular, FM and pager overload; the cheapest large improvement in a city |
| 2, permanent | A dongle with **TCXO + integrated 1090 filter + LNA** (FlightAware Pro Stick Plus, or the "blue" 1090 MHz stick that adsb.im lists as supported), or an RTL-SDR Blog V3/V4 (1 ppm TCXO, software-switchable bias-tee) plus an external filter and LNA at the antenna | The TCXO matters for MLAT: a cheap crystal drifts with temperature, so sync with neighbours degrades as the box heats and cools |
| Order of parts | Antenna, then SAW filter, then LNA, then coax, then SDR | Filter first protects the LNA from out-of-band overload at about 1 dB noise-figure cost |

**Bench note about PPM.** An absolute frequency error of tens of ppm barely affects 1090 MHz demodulation, and MLAT calibrates a constant offset against reference aircraft. What hurts MLAT is instability, so buy for a TCXO rather than tuning PPM. Leave `SDR_PPM` empty unless you measure a large error.

## 1.4 Thermal management (passive)

- Measured on a bare Zero 2 W: 36.5 C idle, 63.4 C at full stress [sourced: Tom's Hardware / PC Pro], so the board itself is easy. The enclosure is the problem: a black box in the sun can exceed 60 C ambient.
- Use a white or reflective vented enclosure in shade, or a die-cast aluminium box with the SoC coupled to the lid through a thermal pad (the box becomes the heatsink). Add a stick-on aluminium heatsink on the SoC either way.
- Keep the SDR **off the Pi board**: a 5-10 cm USB extension separates it from the Zero's 2.4 GHz Wi-Fi radio and from the Pi's heat, and a ferrite on that lead helps. Dongles run warm, and their crystal drifts with temperature.
- Check `vcgencmd measure_temp` and `vcgencmd get_throttled` during the soak test (it must stay `0x0`).

## 1.5 microSD and flash wear

- **Card:** a 32 GB high-endurance card (SanDisk MAX Endurance or Samsung PRO Endurance class). 32 GB rather than 8 GB because wear levelling needs free blocks; leave at least 30 % unallocated or empty. Buy from an authorised seller (counterfeits are common).
- **Reduce writes by design** (all done by `node/provision.sh`): volatile journal, Docker logs to the journal, container `/tmp`, `/run`, `/var/log` and tar1090 history on tmpfs, zram instead of a swapfile, `noatime`.
- **Measure, don't assume.** Sectors written are in `/sys/block/mmcblk0/stat` (field 7, 512 bytes each). Target under 500 MB/day [my threshold; the card's rated endurance is far higher]. The test plan has the 24 h measurement.
- Read-only root filesystem is possible but is **not** the default here, because it conflicts with unattended updates and with Docker's overlay2 (Docker cannot sit on an overlay root, so you would need a separate writable `/data` partition). See `docs/03` for when it is worth it.

## 1.6 Per-node BOM (permanent site)

| Qty | Part | Notes |
|---|---|---|
| 1 | Raspberry Pi Zero 2 W (hub: Pi 4) | with a microUSB OTG adapter or short OTG cable |
| 1 | 32 GB high-endurance microSD | |
| 1 | RTL-SDR with TCXO, filter and LNA (see 1.3) | |
| 1 | 1090 MHz outdoor antenna | |
| 1 | Short low-loss jumper, or LMR-400/RG-213 run | See 1.3 |
| 1 | 12 V to 5 V synchronous buck, 2 A | Or a 5 V supply at mains sites |
| 1 | IP65 enclosure, heatsink, cable glands, USB extension, ferrite | |
| Off-grid | LiFePO4 battery with low-temp cutoff, MPPT charge controller, solar panel | Sized in 1.2 |
| Optional | Cellular router, or a smart relay for remote power-cycling | Router dominates power at off-grid sites |

I have deliberately left prices out: I could not verify current ones, and they vary by region. Price the list locally.

## Sources

- Pi Zero 2 W idle power: CNX Software, "Raspberry Pi Zero 2 W power consumption" (cnx-software.com, 2021-12-09)
- Pi Zero 2 W 2.3 W stress: Jeff Geerling, "Disabling cores to reduce the Pi Zero 2 W's power consumption by half"
- Minimum power by model: Raspberry Pi whitepaper "Use-case-specific thermal performance of Raspberry Pi SBCs"
- Pi 4 idle: raspberry.tips, "Raspberry Pi Power Consumption (Update 2026)"
- Temperatures: Tom's Hardware and PC Pro Zero 2 W reviews
- adsb.im supported hardware: https://adsb.im/supported
