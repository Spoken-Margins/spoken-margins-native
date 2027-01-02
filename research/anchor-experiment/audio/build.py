#!/usr/bin/env python3
"""Make the adverts and every simulated copy.   python build.py WORKDIR [WORKERS]"""
import multiprocessing as mp, sys
from core import *
from asr import words
RATE = 44100
EXTRA = [3911, 4023, 4155, 4288, 4399, 4466]   # other episodes, cut up as adverts

def raw(path, *a):
    cmd = ['ffmpeg', '-v', 'error'] + (['-ss', str(a[0]), '-t', str(a[1])] if a else []) + ['-i', str(path), '-ac', '1', '-ar', str(RATE), '-f', 'f32le', '-']
    return np.frombuffer(subprocess.run(cmd, capture_output=True, check=True).stdout, np.float32)

def adverts(work, eps):
    import requests
    out = Path(work) / 'ads'; out.mkdir(exist_ok=True)
    for k, n in enumerate(EXTRA):
        f = out / f'src-{n}.mp3'
        if not f.exists():
            f.write_bytes(requests.get(f'https://hub.hackerpublicradio.org/ccdn.php?filename=/eps/hpr{n}/hpr{n}.mp3', timeout=120).content)
        for j, at in enumerate((140, 290, 400)):
            p = out / f"ad-{'tune' if k % 3 == 0 else 'test'}-{n}-{j}.npy"
            if not p.exists(): np.save(p, raw(f, at, rng('len', n, j).choice([15, 30, 30, 45, 60, 75])))
    for e in eps:   # the same show's own openings: near-copies of this episode's first words
        if e['show'] == 'librivox': continue
        p = out / f"promo-{e['show']}-{e['split']}-{e['id']}.npy"
        if not p.exists(): np.save(p, raw(copy_path(work, e['id'], 'a'), 0, 30))
    for p in out.glob('*.npy'):
        j = p.with_suffix('.json')
        if not j.exists():
            import scipy.signal as sg
            j.write_text(json.dumps(words(sg.resample_poly(np.load(p), 160, 441).astype(np.float32), 'tiny.en')))

def pool(work, split):
    d = Path(work) / 'ads'; ps = [p for p in d.glob('*.npy') if f'-{split}-' in p.name]
    return {p.stem: p for p in ps}

def shift_of(work, ep):
    """Seconds copy b runs behind copy a, checked at five places; the two hosts' files otherwise play the same."""
    p = Path(work) / f'{ep.id}.shift.json'
    if 'b' not in ep.meta['copies']: return 0.0
    if not p.exists():
        a, b = pcm(copy_path(work, ep.id, 'a')), pcm(copy_path(work, ep.id, 'b'))
        o = [offset(a, b, len(a) / SR * f) for f in (.05, .25, .5, .75, .93)]
        o = [x for x in o if x[0] is not None and x[1] > .7]
        assert len(o) >= 3 and max(x[0] for x in o) - min(x[0] for x in o) < .1, (ep.id, o)
        p.write_text(json.dumps(float(np.median([x[0] for x in o]))))
    return json.loads(p.read_text())

def plan(work, ep):
    """{kind: (Timeline, shift)} for an episode, the same every time."""
    ads = {k: len(np.load(p, mmap_mode='r')) / RATE for k, p in pool(work, ep.meta['split']).items()}
    sh = shift_of(work, ep); b = 'b' if 'b' in ep.meta['copies'] else 'a'
    nb = json.load(open(f'{work}/{ep.id}.{b}.tiny.en.json'))['seconds'] if Path(f'{work}/{ep.id}.{b}.tiny.en.json').exists() else len(pcm(copy_path(work, ep.id, b))) / SR
    return {'sender': (make(ep, 'sender', ads, ep.seconds, 0.0), 0.0), 'light': (make(ep, 'light', ads, nb - .05, sh), sh), 'heavy': (make(ep, 'heavy', ads, nb - .05, sh), sh)}

def one(args):
    work, meta = args; ep = Episode(work, meta)
    plans = plan(work, ep); ads = {k: np.load(p) for k, p in pool(work, meta['split']).items()}
    a = raw(copy_path(work, ep.id, 'a')); b = raw(copy_path(work, ep.id, 'b')) if 'b' in meta['copies'] else a
    write(plans['sender'][0], a, ads, f'{work}/{ep.id}.sender.mp3', kbps=128)
    write(plans['light'][0], b, ads, f'{work}/{ep.id}.light.mp3', kbps=64)
    write(plans['heavy'][0], b, ads, f'{work}/{ep.id}.heavy.mp3', kbps=48, gain=-8)
    return ep.id, round(ep.coverage, 3), [round(p[0].seconds) for p in plans.values()], round(plans['light'][1], 3)

if __name__ == '__main__':
    work = sys.argv[1]; eps = json.load(open(f'{work}/manifest.json')); adverts(work, eps)
    eps = [e for e in eps if Path(f"{work}/{e['id']}.a.base.en.json").exists()]
    with mp.Pool(int(sys.argv[2]) if len(sys.argv) > 2 else 2) as p:
        for r in p.imap_unordered(one, [(work, e) for e in eps]): print(*r, flush=True)
