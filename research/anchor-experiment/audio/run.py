#!/usr/bin/env python3
"""Run one experiment and write its raw rows.   python run.py WORKDIR EXPERIMENT SPLIT [WORKERS] [key=value ...]

  words    a quote of n words looked for in the whole transcript of the listener's copy (app rule and exact words)
  search   the app's outward search from a guess, a window at a time
  sparse   Cole's partial listening: `place` (hears the spot), `infer` (doesn't), one Margin alone and all in a row
  spot     the app's SpotCheckAligner on the published words without times
  landmark the app's landmark fingerprints (#6017) from the sender's audio
  time     trusting the sender's time
audio=real transcribes the simulated MP3 itself with base.en; audio=quick cuts the copy's words from the tiny.en pass.
"""
import multiprocessing as mp, os
from build import plan, pool
from core import *
import asr, sparse

TOOL = os.environ.get('ANCHORTOOL', '/home/user/anchor-work/swiftbuild/release/anchortool')
NEAR, RIGHT = 5.0, 2.0

def swift(reqs):
    reqs = [dict(q, id=k) for k, q in enumerate(reqs)]
    if not reqs: return []
    o = subprocess.run([TOOL], input='\n'.join(map(json.dumps, reqs)) + '\n', capture_output=True, text=True, check=True).stdout
    return [json.loads(l) for l in o.splitlines()]

class Copy:
    """One listener's copy of an episode: its words, its audio, and where each moment of the show truly is."""
    def __init__(s, work, ep, kind, eps):
        s.work, s.ep, s.kind = work, ep, kind
        s.absent = kind == 'wrong'
        if kind == 'wrong':   # another episode of the same show: nothing of this one may be placed in it
            same = [e for e in eps if e['show'] == ep.meta['show'] and e['id'] != ep.id and e['split'] == ep.meta['split']]
            other = rng('wrong', ep.id).choice(same); o = Episode(work, other)
            s.tl, s.shift = plan(work, o)['light']; src, s.path = o, f"{work}/{o.id}.light.mp3"
        elif kind == 'host':  # the other host's real file, untouched
            src = ep; sh = plan(work, ep)['light'][1]
            s.path = asr.copy_path(work, ep.id, 'b'); n = json.load(open(f'{work}/{ep.id}.b.tiny.en.json'))['seconds']
            s.tl, s.shift = Timeline([('show', 0.0, n)]), sh
        else:
            src = ep; s.tl, s.shift = plan(work, ep)[kind]; s.path = f'{work}/{ep.id}.{kind}.mp3'
        b = 'b' if 'b' in src.meta['copies'] else 'a'
        ads = {k: [tuple(x) for x in json.load(open(p.with_suffix('.json')))] for k, p in pool(work, src.meta['split']).items()}
        s.words = s.tl.words([tuple(x) for x in json.load(open(f'{work}/{src.id}.{b}.tiny.en.json'))['words']], ads)
        d = float(subprocess.run(['ffprobe', '-v', 'error', '-show_entries', 'format=duration', '-of', 'csv=p=0', s.path], capture_output=True, text=True).stdout)
        assert abs(d - s.tl.seconds) < .3, (s.path, d, s.tl.seconds)   # the file on disk is the copy the truth describes
        s.seconds = s.tl.seconds; s._pcm = None; s.asr_seconds = 0.0
    def targets(s, n):
        """The episode's Margins, and for a cut copy up to four more inside the cuts: moments this copy doesn't have."""
        T = s.ep.targets(n)
        if s.kind == 'heavy':
            gone = [i for i in range(s.ep.lo, s.ep.hi) if s.ep.good(i) and not s.truth(i) and i not in set(T)]
            T = sorted(T + rng('cut', s.ep.id).sample(gone, min(4, len(gone))))
        return T
    def truth(s, i):
        return [] if s.absent else s.tl.places(s.ep.time[i] + s.shift)
    def quick(s, start, n):
        lo = bisect.bisect_left(s.words, (start, '')); hi = bisect.bisect_left(s.words, (start + n, ''))
        return s.words[lo:hi]
    def real(s, start, n):
        p = Path(s.work) / 'windows' / f'{Path(s.path).stem}-{start:.1f}-{n:.0f}.json'
        if p.exists(): return [tuple(x) for x in json.loads(p.read_text())]
        if s._pcm is None: s._pcm = asr.pcm(s.path)
        t = time.time(); w = [(round(start + x, 2), y) for x, y in asr.words(s._pcm[int(start * SR):int((start + n) * SR)], 'base.en')]
        s.asr_seconds += time.time() - t; p.parent.mkdir(exist_ok=True); p.write_text(json.dumps(w)); return w

def grade(at, truth):
    """right within 2 s, near within 5 s, repeat (the moment's other playing), wrong, or false (placed though it isn't there)."""
    if at is None: return 'none'
    if not truth: return 'false'
    e = abs(at - truth[-1])
    if e <= RIGHT: return 'right'
    if e <= NEAR: return 'near'
    return 'repeat' if any(abs(at - t) <= NEAR for t in truth) else 'wrong'

def published(ep, sender, line=12):
    """The transcript with the times a publisher gives: one per line of a dozen words, spread evenly along it."""
    ids = range(ep.lo, ep.hi + 1); known = [(i, sender.places(ep.time[i])) for i in ids if ep.time[i] is not None]
    known = [(i, p[-1]) for i, p in known if p][::1]
    marks = [known[0]]
    for i, t in known[1:]:
        if i - marks[-1][0] >= line and t > marks[-1][1]: marks.append((i, t))
    xs, ts = zip(*marks); t = np.interp(list(ids), xs, ts)
    return sparse.Transcript([(ep.tokens[i], float(x)) for i, x in zip(ids, t)])

def untimed(ep):
    """The transcript as most publishers give it, words only: each word placed by its letters, at an even pace."""
    n = ep.hi - ep.lo + 1; at = np.cumsum([0] + [len(x) + 1 for x in ep.tokens[ep.lo:ep.hi + 1]])
    return at

def heard_windows(words, starts_lens):
    out = []
    for a, n in starts_lens:
        w = [(t, x) for t, x in words if a <= t < a + n]
        out.append({'startMs': int(a * 1000), 'endMs': int((a + n) * 1000), 'ms': [int(t * 1000) for t, _ in w], 'words': [x for _, x in w]})
    return out

def slip(q, r):
    """An AI's small misquote: one word changed, dropped or added."""
    w = q.split(); k = r.randrange(1, len(w)); what = r.choice('cda')
    if what == 'c': w[k] = r.choice(['something', 'people', 'quite', 'their'])
    elif what == 'd': del w[k]
    else: w.insert(k, r.choice(['really', 'the', 'very', 'then']))
    return ' '.join(w)

def words_exp(ep, c, o):
    T = c.targets(int(o.get('n', 30))); rows = []; h = toks_timed(c.words); ht = [x for x, _ in h]
    whole = [{'startMs': 0, 'endMs': int(c.seconds * 1000), 'ms': [int(t * 1000) for t, _ in c.words], 'words': [x for _, x in c.words]}]
    first = collections.defaultdict(list)
    for k, x in enumerate(ht): first[x].append(k)
    reqs, meta = [], []
    for i in T:
        tr = c.truth(i)
        for n in map(int, o.get('lengths', '3,4,5,6,7,8,10,12,16,20,30').split(',')):
            q = ep.quote(i, n); qt = ep.tokens[i:i + n]
            kept = [c.truth(k) for k in range(i, i + n) if ep.time[k] is not None]
            if tr and sum(bool(k) for k in kept) < len(kept): continue   # the quote runs into a cut: neither there nor gone
            hits = [k for k in first[qt[0]] if ht[k:k + n] == qt]
            rows.append(dict(rule='exact', n=n, t=i, there=bool(tr), result='ambiguous' if len(hits) > 1 else grade(h[hits[0]][1] if hits else None, tr), err=abs(h[hits[0]][1] - tr[-1]) if len(hits) == 1 and tr else None))
            if n >= 6 and o.get('app', '1') == '1':
                reqs.append(dict(op='quote', quote=q, windows=whole)); meta.append(('app', n, i, tr))
                if n in (8, 12, 20): reqs.append(dict(op='quote', quote=slip(q, rng(ep.id, i, n)), windows=whole)); meta.append(('app, one word slipped', n, i, tr))
    for (rule, n, i, tr), a in zip(meta, swift(reqs)):
        at = a.get('ms', 0) / 1000 if a['outcome'] == 'found' else None
        rows.append(dict(rule=rule, n=n, t=i, there=bool(tr), result=a['outcome'] if a['outcome'] in ('ambiguous', 'tooShort') else grade(at, tr), err=abs(at - tr[-1]) if at is not None and tr else None))
    return rows

def search_exp(ep, c, o, sender):
    rows = []; real = o.get('audio') == 'real'; T = c.targets(int(o.get('n', 8)))
    T = [i for i in T if sender.places(ep.time[i])]
    off = [60, -180, 420, -60, 180, -420] if o.get('guess') == 'ai' else [0]   # the repo benchmark's AI guesses, minutes off
    plans = swift([dict(op='plan', estimateMs=int(max(0, sender.places(ep.time[i])[-1] + off[k % len(off)]) * 1000), durationMs=int(c.seconds * 1000)) for k, i in enumerate(T)])
    for i, p in zip(T, plans):
        tr = c.truth(i); W = [(a / 1000, n / 1000) for a, n in p['windows']]
        for n in map(int, o.get('lengths', '8,12,20').split(',')):
            q = ep.quote(i, n)
            if not real: a = swift([dict(op='quote', quote=q, windows=heard_windows(c.words, W))])[0]
            else:       # hear a window only when the earlier ones gave no answer
                got = []
                for a0, n0 in W:
                    got += heard_windows(c.real(a0, n0), [(a0, n0)])
                    a = swift([dict(op='quote', quote=q, windows=got)])[0]
                    if a['outcome'] != 'notHeard': break
            at = a.get('ms', 0) / 1000 if a['outcome'] == 'found' else None
            rows.append(dict(rule='app search', n=n, t=i, there=bool(tr), result='ambiguous' if a['outcome'] == 'ambiguous' else grade(at, tr), err=abs(at - tr[-1]) if at is not None and tr else None, seconds=sum(x for _, x in W[:a['used']])))
    return rows

def sparse_exp(ep, c, o, sender):
    R = sparse.Rules(**{k: type(getattr(sparse.Rules, k))(v) for k, v in o.items() if hasattr(sparse.Rules, k)})
    X = published(ep, sender)
    if o.get('times') == 'none':
        at = untimed(ep); X = sparse.Transcript([(w, float(x) * c.seconds / at[-1]) for w, x in zip(ep.tokens[ep.lo:ep.hi + 1], at)], timed=False)
    if o.get('text') == 'whole':   # every word of the page or book, spoken or not; times=none only
        assert o.get('times') == 'none'; first, ep.lo, ep.hi = (ep.lo, ep.hi), 0, len(ep.tokens) - 1; at = untimed(ep)
        X = sparse.Transcript([(w, float(x) * c.seconds / at[-1]) for w, x in zip(ep.tokens, at)], timed=False)
    if o.get('text') == 'whole': ep.lo, ep.hi = first
    rows = []; T = [i for i in c.targets(int(o.get('n', 12))) if sender.places(ep.time[i])]
    base = 0 if o.get('text') == 'whole' else ep.lo
    raw = c.real if o.get('audio') == 'real' else c.quick
    hear = lambda a, n: [(s, w) for w, s in toks_timed(raw(a, n))]
    def row(rule, i, f, **k):
        tr = c.truth(i); rows.append(dict(rule=rule, t=i, how=f.outcome, result=grade(f.time, tr), err=abs(f.time - tr[-1]) if f.time is not None and tr else None, seconds=f.seconds, windows=f.windows, there=bool(tr), **k))
    if 'alone' in o.get('ways', 'alone,row,infer'):
        for i in T: row('hear the spot, one Margin', i, sparse.Listener(X, hear, c.seconds, R).place(i - base))
    if 'row' in o.get('ways', 'alone,row,infer'):
        L = sparse.Listener(X, hear, c.seconds, R)
        for k, i in enumerate(T): row('hear the spot, all Margins', i, L.place(i - base), order=k)
    if 'infer' in o.get('ways', 'alone,row,infer'):
        L = sparse.Listener(X, hear, c.seconds, R)
        for k, i in enumerate(T): row('infer between, all Margins', i, L.infer(i - base), order=k)
    return rows

def spot_exp(ep, c, o):
    """The app's loop: windows every four minutes, then more where the pace is off, then sentence times."""
    raw = c.real if o.get('audio') == 'real' else c.quick
    a, b = ep.chars[ep.lo], ep.chars[min(ep.hi + 1, len(ep.chars) - 1)]; text = ep.text[a:b]; D = int(c.seconds * 1000)
    starts = swift([dict(op='firstpass', durationMs=D)])[0]['starts']; W = []
    for _ in range(4):
        W += [w for s in starts for w in heard_windows(raw(s / 1000, 30.0), [(s / 1000, 30.0)])]
        r = swift([dict(op='spot', text=text, windows=W, durationMs=D)])[0]; starts = r['next']
        if not starts: break
    rows = []
    for i in c.targets(int(o.get('n', 12))):
        at = None; ch = ep.chars[i] - a
        for c0, c1, t0, t1 in r['segments']:
            if c0 <= ch < c1: at = (t0 + (t1 - t0) * (ch - c0) / (c1 - c0)) / 1000
        tr = c.truth(i); rows.append(dict(rule='app spot check', t=i, result=grade(at, tr), err=abs(at - tr[-1]) if at is not None and tr else None, seconds=30.0 * len(W) , windows=len(W), there=bool(tr)))
    return rows

def landmark_exp(ep, c, o, sender):
    T = [i for i in c.targets(int(o.get('n', 12))) if sender.places(ep.time[i])]; S = [sender.places(ep.time[i])[-1] for i in T]
    ask = lambda ts: swift([dict(op='land', sender=f'{c.work}/{ep.id}.sender.mp3', listener=c.path, times=[int(x * 1000) for x in ts])])[0]
    t = time.time(); alone = o.get('one') == '1'; R = [ask([x]) for x in S] if alone else [ask(S)]; t = time.time() - t   # one=1: each Margin gets the whole 24 MB budget
    rows = []
    for m, i in enumerate(T):
        r, k = (R[m], 0) if alone else (R[0], m)
        ms = r['placed'].get(str(k), -1); at = ms / 1000 if ms >= 0 else None; tr = c.truth(i)
        rows.append(dict(rule='app landmarks', t=i, result=grade(at, tr), err=abs(at - tr[-1]) if at is not None and tr else None, there=bool(tr), why=r['why'].get(str(k), '') or r['stop'], mb=r['bytes'] / 1e6, took=t))
    return rows

def time_exp(ep, c, o, sender):
    rows = []
    for i in c.targets(int(o.get('n', 12))):
        p = sender.places(ep.time[i])
        if p: tr = c.truth(i); rows.append(dict(rule='sender time', t=i, result=grade(p[-1], tr), err=abs(p[-1] - tr[-1]) if tr else None, there=bool(tr)))
    return rows

def one(args):
    work, meta, eps, exp, kind, o = args; ep = Episode(work, meta); t = time.time()
    if kind == 'host' and 'b' not in meta['copies']: return []
    if kind == 'wrong' and not any(e['show'] == meta['show'] and e['id'] != meta['id'] and e['split'] == meta['split'] for e in eps): return []
    c = Copy(work, ep, kind, eps)
    # the other host's file is compared with the first host's as published; simulated copies, with a sender's copy that has adverts of its own
    sender = Timeline([('show', 0.0, ep.seconds)]) if kind == 'host' else plan(work, ep)['sender'][0]
    if kind == 'host' and exp == 'landmark': return []
    f = {'words': words_exp, 'spot': spot_exp}.get(exp)
    rows = f(ep, c, o) if f else {'search': search_exp, 'sparse': sparse_exp, 'landmark': landmark_exp, 'time': time_exp}[exp](ep, c, o, sender)
    for r in rows: r.update(ep=ep.id, show=meta['show'], copy=kind)
    if rows: rows[0].update(asr_seconds=c.asr_seconds, wall=time.time() - t)
    return rows

def run(work, exp, split, workers=4, **o):
    ready = lambda e: all(Path(f"{work}/{e['id']}.{x}").exists() for x in ('heavy.mp3', ('b' if 'b' in e['copies'] else 'a') + '.tiny.en.json'))
    eps = [e for e in json.load(open(f'{work}/manifest.json')) if ready(e)]; kinds = o.get('copies', 'host,light,heavy,wrong').split(',')
    jobs = [(work, e, eps, exp, k, o) for e in eps if e['split'] == split for k in kinds]
    with mp.get_context('spawn').Pool(workers) as p: return [r for rows in p.imap_unordered(one, jobs) for r in rows]

def table(rows, by=('rule', 'copy')):
    for r in rows: r['copy'] += '' if r.get('there', True) else ' (not there)' if r['copy'] != 'wrong' else ''
    g = collections.defaultdict(list)
    for r in rows: g[tuple(r.get(k) for k in by)].append(r)
    for k in sorted(g, key=str):
        v = g[k]; c = collections.Counter(r['result'] for r in v); n = len(v); e = sorted(r['err'] for r in v if r.get('err') is not None and r['result'] in ('right', 'near', 'wrong', 'repeat'))
        s = [r['seconds'] for r in v if 'seconds' in r]
        print(*k, f'n={n}', ' '.join(f'{x}={100 * c[x] / n:.1f}' for x in ('right', 'near', 'repeat', 'ambiguous', 'none', 'tooShort', 'wrong', 'false') if c[x]),
              f'err p50={e[len(e) // 2]:.2f} p95={e[int(len(e) * .95)]:.2f}' if e else '', f'heard mean={sum(s) / n:.0f}s p95={sorted(s)[int(n * .95)]:.0f}s' if s else '')

if __name__ == '__main__':
    work, exp, split = sys.argv[1:4]; rest = sys.argv[4:]; k = int(rest.pop(0)) if rest and rest[0].isdigit() else 4
    o = dict(x.split('=') for x in rest); rows = run(work, exp, split, k, **o)
    out = Path(work) / 'rows'; out.mkdir(exist_ok=True); name = '-'.join([exp, split, *(f'{a}_{b}' for a, b in sorted(o.items()))]).replace(',', '.')
    (out / f'{name}.json').write_text(json.dumps(rows)); print(name); table(rows, ('rule', 'n', 'copy') if exp in ('words', 'search') else ('rule', 'copy'))
