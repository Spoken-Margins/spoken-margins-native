"""Cole's second idea: hear small parts of the listener's copy, compare with the publisher's transcript, work out the shift.

A transcript here is [(token, seconds in the sender's or publisher's copy)]. A `hear(start, seconds)` function returns
[(seconds in the listener's copy, token)]. Nothing in this file knows the truth.
"""
import bisect, collections, statistics
from dataclasses import dataclass, field

@dataclass
class Rules:                    # window and near_hits picked on TUNE (tune.py); nothing tried there placed anything wrongly
    window: float = 15.0        # seconds heard at a time
    min_runs: int = 4           # three-word runs that must agree on one shift
    lead: float = 2.0           # how far that shift must beat the next one
    near_words: int = 12        # transcript words either side of the target that are checked
    near_hits: float = 0.4      # share of them that must be heard, in both directions
    max_windows: int = 12       # the most to hear for one Margin
    same_shift: float = 1.0     # two places with shifts this close have nothing inserted between them
    slack: int = 4              # words a run may slip (misheard, missed, added) and still be on the same line

class Transcript:
    def __init__(s, words, timed=True):
        """`timed` False: the transcript has words and no times, and `words` carries each word's place as if read at an even pace."""
        s.tok = [w for w, _ in words]; s.t = [t for _, t in words]; s.timed = timed
        s.runs = collections.defaultdict(list)
        for i in range(len(words) - 2): s.runs[tuple(s.tok[i:i + 3])].append(i)

    def shifts(s, heard, rules):
        """Groups of heard words that run along one stretch of the transcript, strongest first: [(shift, {transcript index: heard seconds})]."""
        votes = collections.defaultdict(list)
        for k in range(len(heard) - 2):
            places = s.runs.get((heard[k][1], heard[k + 1][1], heard[k + 2][1]), ())
            if len(places) > 6: continue
            for i in places: votes[round((k - i) / rules.slack)].append((i, k))
        groups = []
        used = set()
        for b in sorted(votes, key=lambda b: -sum(len(votes.get(b + d, ())) for d in (-1, 0, 1))):
            if any(abs(b - u) <= 2 for u in used): continue
            used.add(b); hits = {}
            for d in (-1, 0, 1):
                for i, k in votes.get(b + d, ()):
                    for j in range(3): hits[i + j] = heard[k + j][0]
            runs = sum(len(votes.get(b + d, ())) for d in (-1, 0, 1))
            groups.append((statistics.median(t - s.t[i] for i, t in hits.items()), hits, runs))
        groups.sort(key=lambda g: -g[2])
        return groups

@dataclass
class Found:
    outcome: str                # 'heard' (the words round the Margin were heard there), 'inferred', 'not found'
    time: float | None = None
    windows: int = 0
    seconds: float = 0.0

class Listener:
    """One listener's copy of one episode. Remembers every shift it has learned, so later Margins cost less."""
    def __init__(s, transcript, hear, duration, rules=None):
        s.x, s.raw, s.duration, s.r = transcript, hear, duration, rules or Rules()
        s.known = []            # (transcript seconds, listener seconds) pairs, sorted
        s.windows = 0; s.seconds = 0.0; s.cache = {}

    def hear(s, start):
        r = s.r; start = round(max(0.0, min(start, s.duration - r.window)), 1)
        if start in s.cache: return start, s.cache[start]
        w = s.raw(start, r.window); s.windows += 1; s.seconds += r.window
        groups = s.x.shifts(w, r)
        # a group counts when enough runs agree and no rival explains the same heard words nearly as well
        solid = []
        for g in groups:
            if g[2] < r.min_runs: continue
            span = set(g[1].values())
            rival = max((o[2] for o in groups if o is not g and len(span & set(o[1].values())) > .5 * len(o[1])), default=0)
            if g[2] >= r.lead * rival: solid.append(g)
        for shift, hits, _ in solid:
            ids = sorted(hits); s.known += [(s.x.t[ids[0]], hits[ids[0]]), (s.x.t[ids[-1]], hits[ids[-1]])]
        s.known.sort(); s.cache[start] = solid
        return start, solid

    def check(s, i, groups):
        """The listener's time of transcript word i, when the words on both sides of it were heard in step."""
        r = s.r; best = None
        for shift, hits, runs in groups:
            before = [k for k in range(max(0, i - r.near_words), i)]; after = range(i, min(len(s.x.tok), i + r.near_words))
            a = sum(k in hits for k in after) / max(1, len(after)); b = sum(k in hits for k in before) / max(1, len(before))
            if a < r.near_hits or b < r.near_hits / 2: continue
            near = min(hits, key=lambda k: (abs(k - i), k < i)); t = hits[near] + (s.x.t[i] - s.x.t[near] if s.x.timed else .35 * (i - near))
            if best is None or runs > best[0]: best = (runs, t, hits)
        return best

    def in_order(s):
        """The learned places that run forward in both copies. A teaser plays a later moment first, so it falls out."""
        best = []               # longest chain ending at each place
        for k, (a, b) in enumerate(s.known):
            n, j = max(((best[q][0], q) for q in range(k) if s.known[q][0] < a and s.known[q][1] < b), default=(0, -1), key=lambda z: z[0])
            best.append((n + 1, j))
        if not best: return []
        k = max(range(len(best)), key=lambda q: best[q][0]); out = []
        while k >= 0: out.append(s.known[k]); k = best[k][1]
        return out[::-1]

    def bracket(s, t):
        known = s.in_order()
        lo = [p for p in known if p[0] <= t]; hi = [p for p in known if p[0] > t]
        return (lo[-1] if lo else None), (hi[0] if hi else None)

    def place(s, i, first_shift=0.0):
        """Guess from the nearest known shift, hear that spot, correct the guess with what was heard, repeat."""
        r, t = s.r, s.x.t[i]; w0, s0 = s.windows, s.seconds; tried = []
        done = lambda o, at=None: Found(o, at, s.windows - w0, s.seconds - s0)
        def fresh(at):
            at = max(0.0, min(at, s.duration - r.window)); return all(abs(at - q) > r.window * .4 for q in tried)
        while s.windows - w0 < r.max_windows:
            lo, hi = s.bracket(t); guesses = []
            if lo and hi:
                near, far = (lo, hi) if t - lo[0] <= hi[0] - t else (hi, lo)
                guesses = [near[1] + t - near[0], far[1] + t - far[0]]
                if not s.x.timed: guesses = [lo[1] + (hi[1] - lo[1]) * (t - lo[0]) / max(1e-6, hi[0] - lo[0])] + guesses
                a, b = sorted((lo[1], hi[1])); guesses += [(a + b) / 2, a + (b - a) / 4, a + 3 * (b - a) / 4] if b - a > r.window else []
            elif lo or hi:
                k = lo or hi; guesses = [k[1] + t - k[0]]
                guesses += [guesses[0] + d * r.window * (1 if lo else -1) for d in (1, 2, 3, 5, 7, 9, 12)]
            else:
                guesses = [t + first_shift + d * r.window for d in (0, 1, 2, -1, 3, 4, 6, -3, 8, 11)]
            # when what was learned leads nowhere (a teaser learned first), look as if nothing were known
            guesses += [t + first_shift + d * r.window for d in (0, 1, 2, 4, 6, 8, 11, -1, -3)]
            at = next((g - r.window * .4 for g in guesses if 0 <= g <= s.duration and fresh(g - r.window * .4)), None)
            if at is None: return done('not found')
            start, groups = s.hear(at); tried.append(start)
            hit = s.check(i, groups)
            if hit: return done('heard', hit[1])
        return done('not found')

    def survey(s, spots=(.05, .5, .95)):
        """Start, middle and end, nudged on when a spot holds an advert or music."""
        for f in spots:
            for k in range(3):
                _, g = s.hear(f * (s.duration - s.r.window) + k * s.r.window * 1.5 * (-1 if f > .7 else 1))
                if g: break

    def infer(s, i):
        """Cole's idea as he said it: start, middle, end, then more where needed, and no listening at the spot itself."""
        r, t = s.r, s.x.t[i]; w0, s0 = s.windows, s.seconds
        if not s.cache: s.survey()
        done = lambda o, at=None: Found(o, at, s.windows - w0, s.seconds - s0)
        for _ in range(r.max_windows):
            lo, hi = s.bracket(t)
            if not lo or not hi:
                # the ends: trust the one side only when it is the same passage
                k = lo or hi
                if not k: return done('not found')
                n = s.windows; s.hear((s.duration - s.r.window) if lo else 0.0)
                if s.windows == n: return done('not found')
                continue
            if abs((lo[1] - lo[0]) - (hi[1] - hi[0])) <= r.same_shift: return done('inferred', lo[1] + t - lo[0])
            n = s.windows; gap = hi[1] - lo[1]
            if gap < r.window * .7: return done('not found')
            for f in (.5, .25, .75, .35, .65):
                _, g = s.hear(lo[1] + gap * f - r.window / 2)
                if g and s.windows > n: break
            if s.windows == n: return done('not found')
        return done('not found')
