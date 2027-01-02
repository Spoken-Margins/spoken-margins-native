#!/usr/bin/env python3
"""Download the corpus for the text-anchor experiment. Text goes to WORK (outside the repo); only manifest.json is kept here.

    python3 fetch.py --work DIR [--only wiki|papers|books]

Needs lxml, mwparserfromhell and `pdftotext` (poppler). Each saved file is a list of [kind, text] blocks. Sources: English Wikipedia
(CC BY-SA 4.0), PLOS (CC BY 4.0), Project Gutenberg (public domain in the US).
"""
import argparse, hashlib, json, re, subprocess, time, urllib.parse, urllib.request
from pathlib import Path
import mwparserfromhell
from lxml import etree

HERE = Path(__file__).resolve().parent
UA = 'anchor-text-experiment/1.0 (research script)'  # generic on purpose: no names or addresses

WIKI = """Coffee|Photosynthesis|French Revolution|Jazz|Black hole|Chess|Mount Everest|Vaccine|Inflation|Roman Empire|
Artificial intelligence|Climate change|Shakespeare authorship question|Impressionism|Blue whale|Tuberculosis|Bicycle|
Great Wall of China|Silk Road|World War I|Plate tectonics|Insulin|Cricket|Association football|The Beatles|Marie Curie|
Abraham Lincoln|Buddhism|Islam|Stoicism|Quantum mechanics|DNA|Evolution|Bacteria|Solar System|Mars|Apollo 11|Internet|
Bitcoin|COVID-19 pandemic|Brazil|Japan|Kenya|New York City|London|Amazon rainforest|Sahara|Tea|Wine|Chocolate|
Human rights|Democracy|Capitalism|Feminism|Autism|Schizophrenia|Sleep|Diabetes|Cancer|Olympic Games|Tennis|
Star Wars (film)|Citizen Kane|Ludwig van Beethoven|Hip-hop|Opera|Leonardo da Vinci|Gothic architecture|Airbus A380|
Titanic|Nuclear power|Electric car|Python (programming language)|Linux|Cat|Dog|Honey bee|Tyrannosaurus|Volcano|Earthquake"""
WIKI = [t.strip() for t in WIKI.replace('\n', '').split('|')]
AGES = {'m3': 91, 'y1': 365, 'y3': 1096}   # days before the current revision is fetched

# work -> Gutenberg ids. The first two of a work are independent editions of the same text where there are two.
BOOKS = {
 'pride-and-prejudice': [1342, 42671], 'frankenstein': [84, 42324], 'moby-dick': [2701, 15], 'dracula': [345, 45839],
 'sherlock-adventures': [1661, 48320], 'hamlet': [1524, 1122], 'macbeth': [1533, 1129], 'romeo-juliet': [1513, 1112],
 'jekyll-hyde': [43, 42], 'dorian-gray': [174, 4078], 'treasure-island': [120, 27780],
 'jungle-book': [236, 35997], 'christmas-carol': [46, 19337], 'origin-species': [1228, 22764],
 'origin-species-6th': [1228, 2009], 'heart-of-darkness': [219, 526], 'scarlet-letter': [33, 25344],
 'paradise-lost': [20, 26], 'gulliver': [829, 17157], 'shakespeare-sonnets': [1041, 1105], 'alice': [11, 28885],
 'midsummer': [1514, 1113], 'huckleberry-finn': [76, 32325], 'walden': [205], 'leaves-of-grass': [1322],
 'inaugural-addresses': [925], 'gilbert-sullivan-plays': [808], 'importance-earnest': [844], 'federalist': [1404, 18],
 'just-so-stories': [2781], 'ballads-kipling': [7846], 'communist-manifesto': [61], 'plato-republic': [1497],
 'tale-two-cities': [98], 'psalms-metrical-blake': [1934], 'hiawatha': [19], 'grimm': [2591],
}
JOURNALS = ['PLOS ONE', 'PLOS Biology', 'PLOS Medicine', 'PLOS Computational Biology', 'PLOS Genetics',
            'PLOS Pathogens', 'PLOS Neglected Tropical Diseases']
JPATH = dict(zip(JOURNALS, ['plosone', 'plosbiology', 'plosmedicine', 'ploscompbiol', 'plosgenetics', 'plospathogens', 'plosntds']))


def get(url, pause=1.0, tries=60):
    for attempt in range(tries):
        try:
            time.sleep(pause)
            with urllib.request.urlopen(urllib.request.Request(url, headers={'User-Agent': UA}), timeout=90) as r:
                return r.read()
        except Exception as error:
            code = getattr(error, 'code', None)
            if code in (400, 404) or attempt == tries - 1:
                raise
            # Wikipedia's 429 asks for one second; the limit is shared with everyone behind the same address, so keep asking slowly.
            asked = float((getattr(error, 'headers', None) or {}).get('Retry-After') or 0)
            time.sleep(max(asked, 4) if code == 429 else min(60, 3 * 2 ** attempt))


def squeeze(text):
    return re.sub(r'\s+', ' ', text).strip()


def wiki_blocks(source):
    """Wikitext to blocks, the same way for every revision: headings, paragraphs, list items, captions.

    Tables, footnotes, galleries, formulas and templates are dropped, but for unit conversions and foreign words.
    """
    source = re.sub(r'(?s)<!--.*?-->|<gallery.*?</gallery>|<math.*?</math>|<ref[^>/]*/>|<ref.*?</ref>', '', source)
    source = re.sub(r'(?i)\{\{(?:convert|cvt)\|([^|{}]*)\|([^|{}]*)[^{}]*\}\}', r'\1 \2', source)
    source = re.sub(r'(?i)\{\{(?:lang|transl(?:iteration)?)\|[^|{}]*\|([^|{}]*)[^{}]*\}\}', r'\1', source)
    code = mwparserfromhell.parse(source)
    for node in [*code.filter_templates(recursive=False), *code.filter_tags(recursive=False, matches=lambda t: str(t.tag) == 'table')]:
        try:
            code.remove(node)
        except ValueError:
            pass
    captions = []
    for link in code.filter_wikilinks(recursive=False):
        if re.match(r'(?i)\s*(file|image|category):', str(link.title)):
            last = re.split(r'\|(?![^\[]*\]\])', str(link.text or ''))[-1]
            text = squeeze(mwparserfromhell.parse(last).strip_code())
            keep = len(text.split()) > 2 and 'category' not in str(link.title).lower()
            if keep:
                captions.append(text)
            code.replace(link, f'\n@@CAP{len(captions) - 1}@@\n' if keep else '')
    blocks = []
    for line in str(code).split('\n'):
        mark = re.match(r'@@CAP(\d+)@@$', line.strip())
        if mark:
            blocks.append(['caption', captions[int(mark.group(1))]])
            continue
        head = re.match(r'(=+)\s*(.*?)\s*=+\s*$', line)
        kind = 'heading' if head else 'list' if line[:1] in '*#;:' else 'body'
        text = squeeze(mwparserfromhell.parse(head.group(2) if head else line.lstrip('*#;: ')).strip_code())
        if head and re.match(r'(?i)(references|external links|notes|citations|sources)$', text):
            break
        if text:
            blocks.append([kind, text])
    return blocks


def jats_blocks(raw):
    root = etree.fromstring(raw, etree.XMLParser(load_dtd=False, no_network=True, resolve_entities=False, recover=True))
    blocks = []

    def add(kind, node):
        text = squeeze(''.join(node.itertext()))
        if text:
            blocks.append([kind, text])
    for node in root.findall('.//article-title')[:1]:
        add('heading', node)

    def walk(node, kind='body'):
        for child in node:
            tag = child.tag if isinstance(child.tag, str) else ''
            if tag in ('title', 'label'):
                if tag == 'title':
                    add('heading', child)
            elif tag in ('p', 'disp-quote'):
                add(kind, child)
            elif tag in ('fig', 'table-wrap', 'supplementary-material', 'boxed-text'):
                for cap in child.findall('caption'):
                    add('caption', cap)
                if tag == 'boxed-text':
                    walk(child, kind)
            elif tag in ('sec', 'abstract', 'body', 'list', 'list-item', 'ack', 'app', 'app-group'):
                walk(child, 'list' if tag.startswith('list') else kind)
    for path in ('.//article-meta/abstract', './body', './back/ack'):
        for node in root.findall(path):
            walk(node)
    for ref in root.findall('.//ref-list/ref'):
        add('reference', ref)
    return blocks


def pdf_blocks(path):
    """What pdftotext gives, untouched but for form feeds: page headers, line breaks and ligatures stay."""
    text = subprocess.run(['pdftotext', '-enc', 'UTF-8', str(path), '-'], check=True, capture_output=True).stdout.decode()
    return [['pdf', text.replace('\f', '\n')]]


def book_blocks(text):
    start = re.search(r'\*\*\* ?START OF TH.*?\*\*\*', text, re.S)
    end = re.search(r'\*\*\* ?END OF TH', text)
    text = text[start.end() if start else 0:end.start() if end else None]
    blocks = []
    for para in re.split(r'\n\s*\n', text.replace('\r', '')):
        lines = [x for x in para.split('\n') if x.strip()]
        if not lines:
            continue
        widths = [len(x.strip()) for x in lines]
        flat = para.strip()
        letters = [c for c in flat if c.isalpha()]
        if len(lines) <= 3 and (letters and sum(c.isupper() for c in letters) > 0.7 * len(letters)
                                or re.match(r'(?i)(chapter|act|scene|book|letter)\b', flat)):
            kind = 'heading'
        elif len(lines) >= 2 and sum(w < 52 for w in widths[:-1]) >= 0.8 * (len(widths) - 1):
            kind = 'verse'
        else:
            kind = 'body'
        blocks.append([kind, flat])
    return blocks


def save(work, name, blocks):
    path = work / 'corpus' / f'{name}.json'
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(blocks, ensure_ascii=False))
    return {'file': path.name, 'words': sum(len(t.split()) for _, t in blocks),
            'sha256': hashlib.sha256(path.read_bytes()).hexdigest()}


def api(**params):
    return json.loads(get('https://en.wikipedia.org/w/api.php?' + urllib.parse.urlencode({'format': 'json', 'formatversion': 2, **params}), 3))


def stamp(ago):
    return time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime(time.time() - ago * 86400))


def fetch_wiki(work, manifest):
    """One request per title for its revision ids, then the text of 16 revisions per request: the API allows few requests."""
    for first in range(0, len(WIKI), 4):
        batch = {}
        for title in WIKI[first:first + 4]:
            slug = 'wiki-' + re.sub(r'\W+', '-', title.lower()).strip('-')
            if slug in manifest:
                continue
            revisions, cursor = [], {}
            while True:   # newest first, 500 at a time, until the list reaches back past the oldest age
                answer = api(action='query', prop='revisions', titles=title, redirects=1, rvlimit='max', rvprop='ids|timestamp', **cursor)
                revisions += answer['query']['pages'][0]['revisions']
                if revisions[-1]['timestamp'] <= stamp(max(AGES.values())) or 'continue' not in answer:
                    break
                cursor = answer['continue']
            batch[slug] = (title, {age: next(r for r in revisions if r['timestamp'] <= stamp(days))
                                   for age, days in {'now': 0, **AGES}.items()})
        wanted, texts = sorted({r['revid'] for _, rs in batch.values() for r in rs.values()}), {}
        while wanted:
            answer = api(action='query', prop='revisions', revids='|'.join(map(str, wanted)), rvprop='ids|content', rvslots='main')
            for page in answer['query']['pages']:
                for r in page.get('revisions', []):
                    if 'content' in r.get('slots', {}).get('main', {}):
                        texts[r['revid']] = r['slots']['main']['content']
            left = [x for x in wanted if x not in texts]
            if len(left) == len(wanted):
                raise RuntimeError(f'no text for {left}')
            wanted = left
        for slug, (title, revisions) in batch.items():
            entry = {'type': 'wiki', 'title': title, 'source': 'English Wikipedia', 'licence': 'CC BY-SA 4.0', 'copies': {}}
            for age, r in revisions.items():
                entry['copies'][age] = {**save(work, f'{slug}.{age}', wiki_blocks(texts[r['revid']])), 'revid': r['revid'],
                                        'timestamp': r['timestamp'], 'url': f"https://en.wikipedia.org/w/index.php?oldid={r['revid']}"}
            manifest[slug] = entry
            print(slug, {a: c['words'] for a, c in entry['copies'].items()}, flush=True)
        write(manifest)


def fetch_papers(work, manifest, per_journal=8):
    for journal in JOURNALS:
        have = sum(1 for e in manifest.values() if e.get('journal') == journal)
        query = urllib.parse.urlencode({
            'q': f'doc_type:full AND article_type:"Research Article" AND journal:"{journal}" AND '
                 'publication_date:[2018-01-01T00:00:00Z TO 2024-12-31T00:00:00Z]',
            'fl': 'id,title', 'rows': per_journal + 4, 'wt': 'json', 'sort': 'id desc', 'start': 300})
        for doc in json.loads(get('https://api.plos.org/search?' + query, 3))['response']['docs']:
            if have >= per_journal:
                break
            slug = 'paper-' + doc['id'].split('journal.')[1].replace('.', '-')
            if slug in manifest:
                continue
            base = f"https://journals.plos.org/{JPATH[journal]}/article/file?id={doc['id']}&type="
            try:
                raw = get(base + 'manuscript', 2)
                if b'creativecommons.org/licenses/by/4.0' not in raw:
                    print('skip, not CC BY 4.0:', doc['id'])
                    continue
                pdf = work / 'raw' / f'{slug}.pdf'
                pdf.write_bytes(get(base + 'printable', 2))
                copies = {'xml': {**save(work, f'{slug}.xml', jats_blocks(raw)), 'url': base + 'manuscript'},
                          'pdf': {**save(work, f'{slug}.pdf', pdf_blocks(pdf)), 'url': base + 'printable'}}
            except Exception as error:
                print('skip', doc['id'], repr(error)[:120])
                continue
            manifest[slug] = {'type': 'paper', 'title': squeeze(re.sub('<.*?>', '', doc['title'])), 'journal': journal, 'source': 'PLOS',
                              'licence': 'CC BY 4.0', 'copies': copies}
            have += 1
            write(manifest)
            print(slug, {a: c['words'] for a, c in copies.items()}, flush=True)


def fetch_books(work, manifest):
    for name, ids in BOOKS.items():
        slug = 'book-' + name
        if slug in manifest:
            continue
        entry = {'type': 'book', 'title': None, 'source': 'Project Gutenberg', 'licence': 'public domain in the US', 'copies': {}}
        for which, number in zip('ab', ids):
            url = f'https://www.gutenberg.org/cache/epub/{number}/pg{number}.txt'
            try:
                raw = work / 'raw' / f'pg{number}.txt'
                if not raw.exists():
                    raw.write_bytes(get(url, 3))
                text = raw.read_bytes().decode('utf-8-sig')
            except Exception as error:
                print('skip', number, repr(error)[:120])
                continue
            title = re.search(r'Title: (.*)', text)
            entry['copies'][which] = {**save(work, f'{slug}.{which}', book_blocks(text)), 'gutenberg_id': number, 'url': url,
                                      'title': title.group(1).strip() if title else None}
        if entry['copies']:
            entry['title'] = next(iter(entry['copies'].values()))['title']
            manifest[slug] = entry
            write(manifest)
            print(slug, [(c['title'], c['words']) for c in entry['copies'].values()], flush=True)


def write(manifest):
    path = HERE / 'manifest.json'
    # Three fetchers may run side by side: merge, don't overwrite.
    current = json.loads(path.read_text()) if path.exists() else {}
    current.update(manifest)
    path.write_text(json.dumps(current, indent=1, ensure_ascii=False, sort_keys=True) + '\n')


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--work', type=Path, required=True)
    parser.add_argument('--only', choices=['wiki', 'papers', 'books'])
    args = parser.parse_args()
    (args.work / 'raw').mkdir(parents=True, exist_ok=True)
    path = HERE / 'manifest.json'
    manifest = json.loads(path.read_text()) if path.exists() else {}
    for name, job in (('wiki', fetch_wiki), ('papers', fetch_papers), ('books', fetch_books)):
        if args.only in (None, name):
            job(args.work, manifest)
