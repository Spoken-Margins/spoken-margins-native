#!/usr/bin/env python3
"""Helper tools for a listener's own AI that is building a research collection for Spoken Margins (#5872). Prototype.

The point of it: the AI reads each source exactly as the phone will hold it, so the words it quotes are words the app finds,
and it is told before it replies what the app would do with its list.

    python3 margins_research.py mcp                       an MCP server on standard input and output (no network port)
    python3 margins_research.py call <tool> '<json>'      one tool from a shell, for an AI that only has one
    python3 margins_research.py tools                     what each tool does

Needs: node with playwright, and `swift build` once in appcheck/. Standard library otherwise. No key, no account, no
server of ours. It asks Europe PMC (its public search service) and Wikisource (its public API) for searches, and reads each
chosen page once, as a browser would. Work goes in $MARGINS_RESEARCH_DIR (default ~/.cache/margins-research); the finished
list goes in $MARGINS_QUICK_FOLDER, the folder the listener picked in the app.
"""
from __future__ import annotations

import datetime
import hashlib
import json
import math
import os
import re
import subprocess
import sys
import tempfile
import urllib.parse
import urllib.request
from collections import Counter
from pathlib import Path

HERE = Path(__file__).resolve().parent
WORK = Path(os.environ.get('MARGINS_RESEARCH_DIR', Path.home() / '.cache/margins-research'))
APPCHECK = Path(os.environ.get('MARGINS_APPCHECK', HERE / 'appcheck/.build/debug/appcheck'))
AGENT = 'spoken-margins-research-prototype/0.1'
PAGE_CHARACTERS = 24_000
STOP_WORDS = set('the a an of and to in is are was were be been that this these those for on with as by at from or it its we our they their '
                 'not but have has had can may more than which who when where what how also such between during after before other into '
                 'there both each all one two no if then while about over under only most some any do does did'.split())


def _get(url: str) -> bytes:
    with urllib.request.urlopen(urllib.request.Request(url, headers={'User-Agent': AGENT}), timeout=40) as response:
        return response.read()


def _name(url: str) -> str:
    return hashlib.sha256(url.encode()).hexdigest()[:16]


def search_papers(query: str, limit: int = 20) -> dict:
    """Search Europe PMC for research papers anyone may reuse (Creative Commons Attribution). `query` is plain words, or
    Europe PMC syntax such as TITLE_ABS:"mind wandering" AND TITLE_ABS:listening. Gives title, year, type, licence, how often cited, the
    publisher's link and the abstract."""
    asked = f'({query}) AND LICENSE:"cc by" AND OPEN_ACCESS:y AND HAS_DOI:y AND SRC:MED'
    url = 'https://www.ebi.ac.uk/europepmc/webservices/rest/search?' + urllib.parse.urlencode(
        {'query': asked, 'format': 'json', 'resultType': 'core', 'pageSize': max(1, min(int(limit), 50))})
    found = json.loads(_get(url))
    return {'total': found['hitCount'], 'papers': [{
        'title': re.sub('<[^>]+>', '', r.get('title', '')), 'year': r.get('pubYear'), 'authors': (r.get('authorString') or '')[:90],
        'journal': r.get('journalInfo', {}).get('journal', {}).get('title'), 'type': (r.get('pubTypeList') or {}).get('pubType'),
        'license': r.get('license'), 'citedBy': r.get('citedByCount'), 'url': f"https://doi.org/{r.get('doi')}",
        'abstract': re.sub('<[^>]+>', '', r.get('abstractText') or '')[:700],
    } for r in found['resultList']['result']]}


def search_wikisource(query: str, limit: int = 20) -> dict:
    """Search English Wikisource for historical primary sources (letters, reports, old journal articles, book chapters)."""
    url = 'https://en.wikisource.org/w/api.php?' + urllib.parse.urlencode(
        {'action': 'query', 'list': 'search', 'srsearch': query, 'srlimit': max(1, min(int(limit), 50)), 'format': 'json', 'srprop': 'snippet|wordcount'})
    found = json.loads(_get(url))
    return {'pages': [{'title': r['title'], 'words': r['wordcount'], 'snippet': re.sub('<[^>]+>', '', r['snippet']),
                       'url': 'https://en.wikisource.org/wiki/' + urllib.parse.quote(r['title'].replace(' ', '_'), safe='/:(),')}
                      for r in found['query']['search']]}


def _licence(name: str) -> str:
    """The licence Europe PMC records for the paper (its record number is checked against the link), else the page's own words."""
    raw = json.loads((WORK / f'{name}.page.json').read_text())
    text, url = raw['text'], raw['source']['url']
    doi = re.search(r'10\.\d{4,9}/[^\s?#"<>]+', urllib.parse.unquote(raw['requestedURL'] + ' ' + url))
    if doi:
        try:
            asked = re.sub(r'/(full|abstract|pdf)$', '', doi.group(0)).rstrip('.')
            hit = json.loads(_get('https://www.ebi.ac.uk/europepmc/webservices/rest/search?' + urllib.parse.urlencode(
                {'query': f'DOI:"{asked}"', 'format': 'json', 'resultType': 'core', 'pageSize': 1})))['resultList']['result']
            if hit and hit[0].get('doi', '').lower() == asked.lower() and hit[0].get('license'):
                return f"{hit[0]['license']} (Europe PMC's record for {asked})"
        except OSError:
            pass
    found = re.search(r'[^.\n]*(Creative Commons|CC[ -]BY|public domain)[^\n]{0,260}', text, re.I)
    if found:
        return re.sub(r'\s+', ' ', found.group(0)).strip()[:400]
    return 'Wikisource: public domain or a free licence; the page says which' if 'wikisource.org' in url else 'not known'


def _paragraphs(name: str) -> list[tuple[int, str]]:
    """(character offset, paragraph) in the app's text."""
    text = (WORK / f'{name}.app.txt').read_text()
    return [(m.start(), m.group(0)) for m in re.finditer(r'[^\n]+', text) if m.group(0).strip()]


def _references_at(name: str) -> int:
    """Where the list of references starts, or the end of the text: what follows is not listening."""
    text = (WORK / f'{name}.app.txt').read_text()
    heads = [m.start() for m in re.finditer(r'(?m)^(References|Bibliography|Literature cited|\[\^?1\]:? .{20,}|1\. ?[A-Z][^\n]{20,}\b(19|20)\d\d\b.*)$', text)]
    return next((at for at in reversed(heads) if at > len(text) * 0.3), len(text))


def _opened() -> dict[str, dict]:
    index = WORK / 'sources.json'
    return json.loads(index.read_text()) if index.exists() else {}


def open_source(url: str, part: int = 1) -> dict:
    """Open a source the way the listener's phone will, and read the exact text the app will hold. Quote only from this text. Long ones
    come in parts: ask for part 2, 3 and so on. A page the app can't read is refused here with the app's reason, so choose another."""
    WORK.mkdir(parents=True, exist_ok=True)
    name, known = _name(url), _opened()
    if url not in known:
        read = subprocess.run(['node', str(HERE / 'read_page.mjs'), str(WORK), name, url], capture_output=True, text=True)
        if read.returncode:
            return {'refused': read.stdout.strip().split('\t')[-1] or read.stderr[-300:]}
        with tempfile.TemporaryDirectory() as alone:
            (Path(alone) / f'{name}.page.json').write_text((WORK / f'{name}.page.json').read_text())
            report = json.loads(subprocess.run([str(APPCHECK), 'import', alone], capture_output=True, text=True, check=True).stdout)[0]
            if 'error' in report:
                return {'refused': report['error']}
            (WORK / f'{name}.app.txt').write_text((Path(alone) / f'{name}.app.txt').read_text())
        known = _opened()
        known[url] = {'title': report['title'], 'minutes': report['minutes'], 'license': _licence(name)}
        (WORK / 'sources.json').write_text(json.dumps(known, indent=1))
    blocks, parts, size = _paragraphs(name), [[]], 0
    for number, (start, paragraph) in enumerate(blocks, 1):
        if size + len(paragraph) > PAGE_CHARACTERS and parts[-1]:
            parts.append([])
            size = 0
        parts[-1].append(f'[{number} · {start / 14 / 60:.1f} min] {paragraph}')
        size += len(paragraph)
    part = max(1, min(int(part), len(parts)))
    short = known[url]['minutes'] < 15
    return {**known[url], 'minutesBeforeReferences': round(_references_at(name) / 14 / 60, 1), 'url': url, 'part': part, 'parts': len(parts), 'text': '\n'.join(parts[part - 1]),
            **({'warning': 'Very short. This may be an abstract, a robot check or a cut-off copy, not the whole piece.'} if short else {})}


def _words(text: str) -> list[str]:
    return [w for w in re.findall(r"[a-z][a-z'-]{2,}", text.lower()) if w not in STOP_WORDS]


def find_repeats(passage: str, limit: int = 6) -> dict:
    """Where else the opened sources say something like `passage`: use it before you call a stretch a repeat. Gives the closest
    paragraphs with their source and minute. Close words are not proof; read both."""
    docs = [(url, offset, p, Counter(_words(p))) for url in _opened() for offset, p in _paragraphs(_name(url)) if len(p) > 120]
    seen = Counter(w for *_, c in docs for w in c)
    weigh = lambda c: {w: (1 + math.log(n)) * math.log(1 + len(docs) / seen[w]) for w, n in c.items() if w in seen}
    asked = weigh(Counter(_words(passage)))
    size = lambda v: math.sqrt(sum(x * x for x in v.values())) or 1
    scored = []
    for url, offset, paragraph, counts in docs:
        mine = weigh(counts)
        scored.append((sum(asked[w] * mine[w] for w in asked if w in mine) / size(asked) / size(mine), url, offset, paragraph))
    scored.sort(key=lambda s: -s[0])
    return {'closest': [{'score': round(s, 2), 'source': _opened()[u]['title'], 'url': u, 'minute': round(o / 14 / 60, 1), 'paragraph': p[:600]}
                        for s, u, o, p in scored[:int(limit)] if s > 0.05]}


def check_list(reply: str) -> dict:
    """Give the whole reply you are about to send (prose and the JSON block, or the block alone). It goes through the app's own reader:
    what arrives, where each stop lands, and which quotes it can't find. Fix what it reports, then send."""
    with tempfile.TemporaryDirectory() as folder:
        path = Path(folder) / 'reply.txt'
        path.write_text(reply)
        ran = subprocess.run([str(APPCHECK), 'arrive', str(path), str(WORK)], capture_output=True, text=True)
    if not ran.stdout:
        return {'error': ran.stderr[-500:]}
    report = json.loads(ran.stdout)
    if 'refused' in report:
        return report
    for source in report['sources']:
        for quote in source.get('notFound', []):
            source.setdefault('closestToNotFound', {})[quote] = find_repeats(quote, 1)['closest']
        source.pop('characters', None)
    whole = sum(s.get('minutes', 0) for s in report['sources'])
    return {'ready': all(not s.get('notFound') and not s.get('error') and not s.get('droppedBeforePlacing') for s in report['sources']) and not report['skipped'],
            'minutesOfSources': round(whole), **report}


def save_list(reply: str) -> dict:
    """Put the finished list in the folder the listener chose in Spoken Margins, where the app offers it to them. Refused unless
    every quote was found. Nothing is added to their Library until they say so."""
    folder = os.environ.get('MARGINS_QUICK_FOLDER')
    if not folder:
        return {'refused': 'No folder is set. Give the listener the block to copy instead.'}
    checked = check_list(reply)
    if not checked.get('ready'):
        return {'refused': 'The app would not take all of it. Call check_list and fix what it reports.'}
    at = reply.index('{')
    while True:  # the block the app read: the first JSON object that carries the format's line
        try:
            block, _ = json.JSONDecoder().raw_decode(reply, at)
            if isinstance(block, dict) and str(block.get('schemaVersion', '')).startswith('spoken-margins.link-list.'):
                break
        except ValueError:
            pass
        at = reply.index('{', at + 1)
    slug = re.sub(r'[^A-Za-z0-9]+', '-', checked['title']).strip('-')[:60] or 'research'
    path = Path(folder) / f'{slug}-{datetime.datetime.now():%Y-%m-%d-%H%M%S}.json'
    with tempfile.NamedTemporaryFile('w', dir=folder, prefix='.', suffix='.tmp', delete=False) as out:
        out.write(json.dumps(block, ensure_ascii=False, indent=1))
    os.replace(out.name, path)  # whole or not at all: the app may look while it is being written
    return {'saved': str(path), 'stops': checked['stopsPlaced'], 'next': 'Tell the listener to open Spoken Margins; the list waits there until they add it.'}


TEXT, NUMBER = {'type': 'string'}, {'type': 'integer'}
TOOLS = {
    'search_papers': (search_papers, {'query': TEXT, 'limit': NUMBER}, ['query']),
    'search_wikisource': (search_wikisource, {'query': TEXT, 'limit': NUMBER}, ['query']),
    'open_source': (open_source, {'url': TEXT, 'part': NUMBER}, ['url']),
    'find_repeats': (find_repeats, {'passage': TEXT, 'limit': NUMBER}, ['passage']),
    'check_list': (check_list, {'reply': TEXT}, ['reply']),
    'save_list': (save_list, {'reply': TEXT}, ['reply']),
}


def run(tool: str, arguments: dict) -> dict:
    function, properties, _ = TOOLS[tool]
    return function(**{k: v for k, v in arguments.items() if k in properties})


def serve() -> None:
    """MCP over standard input and output: one JSON-RPC message a line."""
    for line in sys.stdin:
        try:
            message = json.loads(line)
        except ValueError:
            continue
        method, params = message.get('method'), message.get('params') or {}
        if 'id' not in message:
            continue
        answer: dict = {'jsonrpc': '2.0', 'id': message['id']}
        if method == 'initialize':
            answer['result'] = {'protocolVersion': params.get('protocolVersion', '2025-06-18'), 'capabilities': {'tools': {}},
                                'serverInfo': {'name': 'spoken-margins-research', 'version': '0.1'}}
        elif method == 'ping':
            answer['result'] = {}
        elif method == 'tools/list':
            answer['result'] = {'tools': [{'name': n, 'description': re.sub(r'\s+', ' ', f.__doc__ or ''),
                                           'inputSchema': {'type': 'object', 'properties': p, 'required': r}} for n, (f, p, r) in TOOLS.items()]}
        elif method == 'tools/call' and params.get('name') in TOOLS:
            try:
                result, bad = run(params['name'], params.get('arguments') or {}), False
            except Exception as error:  # the AI is told, and the server stays up
                result, bad = {'error': f'{type(error).__name__}: {error}'}, True
            answer['result'] = {'content': [{'type': 'text', 'text': json.dumps(result, ensure_ascii=False)}], 'isError': bad}
        else:
            answer['error'] = {'code': -32601, 'message': f'unknown: {method}'}
        print(json.dumps(answer, ensure_ascii=False), flush=True)


if __name__ == '__main__':
    if sys.argv[1:2] == ['mcp']:
        serve()
    elif sys.argv[1:2] == ['call'] and len(sys.argv) == 4 and sys.argv[2] in TOOLS:
        given = sys.stdin.read() if sys.argv[3] == '-' else sys.argv[3]
        print(json.dumps(run(sys.argv[2], json.loads(given)), ensure_ascii=False, indent=1))
    elif sys.argv[1:2] == ['tools']:
        for tool, (function, properties, _) in TOOLS.items():
            print(f"{tool}({', '.join(properties)})\n  {re.sub(chr(10) + ' *', ' ', function.__doc__ or '')}\n")
    else:
        sys.exit(__doc__)
