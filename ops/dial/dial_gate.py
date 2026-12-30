#!/usr/bin/env python3
"""Dial gate (#589): decide, at no Claude cost, whether to wake the Spoken Margins project.

Runs on the VPS every 15 minutes (systemd timer). It reads Cole's tick boxes on the Dial
issue, the latest Claude usage the Mac tick posted on #337, the ready queue, and the
threads' fixed-format claim and stop notes. Only when work is allowed and a thread slot is
open (or the 3-hour fallback is due) does it POST
to the "Dial relay" routine's /fire endpoint; that routine posts into the project
conversation, which wakes the coordinator (verified 2026-09-30 in a test project).

Safety rules (owner, 2026-10-01):
- Every slip fails toward spending less: two ticks in a group take the more cautious one;
  an empty or muddled Mode reads Off.
- Paced mode reads a usage report under 3 hours old at face value. Past that (the Mac is
  asleep), it adds a cautious burn rate for the report's age and holds when that estimate
  reaches the hold line or runs too far ahead of the trend (#3518). With no report at all, it
  doesn't fire.
- At most one fire outstanding: no new fire until a thread claims an issue after the last
  one (or 3 hours pass), so fires can't pile up while the plan limit is hit. With no thread
  active, an unanswered fire is retried sooner, backing off from 30 minutes (#3518).
- Slots are per provider (owner, 2026-10-14): the Threads box is Claude's slot count and the
  Codex workers box is Codex's. The Codex worker (deleted, #1853) left the same
  claim and stop notes under the title `Codex worker N`; the gate counts those against Codex,
  never against the Threads box, and its fire payload states Claude's number and Claude's count.
- Active threads (owner, 2026-10-01): a thread is active from its claim note until its stop
  note, or until it shows nothing on GitHub for 2 hours (a crashed thread leaves no note), or
  for 6 hours while its issue stays `in-progress` and isn't waiting on the owner: a thread
  waiting on a hosted run says nothing for hours (#6999). If threads skip stop notes the gate
  under-fires; those limits and the 3-hour fallback wake-up bound that.
- Machines never edit the issue body. The gate keeps one status comment, edited in place.

Stdlib only, Python 3.9+. `--dry-run` prints the decision and writes nothing.
"""
from __future__ import annotations

import argparse
import datetime as dt
import json
import os
import re
import sys
import urllib.error
import urllib.request
from pathlib import Path
from zoneinfo import ZoneInfo

REPO = os.environ.get('SM_DIAL_REPO', 'Spoken-Margins/spoken-margins-native')
DIAL_ISSUE = int(os.environ.get('SM_DIAL_ISSUE', '589'))
STATUS_ISSUE = int(os.environ.get('SM_DIAL_STATUS_ISSUE', '337'))
CONFIG_DIR = Path(os.environ.get('SM_DIAL_CONFIG', '/etc/sm-dial'))
STATE_FILE = Path(os.environ.get('SM_DIAL_STATE', '/var/lib/sm-dial/state.json'))

MARGIN = 3                      # points below the stop line where new work holds
TREND_SLACK = 10                # Paced may run this many points ahead of the trend line (owner 2026-10-19)
RESET_WEEKDAY = int(os.environ.get('SM_DIAL_RESET_WEEKDAY', '5'))   # Saturday (Mon=0)
RESET_HOUR_UTC = int(os.environ.get('SM_DIAL_RESET_HOUR', '11'))    # 07:00 EDT
FINISH_BY = {'reset': 0, 'fri noon': 19, 'fri 7': 24}             # hours before the reset
USAGE_MAX_AGE = dt.timedelta(hours=3)    # younger reads at face value; the Mac worker still holds past it
# Points an hour added to a report past USAGE_MAX_AGE. Measured from 437 reports on #337, 2026-10-01 to 11-06: the
# busiest 6 hours in 100 burned 2.0 an hour (three threads running), and the busiest 12 hours ever burned 1.38.
# Those windows include the owner's Mac sessions, which can't run while it sleeps. How to re-measure: ops/dial/README.md.
STALE_BURN = 2.0
# Charging all of STALE_BURN for the whole age held the gate on 2026-11-12 (#4111): a 65% report 12 h old read 90%
# while real usage was 66%, because the gate was holding, nothing ran, and the estimate rose with the clock alone.
# So an old report is charged for what ran. IDLE_BURN is the top of the idle gaps (0.09 to 0.33 an hour, gate holding,
# Mac off). THREAD_BURN is per hour a Claude thread was active: with three threads, IDLE_BURN + 3 * THREAD_BURN is
# about STALE_BURN, so a fully busy week still reads as before.
IDLE_BURN = 0.33
THREAD_BURN = 0.55
COMMENT_PAGES = 20                       # pages of 100 repo comments read; the repo gets about 2,000 a week
THREAD_READ_PAD = dt.timedelta(hours=6)  # the thread read starts this long before the report: threads running then
USAGE_WINDOW = dt.timedelta(days=8)      # how far back #337 is read: a week, plus a report from before the reset
MIN_SPACING = dt.timedelta(minutes=15)   # between wake-ups
FALLBACK = dt.timedelta(hours=3)         # wake-up even when every slot looks full
THREAD_QUIET = dt.timedelta(hours=2)     # no stop note and nothing on GitHub: count it gone
HELD_QUIET = dt.timedelta(hours=6)       # the same while its issue stays `in-progress`; sm_sweep releases at 6 h (#6999)
THREAD_WINDOW = dt.timedelta(hours=24)   # how far back the gate reads claim and stop notes
QUIET_SHOWN = dt.timedelta(hours=6)      # the status comment lists stopped/quiet threads this long
ACK_TIMEOUT = dt.timedelta(hours=3)
# First retry of an unanswered fire when no thread is active, doubling up to ACK_TIMEOUT. Of the 19 fires from
# 2026-11-05 19:02Z to 11-06 17:17Z, 12 started a new queue thread that claimed within 3 minutes and 7 started none.
EMPTY_RETRY = dt.timedelta(minutes=30)
STATUS_REFRESH = dt.timedelta(minutes=60)

# Whose comments the gate believes (#1822). This file is deployed alone, so the rule of scripts/comment_trust.py is
# copied here; test_dial_gate.py fails if the two drift. Anyone can comment once the repo is public: a stranger's
# "HALT" on #337 must not stop the project, and a stranger's claim note must not fill the Dial's slots.
TRUSTED_ASSOCIATIONS = ('OWNER', 'MEMBER', 'COLLABORATOR')
TRUSTED_BOTS = ('github-actions[bot]',)
TRUSTED_APP_SLUGS = ('spoken-margins-agent',)  # the GitHub App the agents act as (#4915)


def _rest_bot_logins() -> tuple:
    return TRUSTED_BOTS + tuple(f'{slug}[bot]' for slug in TRUSTED_APP_SLUGS)


def trusted(comment: dict) -> bool:
    return (comment.get('author_association') in TRUSTED_ASSOCIATIONS
            or (comment.get('user') or {}).get('login') in _rest_bot_logins())


STATUS_MARK = '<!-- dial-gate-status -->'
ACK_MARK = '<!-- dial-coordinator -->'
# The notes Cole put in the project instructions (2026-10-01). They must open the comment,
# so a quoted example inside other text doesn't count. A title may quote words of its own, plain or written \":
# in a claim, a quote after a space, "(" or another quote opens a pair and the next unpaired quote closes the title;
# in a stop note the closing quote is the one before " stopping:" (#6920).
# sm_claude_worker.py and sm_project_sync.py read the same notes; test_dial_gate.py fails if the three drift.
CLAIM_RE = re.compile(r'[*_\s]*Claimed by project thread "((?:(?<![^\s"(])"[^"\n]*[^"\s]"|[^"\n])+)"')
STOP_RE = re.compile(r'[*_\s]*Thread "([^\n]+?)" stopping:\s*(.*)')
# A cloud thread's claim note names its branch on a line of its own, so its commits count as signs of life (#6999).
# No dots: the name goes into an API path.
BRANCH_RE = re.compile(r'^[ \t*_]*Branch:[ \t*_]*`?(claude/[\w-]+(?:/[\w-]+)*)`?[ \t*_]*\r?$', re.MULTILINE)
# The issues a PR body names: "Closes #1", "Part of #2, #3".
PR_ISSUES_RE = re.compile(r'\b(?:close[sd]?|fix(?:e[sd])?|resolve[sd]?|part of):?\s+((?:#\d+(?:,\s*|\s+and\s+)?)+)', re.I)

MODES = ('off', 'paced', 'cloud max')

# The Codex worker's notes used the title `Codex worker <slot>`; old notes on GitHub still carry it.
CODEX_TITLE_RE = re.compile(r'Codex worker \d+$', re.IGNORECASE)


def thread_provider(title: str) -> str:
    return 'codex' if CODEX_TITLE_RE.match(title.strip()) else 'claude'


# ---------- parsing (pure) ----------

def parse_dial(body: str) -> dict:
    """Read the tick boxes. Returns mode, threads, stop and a list of plain-word problems."""
    groups: dict[str, list[str]] = {}
    current = None
    for line in body.splitlines():
        heading = re.match(r'\s*\*\*(.+?)\*\*', line)
        if heading and not line.lstrip().startswith('-'):
            current = heading.group(1).strip().lower()
            groups.setdefault(current, [])
            continue
        if line.strip() == '---':
            current = None
            continue
        box = re.match(r'\s*[-*]\s*\[([ xX])\]\s*(.+)', line)
        if box and current and box.group(1).lower() == 'x':
            groups[current].append(box.group(2).strip().lower())

    problems = []
    mode_ticks = {m for m in MODES for t in groups.get('mode', []) if t.startswith(m)}
    if not mode_ticks:
        mode = 'off'
        problems.append('no Mode box is ticked, so it reads Off')
    elif 'off' in mode_ticks:
        mode = 'off'
        if len(mode_ticks) > 1:
            problems.append('Off and another Mode are both ticked, so it reads Off')
    elif mode_ticks == {'paced', 'cloud max'}:
        mode = 'paced'
        problems.append('Paced and Cloud max are both ticked, so it reads Paced (the cautious one)')
    else:
        mode = mode_ticks.pop()

    def numbers(group: str) -> list[int]:
        out = []
        for t in groups.get(group, []):
            m = re.match(r'(\d+)', t)
            if m:
                out.append(int(m.group(1)))
        return out

    threads_ticked = numbers('threads')
    threads = min(threads_ticked) if threads_ticked else 0
    if len(threads_ticked) > 1:
        problems.append(f'{len(threads_ticked)} Threads boxes are ticked, so it uses the lowest, {threads}')
    if not threads_ticked and mode != 'off':
        problems.append('no Threads box is ticked, so nothing new starts')

    stop_group = next((g for g in groups if g.startswith('stop line')), None)
    stops = numbers(stop_group) if stop_group else []
    stop = min(stops) if stops else None
    if len(stops) > 1:
        problems.append(f'{len(stops)} Stop line boxes are ticked, so it uses the lowest, {stop}%')
    if stop is None and mode == 'paced':
        problems.append('no Stop line box is ticked, so Paced starts nothing')
    refill_group = next((g for g in groups if g.startswith('refill when')), None)
    refills = []
    for t in groups.get(refill_group, []):
        if t.startswith('any'):
            refills.append(None)
        elif t.startswith('no '):
            refills.append(0)
        elif re.match(r'\d+', t):
            refills.append(int(re.match(r'\d+', t).group(0)))
    numeric = [r for r in refills if r is not None]
    refill_at = min(numeric) if numeric else None   # two ticks: the one that wakes less
    if len(refills) > 1:
        problems.append('two Refill when boxes are ticked, so it uses the one that wakes the project less')
    finish_group = next((g for g in groups if g.startswith('finish by')), None)
    early = [h for t in groups.get(finish_group, []) for key, h in FINISH_BY.items() if key in t]
    hours_early = min(early) if early else 0   # two ticks: the later deadline spends slower
    if len(early) > 1:
        problems.append('two Finish by boxes are ticked, so it uses the later one')
    return {'mode': mode, 'threads': threads, 'stop': stop, 'hours_early': hours_early,
            'refill_at': refill_at, 'problems': problems}


BREAKER_RE = re.compile(r'(HALT|RESUMED) \(usage breaker(?::\s*([A-Za-z, ]+?))?\)')
PROVIDERS = ('claude', 'codex')
# Claude's weekly number, plain or bold: the Mac tick has written `Claude **3% used**` since 2026-12-25 (#7053).
USAGE_RE = re.compile(r'Claude \*{0,2}(\d+)%\*{0,2} used')
PACE_RE = re.compile(r'^\W*pace\b.*$', re.MULTILINE | re.IGNORECASE)   # a Mac tick's line that carries the number
# A tick's header. It can sit under a warning banner, so it isn't always the comment's first line.
TICK_RE = re.compile(r'^\*\*[^\n]*\(Mac tick', re.MULTILINE)


def breaker_marks(text: str, scoped_only: bool = False) -> list[tuple[str, set[str]]]:
    """Breaker markers in a line, as (HALT|RESUMED, providers). `HALT (usage breaker: Codex)`
    covers Codex only; the older unscoped `HALT (usage breaker)` covers every provider."""
    marks = []
    for m in BREAKER_RE.finditer(text):
        if scoped_only and m.group(2) is None:
            continue
        named = {p.strip().lower() for p in (m.group(2) or '').split(',')} & set(PROVIDERS)
        marks.append((m.group(1), named or set(PROVIDERS)))
    return marks


def parse_usage(comments: list[dict]) -> dict:
    """Latest Claude weekly usage and the usage breaker from the Mac tick's comments on #337.

    The breaker is per provider (owner, 2026-10-09): a provider over its line halts only the
    work that runs on that provider. `halted` is the Claude state, the only one the Dial
    gate acts on; `halted_by` lists every halted provider. A marker opening a comment's first
    line (a Mac tick or a transition comment) sets or clears the providers it names, and an
    unscoped marker keeps its old meaning of all providers. A Mac tick's `advice for dispatch`
    line is read only for the scoped form, so an old-style tick can't hold the gate.

    `unreadable` is the time of a Mac tick that gives no Claude number this can read, with no readable number
    since. Paced holds on it: an older number must not stand in for it, as it may be far lower."""
    usage = unreadable = None
    halted: set[str] = set()
    for c in filter(trusted, comments):  # oldest first
        body = c.get('body') or ''
        first = body.splitlines()[0] if body else ''
        is_tick = '(Mac tick' in first
        tick = TICK_RE.search(body)
        pace = PACE_RE.search(body) if tick else None
        m = USAGE_RE.search(pace.group(0) if pace else body)
        if m:
            usage = {'percent': int(m.group(1)), 'at': parse_time(c['created_at'])}
            unreadable = None
        elif tick and not body.lstrip('*_ ').startswith(('HALT', 'RESUMED')):
            unreadable = parse_time(c['created_at'])
        marks = []
        if is_tick or first.lstrip('*_ ').startswith(('HALT', 'RESUMED')):
            marks = breaker_marks(first)
        if is_tick:
            advice = re.search(r'advice for dispatch:\s*(.*)', body)
            if advice:
                marks += breaker_marks(advice.group(1), scoped_only=True)
        for kind, who in marks:
            halted = halted | who if kind == 'HALT' else halted - who
    return {'usage': usage, 'unreadable': unreadable, 'halted': 'claude' in halted, 'halted_by': sorted(halted)}


UNREADABLE_WORDS = "the usage number in the Mac's newest tick can't be read"


def breaker_holds(dial: dict, usage_info: dict) -> bool:
    """Whether a Claude HALT on #337 stops Claude work under this Dial.

    Cloud max is the owner's "ignore usage" setting (2026-11-21: he set it for the week and the Mac tick
    tripped its own U > E + 10 rule anyway, halting the coordinator and the Mac worker). The Mac tick's rule
    doesn't read the Dial, so every reader of the HALT asks here instead of reading `halted` alone."""
    return bool(usage_info.get('halted')) and dial.get('mode') != 'cloud max'


def parse_ack(comments: list[dict]) -> dict | None:
    """The coordinator's acknowledgement: `Ack fire-<id> · running N`."""
    for c in reversed(list(filter(trusted, comments))):
        body = c.get('body') or ''
        if ACK_MARK in body:
            fire = re.search(r'Ack (fire-[0-9TZ]+)', body)
            running = re.search(r'running (\d+)', body)
            return {
                'fire': fire.group(1) if fire else None,
                'running': int(running.group(1)) if running else None,
                'at': parse_time(c.get('updated_at') or c['created_at']),
                'id': c['id'],
            }
    return None


def issue_number(c: dict) -> int | None:
    m = re.search(r'/issues/(\d+)$', c.get('issue_url') or '')
    return int(m.group(1)) if m else None


def unescaped(c: dict) -> str:
    return (c.get('body') or '').replace('\\"', '"')


def held_issues(rows: list[dict]) -> set[int]:
    """Issues whose silent thread is taken to be still working or waiting on a run, from the open `in-progress` and
    `needs-owner-tap` rows of the issues list (which holds PRs too): `in-progress` issues, less those that wait on the
    owner (`needs-owner`, or a PR naming them that waits for his merge tap)."""
    held, tapping = set(), set()
    for row in rows:
        labels = {label['name'] for label in row.get('labels') or []}
        if 'pull_request' in row:
            if 'needs-owner-tap' in labels:
                for named in PR_ISSUES_RE.findall(row.get('body') or ''):
                    tapping.update(int(n) for n in re.findall(r'\d+', named))
        elif 'in-progress' in labels and 'needs-owner' not in labels:
            held.add(row['number'])
    return held - tapping


def branch_commit(get, branch: str) -> str | None:
    """When the branch's head was committed, or None when there is no such branch. `get` reads a path under the
    repository. matching-refs answers [] for a deleted branch, where the commit read would fail."""
    for ref in get(f'git/matching-refs/heads/{branch}') or []:
        if ref['ref'] == f'refs/heads/{branch}':
            return get(f"commits/{ref['object']['sha']}")['commit']['committer']['date']
    return None


def parse_threads(comments: list[dict], events: list[dict], now: dt.datetime, held=frozenset(),
                  branch_date=None) -> list[dict]:
    """Project threads from their claim and stop notes (repo-wide issue comments, oldest
    first) plus signs of life: a comment that names the thread in quotes, or a push to the
    `ws/<issue>-` branch of the issue it claimed last, or a commit at the head of the branch its
    claim note names (`branch_date(branch)` returns that time). Other comments on its issues don't
    count (the owner's phone checks land on many at once), nor do pushes for its earlier
    issues (their PRs are armed; the finisher may push there). The thread that claimed an issue
    in `held` last, with no stop note, may be silent for HELD_QUIET, any other for THREAD_QUIET. Each thread: title,
    issues (claimed since its last stop note), claims (all claim times), branch, last_seen,
    stop_text, state ('active', 'stopped' or 'quiet')."""
    threads: dict[str, dict] = {}
    comments = [c for c in comments if trusted(c)]
    for c in comments:
        body = unescaped(c)
        at = parse_time(c['created_at'])
        m = CLAIM_RE.match(body)
        if m:
            t = threads.setdefault(m.group(1), {'title': m.group(1), 'provider': thread_provider(m.group(1)),
                                                'issues': [], 'claims': [], 'runs': [], 'started': at,
                                                'stopped_at': None, 'stop_text': None,
                                                'branch': None})
            if t['stopped_at']:   # a new run under the same title
                t['runs'].append({'title': t['title'], 'started': t['started'], 'ended': t['stopped_at'],
                                  'how': 'stop note'})
                t.update(issues=[], started=at, stopped_at=None, stop_text=None, branch=None)
            t['claims'].append(at)
            t['last_claim'] = at
            branch = BRANCH_RE.search(body)
            if branch:
                t['branch'] = branch.group(1)
            n = issue_number(c)
            if n is not None and n not in t['issues']:
                t['issues'].append(n)
            continue
        m = STOP_RE.match(body)
        if m and m.group(1) in threads:
            threads[m.group(1)].update(stopped_at=at, stop_text=m.group(2).strip().splitlines()[0][:80])

    # Who holds each issue now: the last to claim it among those with no stop note.
    holder = {t['issues'][-1]: t['title'] for t in sorted(threads.values(), key=lambda t: t['last_claim'])
              if t['issues'] and not t['stopped_at']}
    for t in threads.values():
        named = f'"{t["title"]}"'
        seen = [t['last_claim']]
        seen += [parse_time(c['created_at']) for c in comments if named in unescaped(c)]
        issue = t['issues'][-1] if t['issues'] else None
        workstream = f'refs/heads/ws/{issue}-' if issue is not None else None
        own = f"refs/heads/{t['branch']}" if t['branch'] else None
        for e in events:
            ref = (e.get('payload') or {}).get('ref') or ''
            if e.get('type') == 'PushEvent' and (ref == own or (workstream and ref.startswith(workstream))):
                seen.append(parse_time(e['created_at']))
        # The events list is late and incomplete, so ask for the branch itself, only when the answer can matter.
        if (branch_date and own and not t['stopped_at'] and now - max(seen) > THREAD_QUIET
                and now - t['last_claim'] <= THREAD_WINDOW):
            committed = branch_date(t['branch'])
            if committed:
                seen.append(min(parse_time(committed), now))
        t['last_seen'] = max(seen)
        limit = HELD_QUIET if issue in held and holder.get(issue) == t['title'] else THREAD_QUIET
        if t['stopped_at']:
            t['state'] = 'stopped'
        elif now - t['last_seen'] > limit:
            t['state'] = 'quiet'
        else:
            t['state'] = 'active'
    return sorted(threads.values(), key=lambda t: t['last_claim'])


def finished_runs(threads: list[dict], now: dt.datetime) -> list[dict]:
    """How long each finished thread run lasted, from its first claim to its stop note, or
    to its last sign of life if it went quiet. Used to tune the spacing (owner, 2026-10-01)."""
    threads = of_provider(threads)   # spacing is tuned on Claude's runs
    runs = [r for t in threads for r in t['runs']]
    for t in threads:
        if t['state'] == 'stopped':
            runs.append({'title': t['title'], 'started': t['started'], 'ended': t['stopped_at'], 'how': 'stop note'})
        elif t['state'] == 'quiet':
            runs.append({'title': t['title'], 'started': t['started'], 'ended': t['last_seen'], 'how': 'went quiet'})
    for r in runs:
        r['minutes'] = int((r['ended'] - r['started']).total_seconds() // 60)
    return sorted(runs, key=lambda r: r['ended'])


def of_provider(threads: list[dict], provider: str = 'claude') -> list[dict]:
    return [t for t in threads if t.get('provider', thread_provider(t['title'])) == provider]


def active_count(threads: list[dict], provider: str = 'claude') -> int:
    """Active threads of one provider. The Threads box is Claude's slot count, so the default
    leaves the Codex workers out; they are counted against the Codex workers box."""
    return sum(t['state'] == 'active' for t in of_provider(threads, provider))


def claims_since(threads: list[dict], when: dt.datetime, provider: str = 'claude') -> int:
    return sum(at >= when for t in of_provider(threads, provider) for at in t['claims'])


def parse_time(s: str) -> dt.datetime:
    return dt.datetime.strptime(s, '%Y-%m-%dT%H:%M:%SZ').replace(tzinfo=dt.timezone.utc)


def next_reset(now: dt.datetime) -> dt.datetime:
    days = (RESET_WEEKDAY - now.weekday()) % 7
    reset = (now + dt.timedelta(days=days)).replace(hour=RESET_HOUR_UTC, minute=0, second=0, microsecond=0)
    return reset if reset > now else reset + dt.timedelta(days=7)


def trend_line(now: dt.datetime, stop: int, hours_early: int) -> float:
    """Where weekly usage should be by now: 0% at the week's start, rising straight to the
    stop line at the finish-by time."""
    reset = next_reset(now)
    start = reset - dt.timedelta(days=7)
    finish = reset - dt.timedelta(hours=hours_early)
    share = (now - start) / (finish - start)
    return stop * max(0.0, min(1.0, share))


def thread_hours(threads: list[dict], start: dt.datetime, end: dt.datetime, now: dt.datetime) -> float:
    """Hours of Claude thread time inside [start, end], summed over threads (two threads for an hour is 2). A
    thread counts from its first claim to its stop note, or its last sign of life if it went quiet, or now."""
    total = 0.0
    for t in of_provider(threads):
        spans = [(r['started'], r['ended']) for r in t['runs']]
        last_end = {'stopped': t['stopped_at'], 'quiet': t['last_seen']}.get(t['state'], now)
        spans.append((t['started'], last_end))
        for a, b in spans:
            lo, hi = max(a, start), min(b, end)
            if hi > lo:
                total += (hi - lo).total_seconds() / 3600
    return total


def covered_from_of(comments: list[dict], window_start: dt.datetime) -> dt.datetime:
    """How far back the thread read can be trusted. A thread is built from its claim comment, so one claimed before
    the read began is invisible. The read starts THREAD_READ_PAD before the report, which covers any normal run. The
    comment read is newest first, so a page cap drops the oldest comments: then threads are readable only from the
    oldest comment kept plus the same pad, and the span before that is charged at the full STALE_BURN."""
    if comments and len(comments) >= COMMENT_PAGES * 100:
        return max(window_start, parse_time(comments[0]['created_at']) + THREAD_READ_PAD)
    return window_start


def usage_estimate(now: dt.datetime, u: dict, activity: dict | None = None) -> dict:
    """What Paced believes about usage, given the Mac's newest report.

    A report under USAGE_MAX_AGE reads at face value. An older one is charged for what ran since it: IDLE_BURN
    for its whole age, plus THREAD_BURN for each hour a Claude thread was active. `activity` is
    {'thread_hours': hours of thread time since the report, 'covered_from': how far back the threads were read}.
    Any part of the age before `covered_from`, or all of it when there is no `activity`, is charged STALE_BURN, so
    missing data holds more, never less. A report from before this week's reset says nothing about this week: the
    first report of each of the four weeks from 2026-10-10 read 0%, so the estimate counts up from 0% at the reset."""
    week_start = next_reset(now) - dt.timedelta(days=7)
    last_week = u['at'] < week_start
    if not last_week and now - u['at'] <= USAGE_MAX_AGE:
        return {'percent': u['percent'], 'estimated': False, 'last_week': False, 'words': f"usage {u['percent']}%"}
    base, since = (0, week_start) if last_week else (u['percent'], u['at'])
    age = (now - since).total_seconds() / 3600
    if activity is None:
        percent = base + STALE_BURN * age
        burn = f'plus {STALE_BURN:g} points an hour'
    else:
        unread = max(0.0, (min(activity['covered_from'], now) - since).total_seconds() / 3600) if activity['covered_from'] > since else 0.0
        read = age - unread
        percent = base + STALE_BURN * unread + IDLE_BURN * read + THREAD_BURN * activity['thread_hours']
        burn = (f"plus {IDLE_BURN:g} points an hour idle and {THREAD_BURN:g} for each hour a thread ran "
                f"({activity['thread_hours']:.1f} thread-hours)")
        if unread:
            burn += f", with the first {unread:.0f} h counted at {STALE_BURN:g} an hour because threads could not be read that far back"
    source = ("the Mac last reported before this week's reset, so counted from 0% at the reset" if last_week
              else f"{u['percent']}% reported {hours(now - u['at'])} ago")
    return {'percent': percent, 'estimated': True, 'last_week': last_week, 'burn': burn,
            'words': f'estimated usage {percent:.0f}% ({source}, {burn})'}


def ack_wait(state: dict, active: int) -> dt.timedelta:
    """How long an unanswered fire stays outstanding. A retry at 0 active threads can't overfill the slots unless
    an earlier fire's thread takes longer than this to claim; answered fires have claimed within 3 minutes. It backs
    off so a coordinator that isn't answering gets a few wake-ups a night, not one every 15 minutes."""
    if active > 0:
        return ACK_TIMEOUT
    return min(ACK_TIMEOUT, EMPTY_RETRY * 2 ** min(state.get('unanswered', 0), 8))


def record_fire(state: dict, fire_id: str, now: dt.datetime, ack: dict | None) -> None:
    """Save a fire, counting how many in a row have gone unanswered."""
    last = state.get('last_fire')
    missed = bool(last) and not (ack and ack['fire'] == last)
    state.update(last_fire=fire_id, last_fire_at=now.strftime('%Y-%m-%dT%H:%M:%SZ'),
                 unanswered=state.get('unanswered', 0) + 1 if missed else 0)


# ---------- decision (pure) ----------

def decide(now, dial, usage_info, ready_count, ack, state, active) -> dict:
    """Return {'fire': bool, 'why': str, 'hold': str|None}."""
    mode, threads, stop = dial['mode'], dial['threads'], dial['stop']
    if mode == 'off' or threads == 0:
        return {'fire': False, 'why': 'Off: nothing new starts.', 'hold': None}

    hold = None
    if mode == 'paced':
        u = usage_info['usage']
        if stop is None:
            return {'fire': False, 'why': 'Paced, but no stop line is ticked.', 'hold': None}
        if usage_info['halted']:
            hold = 'the Mac tick says HALT (usage breaker: Claude)'
        elif usage_info.get('unreadable'):
            hold = UNREADABLE_WORDS
        elif u is None:
            hold = f'no usage report from the Mac found in the last {USAGE_WINDOW.days} days'
        else:
            est = usage_estimate(now, u, usage_info.get('activity'))
            line = trend_line(now, stop, dial.get('hours_early', 0))
            if est['percent'] >= stop - MARGIN:
                hold = f"{est['words']} has reached the hold line {stop - MARGIN}% (stop line {stop}% minus {MARGIN})"
            elif est['percent'] > line + TREND_SLACK:
                hold = (f"{est['words']} is more than {TREND_SLACK} points ahead of the trend "
                        f"({line:.0f}% by now), so Paced waits for the line to catch up")
        if hold:
            return {'fire': False, 'why': f'Holding: {hold}.', 'hold': hold}

    if ready_count == 0:
        return {'fire': False, 'why': 'Nothing in the ready queue.', 'hold': None}

    last_fire = state.get('last_fire')
    last_at = parse_time(state['last_fire_at']) if state.get('last_fire_at') else None
    unanswered = bool(last_fire) and (not ack or ack['fire'] != last_fire)
    if unanswered and last_at and now - last_at < ack_wait(state, active):
        return {'fire': False, 'why': f'Waiting for the coordinator to acknowledge {last_fire} '
                                      f'(sent {hours(now - last_at)} ago).', 'hold': None}
    if last_at and now - last_at < MIN_SPACING:
        return {'fire': False, 'why': f'Last wake-up was {hours(now - last_at)} ago; '
                                      f'wake-ups are at least 15 min apart.', 'hold': None}
    refill_at = dial.get('refill_at')
    wake_at = threads - 1 if refill_at is None else min(refill_at, threads - 1)
    if active > wake_at:
        if last_at and now - last_at < FALLBACK:
            why = (f'{active} of {threads} threads are active, so no slot is open' if wake_at == threads - 1 else
                   f"{active} of {threads} threads are active; the Dial wakes the project at "
                   f"{wake_at} thread{'' if wake_at == 1 else 's'} left")
            return {'fire': False, 'why': f'{why}; a fallback wake-up comes 3 hours after the last one.', 'hold': None}
        return {'fire': True, 'why': f'{active} of {threads} threads look active, but the last wake-up '
                                     f'was 3 hours ago or more: fallback wake-up.', 'hold': None}
    again = f' {last_fire} got no answer, so this is a retry.' if unanswered else ''
    return {'fire': True, 'why': f'Waking the project: {active} of {threads} threads are active.{again}', 'hold': None}


def fire_text(fire_id: str, claude_slots: int, active: list[dict]) -> str:
    """The payload the Dial relay posts. It states Claude's slot number and Claude's active
    count; Codex workers have their own slots and are not in either number."""
    running = '; '.join(f'"{th["title"]}"' for th in active) or 'none'
    return (f'Dial {fire_id}: Cole\'s Dial (#{DIAL_ISSUE}) allows up to {claude_slots} Claude threads '
            f'(Codex workers have their own slots and are not counted). '
            f'{len(active)} Claude threads look active from their claim and stop notes ({running}). '
            f'Keep {claude_slots} Claude threads going from the ready queue.')


def hours(delta: dt.timedelta) -> str:
    minutes = int(delta.total_seconds() // 60)
    return f'{minutes} min' if minutes < 90 else f'{minutes / 60:.1f} h'


def status_text(now, dial, usage_info, ready_count, ack, state, decision, threads) -> str:
    eastern = ZoneInfo('America/New_York')  # daylight and standard time; the gate only reports times
    t = lambda d: d.astimezone(eastern).strftime('%a %H:%M')
    u = usage_info['usage']
    lines = [STATUS_MARK, f"**Dial gate**, read {t(now)} (Eastern)", '']
    stop = f"stop line {dial['stop']}% (holds at {dial['stop'] - MARGIN}%)" if dial['stop'] else 'no stop line'
    refill = ('when any slot opens' if dial.get('refill_at') is None or dial['refill_at'] >= dial['threads'] - 1
              else f"at {dial['refill_at']} thread{'' if dial['refill_at'] == 1 else 's'} left")
    lines.append(f"- I read: **{dial['mode'].capitalize()}**, {dial['threads']} threads, refill {refill}, {stop}.")
    for p in dial['problems']:
        lines.append(f'- Note: {p}.')
    est = usage_estimate(now, u, usage_info.get('activity')) if u else None
    if usage_info.get('unreadable'):
        last = f" The last one read was {u['percent']}% at {t(u['at'])}." if u else ''
        lines.append(f"- Usage: {UNREADABLE_WORDS} ({t(usage_info['unreadable'])}).{last}")
    elif not u:
        lines.append('- Usage: no report from the Mac.')
    elif est['estimated']:
        lines.append(f"- Usage: about {est['percent']:.0f}%, an estimate. The Mac's newest report is "
                     f"{u['percent']}% at {t(u['at'])}" +
                     (", from before this week's reset, so this counts up from 0% at the reset" if est['last_week'] else '') +
                     f", {est['burn']}.")
    else:
        lines.append(f"- Usage: {u['percent']}% from the Mac at {t(u['at'])}.")
    if dial['mode'] == 'paced' and dial['stop'] and u and not usage_info.get('unreadable'):
        line = trend_line(now, dial['stop'], dial.get('hours_early', 0))
        finish = next_reset(now) - dt.timedelta(hours=dial.get('hours_early', 0))
        gap = est['percent'] - line
        lines.append(f"- Trend: about {line:.0f}% by now, reaching {dial['stop']}% by {t(finish)}; "
                     f"{'estimated ' if est['estimated'] else ''}usage is {abs(gap):.0f} points {'ahead' if gap >= 0 else 'behind'} "
                     f"(Paced holds if more than {TREND_SLACK} ahead).")
    if usage_info.get('halted_by'):
        if breaker_holds(dial, usage_info):
            why = 'Claude, so this gate holds'
        elif usage_info['halted']:
            why = 'Claude, but Cloud max ignores usage, so this gate is unaffected'
        else:
            why = 'not Claude, so this gate is unaffected'
        lines.append(f"- Usage breaker: {' and '.join(p.capitalize() for p in usage_info['halted_by'])} halted ({why}).")
    lines.append(f'- Ready issues: {ready_count}.')
    issues = lambda th: ', '.join(f'#{n}' for n in th['issues']) or 'no issue'
    codex = [th for th in of_provider(threads, 'codex') if th['state'] == 'active']
    threads = of_provider(threads)   # the Threads box counts Claude only
    active = [th for th in threads if th['state'] == 'active']
    lines.append(f"- Active threads: {len(active)} of {dial['threads']} (Claude)" + (':' if active else '.'))
    for th in active:
        lines.append(f"  - \"{th['title']}\" on {issues(th)}, last seen {t(th['last_seen'])}")
    if codex:
        lines.append(f"- Codex workers active: {len(codex)} (their own slots on the Dial, not counted above): " +
                     '; '.join(f"\"{th['title']}\" on {issues(th)}" for th in codex) + '.')
    recent = lambda th, at: now - at <= QUIET_SHOWN
    quiet = [th for th in threads if th['state'] == 'quiet' and recent(th, th['last_seen'])]
    if quiet:
        lines.append('- Gone quiet with no stop note (nothing on GitHub for 2 hours, 6 while its issue is in progress): ' + '; '.join(
            f"\"{th['title']}\" on {issues(th)}, last seen {t(th['last_seen'])}" for th in quiet) + '.')
    stopped = [th for th in threads if th['state'] == 'stopped' and recent(th, th['stopped_at'])]
    if stopped:
        lines.append('- Stopped: ' + '; '.join(
            f"\"{th['title']}\" at {t(th['stopped_at'])} ({th['stop_text']})" for th in stopped) + '.')
    if state.get('last_fire'):
        acked = 'acknowledged' if ack and ack['fire'] == state['last_fire'] else 'not acknowledged yet'
        if acked == 'acknowledged' and ack.get('via') == 'claims':
            n = ack['started']
            acked = f"acknowledged by {n} issue claim{'' if n == 1 else 's'} since"
        running = f", {ack['running']} running" if ack and ack['running'] is not None and acked == 'acknowledged' else ''
        lines.append(f"- Last wake-up: {t(parse_time(state['last_fire_at']))}, {acked}{running}.")
    runs = [r for r in finished_runs(threads, now) if now - r['ended'] <= dt.timedelta(hours=24)]
    # Only runs with a stop note have a real length; a quiet run's end is a guess.
    timed = sorted(r['minutes'] for r in runs if r['how'] == 'stop note')
    quiet = len(runs) - len(timed)
    if timed:
        mid = len(timed) // 2
        median = timed[mid] if len(timed) % 2 else (timed[mid - 1] + timed[mid]) / 2
        lines.append(f"- Thread runs ended in the last 24 h: {len(timed)} with a stop note, median {median:.0f} min, "
                     f"longest {timed[-1]} min" + (f"; {quiet} more went quiet (length unknown)." if quiet else '.'))
    elif quiet:
        lines.append(f'- Thread runs ended in the last 24 h: {quiet}, all went quiet with no stop note (length unknown).')
    lines.append(f"- Now: {decision['why']}")
    return '\n'.join(lines)


# ---------- I/O ----------

def gh(method: str, path: str, token: str, body: dict | None = None):
    req = urllib.request.Request(
        f'https://api.github.com/{path}', method=method,
        data=json.dumps(body).encode() if body is not None else None,
        headers={'Authorization': f'Bearer {token}', 'Accept': 'application/vnd.github+json',
                 'X-GitHub-Api-Version': '2022-11-28', 'User-Agent': 'sm-dial-gate',
                 **({'Content-Type': 'application/json'} if body is not None else {})})  # else GitHub: 415 (#2265)
    with urllib.request.urlopen(req, timeout=30) as resp:
        return json.loads(resp.read() or b'null')


def gh_pages(path: str, token: str, max_pages: int = 20) -> list:
    """GET every page of a list endpoint (follows the Link header)."""
    url, out = f'https://api.github.com/{path}', []
    for _ in range(max_pages):
        req = urllib.request.Request(url, headers={
            'Authorization': f'Bearer {token}', 'Accept': 'application/vnd.github+json',
            'X-GitHub-Api-Version': '2022-11-28', 'User-Agent': 'sm-dial-gate'})
        with urllib.request.urlopen(req, timeout=30) as resp:
            out += json.loads(resp.read() or b'[]')
            nxt = re.search(r'<([^>]+)>;\s*rel="next"', resp.headers.get('Link') or '')
        if not nxt:
            break
        url = nxt.group(1)
    return out


def fire_relay(url: str, token: str, text: str) -> dict:
    req = urllib.request.Request(
        url, method='POST', data=json.dumps({'text': text}).encode(),
        headers={'Authorization': f'Bearer {token}', 'Content-Type': 'application/json',
                 'anthropic-beta': 'experimental-cc-routine-2026-04-01',
                 'anthropic-version': '2023-06-01', 'User-Agent': 'sm-dial-gate'})
    with urllib.request.urlopen(req, timeout=30) as resp:
        return json.loads(resp.read() or b'null')


def load_state() -> dict:
    try:
        return json.loads(STATE_FILE.read_text())
    except (OSError, ValueError):
        return {}


def save_state(state: dict) -> None:
    STATE_FILE.parent.mkdir(parents=True, exist_ok=True)
    tmp = STATE_FILE.with_suffix('.tmp')
    tmp.write_text(json.dumps(state, indent=2))
    tmp.replace(STATE_FILE)


def main(argv=None, now: dt.datetime | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument('--dry-run', action='store_true', help='print the decision; write and fire nothing')
    ap.add_argument('--parse-dial', action='store_true',
                    help='read a Dial body on stdin, print what the gate reads from it as JSON, and exit')
    args = ap.parse_args(argv)

    # The Mac tick's usage breaker reads the Mode with this parser instead of its own reading of the boxes, so
    # the tick and the gate can't disagree about Cloud max (#4865). It needs no token: the tick pipes in the body.
    # An empty body is a failed fetch (zsh has no pipefail), not an Off Dial, so it fails and the tick falls back.
    if args.parse_dial:
        body = sys.stdin.read()
        if not body.strip():
            print('dial_gate: no Dial body on stdin', file=sys.stderr)
            return 1
        print(json.dumps(parse_dial(body)))
        return 0

    token = os.environ.get('SM_DIAL_GITHUB_TOKEN') or (CONFIG_DIR / 'github-token').read_text().strip()
    now = now or dt.datetime.now(dt.timezone.utc).replace(microsecond=0)
    state = load_state()

    dial_body = gh('GET', f'repos/{REPO}/issues/{DIAL_ISSUE}', token)['body'] or ''
    dial = parse_dial(dial_body)
    # A 12-hour read lost the Mac's last report on 2026-11-06 at 14:18Z, and any HALT older than that (#3518). #337
    # gets about 200 comments a week, so this needs paging.
    since = (now - USAGE_WINDOW).strftime('%Y-%m-%dT%H:%M:%SZ')
    tick_comments = gh_pages(f'repos/{REPO}/issues/{STATUS_ISSUE}/comments?since={since}&per_page=100', token)
    usage_info = parse_usage(tick_comments)
    ready = gh('GET', f'search/issues?q=repo:{REPO}+is:issue+is:open+label:ready&per_page=1', token)['total_count']
    dial_comments = gh('GET', f'repos/{REPO}/issues/{DIAL_ISSUE}/comments?per_page=100', token)
    ack = parse_ack(dial_comments)
    # Newest first, then reversed: the repo gets over 2,000 comments a week (2026-10-01), so
    # an oldest-first read hit the page cap before the latest notes. A thread is quiet after
    # 2 hours without a sign of life, so 24 hours (inside the week) is plenty.
    # An old report is charged for the thread time since it (#4111), so the read reaches back to it, but never
    # before this week's start.
    week_start = next_reset(now) - dt.timedelta(days=7)
    window_start = now - THREAD_WINDOW
    if usage_info['usage']:
        window_start = min(window_start, usage_info['usage']['at'] - THREAD_READ_PAD)
    window_start = max(week_start, window_start)
    since = window_start.strftime('%Y-%m-%dT%H:%M:%SZ')
    all_comments = gh_pages(f'repos/{REPO}/issues/comments?since={since}&sort=created'
                            f'&direction=desc&per_page=100', token, max_pages=COMMENT_PAGES)[::-1]
    covered_from = covered_from_of(all_comments, window_start)
    events = gh_pages(f'repos/{REPO}/events?per_page=100', token, max_pages=3)
    claimed = gh_pages(f'repos/{REPO}/issues?state=open&labels=in-progress&per_page=100', token)
    tapping = gh_pages(f'repos/{REPO}/issues?state=open&labels=needs-owner-tap&per_page=100', token)

    def branch_date(branch):
        try:
            return branch_commit(lambda path: gh('GET', f'repos/{REPO}/{path}', token), branch)
        except (OSError, ValueError, KeyError, TypeError) as e:   # no sign of life, as before #6999
            print(f'dial_gate: could not read branch {branch} ({e})', file=sys.stderr)
            return None

    threads = parse_threads(all_comments, events, now, held_issues(claimed + tapping), branch_date)
    if usage_info['usage']:
        usage_info['activity'] = {
            'thread_hours': thread_hours(threads, usage_info['usage']['at'], now, now),
            'covered_from': covered_from}
    # The coordinator's own comment can be blocked by its permission check (seen
    # 2026-10-01), so a thread claiming an issue after the fire also counts as the
    # acknowledgement.
    if state.get('last_fire') and not (ack and ack['fire'] == state['last_fire']):
        claimed = claims_since(threads, parse_time(state['last_fire_at']))
        if claimed:
            ack = {'fire': state['last_fire'], 'running': None, 'started': claimed,
                   'at': now, 'id': None, 'via': 'claims'}

    active = [th for th in of_provider(threads) if th['state'] == 'active']   # Claude only
    decision = decide(now, dial, usage_info, ready, ack, state, len(active))

    if decision['fire'] and not args.dry_run:
        fire_id = 'fire-' + now.strftime('%Y%m%dT%H%MZ')
        text = fire_text(fire_id, dial['threads'], active)
        url = (CONFIG_DIR / 'relay-url').read_text().strip()
        try:
            fire_relay(url, (CONFIG_DIR / 'relay-token').read_text().strip(), text)
            record_fire(state, fire_id, now, ack)
        except urllib.error.URLError as e:
            decision = {**decision, 'fire': False, 'why': f'Tried to wake the project, but the relay failed ({e}).'}

    text = status_text(now, dial, usage_info, ready, ack, state, decision, threads)
    if args.dry_run:
        print(text)
        print(f"\n(dry run: fire={decision['fire']}; nothing written)")
        return 0

    # Edit the one status comment only when what it says changed, or hourly so its
    # "read at" time shows the gate is alive. Edits don't notify anyone.
    existing = next((c for c in dial_comments if STATUS_MARK in (c.get('body') or '') and trusted(c)), None)
    material = text.split('\n', 2)[2]  # everything after the "read at" line
    changed = material != state.get('status_material')
    stale = not state.get('status_at') or now - parse_time(state['status_at']) >= STATUS_REFRESH
    if existing is None:
        gh('POST', f'repos/{REPO}/issues/{DIAL_ISSUE}/comments', token, {'body': text})
    elif changed or stale:
        gh('PATCH', f"repos/{REPO}/issues/comments/{existing['id']}", token, {'body': text})
    if existing is None or changed or stale:
        state.update(status_material=material, status_at=now.strftime('%Y-%m-%dT%H:%M:%SZ'))
    save_state(state)
    return 0


if __name__ == '__main__':
    sys.exit(main())
