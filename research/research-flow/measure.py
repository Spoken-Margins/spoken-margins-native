#!/usr/bin/env python3
"""Scores an AI's reply as the app would take it: which links the app can read, which quotes it finds, what licence.

    python3 measure.py <reply.txt> <work dir>      prints one JSON report

A PDF is read with pdftotext (the phone uses PDFKit, so treat those as near, not exact). A podcast stop can't be checked
without the episode's transcript, so it is counted apart and never as found.
"""
import json, os, re, subprocess, sys, tempfile, urllib.request
from pathlib import Path

reply, work = Path(sys.argv[1]), Path(sys.argv[2])
os.environ['MARGINS_RESEARCH_DIR'] = str(work)
sys.path.insert(0, str(Path(__file__).parent))
import margins_research as tools

text = reply.read_text()
block = next(json.loads(b) for b in re.findall(r'```(?:json)?\s*(\{.*?\})\s*```', text, re.S) if 'link-list' in b)
work.mkdir(parents=True, exist_ok=True)
rows = []
for entry in block['entries']:
    url, stops = entry['url'], entry.get('stops', [])
    row = {'url': url, 'title': entry.get('title'), 'stops': len(stops), 'heard': sum(bool(s.get('heard')) for s in stops), 'end': sum(bool(s.get('end')) for s in stops)}
    if 'podcasts.apple.com' in url or any('at' in s or 'chapter' in s for s in stops):
        rows.append({**row, 'kind': 'podcast, not checkable here'}); continue
    got = tools.open_source(url)
    kind = 'page'
    if 'refused' in got:
        try:
            data = tools._get(url)
        except Exception as error:
            rows.append({**row, 'kind': 'refused', 'reason': got['refused'], 'again': str(error)[:80]}); continue
        if data[:5] != b'%PDF-':
            rows.append({**row, 'kind': 'refused', 'reason': got['refused']}); continue
        kind, name = 'pdf', tools._name(url)
        (work / f'{name}.pdf').write_bytes(data)
        plain = subprocess.run(['pdftotext', str(work / f'{name}.pdf'), '-'], capture_output=True, text=True).stdout
        (work / f'{name}.app.txt').write_text(plain)
        got = {'minutes': round(len(plain) / 14 / 60, 1), 'license': 'pdf, not looked up'}
    flat = (work / f'{tools._name(url)}.app.txt').read_text()
    checked = subprocess.run([sys.executable, str(Path(__file__).parents[2] / 'Contracts/tools/quote_check.py'), str(work / f'{tools._name(url)}.app.txt'), *[s['quote'] for s in stops]],
                             capture_output=True, text=True).stdout.strip().splitlines()
    rows.append({**row, 'kind': kind, 'minutes': got['minutes'], 'license': got['license'][:70], 'verdicts': checked})
print(json.dumps(rows, indent=1, ensure_ascii=False))
