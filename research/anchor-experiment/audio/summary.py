#!/usr/bin/env python3
"""Rows to rates with 95% intervals that resample whole episodes.   python summary.py WORKDIR > results.json"""
import collections, json, sys
from pathlib import Path
import numpy as np

KINDS = ('right', 'near', 'repeat', 'ambiguous', 'none', 'wrong', 'false')
def q(v, p): return round(float(np.quantile(v, p)), 3) if v else None
def cell(rows, seed=1, B=2000):
    eps = sorted({r['ep'] for r in rows}); ix = {e: k for k, e in enumerate(eps)}
    M = np.zeros((len(eps), len(KINDS) + 1))
    for r in rows: M[ix[r['ep']], KINDS.index(r['result']) if r['result'] in KINDS else -1] += 1
    w = np.random.default_rng(seed).multinomial(len(eps), [1 / len(eps)] * len(eps), B) @ M; s = w.sum(1, keepdims=True); pct = 100 * w / s
    out = dict(n=len(rows), episodes=len(eps))
    for k, name in enumerate(KINDS):
        if M[:, k].sum(): out[name] = [round(100 * M[:, k].sum() / len(rows), 2), *(round(float(x), 2) for x in np.quantile(pct[:, k], (.025, .975)))]
    e = [r['err'] for r in rows if r.get('err') is not None]; h = [r['seconds'] for r in rows if r.get('seconds') is not None]
    if e: out['error_seconds_p50_p95'] = [q(e, .5), q(e, .95)]
    if h: out['heard_seconds_mean_p50_p95'] = [round(sum(h) / len(h), 1), q(h, .5), q(h, .95)]
    return out

res = {}
for f in sorted((Path(sys.argv[1]) / 'rows').glob('*-test*.json')):
    g = collections.defaultdict(list); rows = json.load(open(f))
    for r in rows:
        copy = r['copy'] if r['copy'] == 'wrong' or r.get('there', True) else r['copy'] + ', moment cut out'
        g[' | '.join(str(x) for x in (r['rule'], r.get('n'), copy) if x is not None)].append(r)
    res[f.stem] = {k: cell(v) for k, v in sorted(g.items())}
    t = sum(r.get('asr_seconds', 0) for r in rows)
    if t: res[f.stem]['speech_to_text_cpu_seconds'] = round(t)
print(json.dumps(res, indent=1))
