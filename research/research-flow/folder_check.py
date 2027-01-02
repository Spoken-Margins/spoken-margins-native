#!/usr/bin/env python3
"""Puts awkward things in a folder and checks what the prototype landing (appcheck open) does with them.

    python3 folder_check.py [<dir of .spokenmargins packets>]
"""
import json, shutil, subprocess, sys, tempfile
from pathlib import Path

APP = Path(__file__).parent / 'appcheck/.build/debug/appcheck'
root = Path(tempfile.mkdtemp(prefix='folder-check-')); folder, library = root / 'folder', root / 'library'; folder.mkdir()


def app(*a): return subprocess.run([str(APP), *map(str, a)], check=True, capture_output=True, text=True).stdout
def opened(): return json.loads(app('open', folder, library))
def course(title, links, **more): return json.dumps({'schemaVersion': 'spoken-margins.link-list.v1', 'title': title, 'by': 'Claude', **more, 'entries': [
    {'url': u, 'title': u[-9:], 'why': 'Because', 'stops': [{'quote': 'one two three four five six seven eight', 'note': 'New here'}]} for u in links]})
def check(what, ok, seen=''):
    print('ok  ' if ok else 'FAIL', what, '' if ok else seen); results.append(ok)


results, page = [], 'https://example.com/page-{:04}'.format
(folder / 'a.json').write_text(course('First', [page(1), page(2)]))
r = opened(); check('a list comes in by itself', len(r['arrived']) == 1 and '2 new items' in r['arrived'][0], r)
r = opened(); check('opening again adds nothing', not r['arrived'] and r['alreadyHere'] == ['a.json'], r)
shutil.copy(folder / 'a.json', folder / 'a (1).json')
r = opened(); check('the same list under another name adds nothing', not r['arrived'], r)
app('delete', library, page(1))
r = opened(); check('a deleted item does not come back', not r['arrived'] and '1 items' in app('library', library), r)
(folder / 'b.json').write_text(course('Second', [page(2), page(3)]))
r = opened(); check('a page already in the Library is not added twice', '1 new items, 1 already' in ''.join(r['arrived']), r)
whole = course('Third', [page(4)]); (folder / 'c.json').write_text(whole[:len(whole) // 2])
r = opened(); check('a half-written list is left alone', not r['arrived'], r)
(folder / 'c.json').write_text(whole)
r = opened(); check('and comes in once it is whole', len(r['arrived']) == 1, r)
follow = json.loads(course('Shows', [])); follow['entries'] = [{'url': 'https://example.com/feed.xml', 'follow': True}]
(folder / 'd.json').write_text(json.dumps(follow))
r = opened(); check('shows to follow wait for a tap', not r['arrived'] and len(r['waiting']) == 1, r)
(folder / 'd.json').unlink()
(folder / 'notes.json').write_text('{"hello": 1}'); (folder / 'essay.md').write_text('# Mine')
r = opened(); check("the listener's own files are not touched", not r['arrived'], r)
for n in range(4): (folder / f'flood-{n}.json').write_text(course(f'Flood {n}', [page(100 * (n + 1) + i) for i in range(25)]))
r = opened(); check('a flood stops at 60 new items', len(r['arrived']) == 2 and len(r['waiting']) == 2, r)
if sys.argv[1:]:
    packets = sorted(Path(sys.argv[1]).glob('*.spokenmargins'))
    for p in packets: shutil.copy(p, folder)
    broken = folder / '0-broken.spokenmargins'; broken.write_bytes(packets[0].read_bytes()[:700])
    r = opened(); check(f'{len(packets)} packets come in by themselves', sum('a packet' in a for a in r['arrived']) == len(packets), r)
    check("today's scan offers none of them", not any(f.endswith('.spokenmargins') for f in r['todaysScanOffers']), r)
    check('a half-written packet is left alone', broken.name in r['notReadYet'], r)
    r = opened(); check('opening again adds no packet twice', not any('a packet' in a for a in r['arrived']), r)
print(sum(results), 'of', len(results)); print(app('library', library))
shutil.rmtree(root); sys.exit(not all(results))
