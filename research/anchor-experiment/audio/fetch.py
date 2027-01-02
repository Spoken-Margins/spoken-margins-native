#!/usr/bin/env python3
"""Fetch openly licensed episodes, their transcripts and, for NASA, both hosts' copies. Nothing fetched goes in git.

    python fetch.py WORKDIR
"""
import concurrent.futures as cf, hashlib, html, json, re, sys
from pathlib import Path
import feedparser, requests

UA = {'User-Agent': 'Mozilla/5.0 (compatible; podcast-research)'}
W = Path(sys.argv[1]); W.mkdir(parents=True, exist_ok=True)
NASA = {'hwhap': ('https://www.nasa.gov/feeds/podcasts/houston-we-have-a-podcast', 10),
        'curious': ('https://www.nasa.gov/feeds/podcasts/curious-universe', 7),
        'smallsteps': ('https://www.nasa.gov/feeds/podcasts/small-steps-giant-leaps', 6)}
HPR = range(3900, 4801)
LIBRIVOX = [  # title words, section index: solo readers, text at Project Gutenberg
    ('Adventures of Sherlock Holmes', 2), ('Walden', 3), ('Art of War', 5), ('Frankenstein', 6),
    ('Origin of Species', 4), ('Souls of Black Folk', 3)]

h = lambda s: int(hashlib.sha256(s.encode()).hexdigest(), 16)
UNSEEN = {'smallsteps', 'librivox'}   # whole sources never tuned on
def split(show, eid): return 'test' if show in UNSEEN or h('split' + eid) % 10 >= 4 else 'tune'

def get(url, path, tries=3):
    if path.exists() and path.stat().st_size > 1000: return path
    for _ in range(tries):
        try:
            with requests.get(url, headers=UA, timeout=60, stream=True) as r:
                r.raise_for_status()
                with open(path, 'wb') as f:
                    for c in r.iter_content(1 << 20): f.write(c)
            return path
        except Exception as e: err = e
    print('FAILED', url, err); return None

def strip(t): return re.sub(r'[ \t]+', ' ', html.unescape(re.sub(r'<[^>]+>', ' ', t)))

def nasa_one(show, e):
    page = requests.get(e.link, headers=UA, timeout=40).text
    page = re.sub(r'<(script|style)\b.*?</\1>', '', page, flags=re.S)
    mp3 = re.findall(r'https://www\.nasa\.gov/wp-content/uploads/[^"\' ]+?\.mp3', page)
    i = page.rfind('>Transcript<'); i = i if i > 0 else max(0, page.find('Transcript'))  # some shows have no heading: page words the audio never says just don't align
    if not mp3: return None
    body = page[i:]
    paras = [strip(p).strip() for p in re.findall(r'<p\b[^>]*>(.*?)</p>', body, flags=re.S)]
    text = '\n'.join(p for p in paras if p)
    if len(text.split()) < 1500: return None
    eid = f"{show}-{h(e.link) % 10**6:06d}"
    a = get(mp3[0], W / f'{eid}.a.mp3'); b = get(e.enclosures[0].href, W / f'{eid}.b.mp3')
    if not a or not b: return None
    (W / f'{eid}.txt').write_text(text)
    return dict(id=eid, show=show, split=split(show, eid), title=e.title, page=e.link, licence='NASA, US Government work',
                copies={'a': mp3[0], 'b': e.enclosures[0].href}, text='human transcript')

def hpr_one(n):
    eid = f'hpr-{n}'; base = f'https://hub.hackerpublicradio.org/ccdn.php?filename=/eps/hpr{n}/hpr{n}'
    a = get(base + '.mp3', W / f'{eid}.a.mp3'); b = get(base + '.ogg', W / f'{eid}.b.ogg'); s = get(base + '.srt', W / f'{eid}.srt')
    if not a or not b or not s: return None
    srt = s.read_text(errors='replace')
    text = '\n'.join(l for l in srt.splitlines() if l.strip() and '-->' not in l and not l.strip().isdigit())
    if len(text.split()) < 500: return None  # one episode's transcript file is empty
    (W / f'{eid}.txt').write_text(text)
    return dict(id=eid, show='hpr', split=split('hpr', eid), title=f'HPR {n}', page=f'https://hackerpublicradio.org/eps/hpr{n}/', licence='CC BY-SA 4.0',
                copies={'a': base + '.mp3', 'b': base + '.ogg'}, text="publisher's own machine transcript")

def lv_one(title, sec):
    r = requests.get('https://librivox.org/api/feed/audiobooks', params={'title': '^' + title, 'format': 'json', 'extended': 1, 'limit': 20}, headers=UA, timeout=60).json()
    for b in r.get('books', []):
        g = re.search(r'gutenberg\.org/(?:ebooks|etext|files)/(\d+)', b.get('url_text_source') or '')
        if not g or b['language'] != 'English' or len(b['sections']) <= sec: continue
        s = b['sections'][sec]; eid = f"librivox-{b['id']}-{sec}"
        if not 700 < int(s['playtime']) < 4200: continue
        a = get(s['listen_url'], W / f'{eid}.a.mp3')
        t = get(f'https://www.gutenberg.org/cache/epub/{g[1]}/pg{g[1]}.txt', W / f'{eid}.txt')
        if a and t:
            return dict(id=eid, show='librivox', split='test', title=b['title'] + ': ' + s['title'], page=b['url_librivox'], licence='Public domain',
                        copies={'a': s['listen_url']}, text=f'Project Gutenberg {g[1]}')
    print('no librivox', title)

jobs = []
with cf.ThreadPoolExecutor(6) as ex:
    for show, (feed, n) in NASA.items():
        es = [e for e in feedparser.parse(requests.get(feed, headers=UA, timeout=60).content).entries
              if e.get('enclosures') and e.get('link') and (show == 'curious' and 700 or 1200) < int(e.get('itunes_duration') or 0) < 3900]
        es.sort(key=lambda e: h('pick' + e.link))
        jobs += [ex.submit(nasa_one, show, e) for e in es[:n]]
    jobs += [ex.submit(hpr_one, n) for n in sorted(HPR, key=lambda n: h(f'pick{n}'))[:10]]
    jobs += [ex.submit(lv_one, *x) for x in LIBRIVOX]
out = []
for j in jobs:
    try: r = j.result()
    except Exception as e: print('ERR', repr(e)[:200]); continue
    if r: out.append(r)
out.sort(key=lambda r: r['id'])
(W / 'manifest.json').write_text(json.dumps(out, indent=1))
print(len(out), {k: sum(r['show'] == k for r in out) for k in {r['show'] for r in out}}, {k: sum(r['split'] == k for r in out) for k in ('tune', 'test')})
