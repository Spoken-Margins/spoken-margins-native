#!/usr/bin/env python3
"""The listening order as a page: the one thing no packet can hold. Each source says why it is here; each stop says what it adds
or what it repeats; each Play opens that source's share link in the web player. A mock of a screen that doesn't exist yet.

    python3 order_page.py <placed.json> <links.txt, one a line in order> <out.html>
"""
import html, json, sys
from pathlib import Path
course, links = json.loads(Path(sys.argv[1]).read_text()), Path(sys.argv[2]).read_text().split()
clock = lambda s: f'{int(s // 60)}:{int(s % 60):02d}'
e = html.escape
parts = []
for n, (piece, link) in enumerate(zip(course['pieces'], links), 1):
    rows = []
    for stop in piece['stops']:
        kind = 'Rest can be skipped' if stop.get('end') else 'You could skip this' if stop.get('heard') else 'Hear this'
        rows.append(f'<li class="{"skip" if stop.get("end") or stop.get("heard") else "hear"}"><span class="at">{clock(stop["seconds"])}</span><p><b>{kind}</b>{e(stop["note"])}</p></li>')
    parts.append(f'''<section><h2><span>{n}</span>{e(piece["title"])}</h2><p class="why">{e(piece["why"] or "")}</p>
<p class="go"><a href="{e(link)}">Play</a> <a class="src" href="{e(piece["url"])}">The source</a> <small>{round(piece["seconds"] / 60)} min, {e(piece["license"].split(" (")[0].upper())}</small></p>
<details{" open" if n == 1 else ""}><summary>{len(piece["stops"])} stops</summary><ol>{"".join(rows)}</ol></details></section>''')
Path(sys.argv[3]).write_text(f'''<!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>{e(course["title"])}</title><style>
body{{margin:0;background:#f7f5f0;color:#1d2433;font:17px/1.5 system-ui,sans-serif}}main{{max-width:640px;margin:auto;padding:28px 20px 80px}}h1{{font-size:28px;line-height:1.2;margin:0 0 8px}}
.lead{{color:#4b5568;margin:0 0 24px}}section{{border-top:1px solid #d5d1c7;padding:22px 0}}h2{{font-size:19px;line-height:1.3;margin:0;display:flex;gap:12px}}h2 span{{color:#2f5fa8}}
.why{{margin:8px 0 12px}}.go a{{display:inline-block;background:#234a87;color:#fff;text-decoration:none;border-radius:999px;padding:9px 22px;font-weight:600}}.go a.src{{background:none;color:#234a87;padding:9px 10px;text-decoration:underline}}small{{color:#5b6475}}
summary{{cursor:pointer;padding:10px 0;font-weight:600}}ol{{list-style:none;margin:0;padding:0}}li{{display:flex;gap:14px;padding:9px 0}}li p{{margin:0}}li b{{display:block;font-size:14px}}.at{{flex:0 0 52px;font-variant-numeric:tabular-nums;color:#5b6475}}
.skip p{{border-left:3px dashed #8a8f9c;padding-left:12px;color:#4b5568}}.hear p{{border-left:3px solid #234a87;padding-left:12px}}</style>
<main><h1>{e(course["title"])}</h1><p class="lead">{len(course["pieces"])} sources, in order. Chosen by {e(course["by"])}, an AI. Every Margin sits on the source's own words. Nothing skips by itself.</p>{"".join(parts)}</main></html>''')
