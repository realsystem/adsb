#!/usr/bin/env python3
"""Saves the aircraft this node sees to CSV files. Optional (FLIGHT_LOG=1). It only reads the map's aircraft.json.

  track_YYYY-MM-DD.csv     a row per aircraft every 10 s while it is heard
  aircraft_YYYY-MM-DD.csv  a row per aircraft that day: first and last seen, highest, fastest, strongest; written every 5 minutes
Days are those of FEEDER_TZ. FLIGHT_LOG_DAYS removes older files, 0 keeps all.

  adsb-flightlog FOLDER NODE-CONFIG
"""
import csv
import datetime as dt
import json
import os
import signal
import sys
import time
import urllib.request
from pathlib import Path

POLL_S = 2
ROW_EVERY_S = 10
SUMMARY_EVERY_S = 300
TRACK_COLS = ["time", "hex", "callsign", "reg", "type", "alt_ft", "gs_kt", "track", "lat", "lon", "rssi"]
SUM_COLS = ["hex", "callsign", "reg", "type", "first_seen", "last_seen", "messages", "max_alt_ft", "min_alt_ft",
            "max_gs_kt", "best_rssi", "first_lat", "first_lon", "last_lat", "last_lon"]
NUMBERS = ("messages", "max_alt_ft", "min_alt_ft", "max_gs_kt", "best_rssi")


def settings(path):
    """The plain KEY=value lines of the node config. A hand-written one may have a comment behind the value."""
    with open(path, encoding="utf-8") as f:
        pairs = [line.split("#")[0].split("=", 1) for line in f if "=" in line.split("#")[0]]
    return {k.strip(): v.strip() for k, v in pairs if v.strip()}


def number(v):
    return v if isinstance(v, (int, float)) and not isinstance(v, bool) else None


def best(choose, old, new):
    return old if new is None else new if old is None else choose(old, new)


class Log:
    def __init__(self, folder, keep_days=0):
        self.folder, self.keep_days = Path(folder), keep_days
        self.day, self.seen, self.last_row, self.last_summary = None, {}, {}, 0.0

    def start_day(self, day):
        self.write_summary()
        self.day, self.seen, self.last_row = day, {}, {}
        path = self.folder / f"aircraft_{day}.csv"      # after a restart the day goes on
        if path.exists():
            with open(path, newline="", encoding="utf-8") as f:
                for row in csv.DictReader(f):
                    if row.get("hex"):
                        self.seen[row["hex"]] = {**row, **{k: float(row[k]) if row.get(k) else None for k in NUMBERS}}
        if self.keep_days > 0:
            oldest = (dt.date.fromisoformat(day) - dt.timedelta(days=self.keep_days)).isoformat()
            for kind in ("track", "aircraft"):
                for old in self.folder.glob(f"{kind}_????-??-??.csv"):
                    if old.stem.split("_")[1] < oldest:
                        old.unlink()

    def write_summary(self):
        if not self.day or not self.seen:
            return
        path = self.folder / f"aircraft_{self.day}.csv"
        tmp = path.with_suffix(".csv.tmp")
        with open(tmp, "w", newline="", encoding="utf-8") as f:
            w = csv.DictWriter(f, SUM_COLS, extrasaction="ignore")
            w.writeheader()
            w.writerows(sorted(self.seen.values(), key=lambda s: s["first_seen"]))
        tmp.replace(path)

    def add(self, aircraft, now):
        day, t, clock = now.date().isoformat(), now.isoformat(timespec="seconds"), now.timestamp()
        if day != self.day:
            self.start_day(day)
        rows = []
        for a in aircraft:
            hexid = a.get("hex")
            if not hexid or a.get("seen", 99) > 5:
                continue
            s = self.seen.setdefault(hexid, {**dict.fromkeys(SUM_COLS, ""), **dict.fromkeys(NUMBERS), "hex": hexid, "first_seen": t})
            alt, speed, rssi = number(a.get("alt_baro")), number(a.get("gs")), number(a.get("rssi"))
            s["last_seen"], s["messages"] = t, a.get("messages", s["messages"])
            s["callsign"] = (a.get("flight") or s["callsign"]).strip()
            s["reg"], s["type"] = a.get("r") or s["reg"], a.get("t") or s["type"]
            s["max_alt_ft"], s["min_alt_ft"] = best(max, s["max_alt_ft"], alt), best(min, s["min_alt_ft"], alt)
            s["max_gs_kt"], s["best_rssi"] = best(max, s["max_gs_kt"], speed), best(max, s["best_rssi"], rssi)
            if "lat" in a and "lon" in a:
                if s["first_lat"] == "":
                    s["first_lat"], s["first_lon"] = a["lat"], a["lon"]
                s["last_lat"], s["last_lon"] = a["lat"], a["lon"]
            if clock - self.last_row.get(hexid, 0) >= ROW_EVERY_S:
                self.last_row[hexid] = clock
                rows.append([t, hexid, s["callsign"], s["reg"], s["type"], a.get("alt_baro", ""), a.get("gs", ""), a.get("track", ""),
                             a.get("lat", ""), a.get("lon", ""), a.get("rssi", "")])
        if rows:
            with open(self.folder / f"track_{day}.csv", "a", newline="", encoding="utf-8") as f:
                w = csv.writer(f)
                if f.tell() == 0:
                    w.writerow(TRACK_COLS)
                w.writerows(rows)
        if clock - self.last_summary >= SUMMARY_EVERY_S:
            self.write_summary()
            self.last_summary = clock


def main(folder, config):
    conf = settings(config)
    os.environ["TZ"] = conf.get("FEEDER_TZ", "UTC")
    time.tzset()
    address = conf.get("WEB_BIND", "0.0.0.0")
    url = f"http://{'127.0.0.1' if address == '0.0.0.0' else address}:{conf.get('WEB_PORT', '8080')}/data/aircraft.json"
    log, failed = Log(folder, int(conf.get("FLIGHT_LOG_DAYS", "0"))), False
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
    try:
        while True:
            try:
                with urllib.request.urlopen(url, timeout=5) as r:
                    aircraft = json.load(r).get("aircraft", [])
                if failed:
                    print("the receiver answers again", flush=True)
                failed = False
            except (OSError, ValueError) as e:           # no radio yet, or the container restarts
                if not failed:
                    print(f"waiting for the receiver: {e}", flush=True)
                failed = True
                time.sleep(15)
                continue
            log.add(aircraft, dt.datetime.now())
            time.sleep(POLL_S)
    finally:
        log.write_summary()


if __name__ == "__main__":
    main(*sys.argv[1:3])
