#!/usr/bin/env python3
"""Reads a source aloud with an open voice and keeps the second at which every sentence starts, so a Margin anchored to words lands
on those words. Stands in for the app's own voice: the web player has none for articles.

    python3 narrate.py <work dir> <url> <voice.onnx> <out dir> [<from character> <to character>]

Text: exactly what the app holds, up to the references, or the part of a book between two characters. Needs piper-tts and ffmpeg. Writes <name>.m4a and <name>.times.json.
"""
import json, re, subprocess, sys
from pathlib import Path
import os
work, url, voice, out = sys.argv[1:5]
part = [int(n) for n in sys.argv[5:7]]
os.environ['MARGINS_RESEARCH_DIR'] = work
sys.path.insert(0, str(Path(__file__).parent))
import margins_research as tools
import onnxruntime
plain = onnxruntime.SessionOptions
class OneThread(plain):  # several papers run at once
    def __init__(self): super().__init__(); self.intra_op_num_threads = 1
onnxruntime.SessionOptions = OneThread
from piper_tts import PiperVoice

name = tools._name(url)
text = (Path(work) / f'{name}.app.txt').read_text()
begin, finish = part or (0, tools._references_at(name))
speak = PiperVoice.load(voice)
rate = speak.config.sample_rate
encoder = subprocess.Popen(['ffmpeg', '-v', 'error', '-y', '-f', 's16le', '-ar', str(rate), '-ac', '1', '-i', '-', '-c:a', 'aac', '-b:a', '48k', '-movflags', '+faststart', f'{out}/{name}.m4a'], stdin=subprocess.PIPE)
times, samples = [], 0
for line in re.compile(r'[^\n]+').finditer(text, begin, finish):
    for s in re.finditer(r'.+?(?:[.!?]["”’)]*(?=\s+[A-Z“"(])|$)', line.group(0)):
        sentence = s.group(0).strip()
        if not re.search(r'\w', sentence): continue
        times.append([line.start() + s.start(), round(samples / rate, 3)])
        pcm = b''.join(c.audio_int16_bytes for c in speak.synthesize(sentence)) + bytes(int(rate * 0.22) * 2)
        encoder.stdin.write(pcm); samples += len(pcm) // 2
    pause = bytes(int(rate * 0.35) * 2); encoder.stdin.write(pause); samples += len(pause) // 2
encoder.stdin.close(); encoder.wait()
Path(f'{out}/{name}.times.json').write_text(json.dumps({'url': url, 'seconds': samples / rate, 'sentences': times}))
print(name, round(samples / rate / 60, 1), 'min')
