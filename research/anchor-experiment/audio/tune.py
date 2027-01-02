#!/usr/bin/env python3
"""Pick the partial-listening rules on the TUNE episodes only.   python tune.py WORKDIR [WORKERS]
Each setting changes one thing from the start point. A wrong or false placement costs 20 right ones, fixed beforehand."""
import sys
from run import *
GRID = {'window': [10, 15, 20, 30], 'min_runs': [2, 3, 4, 6, 8], 'lead': [1.5, 2, 3], 'near_hits': [.3, .4, .5, .6, .7], 'near_words': [6, 8, 12, 16], 'slack': [3, 4, 6], 'max_windows': [6, 12, 18]}
if __name__ == '__main__':
    out = {}
    for k, vs in GRID.items():
        for v in vs:
            rows = run(sys.argv[1], 'sparse', 'tune', int(sys.argv[2]) if len(sys.argv) > 2 else 4, ways='alone,row', **{k: v})
            for rule in sorted({r['rule'] for r in rows}):
                x = [r for r in rows if r['rule'] == rule]; there = [r for r in x if r['there']]
                c = collections.Counter(r['result'] for r in x); n = len(there)
                bad = c['wrong'] + c['false']; right = c['right'] + c['near']
                out[f'{k}={v} {rule}'] = s = dict(n=len(x), there=n, right=round(100 * right / n, 2), repeat=c['repeat'], bad=bad, worth=round((right - 20 * bad) / n, 4), heard=round(sum(r['seconds'] for r in there) / n, 1), heard_when_gone=round(sum(r['seconds'] for r in x if not r['there']) / max(1, len(x) - n), 1))
                print(k, v, rule, s, flush=True)
    (Path(sys.argv[1]) / 'rows' / 'tune.json').write_text(json.dumps(out, indent=1))
