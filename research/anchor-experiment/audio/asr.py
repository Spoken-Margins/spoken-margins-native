#!/usr/bin/env python3
"""Speech to words for windows of audio, cached on disk. faster-whisper on the CPU; container speed is not phone speed.

    python asr.py WORKDIR truth|heard [WORKERS]   whole-episode passes: base.en on copy a (truth times), tiny.en on copy b
"""
import glob, json, multiprocessing as mp, os, subprocess, sys, time
from pathlib import Path
import numpy as np

SR = 16000
_models = {}

def pcm(path, start=None, dur=None):
    cmd = ['ffmpeg', '-v', 'error']
    if start is not None: cmd += ['-ss', f'{start:.3f}']
    cmd += ['-i', str(path)]
    if dur is not None: cmd += ['-t', f'{dur:.3f}']
    return np.frombuffer(subprocess.run(cmd + ['-ac', '1', '-ar', str(SR), '-f', 'f32le', '-'], capture_output=True, check=True).stdout, np.float32)

def words(audio, model='base.en', threads=1):
    """[(seconds from the start of `audio`, word)], greedy, no memory of earlier windows, as an on-device window pass."""
    if len(audio) < SR // 2: return []
    if model not in _models:
        from faster_whisper import WhisperModel
        _models[model] = WhisperModel(model, device='cpu', compute_type='int8', cpu_threads=threads, local_files_only=True)
    segs, _ = _models[model].transcribe(audio, language='en', beam_size=1, temperature=0, word_timestamps=True, condition_on_previous_text=False)
    return [(round(float(w.start), 2), w.word.strip()) for s in segs if s.no_speech_prob < 0.8 for w in s.words]

def copy_path(work, eid, c): return next(p for p in glob.glob(f'{work}/{eid}.{c}.*') if p.rsplit('.', 1)[1] in ('mp3', 'ogg'))

def whole(args):
    work, eid, c, model, step, pad = args
    out = Path(work) / f'{eid}.{c}.{model}.json'
    if out.exists(): return eid, 0, 0
    t = time.time(); a = pcm(copy_path(work, eid, c)); n = len(a) / SR; res = []; s = 0.0
    while s < n:
        lo = max(0, s - pad); w = words(a[int(lo * SR):int((s + step + pad) * SR)], model)
        res += [(round(lo + x, 2), y) for x, y in w if s <= lo + x < s + step]
        s += step
    out.write_text(json.dumps({'seconds': n, 'words': res}))
    return eid, n, time.time() - t

if __name__ == '__main__':
    work, mode = sys.argv[1:3]; k = int(sys.argv[3]) if len(sys.argv) > 3 else 4
    eps = json.load(open(f'{work}/manifest.json'))
    # truth: windows overlap by a second each side so no word is cut; heard: back-to-back 30 s windows, as the app hears
    jobs = [(work, e['id'], 'a', 'base.en', 28, 1) if mode == 'truth' else (work, e['id'], 'b' if 'b' in e['copies'] else 'a', 'tiny.en', 30, 0)
            for e in eps]
    with mp.get_context('spawn').Pool(k) as p:
        for eid, n, t in p.imap_unordered(whole, jobs): print(eid, f'{n:.0f}s audio in {t:.0f}s', flush=True)
