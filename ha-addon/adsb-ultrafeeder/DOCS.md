# ADS-B Ultrafeeder (fleet)

Feeds one RTL-SDR to a local tar1090 map and to adsb.fi, airplanes.live and adsb.lol.

1. Plug the dongle into the Home Assistant host. **Stop any other add-on that uses an SDR**; only one program can open it.
2. Set `mlat_user` (public label, letters/digits/dash/underscore), your `latitude`, `longitude`, and `altitude_m`, the antenna's height above **mean sea level** in metres (ground elevation plus mast height). MLAT depends on these being accurate.
3. Start the add-on and open the Web UI (port 8080).

`gain: auto` uses readsb autogain; judge it after a couple of hours. On metered links raise `beast_reduce_interval` (1 halves traffic, 2.5 cuts it about 4-5x) or turn off feeds you do not need.

This add-on does not run FlightAware or Flightradar24 clients. See docs/05-home-assistant-os.md in the repository.
