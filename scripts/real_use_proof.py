#!/usr/bin/env python3
"""Real-use proof: a listener-facing issue closes only after someone ran it the way a listener would (#4979).

Owner call 2026-11-22, after Apple Podcasts share links (#4783) were his top priority for two days: two web fixes
merged after fixture-only tests in desktop Chrome, the app's sender side was never touched, the issue was parked as
"needs the owner's phone data", and his real link still failed. Nothing asked whether anyone had used the real thing.

What counts as proof is a record, written as a PR-body section or a comment on the issue or the PR by someone the lane
trusts (scripts/comment_trust.py):

    **Real-use proof**
    Real input: the link, file or screen a listener has (a real Apple Podcasts share URL, not a fixture)
    Path: every hop from where the listener starts to where they see or hear the result
    Steps: what was done, in order
    Result: PASS - what was seen (or FAIL - what was seen)
    Commit: the commit it ran on (7 or more hex digits)

or, for work with no listener surface, one line `Real-use proof waived: <reason in three words or more>`. The newest
record decides, so a later FAIL undoes an earlier PASS. docs/workstreams/real-use-proof.md has the longer text.

Three uses, one reading of that record:
  scripts/merge_policy.py   holds a PR whose body says `Closes #N` for a listener-facing issue with no valid proof.
  --issue N [--pr M]        exit 0 when issue N (plus PR M, the one that closed it) holds a proof or a waiver.
  --sweep [--apply]         issues closed as completed from 2026-11-23 in a listener-facing area with no proof; with
                            --apply it reopens each with a comment. Run by the hourly dispatch.
  --parked [--json]         open `bug` or `found-on-phone` issues parked on `needs-owner` with neither an
                            **Owner check** nor a **Repro attempt** comment (rule: a repro attempt comes before "needs
                            the owner's phone or data").

Stdlib only, Python 3.9-compatible. Exit 0 whatever the sweep found; 2 when a read failed.
"""
from __future__ import annotations

import argparse
import datetime as dt
import json
import re
import subprocess
import sys
from pathlib import Path
from typing import Callable, Optional

sys.path.insert(0, str(Path(__file__).resolve().parent))
import comment_trust  # noqa: E402

FLOOR = '2026-11-23'   # the sweep never reopens an issue closed before the rule took effect (the day after the owner's call)
FIELDS = ('real input', 'path', 'steps', 'result', 'commit')
NOT_LISTENER_AREA = 'area: groundwork'   # the one area that is not a listener's: every other label, or none, is listener-facing
MARKER = '<!-- real-use-proof-sweep -->'
REPRO_FIELDS = ('tried', 'result')
FUTURE = '9999-12-31T23:59:59Z'   # an unmerged PR's body: the newest thing there is
GRACE = dt.timedelta(minutes=30)   # the sweep leaves an issue alone this long after it closes: the proof may be a minute behind
SWEEP_COMMENT_WITHIN = dt.timedelta(minutes=2)   # the sweep reopens, then comments
SHIPPED_AREAS = ('App/', 'Packages/', 'Contracts/')   # notes under these ship in the app, so they are not just notes

START = re.compile(r'^[ \t#*_-]*real[- ]use proof[ \t*_]*:?[ \t*_]*$', re.I)
WAIVER = re.compile(r'^[ \t#*_-]*real[- ]use proof[ \t*_]+(?:waived|not needed)[ \t*_]*[:—–-][ \t*_]*(\S.*?)[ \t*_]*$', re.I)
FIELD = re.compile(r'^[ \t*_-]*(real input|path|steps|result|commit|issue)[ \t*_]*:[ \t*_]*(.*?)[ \t*_]*$', re.I)
REPRO_START = re.compile(r'^[ \t#*_-]*repro attempt[ \t*_]*:?[ \t*_]*$', re.I)
REPRO_FIELD = re.compile(r'^[ \t*_-]*(tried|result|needs from owner)[ \t*_]*:[ \t*_]*(.*?)[ \t*_]*$', re.I)
HEADING = re.compile(r'^[ \t]*(?:#{1,6}[ \t]|\*\*[^*\n:]+\*\*[ \t]*$)')   # a # heading, or a line that is only bold text
LIST_ITEM = re.compile(r'^[ \t]*(?:[-*+]|\d+[.)])[ \t]')
OWNER_PASS = re.compile(r'^[ \t#*_-]*owner pass on phone pass\b', re.I)   # scripts/daily-phone-plan's close comment: his own phone is the strongest proof
OWNER_CHECK = re.compile(r'^[ \t>#*_-]*owner check(?![ \t*_:]*(?:not|none|n/a)\b)\b', re.I | re.M)
PLACEHOLDER = re.compile(r'^(?:tbd|todo|n/?a|none|nothing|-+|\.{2,}|…)$', re.I)
ANGLE = re.compile(r'<[^<>\n]+>')   # an unfilled template slot such as <what you observed>
FIXTURE = re.compile(r'\b(?:fixtures?|mocks?|mocked|stubs?|stubbed|fake|synthetic|simulated|canned|hand-?written|sample|test data)\b|\bfixtures?/', re.I)
NEGATION = re.compile(
    r'\b(?:not|no|never|neither|nor|none of|isn\'t|wasn\'t|aren\'t|weren\'t|instead of|rather than|without)\b[^.\n]{0,25}$', re.I)
# Words the record quotes, such as the app's own text ("Sent <name> to Spoken Margins."), are not template slots (#5684).
QUOTED = re.compile(r'"[^"\n]*"|\u201c[^\u201d\n]*\u201d|`[^`\n]*`')
CONTRADICTION = re.compile(r'\b(?:but|however|except|fails?|failed|failing|broken|not working)\b', re.I)
FENCE = re.compile(r'^[ \t]*(```|~~~).*?^[ \t]*\1[ \t]*$', re.M | re.S)
COMMENT = re.compile(r'<!--.*?-->', re.S)
CODE_SPAN = re.compile(r'`[^`\n]*`')
QUOTE = re.compile(r'^[ \t]*>.*$', re.M)

# GitHub's closing keywords, as scripts/pr_issue_link.py reads them; a test keeps the keyword list equal.
CLOSING = re.compile(
    r'\b(?:close[sd]?|fix(?:e[sd])?|resolve[sd]?)[ \t]*:?[ \t]+'
    r'(?:#(?P<n>\d+)|(?P<slug>[\w.-]+/[\w.-]+)#(?P<sn>\d+)|https://github\.com/(?P<url>[\w.-]+/[\w.-]+)/issues/(?P<un>\d+))', re.I)


class Entry:
    """One record found in a text: a proof (fields) or a waiver (reason). pr_side: it came from a PR, not the issue."""

    def __init__(self, kind: str, fields: Optional[dict] = None, reason: str = '', pr_side: bool = False):
        self.kind, self.fields, self.reason, self.pr_side = kind, fields or {}, reason, pr_side
        self.repeated: list[str] = []   # fields that appear twice in one record: which one counts is unclear, so it is held


class Verdict:
    """status: proved, waived, invalid (a record that fails its own rules), none (no record at all)."""

    def __init__(self, status: str, problems: Optional[list] = None, commit: str = ''):
        self.status, self.problems, self.commit = status, problems or [], commit

    @property
    def ok(self) -> bool:
        return self.status in ('proved', 'waived')


def visible(text: Optional[str]) -> str:
    """The text a reader sees as the author's own words: no code fences, HTML comments or quoted lines. A record or a
    closing keyword in one of those is a template, a note or someone else's words, not a claim."""
    return QUOTE.sub('', COMMENT.sub('', FENCE.sub('', (text or '').replace('\r\n', '\n').replace('\r', '\n'))))


def parse(text: Optional[str], pr_side: bool = False) -> list[Entry]:
    """Every proof record and waiver in <text>, in order. A record runs to the next heading or the next record."""
    entries: list[Entry] = []
    current: Optional[Entry] = None
    last = ''
    blank = False
    for line in visible(text).splitlines():
        if not line.strip():
            blank = True
            continue
        if OWNER_PASS.match(line):
            current = None
            entries.append(Entry('owner_pass', pr_side=pr_side))
            continue
        waiver = WAIVER.match(line)
        if waiver:
            current = None
            entries.append(Entry('waiver', reason=waiver.group(1), pr_side=pr_side))
            continue
        if START.match(line):
            current = Entry('proof', pr_side=pr_side)
            entries.append(current)
            last = ''
            blank = False
            continue
        if current is None:
            continue
        if HEADING.match(line):
            current = None
            continue
        field = FIELD.match(line)
        if field:
            name = field.group(1).lower()
            if name in current.fields:
                last = ''
                if name not in current.repeated:
                    current.repeated.append(name)   # held in problems_of: a PASS then a later FAIL line must not pass
            else:
                last = name
                current.fields[name] = field.group(2)
        elif last and (not blank or LIST_ITEM.match(line)):
            current.fields[last] = (current.fields[last] + '\n' + line.strip()).strip()
        else:
            last = ''   # a paragraph after a blank line is not part of the field above it
        blank = False
    return entries


def _empty(value: str) -> bool:
    return not value.strip() or bool(PLACEHOLDER.match(value.strip().replace('`', '')))


def _label(name: str) -> str:
    return 'Real input' if name == 'real input' else name.title()


# A packet from docs/sharing-test-kit counts as a friend's packet for an app sharing flow (Cole, 2026-12-02). Once a
# proof names the kit packet (its file name or the kit's path), only the kit's own words are taken out before the
# fixture words are looked for: that name, that path, and the kit's own sender labels from kit.json ("Ada (synthetic
# test)"). Any other fixture word, quoted or not, still counts (#5709 audit on b425331).
KIT_PACKET = re.compile(r'(?:docs/)?sharing-test-kit\b|\bkit-\d+[\w-]*\.spokenmargins\b', re.I)
KIT_FILE = Path(__file__).resolve().parent.parent / 'docs' / 'sharing-test-kit' / 'kit.json'


def _kit_senders() -> list[str]:
    try:
        packets = json.loads(KIT_FILE.read_text(encoding='utf-8')).get('packets', {})
    except (OSError, ValueError):
        return []
    entries = packets.values() if isinstance(packets, dict) else packets
    return sorted({e['sender'] for e in entries if isinstance(e, dict) and isinstance(e.get('sender'), str)}, key=len, reverse=True)


KIT_SENDERS = _kit_senders()


def _blank(match: re.Match) -> str:
    """Words taken out of a line are blanked to as many spaces, never shortened: the NEGATION scan reads distances, so a
    shorter line would let a "not" before the words reach a fixture word after them (#6261 audit on aa9c9c3)."""
    return ' ' * len(match.group(0))


def _without_kit_packet(value: str) -> str:
    if not KIT_PACKET.search(value):
        return value
    for sender in KIT_SENDERS:
        value = re.sub(r'["“]?' + re.escape(sender) + r'["”]?', _blank, value, flags=re.I)
    return KIT_PACKET.sub(_blank, value)


# The app's own words can hold a fixture word: the first-run coach's button is "Try it on a sample page" (#6247, from
# #6145's proof). A quoted phrase that is, word for word, a string in the app's or the web listener's own sources is
# taken out before the fixture words are looked for, but only when:
#   - its only fixture word is "sample", the one such word the app's labels use. Source strings that hold "synthetic",
#     "fixture", "fake" and the rest name test data ("A friend (synthetic)", "Web fixture"), so those never pass; and
#   - it is not a label that brings the app's built-in sample in ("Reset Library and Load Sample", "Add Sample
#     Source", "Sample added"): those name the sample as the input, so they still count; and
#   - it is not a label that offers the sample itself, with "sample" as its last word ("Yours, or a sample"); and
#   - outside its quotes the line still names a real link, a real file or the screen it was used on (the share sheet,
#     the coach, Safari, a test iPhone), so a label alone never stands for a real input.
# Any other fixture word, quoted or not, still counts (#5709).
ROOT = Path(__file__).resolve().parent.parent
APP_TEXT_DIRS = ('App', 'Packages', 'Web/src')
APP_TEXT_SUFFIXES = {'.swift': 'swift', '.ts': 'ts', '.tsx': 'ts'}
STRING_LITERAL = {
    'swift': re.compile(r'"((?:[^"\\\n]|\\.)*)"'),
    'ts': re.compile(r'"((?:[^"\\\n]|\\.)*)"|\'((?:[^\'\\\n]|\\.)*)\'|>([^<>{}\n]+)<'),
}
LOADS_SAMPLE = re.compile(r'\b(?:loads?|loaded|loading|add|adds|added|adding|reset|seed|seeds|seeded)\b', re.I)
OFFERS_SAMPLE = re.compile(r'\bsample\W*$', re.I)
# A host that is never a listener's: this machine, a bare IP address (a LAN or dev server such as 192.168.1.20:5173),
# the reserved example domains and their subdomains, and the reserved .test, .local, .invalid,
# .localhost, .example, .lan, .internal and .home.arpa names.
NOT_REAL_HOST = re.compile(
    r'^(?:localhost|[\d.]+|\[[\da-f:.]*\]|(?:[\w-]+\.)*example\.(?:com|org|net)|[\w.-]+\.(?:test|local|invalid|localhost|example|lan|internal|home\.arpa))(?::\d+)?$',
    re.I)
LINK = re.compile(r'\bhttps?://([\w.:\[\]-]+)', re.I)
REAL_SCREEN = re.compile(r'\b(?:screen|sheet|tab|coach|Safari|iPhone|iPad|simulator)\b', re.I)
REAL_FILE = re.compile(
    r'\b[\w()\[\] .,\'-]*\w\.(?:mp3|m4a|m4b|aac|wav|mp4|mov|pdf|epub|html?|docx?|txt|md|vtt|srt|rtf|spokenmargins|zip)\b', re.I)


LINE_COMMENT = re.compile(r'^[ \t]*(?://|\*|/\*).*$', re.M)
# A block comment starts a line or follows a space or punctuation, so "audio/*" inside a string is not one (it would
# otherwise swallow everything up to the next "*/").
BLOCK_COMMENT = re.compile(r'(?:^|(?<=[\s;,{}()]))/\*.*?\*/', re.S | re.M)


def _without_comments(source: str) -> str:
    """Swift or TypeScript source with its block comments and whole-line comments out (doc comments included), so a
    label is read only from code. A comment after code on the same line stays: telling it from a "//" inside a string
    needs a tokenizer."""
    return LINE_COMMENT.sub('', BLOCK_COMMENT.sub('', source))


def _label_key(text: str) -> str:
    return ' '.join(text.split()).strip(' .!?:;,…').casefold()


def _is_test_path(path: Path) -> bool:
    return (any(part.endswith('Tests') or part in ('tests', 'test', '__tests__', 'fixtures') for part in path.parts)
            or '.test.' in path.name or '.spec.' in path.name)


_APP_LABELS: Optional[frozenset] = None


def app_labels(root: Path = ROOT) -> frozenset:
    """Every string literal in the app's and the web listener's own sources (tests left out) whose only fixture word is
    "sample" and that reads as shown text (a capital first letter; lower-case strings such as the web listener's
    "sample runs past the file" are error and parser words, not labels), as `_label_key` keys. Read once per process."""
    global _APP_LABELS
    if _APP_LABELS is not None and root == ROOT:
        return _APP_LABELS
    found = set()
    for top in APP_TEXT_DIRS:
        base = root / top
        if not base.is_dir():
            continue
        for path in base.rglob('*'):
            kind = APP_TEXT_SUFFIXES.get(path.suffix)
            if not kind or _is_test_path(path.relative_to(root)) or {'node_modules', '.build', 'checkouts'} & set(path.parts):
                continue
            try:
                text = path.read_text(encoding='utf-8')
            except (OSError, UnicodeDecodeError):
                continue
            if not FIXTURE.search(text):
                continue
            text = _without_comments(text)
            for match in STRING_LITERAL[kind].finditer(text):
                literal = next((g for g in match.groups() if g), '')
                words = {m.group(0).casefold() for m in FIXTURE.finditer(literal)}
                if '\\(' in literal or words != {'sample'} or LOADS_SAMPLE.search(literal) or OFFERS_SAMPLE.search(literal):
                    continue
                literal = literal.strip()
                if len(literal) <= 120 and literal[:1].isupper():
                    found.add(_label_key(literal))
    labels = frozenset(found)
    if root == ROOT:
        _APP_LABELS = labels
    return labels


def _drop_app_labels(value: str, labels: frozenset) -> str:
    def drop(match: re.Match) -> str:
        return _blank(match) if _label_key(match.group(0)[1:-1]) in labels else match.group(0)
    return QUOTED.sub(drop, value)


# A file under one of this repository's own folders (docs/journeys.md, Contracts/fixtures/…) is not a listener's file;
# the sharing-test-kit packets are the one exception, and KIT_PACKET passes them on its own.
REPO_PATH = re.compile(r'\b(?:docs|Contracts|scripts|App|Packages|Web|Site|Design|ops|TestPlans|artifacts)/[\w./-]*', re.I)


def _names_real_file(value: str) -> bool:
    return bool(KIT_PACKET.search(value) or REAL_FILE.search(REPO_PATH.sub(_blank, value)))


def _names_real_link(value: str) -> bool:
    return any('.' in m.group(1) and not NOT_REAL_HOST.match(m.group(1).rstrip('.')) for m in LINK.finditer(value))


# A phrase in straight or curly double quotes is read as words someone wrote or the app shows, never as the real input.
# A `code span` is how a proof writes a link or a file name, so it stays (#6247 audit on 9f70554).
DOUBLE_QUOTED = re.compile(r'"[^"\n]*"|\u201c[^\u201d\n]*\u201d')


def _names_screen(value: str) -> bool:
    """A screen word that is not negated ("not on any screen" names none)."""
    return any(not NEGATION.search(value[:m.start()]) for m in REAL_SCREEN.finditer(value))


def _names_real_input(value: str, labels: frozenset = frozenset()) -> bool:
    """A real link, a real file or a named screen, read with the app's labels (in any quotes) and every double-quoted
    phrase taken out, so neither a label nor a quoted phrase supplies it. A link or file in a code span counts."""
    rest = DOUBLE_QUOTED.sub(' ', _drop_app_labels(value, labels))
    return bool(_names_real_link(rest) or _names_real_file(rest) or _names_screen(rest))


# The app ships a sample paper and a sample page, and an issue can be about one of them (#6902, a fault in the sample
# paper's Timeline): the sample is then the real thing to run. Two things must both hold (#6998):
#   - the issue's title starts with that sample ("The sample paper's ...", "The sample page ..."), or it
#     says the app itself froze or crashed while the listener scrolled, read or played one of the sample's own views
#     ("The app froze while scrolling the sample paper's Timeline", #7063). Only that shape: "Importing a PDF opens the
#     sample paper's Timeline" is about the listener's own input, as is any title or body that only mentions it; and
#   - the Real input says it is the app's: "the app's own sample paper" (or "built-in", "bundled" after "the app's").
#     "The built-in sample paper" alone does not: another app has one too.
# Only those words are taken out, so "a sample paper I wrote", another app's sample, the other kind of sample and any
# other fixture word on the line still count.
SHIPPED_SAMPLE_TITLE = re.compile(r'^\W*the (?:app[\'\u2019]s (?:own )?)?(?:(?:built-in|bundled) )?sample (paper|page)(?![\w-])', re.I)
SAMPLE_VIEW_TITLE = re.compile(r'^\W*the app (?:froze|freezes|hung|hangs|crashed|crashes|stalled|stalls) (?:while|when) '
                               r'(?:scrolling|reading|playing) the sample (paper|page)[\'\u2019]s (?:own )?'
                               r'(?:Timeline|Now|Margins|reader|player)\W*$', re.I)
SHIPPED_SAMPLE = r"\bthe app['\u2019]s(?: own)?(?: built-in| bundled)? sample {kind}(?![\w-])"


def _without_shipped_sample(value: str, title: str) -> str:
    title = title or ''
    about = SHIPPED_SAMPLE_TITLE.match(title) or SAMPLE_VIEW_TITLE.match(title)
    if not about:
        return value
    return re.sub(SHIPPED_SAMPLE.format(kind=about.group(1).lower()), _blank, value, flags=re.I)


# A test word is also tolerated in two places, and only beside another real input (#7084): the sample beside a real
# link, and "synthetic" inside a file's own title. Three audits showed that reading free prose for signs that an input
# was not used cannot be closed with more words to look for, so these exceptions read no prose at all. They apply only
# to a line that is only a list of inputs (_states_only_inputs): links, file names, a title right after a link or the
# sample, PLAIN_WORDS, lengths and sizes. No quoted span may hold a word of doubt (a negation, a failure, "made" and its
# kin, "test"). A line that says anything else, an error code included, is judged as before. Not caught: a failure
# written as the link's own title.
#   - "the app's own sample paper" (or page) written right beside a real link, with "and" or "plus" between them ("the
#     live article https://… ("title"), and the app's own sample paper"). The link is not in double quotes and not to
#     this project's repository. #7055's run.
#   - "synthetic" inside a quoted or `code` file name that reads as a title (four words or more, so `synthetic.pdf`
#     never passes, and no stand-in word such as "PDF" or "copy"), of a document or a recording (never a packet or a
#     zip), when the line also names a real link or another such file.
PLAIN_WORDS = frozenset("""a an the and plus also live real public article page link paper pdf pdfs file files recording
    episode in from on of its own app app's built-in bundled sample about one long scene h min kb mb""".split())
BARE_LINK = r'https?://[^\s,()"\u201c\u201d`]+'
ASIDE = r'(?:\s*(?:\([^()\n]*\)|"[^"\n]*"|\u201c[^\u201d\n]*\u201d))?'   # the title after a link or the sample
LINK_THEN = re.compile(rf'({BARE_LINK})`?{ASIDE}\s*,?\s*\b(?:and|plus)\s+(?:also\s+)?$', re.I)
THEN_LINK = re.compile(
    rf'{ASIDE}\s*,?\s*(?:and|plus)\s+(?:also\s+)?(?:(?:the|a) )?(?:(?:live|real) )?(?:(?:article|page|link) )?`?({BARE_LINK})', re.I)
NAMED_FILE = re.compile(r'[^/\n]*\.(?:pdf|epub|docx?|txt|md|rtf|mp3|m4a|m4b|aac|wav|mp4|mov)', re.I)
DOUBT = re.compile(
    r'\b(?:not|no|never|none|neither|nor|nothing|without|instead|rather|but|however|except|could|would|\w+n[\'\u2019]t|cannot|'
    r'fail\w*|broken|error\w*|unreachable|refused|offline|timed? out|404|'
    r'make|made|generated?|created?|renamed|written|wrote|produced|built(?!-in)|printed|exported|saved|hand-?made|dummy|placeholder|'
    r'stand-?in|test(?:s|ing)?)\b', re.I)
STAND_IN = re.compile(r'\bsynthetic\W+(?:\w+\W+)?(?:pdf|file|copy|version|document|recording|audio|clip)\b', re.I)
EXTENSION = re.compile(r'\.\w+(?=["\u201d`]$)')


TEST_WORD = re.compile(r'\btest(?:s|ing)?\b', re.I)


TITLE_SLOT = re.compile(rf'(?:{BARE_LINK}(?<![;:.])|\bsample (?:paper|page))\s*\(?\s*$', re.I)
AMOUNT = re.compile(r'\b[1-9][\d.]*\s*(?:h|min|kb|mb)\b', re.I)   # "about 1 h 20 min": any other number may be an error code
LIST_CHARS = re.compile(r"[a-z\s,;:.()'\-\u2013\u2014]*", re.I)


def _listener_link(value: str, match: re.Match) -> bool:
    """Whether the link <match> found in <value> (its group 1) is one a listener has."""
    link, start = match.group(1), match.start(1)
    quoted = any(q.start() < start < q.end() for q in DOUBLE_QUOTED.finditer(value))
    return _names_real_link(link) and 'spoken-margins' not in link.lower() and not quoted


def _states_only_inputs(value: str) -> bool:
    """Whether <value> holds nothing but a list of inputs. Every quoted span is a link, a file name or the title right
    after a link or the sample; every other character is a plain word, list punctuation or a length or size."""
    for span in QUOTED.finditer(value):
        inner = span.group(0)[1:-1]
        named = re.fullmatch(BARE_LINK, inner) or NAMED_FILE.fullmatch(inner)
        if DOUBT.search(inner) or not (named or TITLE_SLOT.search(value[:span.start()])):
            return False
    rest = AMOUNT.sub(' ', re.sub(BARE_LINK, ' ', QUOTED.sub(' ', value))).replace('\u2019', "'")
    if not LIST_CHARS.fullmatch(rest):
        return False
    return all(word.strip("'-").casefold() in PLAIN_WORDS for word in re.findall(r"[a-z][a-z'-]*", rest, re.I))


def _without_sample_beside_a_link(value: str) -> str:
    def drop(match: re.Match) -> str:
        before = LINK_THEN.search(value[:match.start()])
        after = THEN_LINK.match(value, match.end())
        if any(m and _listener_link(value, m) for m in (before, after)):
            return _blank(match)
        return match.group(0)
    return re.sub(SHIPPED_SAMPLE.format(kind='(?:paper|page)'), drop, value, flags=re.I)


def _without_synthetic_in_titles(value: str) -> str:
    # Whole quoted spans only, so the closing quote of one phrase never opens a "file name" of the prose after it.
    files = [m for m in QUOTED.finditer(value) if NAMED_FILE.fullmatch(m.group(0)[1:-1])]
    link = any(_listener_link(value, m) for m in re.finditer(f'({BARE_LINK})', value))
    if not link and not any(not FIXTURE.search(m.group(0)) and not TEST_WORD.search(m.group(0)) for m in files):
        return value
    for m in files:
        name = m.group(0)
        if len(name.split()) >= 4 and not STAND_IN.search(EXTENSION.sub(' ', name)):
            name = re.sub(r'\bsynthetic\b', _blank, name, flags=re.I)
            value = value[:m.start()] + name + value[m.end():]
    return value


def _fixture_problem(value: str, labels: Optional[frozenset] = None, title: str = '') -> bool:
    stated = value
    value = _without_shipped_sample(value, title)
    if FIXTURE.search(value):
        labels = app_labels() if labels is None else labels
        # Whether the line names a real link or file is read before the kit's own words come out (a kit packet is a
        # real file), and with the app's labels already out, so a label never stands for the real input it lacks.
        if labels and _names_real_input(value, labels):
            value = _drop_app_labels(value, labels)
    value = _without_kit_packet(value)
    if _states_only_inputs(stated):
        value = _without_synthetic_in_titles(_without_sample_beside_a_link(value))
    for match in FIXTURE.finditer(value):
        if not NEGATION.search(value[:match.start()]):
            return True
    return False


def commit_of(value: str) -> str:
    """The commit hash a Commit line starts with (after any quoting), or ''. Only the first word counts."""
    match = re.match(r'^(?:main\W+)?([0-9a-f]{7,40})\b', (value or '').strip().lstrip('`*_ '), re.I)
    return match.group(1).lower() if match else ''


def problems_of(fields: dict, repeated: Optional[list] = None, title: str = '') -> list[str]:
    """Why a proof record does not count, or [] when it does. <title> is the title of the issue it speaks for."""
    found = [f'its `{_label(name)}:` line appears twice; keep one value, or start a new record' for name in repeated or []]
    for name in FIELDS:
        if name not in fields:
            found.append(f'it has no `{_label(name)}:` line')
        elif _empty(fields[name]):
            found.append(f'its `{_label(name)}:` line is empty or a placeholder')
        elif ANGLE.search(QUOTED.sub('', fields[name])):
            found.append(f'its `{_label(name)}:` line still has a template slot like `<...>` to fill in')
    real = fields.get('real input', '')
    if real and _fixture_problem(real, title=title):
        hint = ''
        if re.search(r'\btest[- ]kit\b', real, re.I):
            hint = (' (for a docs/sharing-test-kit packet, name its file, such as `kit-1-episode-a.spokenmargins`, '
                    'and leave out "synthetic friend")')
        found.append('its Real input is a fixture, a mock, a sample or made-up data; use the real link, file or screen' + hint)
    result = fields.get('result', '').strip().lstrip('`*_ ')
    if result and not _empty(result):
        if re.match(r'^fail', result, re.I):
            found.append('its Result is FAIL: the run did not work')
        elif not re.match(r'^pass(?:ed)?(?![\w-])', result, re.I):
            found.append('its Result must start with PASS or FAIL')
        elif CONTRADICTION.search(result):
            found.append('its Result says PASS but also describes a failure or a "but"; say FAIL, or say what worked without it')
    commit = fields.get('commit', '')
    if commit.strip() and not _empty(commit) and not commit_of(commit):
        found.append('its Commit line must start with the commit hash (7 or more hex digits)')
    return found


def waiver_problem(reason: str) -> Optional[str]:
    words = [w.lower().strip('.,;:!') for w in reason.split()]
    real = [w for w in words if w and not PLACEHOLDER.match(w)]
    if len(set(real)) < 3 or len(reason) < 15:
        return 'the waiver gives no real reason (three different words, say why no listener sees this)'
    return None


def judge(entries: list[Entry], title: str = '') -> Verdict:
    """The newest record decides: a later FAIL undoes an earlier PASS, and a later waiver stands in for both. An
    `Owner PASS on phone pass` comment (the daily phone plan's close comment) is the owner's own run and proves it."""
    if not entries:
        return Verdict('none')
    last = entries[-1]
    if last.kind == 'waiver':
        problem = waiver_problem(last.reason)
        return Verdict('invalid', [problem]) if problem else Verdict('waived')
    if last.kind == 'owner_pass':
        return Verdict('proved')
    found = problems_of(last.fields, last.repeated, title)
    if found:
        return Verdict('invalid', found)
    return Verdict('proved', commit=commit_of(last.fields['commit']))


HUMAN_REPORT_LABELS = {'bug', 'found-on-phone', 'owner-asked', 'priority', 'needs-human-validation', 'agent-verify', 'validate-by-use'}


def listener_facing(labels) -> bool:
    """Whether an issue is a listener's. Any area label but `area: groundwork` says yes, and so does a groundwork label
    beside a product one. With no area label it depends on who wrote it: a `bug`, `found-on-phone`, `owner-asked` or
    validation label is a person's report about the app, so yes; an issue with none of those is a pipeline alarm that
    scripts open and close themselves (the "Main T3 failed" regression issue, "Merging has stalled"), so no. Triage
    sets the area within a day, and a listener's bug carries `bug` from the start."""
    names = {(label.get('name') if isinstance(label, dict) else label or '').lower() for label in labels or []}
    areas = {n for n in names if n.startswith('area:')}
    if areas:
        return areas != {NOT_LISTENER_AREA}
    return bool(names & HUMAN_REPORT_LABELS)


def area_of(labels) -> str:
    names = sorted({(label.get('name') if isinstance(label, dict) else label or '') for label in labels or []})
    areas = [n for n in names if n.lower().startswith('area:')]
    return ', '.join(areas) if areas else 'no area label, but a bug or owner label'


def closing_issues(body: Optional[str], own_number: int, repo: str) -> list[int]:
    """The issues of <repo> whose closing keyword the text carries (not the PR's own number, not other repositories).
    Keywords inside code, quotes and HTML comments are ignored, as GitHub ignores them."""
    found = []
    for match in CLOSING.finditer(CODE_SPAN.sub('', visible(body))):
        slug = match.group('slug') or match.group('url') or ''
        number = match.group('n') or match.group('sn') or match.group('un')
        if slug and slug.lower() != repo.lower():
            continue
        if number and int(number) != own_number:
            found.append(int(number))
    return list(dict.fromkeys(found))


def timed_items(pull: dict, trusted_comments: list, closes: bool = True) -> list[tuple]:
    """(time, text, pr_side, closes) for a PR: its body when its author is trusted, and its trusted comments. <closes>
    says whether the PR closes the issue in question (False: it only says `Part of #N`, so its waiver does not count)."""
    items = []
    if comment_trust.trusted_author(pull.get('author_association'), (pull.get('user') or {}).get('login')):
        # Ordered by when the PR was opened, but its body is edited until the merge, so for the reopening cutoff it is as
        # new as the merge (or, unmerged, as new as now): a PR opened before the reopening may carry a newer proof.
        items.append((pull.get('created_at') or '', pull.get('body') or '', True, closes, pull.get('merged_at') or FUTURE))
    items.extend((c.get('created_at') or '', c.get('body') or '', True, closes) for c in trusted_comments)
    return items


def entries_for(items: list[tuple], target: int, several: bool = False, not_before: str = '') -> list[Entry]:
    """The records in <items> in the order they were written, that speak for issue <target>. Items are (time, text,
    pr_side[, closes[, cutoff time]]). Records older than <not_before> (the issue's last reopening) are dropped: they proved a build
    that has since regressed. On the PR side, a proof that names issues in an `Issue:` line speaks only for those; when
    the PR closes several listener-facing issues (<several>) it must say which; a waiver counts only from a PR that
    closes the issue (not one that says `Part of`); and an `Owner PASS` line never counts, it is the owner's alone."""
    entries: list[Entry] = []
    for item in sorted(items, key=lambda item: item[0]):
        when, text, pr_side = item[:3]
        closes = item[3] if len(item) > 3 else True
        written = item[4] if len(item) > 4 else when
        if not_before and written and written < not_before:
            continue
        for entry in parse(text, pr_side):
            if entry.pr_side:
                if entry.kind == 'owner_pass' or (entry.kind == 'waiver' and not closes):
                    continue
                if entry.kind == 'proof':
                    named = {int(n) for n in re.findall(r'\d+', entry.fields.get('issue', ''))}
                    if (named and target not in named) or (not named and several):
                        continue
            entries.append(entry)
    return entries


def exempt_path(path: str) -> bool:
    """Files a later push may change without making an earlier proof stale: notes and tests. A note under App/,
    Packages/ or Contracts/ ships in the app (a bundled checklist, a contract doc), so it is not exempt."""
    parts = path.split('/')
    if path.startswith(SHIPPED_AREAS) and not any(p == 'Tests' or p == 'tests' or p.endswith('Tests') for p in parts[:-1]):
        return False
    return path.lower().endswith('.md') or parts[0] == 'docs' or any(p in ('tests', 'Tests') or p.endswith('Tests') for p in parts[:-1])


def stale_after(commit: str, own_commits: list[str], paths_after: Callable[[str], list[str]]) -> Optional[str]:
    """Why a proof run on <commit> does not cover the PR as it stands, or None. The commit must be one of the PR's own;
    anything the PR changed after it, other than notes and tests, means the run is out of date."""
    matches = [c for c in own_commits if c.lower().startswith(commit.lower())]
    if not matches:
        return f'its commit `{commit[:7]}` is not one of this PR\'s own commits'
    changed = sorted({p for p in paths_after(matches[0]) if p and not exempt_path(p)})
    if changed:
        shown = ', '.join(f'`{p}`' for p in changed[:3]) + (f' and {len(changed) - 3} more' if len(changed) > 3 else '')
        return f'the PR changed {shown} after commit `{commit[:7]}`, so run it again on the head'
    return None


def message(number: int, area: str, verdict: Verdict) -> str:
    why = '; '.join(verdict.problems) if verdict.status == 'invalid' else 'none is recorded'
    return (f'it says `Closes #{number}`, a listener-facing issue ({area}), and its real-use proof does not count: {why}. '
            'Run it the way a listener would (a real link, file or screen, not a fixture) and add a `**Real-use proof**` '
            f'record (Real input, Path, Steps, Result: PASS, Commit) to the PR body or a new comment on the PR or #{number}; '
            f'or write `Part of #{number}` if it cannot be run before the merge; or `Real-use proof waived: <reason>` if it '
            'has no listener surface. This check re-runs when a label changes, so after adding the record remove and re-add '
            'the `automerge` label (docs/workstreams/real-use-proof.md)')


def verdict_for(number: int, issue_comments: list, pr_sources: list, events: list, several: bool = False,
                allow_owner_pass: bool = True, title: str = '') -> Verdict:
    """The one place that decides whether issue <number> has real-use proof; merge policy, the sweep and `--issue` all
    call it, so they cannot disagree. <issue_comments> are the issue's trusted comments; <pr_sources> are
    (pull, trusted comments, closes) for each PR that speaks for it; <events> is the issue's timeline, whose last
    `reopened` event (other than the sweep's own) ends every record written before it. A PR in merge policy can't be cleared by an Owner PASS
    (<allow_owner_pass> False): it proves a build already on main, not the PR's commits. <title> is the issue's title,
    which says whether the app's own sample is the thing it is about."""
    items = issue_items(issue_comments)
    for pull, comments, closes in pr_sources:
        items += timed_items(pull, comments, closes)
    entries = entries_for(items, number, several, not_before=last_reopened(events, issue_comments))
    if not allow_owner_pass:
        entries = [e for e in entries if e.kind != 'owner_pass']
    return judge(entries, title)


def pr_blockers(api, number: int, pull: dict, comments: list, own_commits: Callable[[], list],
                paths_after: Callable[[str], list], extra_text: str = '') -> list[str]:
    """Why PR <number> may not merge for want of real-use proof, one reason per closing issue. api needs `repo`,
    `issue(n)`, `issue_comments(n)` (trusted comments only) and `issue_timeline(n)`; own_commits and paths_after read
    the PR's git history. <extra_text> is more text GitHub reads closing keywords in (the PR's commit messages)."""
    targets = []
    for target in closing_issues((pull.get('body') or '') + '\n' + extra_text, number, api.repo):
        issue = api.issue(target)
        if 'pull_request' not in issue and listener_facing(issue.get('labels')):
            targets.append((target, issue))
    reasons = []
    for target, issue in targets:
        verdict = verdict_for(target, api.issue_comments(target), [(pull, comments, True)], api.issue_timeline(target),
                              several=len(targets) > 1, allow_owner_pass=False, title=issue.get('title') or '')
        if verdict.status == 'proved' and verdict.commit:
            stale = stale_after(verdict.commit, own_commits(), paths_after)
            if stale:
                verdict = Verdict('invalid', [stale])
        if not verdict.ok:
            reasons.append(message(target, area_of(issue.get('labels')), verdict))
    return reasons


def repro_attempted(comments: list) -> bool:
    """Whether a trusted comment records a repro attempt (Tried and Result filled in) or an Owner check."""
    for comment in comment_trust.trusted_only(comments):
        text = comment.get('body') or ''
        if OWNER_CHECK.search(text):
            return True
        fields: dict = {}
        active = False
        for line in text.splitlines():
            if REPRO_START.match(line):
                active, fields = True, {}
            elif active and (field := REPRO_FIELD.match(line)):
                fields[field.group(1).lower()] = field.group(2)
        if active and all(not _empty(fields.get(name, '')) for name in REPRO_FIELDS):
            return True
    return False


class Gh:
    """`gh api` for the sweep. run is injected in tests."""

    def __init__(self, repo: str, run=subprocess.run):
        self.repo, self.run = repo, run

    def api(self, path: str, paginate: bool = False, method: str = 'GET', fields: Optional[dict] = None):
        args = ['gh', 'api', '-X', method, f'repos/{self.repo}/{path}']
        for key, value in (fields or {}).items():
            args += ['-f', f'{key}={value}']
        if paginate:
            args += ['--paginate', '--jq', '.[]']
        done = self.run(args, capture_output=True, text=True, timeout=120)
        if done.returncode:
            raise RuntimeError(f'gh api {path}: {(done.stderr or "").strip()[:200]}')
        if paginate:
            return [json.loads(line) for line in done.stdout.splitlines() if line.strip()]
        return json.loads(done.stdout) if done.stdout.strip() else {}

    def issue(self, number: int) -> dict:
        return self.api(f'issues/{number}')

    def issue_comments(self, number: int) -> list:
        return comment_trust.trusted_only(self.api(f'issues/{number}/comments?per_page=100', paginate=True))

    def issue_timeline(self, number: int) -> list:
        return self.api(f'issues/{number}/timeline?per_page=100', paginate=True)


def issue_items(comments: list) -> list[tuple]:
    return [(c.get('created_at') or '', c.get('body') or '', False, True) for c in comments]


PART_OF = re.compile(
    r'\bpart[ \t]+of[ \t]*:?[ \t]+(?:#(?P<n>\d+)|(?P<slug>[\w.-]+/[\w.-]+)#(?P<sn>\d+)|https://github\.com/(?P<url>[\w.-]+/[\w.-]+)/issues/(?P<un>\d+))', re.I)


def how_named(text: Optional[str], number: int, repo: str) -> Optional[str]:
    """`closes` when the text carries a closing keyword for issue <number> of <repo>, `part` when it says `Part of #N`,
    else None. Code, quotes and HTML comments are ignored, as GitHub ignores them."""
    if number in closing_issues(text, -1, repo):
        return 'closes'
    for match in PART_OF.finditer(CODE_SPAN.sub('', visible(text))):
        slug = match.group('slug') or match.group('url') or ''
        if (not slug or slug.lower() == repo.lower()) and int(match.group('n') or match.group('sn') or match.group('un')) == number:
            return 'part'
    return None


def named_issues(text: Optional[str], own_number: int, repo: str) -> list[int]:
    """Every issue of <repo> the text names with a closing keyword or `Part of`, in order, not the PR's own number
    (merge policy rule 7, #5696). Code, quotes and HTML comments are ignored, as in closing_issues."""
    found = closing_issues(text, own_number, repo)
    for match in PART_OF.finditer(CODE_SPAN.sub('', visible(text))):
        slug = match.group('slug') or match.group('url') or ''
        number = int(match.group('n') or match.group('sn') or match.group('un'))
        if (not slug or slug.lower() == repo.lower()) and number != own_number:
            found.append(number)
    return list(dict.fromkeys(found))


def pr_source(gh, pull: dict, number: int, message: str = '') -> Optional[tuple]:
    """(pull, trusted comments, closes) for one merged PR as a source for issue <number>, or None when the PR does not name
    the issue. Its body and the closing commit's <message> are what merge policy reads; a PR that merely mentions the
    issue speaks for nothing, and one that says `Part of #N` has its proofs counted but not its waiver."""
    via = how_named((pull.get('body') or '') + '\n' + message, number, gh.repo)
    if via is None:
        return None
    comments = comment_trust.trusted_only(gh.api(f'issues/{pull["number"]}/comments?per_page=100', paginate=True))
    return pull, comments, via == 'closes'


def _stamp(when: str) -> dt.datetime:
    return dt.datetime.fromisoformat((when or '1970-01-01T00:00:00Z').replace('Z', '+00:00'))


def last_reopened(events: list, comments: list = ()) -> str:
    """When the issue was last reopened ('' if never): earlier proofs belong to a build that has since regressed.
    The sweep's own reopening is not one (#7063): it says the check found no proof, not that anything broke, so a
    record the check has since learned to read still counts. It is known by the sweep's comment, which starts with
    MARKER and follows the reopening at once."""
    marks = [_stamp(c.get('created_at')) for c in comments if (c.get('body') or '').startswith(MARKER)]
    times = [e.get('created_at') or '' for e in events if e.get('event') == 'reopened']
    return max([t for t in times if not any(dt.timedelta(0) <= m - _stamp(t) <= SWEEP_COMMENT_WITHIN for m in marks)] or [''])


def closing_sources(gh, number: int, events: list) -> list[tuple]:
    """The PRs that speak for issue <number> after it closed, as pr_source tuples (the sweep and `--issue N --pr M`): the merged PR of the closing commit, and each merged PR of this repository the
    issue's timeline shows referencing it, kept only when its body or the closing commit's message says `Closes #N` or
    `Part of #N` (a change that couldn't be run first says `Part of #N` and gets its proof after the merge)."""
    closed = [e for e in events if e.get('event') == 'closed']
    sha = (closed[-1].get('commit_id') if closed else None) or ''
    pulls: dict[int, dict] = {}
    message = ''
    if sha:
        message = ((gh.api(f'commits/{sha}') or {}).get('commit') or {}).get('message') or ''
        for pull in gh.api(f'commits/{sha}/pulls?per_page=20', paginate=True):
            pulls[pull['number']] = pull
    for event in events:
        source = (event.get('source') or {}).get('issue') or {}
        if event.get('event') != 'cross-referenced' or 'pull_request' not in source or source.get('number') in pulls:
            continue
        repo = (source.get('repository') or {}).get('full_name')
        if repo and repo.lower() != gh.repo.lower():
            continue   # another repository's PR (ops-private) that mentions this number
        try:
            pull = gh.api(f'pulls/{source["number"]}')
        except RuntimeError:
            continue   # not a PR of this repository
        if pull.get('merged_at'):
            pulls[pull['number']] = pull
    sources = [pr_source(gh, pull, number, message) for pull in pulls.values()]
    return [source for source in sources if source]


def sweep(gh, since: dt.datetime, apply: bool = False, now: Optional[dt.datetime] = None) -> dict:
    now = now or dt.datetime.now(dt.timezone.utc)
    report = {'apply': apply, 'reopened': [], 'flagged': [], 'again': [], 'proved': 0, 'waived': 0, 'unknown': []}
    floor = max(since, dt.datetime.fromisoformat(FLOOR + 'T00:00:00+00:00'))
    closed = gh.api(f'issues?state=closed&since={floor.strftime("%Y-%m-%dT%H:%M:%SZ")}&per_page=100&sort=updated', paginate=True)
    for issue in closed:
        number = issue['number']
        if 'pull_request' in issue or issue.get('state_reason') in ('not_planned', 'duplicate'):
            continue
        closed_at = issue.get('closed_at') or ''
        stamp = dt.datetime.fromisoformat(closed_at.replace('Z', '+00:00')) if closed_at else None
        if stamp is None or stamp < floor or now - stamp < GRACE:
            continue
        if not listener_facing(issue.get('labels')):
            continue
        try:
            comments = gh.issue_comments(number)
            events = gh.api(f'issues/{number}/timeline?per_page=100', paginate=True)
            title = issue.get('title') or ''
            verdict = verdict_for(number, comments, [], events, title=title)
            if not verdict.ok:   # the proof may sit on the PR that closed it
                verdict = verdict_for(number, comments, closing_sources(gh, number, events), events, title=title)
            if verdict.status == 'proved':
                report['proved'] += 1
            elif verdict.status == 'waived':
                report['waived'] += 1
            elif any(MARKER in (c.get('body') or '') for c in comments):
                report['again'].append(number)   # reopened once already and closed again by hand: not reopened twice
            else:
                report['flagged'].append({'issue': number, 'title': issue.get('title'), 'why': verdict.problems or ['no proof recorded']})
                if apply:
                    gh.api(f'issues/{number}', method='PATCH', fields={'state': 'open', 'state_reason': 'reopened'})
                    gh.api(f'issues/{number}/comments', method='POST', fields={'body': reopen_comment(verdict)})
                    report['reopened'].append(number)
        except (RuntimeError, KeyError, TypeError, ValueError, OSError) as error:
            report['unknown'].append({'issue': number, 'reason': str(error)[:200]})
    return report


def reopen_comment(verdict: Verdict) -> str:
    why = '; '.join(verdict.problems) if verdict.problems else 'no `**Real-use proof**` record is on this issue or on the PR that closed it'
    return (f'{MARKER}\nReopened: this is a listener-facing issue and it was closed without real-use proof ({why}). '
            'Merged is not fixed. Run it the way a listener would (a real link, file or screen, not a fixture) and comment '
            'a `**Real-use proof**` record (Real input, Path, Steps, Result: PASS, Commit), then close it; or comment '
            '`Real-use proof waived: <reason>` if it has no listener surface. The rule is in AGENTS.md and '
            'docs/workstreams/real-use-proof.md (#4979).\n\n---\n_Generated by [Claude Code](https://claude.ai/code)_')


def parked(gh) -> list[dict]:
    """Open `bug` / `found-on-phone` issues on `needs-owner` with no Owner check and no Repro attempt."""
    found = []
    for issue in gh.api('issues?state=open&labels=needs-owner&per_page=100', paginate=True):
        names = {label['name'] for label in issue.get('labels') or []}
        if 'pull_request' in issue or not names & {'bug', 'found-on-phone'}:
            continue
        if not repro_attempted(gh.api(f'issues/{issue["number"]}/comments?per_page=100', paginate=True)):
            found.append({'issue': issue['number'], 'title': issue.get('title')})
    return found


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split('\n\n')[0])
    parser.add_argument('--repo', default='Spoken-Margins/spoken-margins-native')
    parser.add_argument('--issue', type=int, help='check one issue')
    parser.add_argument('--pr', type=int, help='with --issue: the PR that closed it')
    parser.add_argument('--sweep', action='store_true')
    parser.add_argument('--parked', action='store_true')
    parser.add_argument('--apply', action='store_true')
    parser.add_argument('--days', type=int, default=3, help='sweep: how far back to look (never before %s)' % FLOOR)
    args = parser.parse_args(argv)
    gh = Gh(args.repo)
    try:
        if args.issue:
            issue = gh.issue(args.issue)
            if not listener_facing(issue.get('labels')):
                print(f'#{args.issue} is not listener-facing ({area_of(issue.get("labels"))}): no proof needed.')
                return 0
            sources = []
            if args.pr:
                source = pr_source(gh, gh.api(f'pulls/{args.pr}'), args.issue)
                sources = [source] if source else []
            verdict = verdict_for(args.issue, gh.issue_comments(args.issue), sources, gh.issue_timeline(args.issue),
                                  title=issue.get('title') or '')
            print(f'#{args.issue}: {verdict.status}' + (': ' + '; '.join(verdict.problems) if verdict.problems else ''))
            return 0 if verdict.ok else 1
        if args.sweep:
            since = dt.datetime.now(dt.timezone.utc) - dt.timedelta(days=args.days)
            report = sweep(gh, since, args.apply)
            print(json.dumps(report, indent=2))
            return 2 if report['unknown'] else 0
        if args.parked:
            print(json.dumps(parked(gh), indent=2))
            return 0
    except (RuntimeError, OSError, ValueError) as error:
        print(json.dumps({'unknown': [{'reason': str(error)[:200]}]}))
        return 2
    parser.error('one of --issue, --sweep or --parked is required')
    return 2


if __name__ == '__main__':
    sys.exit(main())
