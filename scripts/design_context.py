#!/usr/bin/env python3
"""Design context (#5933): hand a design pass the whole ask family and the map records it touches. Stdlib, 3.9+.

    scripts/design_context.py 5475                       print the context for a batch of one
    scripts/design_context.py 5474 5475 --out ctx.md     write it to a file (the design pass's prompt reads it)
    scripts/design_context.py 5475 --json                the family and features as JSON, for scripts
    scripts/design_context.py --use-case podcasts --out ctx.md   one listener flow's context, for a flow review (#5935)

Why: on 2026-12-03 #5475 was designed alone. `scripts/design_queue.py` joins only issues that are still waiting
for a design, so its siblings #5474 and #5604, both already designed, never reached the session, and listening
signals and podcasts fell out of the flow. PR #5878 told design sessions to "search for siblings"; a search is the
model's guess. The owner, on 2026-12-07: "if the design sessions don't get the siblings, and also don't get the
map of where this feature is gonna lie in, the user flows, ... it can't really do a good work designing."

What the file holds, in this order:
  1. The ask family: every issue linked to a batch member, whatever its label or state, with its newest Design
     comment and its open or merged PRs. Open issues and those closed in the last FAMILY_CLOSED_DAYS days.
  2. The owner's words: the quoted owner lines from the **Evidence** of the batch and its family.
  3. The user-flow map features (`Design/user-flow/user-flow.json`) whose `origin.issue`, `origin.design_ref` or
     `notes` names a batch or family issue, each with its `scripts/flow_audit.py --feature` scorecard.
It is cut at MAX_WORDS, family first.

How issues link. A link is "strong" (`Part of #N`, `parent #N`, `sub-issue of #N`, or a **Same ask** line naming
#N) or a plain `#N` mention. Links are read from the issue's body and its comments, both directions: what an issue
names, and the issues whose text names it (found through the issue's timeline). Only trusted text counts
(`scripts/comment_trust.py`): an outsider's body or comment never adds a link. Two hops from the batch:
  - hop 1 follows every link;
  - hop 2 follows only strong links, so a hub issue that mentions dozens of others (the Dial, a tracker) never
    pulls its whole mention list in. Hop-2 issues are leaves.
An `area: groundwork` issue reached only by plain mentions is left out: pipeline issues cite listener issues as
evidence and are not siblings of a design. Pull requests are never family members; they are listed under the
issue they name with `Closes`, `Fixes`, `Resolves` or `Part of`.

A flow (--use-case, #5935). The flow review (ops/claude/flow-review-brief.md) ranks one listener flow's issues
instead of designing one batch. Its context starts from the map, not from issues: every feature whose `use_cases`
names the flow, the issues those features' origin, design_ref or notes name (the seeds), and every issue linked to a
seed one hop out (FLOW_HOPS). The file lists the flow's open issues first, with the features each one names, then
the issues already closed, the owner's words, every `flow_audit.py` finding on the flow (its features, the jobs they
share, and F8 for its states), and each feature's scorecard. It is cut at FLOW_MAX_WORDS.

Reads through `gh api` (REST, so it runs in a cloud session too); writes only the --out file.
"""
from __future__ import annotations

import argparse
import datetime as dt
import json
import re
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import comment_trust  # noqa: E402  (#1822)
import design_queue  # noqa: E402  (is_design_comment, gh_api)
import flow_audit  # noqa: E402  (the map and its scorecards)

REPO = design_queue.REPO
FAMILY_CLOSED_DAYS = 90
MAX_FAMILY = 40          # family members beyond the batch; ordered hop, strong first, newest first
MAX_FETCH = 160          # issues read in one run, so a hub can never turn one run into hundreds of calls
MAX_WORDS = 6000         # the issue's cap on what the prompt grows by
QUOTE_WORDS = 150        # one owner line, at most
FLOW_HOPS = 1            # a flow starts from up to ~50 seed issues, so one hop out already reaches the follow-ups
FLOW_MAX_FETCH = 320     # a flow's seeds plus their links; about 3 calls each, well inside GitHub's hourly limit
FLOW_MAX_FAMILY = 150
FLOW_MAX_WORDS = 9000

PART_OF = design_queue.PART_OF
MENTION = design_queue.MENTION
SAME_ASK_LINE = re.compile(r'^[\s>*_\-]*(?:\*\*|__)?\s*Same ask\b[^\n]*', re.I | re.M)
CLOSES = re.compile(r'\b(?:close[sd]?|fix(?:e[sd])?|resolve[sd]?|part of)\s+#(\d+)\b', re.I)
EVIDENCE_HEAD = re.compile(r'^\s*(?:#{1,6}\s*)?(?:\*\*|__)?Evidence(?:\*\*|__)?\s*:?(?:\*\*|__)?\s*:?\s*(.*)$', re.I)
NEXT_HEAD = re.compile(r'^\s*(?:#{1,6}\s+\S|(?:\*\*|__)[A-Z][^*_\n]{0,60}:?(?:\*\*|__)\s*:?)')
OWNER_WORD = re.compile(r'\b(?:owner|cole)\b', re.I)
QUOTE_MARK = re.compile(r'["“”]')
ISSUE_REF = re.compile(r'#(\d+)\b')


# ---------------------------------------------------------------------------
# Reading GitHub
# ---------------------------------------------------------------------------

class GitHub:
    """The three reads the family needs. `one(path)` returns one JSON object, `lines(path)` every row of a list."""

    def __init__(self, repo: str = REPO, one=None, lines=None):
        self.repo = repo
        self._one = one or _gh_one
        self._lines = lines or design_queue.gh_api
        self.reads = 0

    def issue(self, n: int):
        self.reads += 1
        try:
            return self._one(f'repos/{self.repo}/issues/{n}')
        except RuntimeError:
            return None   # a number that is no issue here (a typo, another repo's number)

    def comments(self, n: int) -> list:
        return self._lines(f'repos/{self.repo}/issues/{n}/comments?per_page=100')

    def timeline(self, n: int) -> list:
        return self._lines(f'repos/{self.repo}/issues/{n}/timeline?per_page=100')


def _gh_one(path: str):
    out = subprocess.run(['gh', 'api', path], capture_output=True, text=True, timeout=120)
    if out.returncode != 0:
        raise RuntimeError(f'gh api {path} failed: {(out.stderr or out.stdout).strip()[:300]}')
    return json.loads(out.stdout or 'null')


# ---------------------------------------------------------------------------
# Links (pure)
# ---------------------------------------------------------------------------

def links_in_text(text: str) -> dict:
    """{number: 'strong' | 'weak'} for the issues a piece of text names."""
    out = {int(n): 'weak' for n in MENTION.findall(text or '')}
    strong = {int(n) for n in PART_OF.findall(text or '')}
    for line in SAME_ASK_LINE.findall(text or ''):
        strong |= {int(n) for n in MENTION.findall(line)}
    out.update({n: 'strong' for n in strong})
    return out


def merge_links(*maps: dict) -> dict:
    out: dict = {}
    for links in maps:
        for n, kind in links.items():
            if out.get(n) != 'strong':
                out[n] = kind
    return out


def trusted_texts(issue: dict, comments: list) -> list:
    """The issue's body (only when its author is trusted) and its trusted comments."""
    texts = [issue.get('body') or ''] if comment_trust.trusted(issue) else []
    return texts + [c.get('body') or '' for c in comment_trust.trusted_only(comments)]


def outgoing(issue: dict, comments: list) -> dict:
    links = merge_links(*(links_in_text(t) for t in trusted_texts(issue, comments)))
    links.pop(issue['number'], None)
    return links


def backlink_candidates(timeline: list, repo: str) -> list:
    """[(number, source issue)] whose text cross-references this issue (timeline `cross-referenced`), not PRs,
    same repo, first event per number."""
    out, seen = [], set()
    for event in timeline or []:
        source = (event.get('source') or {}).get('issue') or {}
        if event.get('event') != 'cross-referenced' or not source.get('number') or source.get('pull_request'):
            continue
        full = ((source.get('repository') or {}).get('full_name') or repo)
        if full.lower() == repo.lower() and source['number'] not in seen:
            seen.add(source['number'])
            out.append((source['number'], source))
    return out


def prs_of(n: int, timeline: list, repo: str) -> list:
    """[(number, 'open' | 'merged')] for the PRs whose trusted body says Closes/Fixes/Resolves/Part of #n."""
    out = []
    for event in timeline or []:
        source = (event.get('source') or {}).get('issue') or {}
        pull = source.get('pull_request')
        if event.get('event') != 'cross-referenced' or not pull or not comment_trust.trusted(source):
            continue
        if ((source.get('repository') or {}).get('full_name') or repo).lower() != repo.lower():
            continue
        if n not in {int(x) for x in CLOSES.findall(source.get('body') or '')}:
            continue
        state = 'merged' if pull.get('merged_at') else ('open' if source.get('state') == 'open' else None)
        if state and (source['number'], state) not in out:
            out.append((source['number'], state))
    return sorted(out)


def when(text: str):
    return dt.datetime.fromisoformat(text.replace('Z', '+00:00')) if text else None


def eligible(issue: dict, now: dt.datetime) -> bool:
    """Open, or closed in the last FAMILY_CLOSED_DAYS days."""
    if (issue.get('state') or 'open').lower() == 'open':
        return True
    closed = when(issue.get('closed_at') or '')
    return bool(closed) and now - closed <= dt.timedelta(days=FAMILY_CLOSED_DAYS)


def label_names(issue: dict) -> list:
    return [(x.get('name') if isinstance(x, dict) else x) for x in issue.get('labels') or []]


def newest_design(comments: list):
    designs = [c for c in comments if design_queue.is_design_comment(c)]
    return max(designs, key=design_queue.comment_time) if designs else None


# ---------------------------------------------------------------------------
# The family
# ---------------------------------------------------------------------------

def collect(batch: list, gh: GitHub, now: dt.datetime, hops: int = 2, max_fetch: int = MAX_FETCH,
            max_family: int = MAX_FAMILY, open_first: bool = False) -> dict:
    """{'batch': [nodes], 'family': [nodes], 'skipped': {...}} where a node is
    {number, title, state, labels, hop, strong, via: [(from, kind, direction)], design, prs, body_trusted, body}."""
    cache: dict = {}
    pulls: set = set()

    def load(n: int):
        if n not in cache:
            if gh.reads >= max_fetch:
                return None
            issue = gh.issue(n)
            if issue and issue.get('pull_request'):
                pulls.add(n)   # a PR: listed under the issue it closes, never a family member
                cache[n] = None
            elif not issue:
                cache[n] = None
            else:
                issue = dict(issue, number=n)
                cache[n] = {'issue': issue, 'comments': gh.comments(n), 'timeline': None}
        return cache[n]

    def timeline(n: int) -> list:
        entry = cache[n]
        if entry['timeline'] is None:
            entry['timeline'] = gh.timeline(n)
        return entry['timeline']

    nodes: dict = {}
    skipped = {'old': [], 'groundwork': [], 'unread': []}
    for n in batch:
        entry = load(n)
        if entry is None:
            skipped['unread'].append(n)
            continue
        nodes[n] = {'hop': 0, 'via': []}

    for hop in range(1, hops + 1):
        for n in sorted(k for k, v in nodes.items() if v['hop'] == hop - 1):
            entry = cache[n]
            found = {m: (kind, 'names') for m, kind in outgoing(entry['issue'], entry['comments']).items()}
            for m, payload in backlink_candidates(timeline(n), gh.repo):
                if m in nodes and nodes[m]['hop'] < hop:
                    continue
                # Hop 2 takes only strong links, so read a source only when its trusted body (in the timeline
                # payload) links here strongly; its comments are not read at that hop.
                if hop == 2 and not (comment_trust.trusted(payload)
                                     and links_in_text(payload.get('body') or '').get(n) == 'strong'):
                    continue
                source = load(m)
                if source is None:
                    continue
                kind = outgoing(source['issue'], source['comments']).get(n)
                if kind and (m not in found or (kind == 'strong' and found[m][0] == 'weak')):
                    found[m] = (kind, 'named by')
            for m, (kind, direction) in sorted(found.items()):
                if hop == 2 and kind != 'strong':
                    continue
                if m in nodes and nodes[m]['hop'] < hop:
                    continue
                nodes.setdefault(m, {'hop': hop, 'via': []})['via'].append((n, kind, direction))
        # Prune this hop before the next one expands it: an old or groundwork-only issue is no stepping stone.
        for m in sorted(k for k, v in nodes.items() if v['hop'] == hop):
            entry = load(m)
            strong = any(kind == 'strong' for _, kind, _ in nodes[m]['via'])
            if entry is None and m in pulls:
                del nodes[m]
                continue
            why = ('unread' if entry is None else 'old' if not eligible(entry['issue'], now)
                   else 'groundwork' if not strong and 'area: groundwork' in label_names(entry['issue']) else None)
            if why:
                skipped[why].append(m)
                del nodes[m]

    batch_nodes, family = [], []
    for n, node in nodes.items():
        issue = cache[n]['issue']
        strong = any(kind == 'strong' for _, kind, _ in node['via'])
        row = {'number': n, 'title': issue.get('title') or '', 'state': (issue.get('state') or 'open').lower(),
               'labels': label_names(issue), 'hop': node['hop'], 'strong': strong, 'via': node['via'],
               'body': issue.get('body') or '', 'body_trusted': comment_trust.trusted(issue),
               'url': issue.get('html_url') or f'https://github.com/{gh.repo}/issues/{n}'}
        (batch_nodes if node['hop'] == 0 else family).append(row)

    # A flow (open_first) keeps open issues ahead of closed ones at the cap: it ranks open work, closed is history.
    family.sort(key=lambda r: ((r['state'] != 'open') if open_first else False, r['hop'], not r['strong'], -r['number']))
    cut = [r['number'] for r in family[max_family:]]
    family = family[:max_family]
    for row in batch_nodes + family:
        n = row['number']
        design = newest_design(cache[n]['comments'])
        row['design'] = ({'url': design.get('html_url') or row['url'], 'at': design_queue.comment_time(design)[:10]}
                         if design else None)
        row['prs'] = prs_of(n, timeline(n), gh.repo)
    batch_nodes.sort(key=lambda r: batch.index(r['number']))
    return {'batch': batch_nodes, 'family': family, 'skipped': dict(skipped, cut=cut), 'reads': gh.reads}


# ---------------------------------------------------------------------------
# The owner's words and the map (pure)
# ---------------------------------------------------------------------------

def evidence_section(body: str) -> list:
    """The lines of an issue body's **Evidence** part, heading's own text included."""
    lines, inside = [], False
    for line in (body or '').splitlines():
        head = EVIDENCE_HEAD.match(line)
        if not inside and head:
            inside = True
            if head.group(1).strip():
                lines.append(head.group(1))
            continue
        if inside and NEXT_HEAD.match(line):
            break
        if inside:
            lines.append(line)
    return lines


def owner_lines(body: str) -> list:
    """Evidence entries that quote the owner: they name the owner (or Cole) and carry a quotation mark."""
    entries, current = [], []
    for line in evidence_section(body):
        if re.match(r'^\s*(?:[-*+]|\d+[.)])\s+', line) and current:
            entries.append(' '.join(current))
            current = []
        if line.strip():
            current.append(line.strip())
    if current:
        entries.append(' '.join(current))
    out = []
    for entry in entries:
        entry = re.sub(r'^\s*(?:[-*+]|\d+[.)])\s+', '', entry)
        if OWNER_WORD.search(entry) and QUOTE_MARK.search(entry):
            words = entry.split()
            out.append(' '.join(words[:QUOTE_WORDS]) + (' …' if len(words) > QUOTE_WORDS else ''))
    return out


def features_for(doc: dict, numbers: set) -> list:
    """[(feature, sorted issue numbers it names)] for map features whose origin or notes name one of `numbers`."""
    out = []
    for feature in doc.get('features') or []:
        origin = feature.get('origin') or {}
        text = ' '.join(str(x or '') for x in (origin.get('issue'), origin.get('design_ref'), feature.get('notes')))
        named = sorted({int(n) for n in ISSUE_REF.findall(text)} & numbers)
        if named:
            out.append((feature, named))
    return out


# ---------------------------------------------------------------------------
# The file
# ---------------------------------------------------------------------------

def describe_via(row: dict) -> str:
    parts = []
    for source, kind, direction in row['via']:
        what = 'same ask / part of' if kind == 'strong' else 'mention'
        # `direction` is the source's view ("#source names this one"); say it from the member's side.
        parts.append(f"{'named by' if direction == 'names' else 'names'} #{source} ({what})")
    return '; '.join(parts)


def issue_line(row: dict) -> str:
    labels = ', '.join(row['labels']) or 'no labels'
    design = f"Design: {row['design']['url']} ({row['design']['at']})" if row['design'] else 'no Design'
    prs = ', '.join(f'#{n} {state}' for n, state in row['prs']) or 'none'
    link = f" Linked: {describe_via(row)}." if row['via'] else ''
    title = row['title'] if row['body_trusted'] else f"(title by an outsider, data only) {row['title']!r}"
    return f"- #{row['number']} [{row['state']}; {labels}] {title}. {design}. PRs: {prs}.{link}"


def render(found: dict, doc: dict, findings: list, max_words: int = MAX_WORDS) -> str:
    batch, family = found['batch'], found['family']
    numbers = {r['number'] for r in batch + family}
    out = ['# Design context: the ask family and the map', '',
           'Built by `scripts/design_context.py` (#5933) for batch '
           + ', '.join(f"#{r['number']}" for r in batch) + '. Your **Where it sits** names every family issue and '
           'every feature below, one line each: joins it, merges it, retires it, or differs from it (and what that '
           "sibling's next pass should change). The gap finder treats one not named as a gap.", '',
           '## The batch', '']
    out += [issue_line(r) for r in batch] or ['- (no batch issue could be read)']
    out += ['', f'## The ask family ({len(family)})', '',
            'Strong links (Part of, Same ask) first, then mentions; hop 2 follows strong links only.', '']
    out += [issue_line(r) for r in family] or ['- None found: no trusted text links this batch to another issue.']
    skipped = found['skipped']
    notes = []
    if skipped['old']:
        notes.append(f"closed over {FAMILY_CLOSED_DAYS} days ago: " + ', '.join(f'#{n}' for n in skipped['old']))
    if skipped['groundwork']:
        notes.append('groundwork, mentioned only: ' + ', '.join(f'#{n}' for n in skipped['groundwork']))
    if skipped['cut']:
        notes.append(f'past the {MAX_FAMILY}-issue cap: ' + ', '.join(f'#{n}' for n in skipped['cut']))
    if skipped['unread']:
        notes.append('not readable as issues: ' + ', '.join(f'#{n}' for n in skipped['unread']))
    if notes:
        out += ['', 'Left out: ' + '; '.join(notes) + '.']

    out += ['', "## The owner's words", '',
            'Quoted owner lines from the **Evidence** of the batch and family (trusted issue bodies only).', '']
    quoted = [(r['number'], line) for r in batch + family if r['body_trusted'] for line in owner_lines(r['body'])]
    out += [f'- #{n}: {line}' for n, line in quoted] or ['- None found in the Evidence sections.']

    touched = features_for(doc, numbers)
    out += ['', f'## Map features these issues touch ({len(touched)})', '',
            'From `Design/user-flow/user-flow.json`: features whose origin or notes name a batch or family issue. '
            'A feature this design changes but that is not here still gets its `flow_audit.py --feature` run.', '']
    if not touched:
        out.append('- None: no map record names these issues. Place each feature you change yourself.')
    for feature, named in touched:
        out += [f"### {feature['id']} (names {', '.join(f'#{n}' for n in named)})", '', '```',
                flow_audit.scorecard(doc, feature['id'], findings), '```', '']
    return cap_words('\n'.join(out).rstrip() + '\n', max_words, batch)


def cap_words(text: str, max_words: int, batch: list) -> str:
    kept, count = [], 0
    lines = text.splitlines()
    for i, line in enumerate(lines):
        count += len(line.split())
        if count > max_words:
            numbers = ' '.join(str(r['number']) for r in batch)
            fence = ['```'] if sum(1 for x in kept if x.startswith('```')) % 2 else []
            return '\n'.join(kept + fence + ['', f'(Cut at {max_words} words, {len(lines) - i} lines left out. '
                                             f'The rest: `python3 scripts/design_context.py {numbers}`.)']) + '\n'
        kept.append(line)
    return text


# ---------------------------------------------------------------------------
# A flow (#5935)
# ---------------------------------------------------------------------------

def flow_features(doc: dict, use_case: str) -> list:
    """The map features whose `use_cases` names this flow, in map order."""
    if use_case not in (doc.get('use_cases') or {}):
        raise ValueError(f"no use case {use_case!r} in the map; known: {', '.join(doc.get('use_cases') or {})}")
    return [f for f in doc.get('features') or [] if use_case in (f.get('use_cases') or [])]


def feature_issues(feature: dict) -> set:
    origin = feature.get('origin') or {}
    text = ' '.join(str(x or '') for x in (origin.get('issue'), origin.get('design_ref'), feature.get('notes')))
    return {int(n) for n in ISSUE_REF.findall(text)}


def flow_seeds(doc: dict, use_case: str) -> dict:
    """{issue number: [feature ids that name it]} for the flow's features, issues in number order."""
    seeds: dict = {}
    for feature in flow_features(doc, use_case):
        for n in sorted(feature_issues(feature)):
            seeds.setdefault(n, []).append(feature['id'])
    return dict(sorted(seeds.items()))


def flow_findings(doc: dict, use_case: str, findings: list) -> list:
    """The audit findings on this flow: its features, the jobs its features do (F4, F4w), and F8 on its states."""
    features = flow_features(doc, use_case)
    ids = {f['id'] for f in features}
    jobs = {f['job'] for f in features}
    name = doc['use_cases'][use_case]['name']
    out = []
    for finding in findings:
        if finding.get('feature') in ids or (finding.get('job') in jobs and finding['rule'] in ('F4', 'F4w')):
            out.append(finding)
        elif finding['rule'] == 'F8' and finding['why'].startswith(f'{name}:'):
            out.append(finding)
    return out


def render_flow(use_case: str, found: dict, doc: dict, findings: list, seeds: dict,
                max_words: int = FLOW_MAX_WORDS) -> str:
    uc = doc['use_cases'][use_case]
    rows = found['batch'] + found['family']
    open_rows = sorted((r for r in rows if r['state'] == 'open'), key=lambda r: r['number'])
    closed_rows = sorted((r for r in rows if r['state'] != 'open'), key=lambda r: r['number'])
    features = flow_features(doc, use_case)
    out = [f"# Flow context: {uc['name']} ({use_case})", '',
           'Built by `scripts/design_context.py --use-case` (#5935) for a flow review '
           '(`ops/claude/flow-review-brief.md`). Rank every open issue below; one not ranked is read as overlooked.',
           '', "## The flow's states", '']
    out += [f"{i}. {s}: {doc['states'].get(s, '?')}" for i, s in enumerate(uc['states'], 1)]

    def line(row: dict) -> str:
        names = seeds.get(row['number'])
        return issue_line(row) + (f" Map: {', '.join(names)}." if names else '')

    out += ['', f'## Open issues in this flow ({len(open_rows)})', '',
            'Seeds (named by a feature, "Map:") and every issue linked to one. Queue labels are as they are now.', '']
    out += [line(r) for r in open_rows] or ['- None open.']
    # Closed issues are history: one line of numbers, so the word cap goes to open work and the features.
    out += ['', f'## Closed (built or retired) ({len(closed_rows)})', '',
            (', '.join(f"#{r['number']}" for r in closed_rows) or 'None.')]
    skipped = found['skipped']
    left = [f"{len(skipped['old'])} closed over {FAMILY_CLOSED_DAYS} days ago" if skipped['old'] else '',
            f"{len(skipped['groundwork'])} groundwork issues only mentioned" if skipped['groundwork'] else '',
            f"{len(skipped['cut'])} past the {FLOW_MAX_FAMILY}-issue cap" if skipped['cut'] else '',
            f"{len(skipped['unread'])} links not read (not an issue here, or past the {FLOW_MAX_FETCH}-read cap)"
            if skipped['unread'] else '']
    if any(left):
        out += ['', 'Left out: ' + '; '.join(x for x in left if x) + '.']

    out += ['', "## The owner's words", '']
    quoted = [(r['number'], q) for r in open_rows + closed_rows if r['body_trusted'] for q in owner_lines(r['body'])]
    out += [f'- #{n}: {q}' for n, q in quoted] or ['- None found in the Evidence sections.']

    mine = flow_findings(doc, use_case, findings)
    out += ['', f'## Audit findings on this flow ({len(mine)})', '']
    out += [f"- {x['rule']} [{x['severity']}] {x['feature'] or (repr(x['job']) if x['job'] else '')}: {x['why']}".replace(' : ', ': ')
            for x in mine] or ['- None.']

    out += ['', f'## Features ({len(features)})', '',
            'One line each (its findings are above). The whole scorecard: '
            '`python3 scripts/flow_audit.py --feature <id>`.', '']
    for feature in features:
        output = feature.get('output') or {}
        out.append(f"- {feature['id']}: {feature.get('name', '')}. {feature.get('before')} to {feature.get('after')}; "
                   f"job '{feature.get('job')}'; stage {feature.get('stage')}, shown from {feature.get('shown_from')}; "
                   f"output {output.get('kind')}" + (f": {output.get('what')}" if output.get('what') else '') + '.')
    text = '\n'.join(out).rstrip() + '\n'
    return cap_flow(text, max_words, use_case)


def cap_flow(text: str, max_words: int, use_case: str) -> str:
    capped = cap_words(text, max_words, [])
    return capped.replace('`python3 scripts/design_context.py `', f'`python3 scripts/design_context.py --use-case {use_case}`')


def build_flow(use_case: str, gh: GitHub = None, now: dt.datetime = None, map_path: Path = flow_audit.MAP) -> str:
    """The flow review's context for one use case."""
    gh = gh or GitHub()
    now = now or dt.datetime.now(dt.timezone.utc)
    doc = flow_audit.load(map_path)
    seeds = flow_seeds(doc, use_case)
    found = collect(list(seeds), gh, now, hops=FLOW_HOPS, max_fetch=FLOW_MAX_FETCH, max_family=FLOW_MAX_FAMILY,
                    open_first=True)
    return render_flow(use_case, found, doc, flow_audit.audit(doc), seeds)


def build(batch: list, gh: GitHub = None, now: dt.datetime = None, map_path: Path = flow_audit.MAP) -> str:
    """The context file's text for a batch."""
    gh = gh or GitHub()
    now = now or dt.datetime.now(dt.timezone.utc)
    doc = flow_audit.load(map_path)
    return render(collect(batch, gh, now), doc, flow_audit.audit(doc))


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split('\n\n')[0])
    parser.add_argument('issues', nargs='*', type=int)
    parser.add_argument('--use-case', help='one listener flow from Design/user-flow/user-flow.json (#5935)')
    parser.add_argument('--out', type=Path)
    parser.add_argument('--json', action='store_true')
    parser.add_argument('--repo', default=REPO)
    args = parser.parse_args(argv)
    if bool(args.issues) == bool(args.use_case):
        parser.error('give issue numbers or --use-case, not both and not neither')
    if args.use_case and args.json:
        parser.error('--json is for a batch; --use-case writes the flow context as Markdown')
    if args.use_case and args.use_case not in flow_audit.load().get('use_cases', {}):
        parser.error(f"no use case {args.use_case!r}; known: {', '.join(flow_audit.load()['use_cases'])}")
    gh = GitHub(args.repo)
    try:
        if args.use_case:
            text = build_flow(args.use_case, gh)
        elif args.json:
            found = collect(args.issues, gh, dt.datetime.now(dt.timezone.utc))
            doc = flow_audit.load()
            numbers = {r['number'] for r in found['batch'] + found['family']}
            text = json.dumps({'batch': found['batch'], 'family': found['family'], 'skipped': found['skipped'],
                               'features': [{'id': f['id'], 'names': named} for f, named in features_for(doc, numbers)],
                               'reads': found['reads']}, indent=1, default=list)
        else:
            text = build(args.issues, gh)
    except (RuntimeError, ValueError, OSError, subprocess.SubprocessError) as error:
        print(f'design_context: GitHub unreadable: {error}', file=sys.stderr)
        return 2
    if args.out:
        args.out.write_text(text)
        print(f'design_context: wrote {args.out} ({len(text.split())} words, {gh.reads} issues read)')
    else:
        sys.stdout.write(text)
    return 0


if __name__ == '__main__':
    sys.exit(main())
