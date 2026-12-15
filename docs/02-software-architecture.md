# 2. Software architecture and multi-aggregator feeding

## 2.1 adsb.im vs a plain OS with the sdr-enthusiasts stack

| | adsb.im image | Plain Raspberry Pi OS Lite + this repo's compose stack |
|---|---|---|
| Setup | Flash, boot, configure in a web UI (`adsb-feeder.local`); Wi-Fi hotspot onboarding | Flash, `provision.sh`, edit one config file |
| Aggregators | Very broad list (adsb.fi, airplanes.live, adsb.lol, FlightAware, FR24 and many more) [sourced: adsb.im] | The ones you put in the compose file; adding one is a line of config |
| What runs underneath | A web management layer over the same SDR-Enthusiasts container family (its FAQ describes the open aggregators as served by one container) | The containers directly |
| Config as code | State lives in the UI and its settings files; awkward to template | `node.env` rendered to `.env`; fully git- and Ansible-able |
| Cloning to N sites | Per-node UI setup, or image plus manual steps | Golden image + one env file per card, or Ansible |
| RAM on a 512 MB board | Extra management layer; check it on your board | Smaller footprint |
| Updates | Via the UI | `adsb-update.timer`, or Ansible |
| Best for | A single host, or a site host who is not technical | A fleet you manage centrally |

**Decision.** Fleet nodes use the plain-OS stack, because the thing you are optimising is repeatability: a node is a text file plus a golden image. Keep adsb.im in your back pocket for a site where someone else will plug the thing in and click through a UI. For the prototype, use the same stack you will deploy, otherwise the bench proves a different system.

## 2.2 One SDR, many feeds

```
 antenna -> [SAW filter] -> [LNA] -> RTL-SDR
                                        |  USB, 2.4 Msps
                                  +-----v------------------------------+
                                  | ultrafeeder container              |
                                  |  readsb decoder                    |
                                  |   |-- tar1090 map + graphs1090     |
                                  |   |-- beast_reduce_plus_out -----------> adsb.fi        :30004
                                  |   |                         -----------> airplanes.live :30004
                                  |   |                         -----------> adsb.lol       :30004
                                  |   '-- mlat-client x3 (raw timestamps) -> each aggregator :31090
                                  |  mlathub: merges MLAT results back into the local map
                                  +-----+------------------------+-----+
                                   Beast :30005             :31004 MLAT results
                                        |                         |
                                  piaware ---> FlightAware        |  (hub node only)
                                  fr24 -----> Flightradar24       |
```

The hardware stays exclusive to one process (the decoder). Everything else, local map and every aggregator, consumes the decoder's network output, so adding a feed costs bandwidth and a little CPU, not another dongle.

## 2.3 What this repo configures

`node/bin/adsb-render.sh` turns `node.env` into the ultrafeeder config. For the open aggregators it produces entries of this form (hosts and ports from the ultrafeeder README):

```
adsb,feed.adsb.fi,30004,beast_reduce_plus_out;mlat,feed.adsb.fi,31090,39000
adsb,feed.airplanes.live,30004,beast_reduce_plus_out;mlat,feed.airplanes.live,31090,39001
adsb,in.adsb.lol,30004,beast_reduce_plus_out;mlat,in.adsb.lol,31090,39002
```

Notes:

- **Position and altitude must be accurate.** `READSB_LAT/LON` and `READSB_ALT` (metres above mean sea level, antenna elevation, not ground) are used by every MLAT server. Wrong altitude is the most common reason sync is poor.
- **`MLAT_USER`** is the public label on aggregator maps. Letters, digits, dashes and underscores only.
- **Gain:** `READSB_GAIN=auto` selects readsb's built-in autogain (the ultrafeeder-recommended mode; `autogain` is the legacy RTL-SDR-only algorithm).
- **Fleet identity:** you do not register nodes with the open aggregators. A unique `MLAT_USER` and the location are enough.

## 2.4 Commercial aggregators and the free tiers

Run these on **one or two nodes**, normally the hub. Both free-tier benefits attach to the account, not to each site.

**FlightAware (PiAware container)**
- Feeding gives a complimentary Enterprise account (FlightAware has described it as a roughly $90-100/month value) [sourced: FlightAware blog and feeder pages].
- Set `ENABLE_PIAWARE=1`. If `PIAWARE_FEEDER_ID` is empty, `adsb-personalize` requests one on first boot (about 60 s); otherwise generate one by running `docker run --rm -e LAT=... -e LONG=... ghcr.io/sdr-enthusiasts/docker-piaware:latest` for a minute and copying the "my feeder ID is" line.
- **Claim it** at `https://flightaware.com/adsb/piaware/claim`, then set exact lat/lon/altitude on the FlightAware "My ADS-B" page. Per the sdr-enthusiasts docs, feeding and MLAT do not work without it.
- MLAT results come back to ultrafeeder through the `mlathub` link already in the compose file.

**Flightradar24 (fr24 container)**
- Feeding gives a complimentary subscription. **Caveat:** FR24's own pages currently describe both a complimentary Business subscription (which downgrades to Gold 48 hours after you stop sharing) and a "Contributor plan" whose contents FR24 says it may change without notice. Check what your account actually receives before you depend on it.
- **Do not start a trial Business subscription**; FR24's support page warns you will be charged at the end of the trial.
- Each receiver needs its own sharing key. Run the container's `--signup` flow once (answer **no** to MLAT, receiver type **4**, connection type **1**, host 127.0.0.1, port 30005), then put the key in `FR24_SHARING_KEY`. An account allows three receivers.
- **MLAT stays off on FR24.** The gitbook signup answer is no, and another aggregator's documentation says FR24's terms require MLAT off on the FR24 client when you also feed other networks (second-hand; I could not find FR24's own wording). The open aggregators still receive MLAT from ultrafeeder, so you lose nothing there.

**Other networks** (ADS-B Exchange, RadarBox, Plane Finder and so on) are not configured here. Adding one is another service block in `node/docker-compose.yml` and a profile.

## 2.5 Bandwidth

There is no single authoritative figure; community reports span an order of magnitude, depending on traffic and settings. So this section gives a model, shows where it comes from, and tells you to replace it with a measurement from your bench (test plan step 9).

**Model [estimate].** One external anchor: ADS-B Exchange's low-bandwidth feeder documents about **1 GB/month with an average of 10 aircraft in view** and about **5 GB/month at 50 aircraft**, sending at a 2.5 s reporting interval. That is about 100 MB per month per average tracked aircraft. Ultrafeeder's default reduce interval is **0.5 s**, so I assume about **3x** that per aircraft (the interval throttles position reports, but identity and velocity messages keep flowing, so the relationship is not linear). I could not verify the 3x factor; it is the assumption most worth checking.

Per open aggregator, ADS-B only:

| Average aircraft in view | 2.5 s interval | 0.5 s (default) |
|---|---|---|
| 4 (remote or rural) | about 0.4 GB/mo | about 1.2 GB/mo |
| 15 (suburban) | about 1.5 GB/mo | about 4.5 GB/mo |
| 40 (busy) | about 4 GB/mo | about 12 GB/mo |

MLAT adds traffic to each aggregator. FlightAware forum users report MLAT roughly doubling their FlightAware usage; I assume **+50 %** per open aggregator [estimate].

Commercial feeders from forum reports: FlightAware about 1 GB/month typical (2.5-3 GB for heavy FlightFeeder sites; roughly 120 MB/day with MLAT for one user), FR24 similar order. Budget 0.5-3 GB/month each.

### Planning profiles

| Profile | Config | MB/day | GB/month |
|---|---|---|---|
| Satellite-lean | 1 open aggregator, interval 5 s, MLAT off, avg 5 aircraft, auto-update off | 10-20 | 0.3-0.6 |
| Metered, balanced | 2 open aggregators, interval 2.5 s, MLAT on, avg 10 aircraft | 65-100 | 2-3 |
| Full open-data | 3 open aggregators, default interval, MLAT on, avg 15 aircraft | 500-830 | 15-25 |
| Hub | Full open-data + FlightAware + FR24 | 600-1000 | 18-30 |

Treat every figure as plus or minus 2x until measured.

### Other traffic that surprises people

- **Container image pulls.** A weekly `docker compose pull` can fetch hundreds of MB when images update. On a metered link set `AUTO_UPDATE=0` and update on demand.
- **OS security updates:** tens of MB a week.
- **Tailscale:** idle keepalives are small (tens of MB/month) when connections are direct; a relayed (DERP) session costs more only while you are actually using it.

### Reducing it

1. Raise `BEAST_REDUCE_INTERVAL` (valid 0-14.999). Biggest lever.
2. Feed fewer open aggregators; the three share data with each other, so one or two lose little coverage.
3. `MLAT_ENABLE=0` on sites with no neighbouring receivers: MLAT cannot sync there anyway.
4. `AUTO_UPDATE=0`.

Measure per interface with `vnstat`, and per container with `docker stats --no-stream --format '{{.Name}} {{.NetIO}}'` (the ultrafeeder row is all the open-aggregator traffic).

## Sources

- sdr-enthusiasts ultrafeeder README: https://github.com/sdr-enthusiasts/docker-adsb-ultrafeeder
- PiAware container docs: https://sdr-enthusiasts.gitbook.io/ads-b/feeder-containers/feeding-flightaware-piaware
- FR24 container docs: https://sdr-enthusiasts.gitbook.io/ads-b/feeder-containers/feeding-flightradar24
- FlightAware Enterprise benefit: https://blog.flightaware.com/201802-free-benefits-with-your-enterprise-account
- FR24 complimentary Business subscription: https://support.fr24.com/support/solutions/articles/3000115332-complimentary-business-subscription-when-sharing-data and https://www.flightradar24.com/add-coverage
- ADS-B Exchange low-bandwidth feed estimates: github.com/wiedehopf/lowbandwidthfeedadsbx
- FlightAware forum threads on data usage (discussions.flightaware.com: "Internet usage?", "Bandwidth consumption", "How many MB is required for FlightAware?")
- adsb.im: https://adsb.im/ and https://adsb.im/faq
