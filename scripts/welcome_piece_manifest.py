#!/usr/bin/env python3
"""Chapter metadata and the bundled manifest for the welcome piece (#4712); scripts/render-welcome-piece.sh runs it.

  welcome_piece_manifest.py chapters <timings.json> <chapters.txt> [offsetMs]
  welcome_piece_manifest.py offset <render.wav> <decoded.wav>
  welcome_piece_manifest.py manifest <timings.json> <welcome-piece.m4a> <decoded.wav> <welcome-piece.json> [offsetMs]

ffmpeg's chapter mux keeps less of the encoder's priming than afconvert wrote, so the m4a plays a little later than
the render (88 ms in December 2026). `offset` measures that from the first speech in each, as Apple's decoder plays
the m4a, and the times written to the m4a's chapters and the manifest include it.
"""
import hashlib
import json
import re
import subprocess
import sys

TITLE = "Welcome to Spoken Margins"


def shifted(timings, offset_ms):
    offset = int(offset_ms)
    return {
        # The first chapter starts with the file, not with its first word.
        "chapters": [dict(mark, startMs=mark["startMs"] + offset if mark["startMs"] else 0) for mark in timings["chapters"]],
        "paragraphs": [
            dict(p, startMs=p["startMs"] + offset, endMs=p["endMs"] + offset) for p in timings["paragraphs"]
        ],
    }


def first_speech_ms(path):
    log = subprocess.run(
        ["ffmpeg", "-hide_banner", "-i", path, "-af", "silencedetect=n=-40dB:d=0.8", "-f", "null", "-"],
        capture_output=True, text=True, check=True,
    ).stderr
    return round(float(re.search(r"silence_end: ([0-9.]+)", log).group(1)) * 1000)


def offset(render_path, decoded_path):
    print(first_speech_ms(decoded_path) - first_speech_ms(render_path))


def duration_ms(decoded_path):
    info = subprocess.run(["afinfo", decoded_path], capture_output=True, text=True, check=True).stdout
    return round(float(re.search(r"estimated duration: ([0-9.]+)", info).group(1)) * 1000)


def chapters(timings_path, out_path, offset_ms="0"):
    timings = json.load(open(timings_path))
    marks = shifted(timings, offset_ms)["chapters"]
    lines = [";FFMETADATA1", f"title={TITLE}", "artist=Spoken Margins"]
    for index, mark in enumerate(marks):
        end = marks[index + 1]["startMs"] if index + 1 < len(marks) else timings["durationMs"]
        lines += ["[CHAPTER]", "TIMEBASE=1/1000", f"START={mark['startMs']}", f"END={end}", f"title={mark['title']}"]
    open(out_path, "w").write("\n".join(lines) + "\n")


def manifest(timings_path, audio_path, decoded_path, out_path, offset_ms="0"):
    timings = json.load(open(timings_path))
    times = shifted(timings, offset_ms)
    audio = open(audio_path, "rb").read()
    document = {
        "schemaVersion": 1,
        "title": TITLE,
        "audioFile": "welcome-piece.m4a",
        "textFile": "welcome-piece.md",
        "audioSHA256": hashlib.sha256(audio).hexdigest(),
        "audioByteCount": len(audio),
        "durationMs": duration_ms(decoded_path),
        "voice": {"catalogId": "phonon-31m-en", "runtime": "xn-ptts 0.4.2", "name": timings["voice"]},
        "chapters": times["chapters"],
        "paragraphs": times["paragraphs"],
    }
    open(out_path, "w").write(json.dumps(document, indent=2, ensure_ascii=False) + "\n")


if __name__ == "__main__":
    command, *args = sys.argv[1:]
    {"chapters": chapters, "offset": offset, "manifest": manifest}[command](*args)
