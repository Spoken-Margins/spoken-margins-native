#!/usr/bin/env python3
"""Measure every quote once (`features`, slow), then score the rules (`score`, seconds).

    python3 run.py features --work DIR [--jobs 2] [--limit N]
    python3 run.py score    --work DIR            writes results.json next to this file
    python3 run.py show     --work DIR --rule app [--count 40]     prints wrong placements to the terminal, for reading

Rules and their thresholds are chosen on TUNE documents only; results.json reports TEST.
"""
import argparse, hashlib, json, re, sys, time
from multiprocessing import Pool
from pathlib import Path
import numpy as np
HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import core
from core import AMBIGUOUS, NEAR, NOT_FOUND, RIGHT, TOO_SHORT, UNCERTAIN, WRONG, Copy, Truth

LENGTHS = [3, 4, 5, 6, 7, 8, 9, 10, 12, 14, 16, 20]
CONDITIONS = ['clean', 'swap', 'drop', 'add', 'smart', 'hyphen', 'ocr']
# pair -> (copy the quote is taken from, the listener's copy, windows per length per document, also damaged)
PAIRS = {'wiki-3m': ('m3', 'now', 25, False), 'wiki-1y': ('y1', 'now', 25, True), 'wiki-3y': ('y3', 'now', 25, False),
         'paper-web-to-pdf': ('xml', 'pdf', 40, True), 'paper-pdf-to-web': ('pdf', 'xml', 40, False),
         'book-editions': ('a', 'b', 60, True)}
POLICIES = ['unique', 'unique-6', 'unique-8', 'margin2-6', 'margin3-6', 'margin4-6', 'margin3-8']
LONGEST = 56       # with the 8 words before it, a quote then fits the 64-word near match
BEFORE = 8
HINTS = {'exact': (None, 0.05), 'sd5': (0.05, 0.15), 'sd10': (0.10, 0.30)}   # noise, search window (share of the text)
KINDS = ['body', 'heading', 'list', 'caption', 'reference', 'verse', 'pdf']


def work_of(name):
    return name.removesuffix('-6th')        # two pairs that share a book stay on one side of the split


def split(name):
    return 'tune' if int(hashlib.sha256(('anchor-text-v1:' + work_of(name)).encode()).hexdigest(), 16) % 10 < 3 else 'test'


def seeded(*parts):
    return np.random.default_rng(int(hashlib.sha256(repr(parts).encode()).hexdigest()[:16], 16))


def runner_up(a, i, n):
    """Least edit distance from this quote to any other place in its own text."""
    return int(other_place(core.distances(a.ids[i:i + n], a.ids), i, n))


@core.njit(cache=True)
def other_place(dist, i, n):
    best = n
    for j in range(len(dist)):
        if dist[j] < best and abs(j - (i + n - 1)) >= n:
            best = dist[j]
    return best


def margins(a, i, longest, enough):
    """For lengths 3..longest: the runner-up's distance in the quote's own text. Stops when it reaches `enough`."""
    out = np.full(longest + 1, -1)
    for n in range(3, longest + 1):
        out[n] = runner_up(a, i, n)
        if out[n] >= enough:
            break
    return out


def app_tie_break(a, i, n, b, hits, side=500):
    """`uniqueContextWinner` with the 500 characters a packet carries on each side; None when there is no clear winner."""
    def words(text):
        return set(core.quote_words(text))

    def alike(x, y):
        return 1.0 if not x and not y else len(x & y) / len(x | y)
    s, e = int(a.start[i]), int(a.end[i + n - 1])
    before, after = words(a.text[max(0, s - side):s]), words(a.text[e:e + side])
    scores = []
    for h in hits[:300]:
        hs, he = int(b.start[h]), int(b.end[h + n - 1])
        scores.append((alike(words(b.text[max(0, hs - side):hs]), before) + alike(words(b.text[he:he + side]), after)) / 2)
    order = np.argsort(scores)[::-1]
    if scores[order[0]] > 0 and (len(scores) == 1 or scores[order[0]] - scores[order[1]] >= 0.25):
        return hits[order[0]]
    return None


def measure(a, b, truth, i, n, quote, where):
    """Everything any rule needs to know about one quote in one copy, already judged against the truth map."""
    row = {}
    judge = lambda span: truth.judge(i, n, span)
    words = core.quote_words(quote)
    row['chars'] = len(quote)
    plain = core.app_place(b, quote, gate=False)
    row['app_free'] = judge(plain)
    row['app'] = TOO_SHORT if len(quote) < core.quote_check.MIN_QUOTE_CHARACTERS else row['app_free']
    hits = b.word_hits(words) if words else []
    m = len(words)
    row['hits'] = len(hits)
    row['words'] = judge((hits[0], hits[0] + m)) if len(hits) == 1 else AMBIGUOUS if hits else NOT_FOUND
    row['packet'] = row['app']
    if row['app'] == AMBIGUOUS and m == n:
        winner = app_tie_break(a, i, n, b, hits)
        if winner is not None:
            row['packet'] = judge((winner, winner + m))
    row['ctx_judge'], row['ctx'], row['ctx_lead'] = NOT_FOUND, -1.0, 0.0
    if hits:
        scores = np.array([core.context_score(a, i, b, h) for h in hits[:300]])
        top = int(np.argmax(scores)); rest = np.delete(scores, top)
        row['ctx_judge'] = judge((hits[top], hits[top] + m)); row['ctx'] = scores[top]
        row['ctx_lead'] = scores[top] - rest.max() if len(rest) else 1.0
    ids = np.array([core.VOCAB[w] for w in words], dtype=np.int64)
    dist = core.distances(ids, b.ids)
    d, s, e, second = core.best_two(ids, b.ids, dist, 0, b.n)
    row['near_d'], row['near_2'], row['near_judge'] = d, second, judge((int(s), int(e)))
    row['near_bits'] = core.bits(b, ids.tolist(), s, e)
    row['near_ctx'] = core.context_score(a, i, b, int(s))
    # The quote and the 8 words before it, looked for as one run. Those 8 come from the source as they stand.
    before = a.ids[max(0, i - BEFORE):i]
    both = np.concatenate([before, ids])
    d, s2, e2, second = core.best_two(both, b.ids, core.distances(both, b.ids), 0, b.n)
    row['long_n'], row['long_d'], row['long_2'] = len(both), d, second
    row['long_judge'] = judge((max(int(s2), int(e2) - m), int(e2)))
    for name, (_, window) in HINTS.items():
        at = where[name]
        far = np.abs(np.array(hits) / b.n - at) if hits else np.array([])
        order = np.argsort(far)
        row[f'{name}_judge'] = judge((hits[order[0]], hits[order[0]] + m)) if hits else NOT_FOUND
        row[f'{name}_gap'] = far[order[0]] if hits else 9.0
        row[f'{name}_gap2'] = far[order[1]] if len(hits) > 1 else 9.0
        row[f'{name}_near_gap'] = abs(s / b.n - at)
        lo, hi = int(max(0, (at - window) * b.n)), int(min(b.n, (at + window) * b.n))
        wd, ws, we, w2 = core.best_two(ids, b.ids, dist, lo, hi)
        row[f'{name}_in_d'], row[f'{name}_in_2'] = (wd, w2) if wd >= 0 else (99, 99)
        row[f'{name}_in_judge'] = judge((int(ws), int(we))) if wd >= 0 else NOT_FOUND
    return row


def one_pair(job):
    name, pair, work = job
    began = time.time()
    manifest = json.loads((HERE / 'manifest.json').read_text())[name]['copies']
    source, target, per_length, damaged = PAIRS[pair]
    a, b = (Copy.load(Path(work) / 'corpus' / manifest[c]['file']) for c in (source, target))
    truth = Truth(a, b)
    there = np.concatenate([[0], np.cumsum(truth.sure >= 0)])
    rng = seeded(name, pair, 'places')
    queries = []
    for n in LENGTHS:
        for i in rng.integers(0, a.n - n, per_length).tolist():
            queries.append((n, i, 'random', runner_up(a, i, n), len(a.word_hits(a.words[i:i + n]))))
        gone = np.flatnonzero((there[n:] - there[:-n])[:a.n - n] / n < 0.5)
        if len(gone):
            for i in rng.choice(gone, min(per_length, len(gone)), replace=False).tolist():
                queries.append((n, i, 'absent', runner_up(a, i, n), len(a.word_hits(a.words[i:i + n]))))
    chosen = []
    for i in rng.integers(0, a.n - LONGEST, per_length * 3).tolist():
        other = margins(a, i, LONGEST, 4)
        known = int(np.argmax(other >= 4)) if np.any(other >= 4) else LONGEST + 1
        for policy in POLICIES:
            need = {'unique': 1, 'unique-6': 1, 'unique-8': 1}.get(policy) or int(policy[6])
            least = {'unique': 3}.get(policy) or int(policy.split('-')[1])
            n = next((k for k in range(least, LONGEST + 1) if k > known or other[k] >= need), 0)
            chosen.append((n, i, policy, need if n else -1, 1 if n else 0))
    copies = {c: (b, truth) for c in CONDITIONS}
    for how in ('hyphen', 'ocr') if damaged else ():
        worse, place = core.damaged_copy(b, how, seeded(name, pair, how))
        move = lambda m: np.where(m >= 0, place[np.maximum(m, 0)], -1)
        copies[how] = (worse, Truth(a, worse, (move(truth.sure), move(truth.weak))))
    rows = []
    for condition in CONDITIONS if damaged else ['clean']:
        other, known = copies[condition]
        noise = seeded(name, pair, condition, 'noise')
        for n, i, policy, second, count in queries + (chosen if condition in ('clean', 'swap', 'ocr') else []):
            base = {'condition': CONDITIONS.index(condition), 'n': n, 'i': i, 'policy': policy, 'source_second': second,
                    'source_hits': count, 'share': truth.share(i, n) if n else 1.0, 'kind': KINDS.index(a.kinds[i])}
            if not n:
                rows.append(base); continue
            quote = a.quote(i, n)
            if condition in ('swap', 'drop', 'add', 'smart'):
                quote = core.damaged_quote(quote, condition, noise, a)
            fraction = i / a.n
            where = {'exact': round(fraction, 2)}
            for hint, (spread, _) in HINTS.items():
                if spread:
                    where[hint] = float(np.clip(fraction + noise.normal(0, spread), 0, 1))
            rows.append({**base, **measure(a, other, known, i, n, quote, where)})
    keys = sorted({k for r in rows for k in r})
    table = {k: np.array([r.get(k, '' if k == 'policy' else np.nan) for r in rows]) for k in keys}
    stats = {'words': [a.n, b.n], 'still_there': float(np.mean(truth.sure >= 0)), 'weak': float(np.mean(truth.weak >= 0)),
             'seconds': round(time.time() - began, 1)}
    print(name, pair, stats, flush=True)
    np.savez_compressed(Path(work) / 'features' / f'{name}.{pair}.npz', **table)
    return [name, pair, stats]


def repeats(name, which, copy):
    """Every window of every length, not a sample: which words start a run that occurs again."""
    unique_at = np.full(copy.n, 0, dtype=np.int64)
    ids, width = copy.ids.copy(), int(copy.ids.max()) + 2
    by_length, kinds = {}, np.array([KINDS.index(k) for k in copy.kinds])
    group = np.unique(ids, return_inverse=True)[1]
    for n in range(1, LONGEST * 2 + 1):
        if n > 1:
            group = np.unique(group[:-1].astype(np.int64) * width + ids[n - 1:], return_inverse=True)[1]
        again = np.bincount(group)[group] > 1
        here = np.flatnonzero(~again)
        unique_at[here] = np.where(unique_at[here] == 0, n, unique_at[here])
        if n in LENGTHS:
            starts = np.flatnonzero(again)
            blocks = kinds[starts]
            number = np.array([sum(w.isdigit() for w in copy.words[s:s + n]) * 2 >= n for s in starts.tolist()], dtype=bool)
            by_length[n] = {'windows': len(group), 'repeated': len(starts), 'numbers': int(number.sum()),
                            **{k: int(np.sum(blocks[~number] == j)) for j, k in enumerate(KINDS)}}
    shortest = {str(q): next((n for n in range(1, LONGEST * 2 + 1) if np.mean((unique_at[:copy.n - n] > n) | (unique_at[:copy.n - n] == 0)) <= 1 - q), None)
                for q in (0.99, 0.999)}
    settled = unique_at[:copy.n - LONGEST]
    histogram = np.bincount(np.where(settled == 0, LONGEST * 2 + 1, settled), minlength=LONGEST * 2 + 2)
    share = {k: int(np.sum(kinds == j)) for j, k in enumerate(KINDS)}
    return {'name': name, 'copy': which, 'words': copy.n, 'by_length': by_length, 'shortest': shortest,
            'unique_at': histogram.tolist(), 'kind_words': share}


def one_repeat(job):
    name, which, path = job
    return repeats(name, which, Copy.load(path))


def features(args):
    manifest = json.loads((HERE / 'manifest.json').read_text())
    (args.work / 'features').mkdir(exist_ok=True)
    jobs = [(name, pair, str(args.work)) for name, entry in sorted(manifest.items()) for pair, (s, t, _, _) in PAIRS.items()
            if s in entry['copies'] and t in entry['copies'] and not (args.work / 'features' / f'{name}.{pair}.npz').exists()]
    jobs.sort(key=lambda j: hashlib.sha256(repr(j[:2]).encode()).hexdigest())
    first = {'wiki': ['now'], 'paper': ['xml', 'pdf'], 'book': ['a']}
    with Pool(args.jobs) as pool:
        if not (args.work / 'repeats.json').exists() and not args.limit:
            alone = [(n, c, args.work / 'corpus' / e['copies'][c]['file']) for n, e in sorted(manifest.items()) for c in first[e['type']] if c in e['copies']]
            (args.work / 'repeats.json').write_text(json.dumps(pool.map(one_repeat, alone, chunksize=1)))
        for name, pair, stats in pool.imap_unordered(one_pair, jobs[:args.limit]):
            with open(args.work / 'pairs.jsonl', 'a') as out:
                out.write(json.dumps([name, pair, stats]) + '\n')


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('step', choices=['features', 'score', 'show'])
    parser.add_argument('--work', type=Path, required=True)
    parser.add_argument('--jobs', type=int, default=2)
    parser.add_argument('--limit', type=int)
    parser.add_argument('--rule', default='app'); parser.add_argument('--count', type=int, default=40)
    parser.add_argument('--uncertain', action='store_true', help='show: the ones the truth map could not call')
    args = parser.parse_args()
    if args.step == 'features':
        features(args)
    else:
        import score
        getattr(score, args.step)(args)
