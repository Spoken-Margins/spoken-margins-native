"""Truth, simulated copies and matching for the podcast half. Pure except `build`, which writes audio with ffmpeg."""
import bisect, collections, difflib, hashlib, json, random, re, subprocess, sys, time, unicodedata
from pathlib import Path
import numpy as np
from asr import SR, copy_path, pcm

def rng(*k): return random.Random(hashlib.sha256('|'.join(map(str, k)).encode()).hexdigest())

def tok(text):
    """[(token, character offset)]: letters and digits, case, accents and inner apostrophes folded."""
    out = []
    for m in re.finditer(r"[^\W_]+(?:['’‘ʼ][^\W_]+)*", text):
        t = unicodedata.normalize('NFKD', re.sub("['’‘ʼ]", '', m[0])).encode('ascii', 'ignore').decode().lower()
        if t: out.append((t, m.start()))
    return out

def toks_timed(words):
    return [(t, s) for s, w in words for t, _ in tok(w)]

def lis(pairs):
    tails, idx, prev = [], [], [-1] * len(pairs)
    for i, (_, b) in enumerate(pairs):
        k = bisect.bisect_left(tails, b)
        if k == len(tails): tails.append(b); idx.append(i)
        else: tails[k] = b; idx[k] = i
        prev[i] = idx[k - 1] if k else -1
    out, i = [], idx[-1] if idx else -1
    while i >= 0: out.append(pairs[i]); i = prev[i]
    return out[::-1]

def align(a, b, n=4):
    """Index pairs of equal tokens in order: n-grams unique in both as anchors, then the stretches between."""
    def uniq(x):
        c = collections.defaultdict(list)
        for i in range(len(x) - n + 1): c[tuple(x[i:i + n])].append(i)
        return {k: v[0] for k, v in c.items() if len(v) == 1}
    ua, ub = uniq(a), uniq(b)
    pairs = lis(sorted((i, ub[k]) for k, i in ua.items() if k in ub))
    out = {}
    for i, j in pairs:
        for d in range(n): out.setdefault(i + d, j + d)
    done = sorted(out.items()); keep = []
    for i, j in done:
        if not keep or j > keep[-1][1]: keep.append((i, j))
    res = list(keep)
    for (i0, j0), (i1, j1) in zip(keep, keep[1:]):
        if 1 < i1 - i0 < 400 and 1 < j1 - j0 < 400:
            for m in difflib.SequenceMatcher(None, a[i0 + 1:i1], b[j0 + 1:j1], autojunk=False).get_matching_blocks():
                res += [(i0 + 1 + m.a + d, j0 + 1 + m.b + d) for d in range(m.size)]
    return sorted(res)

class Episode:
    """The published words with their times in copy a. `time[i]` is None where the audio pass never heard word i."""
    def __init__(s, work, meta):
        s.meta, s.id, s.work = meta, meta['id'], Path(work)
        s.text = (s.work / f'{s.id}.txt').read_text(errors='replace')
        t = tok(s.text); s.tokens = [x for x, _ in t]; s.chars = [c for _, c in t]
        j = json.load(open(s.work / f'{s.id}.a.base.en.json')); s.seconds = j['seconds']
        heard = toks_timed(j['words'])
        s.pairs = align(s.tokens, [x for x, _ in heard])
        s.time = [None] * len(s.tokens)
        for i, k in s.pairs: s.time[i] = heard[k][1]
        # LibriVox reads one chapter of a book, and a web page has words the episode never says: stray matches far before
        # or after the spoken text are dropped, so the transcript is what this recording reads
        runs = [[s.pairs[0]]]
        for p, q in zip(s.pairs, s.pairs[1:]):
            if q[0] - p[0] > 200 and q[0] - p[0] > 3 * (q[1] - p[1]): runs.append([])
            runs[-1].append(q)
        while len(runs) > 1 and len(runs[0]) < .05 * len(s.pairs): runs.pop(0)
        while len(runs) > 1 and len(runs[-1]) < .05 * len(s.pairs): runs.pop()
        s.lo, s.hi = runs[0][0][0], runs[-1][-1][0]; s.pairs = [p for p in s.pairs if s.lo <= p[0] <= s.hi]
        s.coverage = len(s.pairs) / (s.hi - s.lo + 1)

    def good(s, i, n=30):
        """Word i can carry a Margin: it was heard, and so was most of what surrounds it."""
        if s.time[i] is None or i - 8 < s.lo or i + n > s.hi: return False
        near = [s.time[k] is not None for k in range(i - 8, i + n)]
        return sum(near) >= 0.8 * len(near)

    def targets(s, count):
        ok = [i for i in range(s.lo, s.hi) if s.good(i)]
        r = rng('targets', s.id); return sorted(r.sample(ok, min(count, len(ok))))

    def quote(s, i, n):
        """The n published words from word i, as written."""
        end = s.chars[i + n] if i + n < len(s.chars) else len(s.text)
        return ' '.join(s.text[s.chars[i]:end].split())

# --- copies -----------------------------------------------------------------------------------------------------------
class Timeline:
    """A copy as pieces: (start in this copy, 'show' or an advert's name, start in the source, seconds)."""
    def __init__(s, pieces):
        s.pieces, at = [], 0.0
        for name, src, dur in pieces: s.pieces.append((at, name, src, dur)); at += dur
        s.seconds = at
    def places(s, t):
        """Every time in this copy where second t of the show plays."""
        return [at + t - src for at, name, src, dur in s.pieces if name == 'show' and src <= t < src + dur]
    def words(s, show, ads):
        """The heard words of this copy, from the heard words of its parts."""
        out = []
        for at, name, src, dur in s.pieces:
            w = show if name == 'show' else ads[name]
            lo, hi = bisect.bisect_left(w, (src, '')), bisect.bisect_left(w, (src + dur, ''))
            out += [(round(at + x - src, 2), y) for x, y in w[lo:hi]]
        return out

def breaks(ep, r, k, lo, hi, apart=150):
    """k pauses of half a second or more between words, where a host would put an advert."""
    ts = [t for t in ep.time if t is not None]
    gaps = [(a + b) / 2 for a, b in zip(ts, ts[1:]) if b - a >= 0.9 and lo < a < hi]
    r.shuffle(gaps); out = []
    for g in gaps:
        if all(abs(g - o) > apart for o in out): out.append(g)
        if len(out) == k: break
    return sorted(out)

def cut_in(pieces, where, what):
    """Insert pieces `what` at second `where` of the show."""
    out = []
    for p in pieces:
        n, s, d = p
        if n == 'show' and s < where < s + d: out += [(n, s, where - s), *what, (n, where, s + d - where)]
        else: out.append(p)
    return out

def remove(pieces, a, b):
    out = []
    for n, s, d in pieces:
        if n != 'show' or s + d <= a or s >= b: out.append((n, s, d)); continue
        if s < a: out.append((n, s, a - s))
        if s + d > b: out.append((n, b, s + d - b))
    return out

def make(ep, kind, ads, seconds, shift):
    """Pieces of one copy, in the times of the audio it is cut from (`shift`: that audio's time minus copy a's)."""
    r = rng('copy', ep.id, kind); n = seconds; names = sorted(ads)
    other = [a for a in names if a.startswith('ad-')]
    own = [a for a in names if a.startswith(f"promo-{ep.meta['show']}-") and ep.id not in a]   # the same show's other openings
    ad = lambda: (lambda x: (x, 0.0, ads[x]))(r.choice(own) if own and r.random() < 0.3 else r.choice(other))
    P = [('show', 0.0, n)]
    at = lambda k, lo, hi: [b + shift for b in breaks(ep, r, k, lo * ep.seconds, hi * ep.seconds)]
    if kind == 'sender':      # the publisher's or friend's copy has adverts too, and the transcript is timed on it
        for b in at(1, .3, .8): P = cut_in(P, b, [ad()])
        if r.random() < .6: P = [ad()] + P
    elif kind == 'light':
        for b in at(1 if n < 1500 else 2, .1, .9): P = cut_in(P, b, [ad(), ad()])
        P = [ad()] + P + [ad()]
    elif kind == 'heavy':     # adverts that repeat, a trimmed start, a passage cut, and a teaser that plays a later moment twice
        same = ad(); c = r.uniform(.3, .7) * n
        t0 = r.uniform(.55, .9) * n
        P = remove(P, 0, r.uniform(20, 60)); P = remove(P, c, c + r.uniform(45, 150))
        for b in at(3 if n < 1500 else 4, .06, .95):
            P = cut_in(P, b, r.choice([[same, ad()], [ad(), same, ad()], [same]]))
        P = [('show', t0, 20.0), same] + P + [ad()]
    return Timeline(P)

def write(tl, show, ads, path, rate=44100, kbps=64, gain=0.0):
    """Encode a copy as constant-bitrate MP3."""
    if Path(path).exists(): return
    x = np.concatenate([(show if n == 'show' else ads[n])[int(round(s * rate)):int(round((s + d) * rate))] for _, n, s, d in tl.pieces])
    subprocess.run(['ffmpeg', '-v', 'error', '-y', '-f', 'f32le', '-ar', str(rate), '-ac', '1', '-i', '-', '-af', f'volume={gain}dB', '-c:a', 'libmp3lame',
                    '-b:a', f'{kbps}k', '-abr', '0', '-write_xing', '0', str(path)], input=x.tobytes(), check=True)

def offset(a, b, at, span=8, reach=20):
    """Seconds copy b runs behind copy a around second `at`, by correlating 10 ms loudness steps then samples."""
    q = a[int(at * SR):int((at + span) * SR)]; lo = max(0, int((at - reach) * SR)); w = b[lo:int((at + span + reach) * SR)]
    if len(q) < span * SR or len(w) <= len(q): return None, 0
    n = 1 << (len(w) + len(q)).bit_length()
    c = np.fft.irfft(np.fft.rfft(w, n) * np.conj(np.fft.rfft(q, n)), n)[:len(w) - len(q)]
    k = int(np.argmax(c)); e = np.sqrt((q ** 2).sum() * (w[k:k + len(q)] ** 2).sum()) + 1e-9
    return (lo + k) / SR - at, float(c[k] / e)
