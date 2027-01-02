#!/usr/bin/env python3
"""Turns the checked list into Margins at exact seconds of the narration: each quote is found in the app's text, and its Margin sits at
the start of the sentence that holds it. Stops the run if a quote is missing or said twice.

    python3 place_stops.py <reply.txt> <work dir> <audio dir> <out.json>
"""
import bisect, json, os, re, sys
from pathlib import Path
reply, work, audio, out = sys.argv[1:5]
os.environ['MARGINS_RESEARCH_DIR'] = work
sys.path.insert(0, str(Path(__file__).parent))
import margins_research as tools
block = json.loads(re.search(r'```json\s*(\{.*?\})\s*```', Path(reply).read_text(), re.S).group(1))
pieces = []
for entry in block['entries']:
    name = tools._name(entry['url'])
    times = Path(audio) / f'{name}.times.json'
    if not times.exists():
        print('not narrated yet:', entry['title'][:60]); continue
    spoken, text = json.loads(times.read_text()), (Path(work) / f'{name}.app.txt').read_text()
    starts, stops = [s[0] for s in spoken['sentences']], []
    for stop in entry['stops']:
        found = list(re.finditer(r'[\W_]+'.join(map(re.escape, re.findall(r'[^\W_]+', stop['quote']))), text, re.I))
        if len(found) != 1: sys.exit(f"{len(found)} places for: {stop['quote']}")
        if found[0].start() > starts[-1] + 2000: continue
        seconds = spoken['sentences'][bisect.bisect_right(starts, found[0].start()) - 1][1]
        stops.append({**stop, 'seconds': seconds})
    opened = tools._opened()[entry['url']]
    pieces.append({'url': entry['url'], 'title': entry['title'], 'why': entry.get('why'), 'license': opened['license'], 'audio': f'{name}.m4a', 'seconds': spoken['seconds'], 'stops': stops})
Path(out).write_text(json.dumps({'title': block['title'], 'by': block.get('by'), 'pieces': pieces}, indent=1, ensure_ascii=False))
print(len(pieces), 'pieces', sum(len(p['stops']) for p in pieces), 'stops')
