#!/usr/bin/env python3
"""A local audio stream that can be stalled, for checks of playback that goes silent (#7196).

A simulator shares the Mac's network, which can't be cut for it alone. This serves a 60-minute tone from this Mac,
no faster than a little over real time so the player holds only seconds of it, and sends nothing while the stall
file exists.

    python3 scripts/stall_stream_server.py
    xcrun simctl launch <udid> com.spokenmargins.native -SMStallStreamURL http://127.0.0.1:8765/episode.wav
                                                             # Debug builds only: adds "Stall test episode"
    touch /tmp/sm-stall                                      # stall: connections stay open, no bytes
    rm /tmp/sm-stall                                         # the stream carries on
    Ctrl-C                                                   # the server goes away: a hard failure
"""
import argparse
import math
import os
import re
import struct
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

RATE = 16_000  # 16-bit mono samples a second
BYTES_PER_SECOND = RATE * 2
SECONDS = 60 * 60
DATA = BYTES_PER_SECOND * SECONDS
HEADER = (b"RIFF" + struct.pack("<I", 36 + DATA) + b"WAVEfmt " + struct.pack("<IHHIIHH", 16, 1, 1, RATE, BYTES_PER_SECOND, 2, 16)
          + b"data" + struct.pack("<I", DATA))
TOTAL = len(HEADER) + DATA
# One second of a tone that beeps, so a listener can hear that it moves.
SECOND = b"".join(struct.pack("<h", int(6000 * math.sin(2 * math.pi * 440 * n / RATE)) if n < RATE // 2 else 0) for n in range(RATE))
CHUNK = 4096


def wave_bytes(start, length):
    """`length` bytes of the file from `start`."""
    out = HEADER[start:start + length]
    at = start + len(out) - len(HEADER)
    while len(out) < length and start + len(out) < TOTAL:
        offset = at % len(SECOND)
        piece = SECOND[offset:offset + length - len(out)]
        out += piece
        at += len(piece)
    return out


def byte_range(header):
    """The first and last byte asked for, and whether a range was asked at all."""
    match = re.fullmatch(r"bytes=(\d+)-(\d*)", header or "")
    if not match:
        return 0, TOTAL - 1, False
    last = int(match.group(2)) if match.group(2) else TOTAL - 1
    return int(match.group(1)), min(last, TOTAL - 1), True


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    stall_file = "/tmp/sm-stall"
    speed = 1.25

    def do_HEAD(self):
        self.answer(body=False)

    def do_GET(self):
        self.answer(body=True)

    def answer(self, body):
        first, last, partial = byte_range(self.headers.get("Range"))
        if first > last:
            self.send_error(416)
            return
        self.send_response(206 if partial else 200)
        self.send_header("Content-Type", "audio/wav")
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("Content-Length", str(last - first + 1))
        if partial:
            self.send_header("Content-Range", f"bytes {first}-{last}/{TOTAL}")
        self.end_headers()
        if not body:
            return
        sent = 0
        while first + sent <= last:
            if os.path.exists(self.stall_file):
                time.sleep(0.2)
                continue
            piece = wave_bytes(first + sent, min(CHUNK, last - first - sent + 1))
            try:
                self.wfile.write(piece)
            except (BrokenPipeError, ConnectionResetError):
                return
            sent += len(piece)
            # Three seconds go at once, so a start is quick; the rest trickles.
            if sent > 3 * BYTES_PER_SECOND:
                time.sleep(len(piece) / (BYTES_PER_SECOND * self.speed))


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--port", type=int, default=8765)
    parser.add_argument("--stall-file", default=Handler.stall_file)
    args = parser.parse_args()
    Handler.stall_file = args.stall_file
    print(f"http://127.0.0.1:{args.port}/episode.wav  (stall: touch {args.stall_file})")
    ThreadingHTTPServer(("127.0.0.1", args.port), Handler).serve_forever()


if __name__ == "__main__":
    main()
