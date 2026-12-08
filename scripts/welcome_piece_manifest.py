#!/usr/bin/env python3
"""Chapter metadata and the bundled manifest for the welcome piece (#4712); scripts/render-welcome-piece.sh runs it.

  welcome_piece_manifest.py chapters <timings.json> <chapters.txt> [offsetMs]
  welcome_piece_manifest.py offset <render.wav> <decoded.wav>
  welcome_piece_manifest.py manifest <timings.json> <welcome-piece.m4a> <decoded.wav> <welcome-piece.json> [offsetMs]

ffmpeg's chapter mux keeps less of the encoder's priming than afconvert wrote, so the m4a plays a little later than
the render (88 ms in December 2026). `offset` measures that from where speech starts in each, as Apple's decoder
plays the m4a, by lining up the two waveforms' loudness, and the times written to the m4a's chapters and the manifest
include it.
"""
import array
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


def envelope(path, seconds=30):
    """Mean loudness of each millisecond of the first `seconds`, as ffmpeg decodes `path` (a WAV)."""
    raw = subprocess.run(
        ["ffmpeg", "-v", "error", "-i", path, "-t", str(seconds), "-ac", "1", "-ar", "8000", "-f", "s16le", "-"],
        capture_output=True, check=True,
    ).stdout
    samples = array.array("h", raw)
    return [sum(abs(v) for v in samples[i:i + 8]) / 8 for i in range(0, len(samples) - 7, 8)]


def offset(render_path, decoded_path, window_ms=500):
    """How much later the decoded m4a plays than the render, in ms: the lag that best lines up their loudness."""
    render, decoded = envelope(render_path), envelope(decoded_path)
    span = min(len(render), len(decoded)) - window_ms

    def score(lag):
        return sum(render[i] * decoded[i + lag] for i in range(window_ms, span - window_ms))

    shift = max(range(-window_ms, window_ms + 1), key=score)
    if abs(shift) >= window_ms:
        sys.exit(f"the m4a lines up with the render only at {shift} ms; expected encoder priming of under {window_ms} ms")
    print(shift)


def duration_ms(decoded_path):
    info = subprocess.run(["afinfo", decoded_path], capture_output=True, text=True, check=True).stdout
    return round(float(re.search(r"estimated duration: ([0-9.]+)", info).group(1)) * 1000)


def chapters(timings_path, out_path, offset_ms="0"):
    timings = json.load(open(timings_path))
    marks = shifted(timings, offset_ms)["chapters"]
    duration = timings["durationMs"] + int(offset_ms)
    lines = [";FFMETADATA1", f"title={TITLE}", "artist=Spoken Margins"]
    for index, mark in enumerate(marks):
        end = marks[index + 1]["startMs"] if index + 1 < len(marks) else duration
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
