#!/usr/bin/env python3
"""node/bin/adsb-flightlog.py with made-up aircraft."""
import csv
import datetime as dt
import importlib.util
import tempfile
import unittest
from importlib.machinery import SourceFileLoader
from pathlib import Path

path = str(Path(__file__).resolve().parent.parent / "node/bin/adsb-flightlog.py")
fl = importlib.util.module_from_spec(importlib.util.spec_from_loader("fl", SourceFileLoader("fl", path)))
fl.__spec__.loader.exec_module(fl)
NOON = dt.datetime(2030, 1, 2, 12, 0, 0)


def plane(**more):
    return {"hex": "abc123", "seen": 0.1, "messages": 5, "alt_baro": 1000, "gs": 200.5, "rssi": -20.0, "flight": "TEST1  ", **more}


class FlightLog(unittest.TestCase):
    def setUp(self):
        self.dir = Path(tempfile.mkdtemp())

    def rows(self, name):
        with open(self.dir / name, newline="") as f:
            return list(csv.DictReader(f))

    def test_a_row_every_ten_seconds(self):
        log = fl.Log(self.dir)
        for s in range(0, 22, 2):
            log.add([plane()], NOON + dt.timedelta(seconds=s))
        self.assertEqual([r["time"][-2:] for r in self.rows("track_2030-01-02.csv")], ["00", "10", "20"])

    def test_summary_and_silent_aircraft(self):
        log = fl.Log(self.dir)
        log.add([plane(), plane(hex="old", seen=60), {"seen": 1}], NOON)
        log.add([plane(alt_baro="ground", gs=3, rssi=-10, lat=0.0, lon=0.0)], NOON + dt.timedelta(seconds=10))
        log.add([plane(alt_baro=3000, lat=1.5, lon=2.5, flight=None)], NOON + dt.timedelta(seconds=20))
        log.write_summary()
        (r,) = self.rows("aircraft_2030-01-02.csv")
        self.assertEqual([r[k] for k in ("callsign", "max_alt_ft", "min_alt_ft", "max_gs_kt", "best_rssi", "first_lat", "last_lat")],
                         ["TEST1", "3000", "1000", "200.5", "-10", "0.0", "1.5"])
        self.assertEqual(self.rows("track_2030-01-02.csv")[1]["alt_ft"], "ground")

    def test_a_restart_continues_the_day(self):
        log = fl.Log(self.dir)
        log.add([plane(alt_baro=9000)], NOON)
        log.write_summary()
        log = fl.Log(self.dir)
        log.add([plane(alt_baro=100)], NOON + dt.timedelta(hours=1))
        log.write_summary()
        (r,) = self.rows("aircraft_2030-01-02.csv")
        self.assertEqual((float(r["max_alt_ft"]), float(r["min_alt_ft"]), r["first_seen"]), (9000, 100, "2030-01-02T12:00:00"))

    def test_midnight_and_old_files(self):
        for name in ("track_2029-12-01.csv", "aircraft_2029-12-01.csv", "track_2030-01-01.csv", "notes_2029-12-01.csv"):
            (self.dir / name).write_text("x\n")
        log = fl.Log(self.dir, keep_days=7)
        log.add([plane()], NOON)
        log.add([plane()], NOON + dt.timedelta(days=1))
        self.assertEqual(sorted(p.name for p in self.dir.iterdir()), [
            "aircraft_2030-01-02.csv", "aircraft_2030-01-03.csv", "notes_2029-12-01.csv", "track_2030-01-01.csv", "track_2030-01-02.csv",
            "track_2030-01-03.csv"])

    def test_settings(self):
        conf = self.dir / "node.conf"
        conf.write_text("# a comment=x\nFEEDER_TZ=UTC\nWEB_PORT=8090   # the map\nWEB_BIND=\n")
        self.assertEqual(fl.settings(conf), {"FEEDER_TZ": "UTC", "WEB_PORT": "8090"})


if __name__ == "__main__":
    unittest.main()
