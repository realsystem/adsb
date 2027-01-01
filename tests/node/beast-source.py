#!/usr/bin/env python3
"""A made-up receiver: sends a few recorded ADS-B messages as Beast frames, for ever, to whoever connects."""
import socketserver
import time

MESSAGES = [  # public decoding examples (The 1090 Megahertz Riddle)
    "8D4840D6202CC371C32CE0576098",
    "8D40621D58C382D690C8AC2863A7",
    "8D40621D58C386435CC412692AD6",
    "8D485020994409940838175B284F",
]


def frame(message: str) -> bytes:
    ticks = int(time.monotonic() * 12_000_000) & 0xFFFFFFFFFFFF
    body = ticks.to_bytes(6, "big") + b"\x80" + bytes.fromhex(message)
    return b"\x1a3" + body.replace(b"\x1a", b"\x1a\x1a")


class Source(socketserver.BaseRequestHandler):
    def handle(self):
        try:
            while True:
                for message in MESSAGES:
                    self.request.sendall(frame(message))
                    time.sleep(0.25)
        except OSError:
            pass


socketserver.ThreadingTCPServer.allow_reuse_address = True
socketserver.ThreadingTCPServer(("0.0.0.0", 30005), Source).serve_forever()
