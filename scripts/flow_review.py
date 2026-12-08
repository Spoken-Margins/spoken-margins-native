#!/usr/bin/env python3
"""Flow review (#5935): which listener flow is reviewed next, and the ready queue with its tail ranked. Stdlib, 3.9+.

    scripts/flow_review.py            each flow's last review, and whether a run is due; changes nothing
    scripts/flow_review.py --due      one line: `due: <use case>` or `not due: <why>` (the dispatch reads it)
    scripts/flow_review.py --queue    the ready queue in the coordinator's order, the tail ranked by the reviews
    scripts/flow_review.py --waste    the last WASTE_RUNS finished reviews and whether they changed anything

Why: on 2026-12-07 the owner chose a flow review over a designer per area (decision card on #5935): one Opus session
per run, one listener flow per run (the use cases in `Design/user-flow/user-flow.json`), twice a week. The run
ranks the flow's open issues, merges issues that carry one ask, and designs the flow where it needs one. The
ranking orders only the queue's tail: never above priority, regressions and Revert PRs, owner-asked,
agent-verify, found-on-phone or the lowest milestone, and a review never sets `priority`.

The record. Each run posts one comment on the tracker (TRACKER, #5946) and edits it when it finishes:

    <!-- flow-review: podcasts -->
    **Flow review: Podcasts** (Status: started)       ... (Status: done) once finished
    **Ranked**
    1. #5449 one-line reason
    2. #5880 one-line reason
    Changed order: yes      Merges: 2      Flow Design: no

Only trusted comments count (`scripts/comment_trust.py`). A run's time is the comment's `created_at`.

The queue (--queue). The head tiers keep the coordinator's order. The issue's tail, "lowest milestone, then
oldest", is where the ranking applies: the lowest open release milestone still comes first, and inside it and inside
the rest, ranked issues come first by their best position in any flow's newest finished review, then oldest.

Pacing. A run is due when no review (started or done) began in the last DUE_HOURS (84 h: twice a week). The flow
taken is the one whose newest finished review is oldest, flows never reviewed first, in map order. A flow whose
last STUCK_RUNS runs in a week never finished is passed over until a week has gone by.

Waste signal (the issue's Cost and catch): WASTE_RUNS finished reviews in a row with `Changed order: no`,
`Merges: 0` and `Flow Design: no`. `--waste` prints it; the dispatch says so on #5935 when it shows.

Reads through `gh api` (REST, so it runs in a cloud session too); writes nothing.
"""
from __future__ import annotations

import argparse
import datetime as dt
import json
import re
import signal
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import comment_trust  # noqa: E402  (#1822)
import flow_audit  # noqa: E402  (the map's use cases)

REPO = 'Spoken-Margins/spoken-margins-native'
TRACKER = 5946
DUE_HOURS = 84
STUCK_RUNS = 2
WASTE_RUNS = 3

MARKER = re.compile(r'<!--\s*flow-review:\s*([a-z_]+)\s*-->')
STATUS = re.compile(r'\bStatus:\s*(started|done)\b', re.I)
RANKED_HEAD = re.compile(r'^\s*(?:#{1,6}\s*)?(?:\*\*)?Ranked(?:\*\*)?\s*:?\s*$', re.I | re.M)
RANK_LINE = re.compile(r'^\s*(\d+)[.)]\s+#(\d+)\b')
FIELD = {'changed': re.compile(r'Changed order:\s*(yes|no)\b', re.I),
         'merges': re.compile(r'Merges:\s*(\d+)', re.I),
         'design': re.compile(r'Flow Design:\s*(yes|no)\b', re.I)}

# The coordinator's queue (project instructions, THE QUEUE): these are skipped, and these order the head.
SKIP = ('in-progress', 'needs-owner', 'needs-design', 'deferred', 'blocked')


def when(text: str) -> dt.datetime:
    return dt.datetime.fromisoformat((text or '1970-01-01T00:00:00Z').replace('Z', '+00:00'))


# ---------------------------------------------------------------------------
# Reading the record (pure)
# ---------------------------------------------------------------------------

def parse(comment: dict):
    """A flow review record from one comment, or None when it is not one."""
    body = comment.get('body') or ''
    mark = MARKER.search(body)
    if not mark:
        return None
    status = STATUS.search(body)
    ranked, head = [], RANKED_HEAD.search(body)
    if head:
        for line in body[head.end():].splitlines():
            row = RANK_LINE.match(line)
            if row:
                ranked.append(int(row.group(2)))
            elif ranked and line.strip() and not line.lstrip().startswith(('-', '*')):
                break   # the list ended
    fields = {k: (rx.search(body).group(1).lower() if rx.search(body) else None) for k, rx in FIELD.items()}
    return {'use_case': mark.group(1), 'status': (status.group(1).lower() if status else 'started'),
            'at': when(comment.get('created_at')), 'ranked': ranked, 'url': comment.get('html_url') or '',
            'changed': fields['changed'], 'merges': int(fields['merges']) if fields['merges'] else 0,
            'design': fields['design']}


def records(comments: list) -> list:
    """Every trusted record, oldest first."""
    out = [r for r in (parse(c) for c in comment_trust.trusted_only(comments)) if r]
    return sorted(out, key=lambda r: r['at'])


def plan(doc: dict, recs: list, now: dt.datetime) -> dict:
    """{'due': bool, 'why': str, 'next': use case or None, 'flows': {uc: {...}}}."""
    flows = {}
    week = now - dt.timedelta(days=7)
    for uc in doc['use_cases']:
        mine = [r for r in recs if r['use_case'] == uc]
        done = [r for r in mine if r['status'] == 'done']
        recent = [r for r in mine if r['at'] >= week][-STUCK_RUNS:]
        stuck = len(recent) == STUCK_RUNS and all(r['status'] != 'done' for r in recent)
        flows[uc] = {'name': doc['use_cases'][uc]['name'], 'last_done': done[-1]['at'] if done else None,
                     'last_url': done[-1]['url'] if done else '', 'runs': len(mine), 'stuck': stuck}
    order = list(doc['use_cases'])
    candidates = [uc for uc in order if not flows[uc]['stuck']]
    nxt = min(candidates, key=lambda uc: (flows[uc]['last_done'] is not None,
                                          flows[uc]['last_done'] or now, order.index(uc)), default=None)
    latest = recs[-1]['at'] if recs else None
    if latest and now - latest < dt.timedelta(hours=DUE_HOURS):
        left = dt.timedelta(hours=DUE_HOURS) - (now - latest)
        why = f'the last run began {latest:%Y-%m-%d %H:%MZ}; next in {left.total_seconds() / 3600:.0f} h'
        return {'due': False, 'why': why, 'next': nxt, 'flows': flows}
    if nxt is None:
        return {'due': False, 'why': 'every flow is stuck (two unfinished runs in a week)', 'next': None,
                'flows': flows}
    return {'due': True, 'why': '', 'next': nxt, 'flows': flows}


def waste(recs: list) -> dict:
    done = [r for r in recs if r['status'] == 'done'][-WASTE_RUNS:]
    idle = [r for r in done if r['changed'] == 'no' and r['merges'] == 0 and r['design'] == 'no']
    return {'runs': done, 'waste': len(done) == WASTE_RUNS and len(idle) == WASTE_RUNS}


# ---------------------------------------------------------------------------
# The queue (pure)
# ---------------------------------------------------------------------------

def labels_of(issue: dict) -> set:
    return {(x.get('name') if isinstance(x, dict) else x) for x in issue.get('labels') or []}


def version_key(title: str):
    """A milestone's place: release versions ascending (0.2 before 0.2.1 before 0.3); others after."""
    parts = re.findall(r'\d+', title or '')
    return (0, tuple(int(p) for p in parts)) if re.fullmatch(r'\s*\d+(?:\.\d+)*\s*', title or '') else (1, ())


def ranks(recs: list) -> dict:
    """{issue: best position} from each flow's newest finished review."""
    newest = {}
    for r in recs:
        if r['status'] == 'done':
            newest[r['use_case']] = r
    out = {}
    for r in newest.values():
        for pos, n in enumerate(r['ranked'], 1):
            out[n] = min(out.get(n, pos), pos)
    return out


def queue(issues: list, recs: list, open_milestones: list = None) -> list:
    """[(issue, tier name, rank or None)] for open `ready` issues the coordinator may start, in its order.
    The head tiers (priority to found-on-phone) keep their order, oldest first inside each. The tail the issue names,
    "lowest milestone, then oldest", is ranked: the lowest open release milestone still comes before the rest, and
    inside each of those two tiers ranked issues come first by rank, then oldest.
    `open_milestones` are the repository's open milestone titles; without them, the ready issues' own are used."""
    rank = ranks(recs)
    titles = open_milestones if open_milestones is not None else [
        (i.get('milestone') or {}).get('title') for i in issues]
    releases = sorted({t for t in titles if t and version_key(t)[0] == 0}, key=version_key)
    lowest = releases[0] if releases else None
    rows = []
    for issue in issues:
        labels = labels_of(issue)
        if issue.get('pull_request') or 'ready' not in labels or labels & set(SKIP):
            continue
        if (issue.get('milestone') or {}).get('title') == 'Later':
            continue   # the Later milestone is a queue state of its own (AGENTS.md), not ready work
        blocked = (issue.get('issue_dependencies_summary') or {}).get('blocked_by') or 0
        if blocked:
            continue
        title = issue.get('title') or ''
        tiers = [('priority', 'priority' in labels),
                 ('regression', 'regression' in labels or title.startswith('Revert')),
                 ('owner-asked', 'owner-asked' in labels),
                 ('agent-verify', 'agent-verify' in labels),
                 ('found-on-phone', 'found-on-phone' in labels),
                 ('milestone ' + (lowest or ''), bool(lowest) and (issue.get('milestone') or {}).get('title') == lowest)]
        tier = next((i for i, (_, hit) in enumerate(tiers) if hit), len(tiers))
        name = tiers[tier][0] if tier < len(tiers) else 'tail'
        r = rank.get(issue['number']) if tier >= len(tiers) - 1 else None   # the milestone tier and the rest
        rows.append((tier, r if r is not None else float('inf'), issue.get('created_at') or '', issue, name, r))
    rows.sort(key=lambda x: x[:3])
    return [(issue, name, r) for _, _, _, issue, name, r in rows]


# ---------------------------------------------------------------------------
# GitHub and the command line
# ---------------------------------------------------------------------------

def gh_lines(path: str) -> list:
    out = subprocess.run(['gh', 'api', '--paginate', path, '--jq', '.[]'], capture_output=True, text=True, timeout=300)
    if out.returncode != 0:
        raise RuntimeError(f'gh api {path} failed: {(out.stderr or out.stdout).strip()[:300]}')
    return [json.loads(line) for line in (out.stdout or '').splitlines() if line.strip()]


def tracker_comments(repo: str = REPO) -> list:
    return gh_lines(f'repos/{repo}/issues/{TRACKER}/comments?per_page=100')


def ready_issues(repo: str = REPO) -> list:
    return gh_lines(f'repos/{repo}/issues?labels=ready&state=open&per_page=100')


def open_milestones(repo: str = REPO) -> list:
    return [m.get('title') for m in gh_lines(f'repos/{repo}/milestones?state=open&per_page=100')]


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split('\n\n')[0])
    what = parser.add_mutually_exclusive_group()
    what.add_argument('--due', action='store_true')
    what.add_argument('--queue', action='store_true')
    what.add_argument('--waste', action='store_true')
    parser.add_argument('--repo', default=REPO)
    args = parser.parse_args(argv)
    now = dt.datetime.now(dt.timezone.utc)
    try:
        recs = records(tracker_comments(args.repo))
        issues = ready_issues(args.repo) if args.queue else []
        milestones = open_milestones(args.repo) if args.queue else []
    except (RuntimeError, ValueError, OSError, subprocess.SubprocessError) as error:
        print(f'flow_review: GitHub unreadable: {error}', file=sys.stderr)
        return 2
    if args.queue:
        for issue, tier, r in queue(issues, recs, milestones):
            mac = ' (where:mac)' if 'where:mac' in labels_of(issue) else ''
            rank = f' rank {r}' if r else ''
            print(f"#{issue['number']} [{tier}{rank}]{mac} {issue.get('title', '')}")
        return 0
    if args.waste:
        found = waste(recs)
        for r in found['runs']:
            print(f"{r['at']:%Y-%m-%d} {r['use_case']}: changed order {r['changed']}, merges {r['merges']}, "
                  f"flow Design {r['design']} {r['url']}")
        newest = found['runs'][-1]['url'] if found['runs'] else ''
        print(f'WASTE: the last {WASTE_RUNS} reviews changed nothing, newest {newest}; say so on #5935 once '
              'for that run (look for its link there first)' if found['waste'] else 'no waste signal')
        return 0
    result = plan(flow_audit.load(), recs, now)
    if args.due:
        print(f"due: {result['next']}" if result['due'] else f"not due: {result['why']}")
        return 0
    for uc, row in result['flows'].items():
        last = f"{row['last_done']:%Y-%m-%d}" if row['last_done'] else 'never'
        print(f"{uc:16} last done {last}{' (stuck)' if row['stuck'] else ''} {row['last_url']}")
    print(f"\nnext flow: {result['next']}; " + ('due now' if result['due'] else f"not due: {result['why']}"))
    return 0


if __name__ == '__main__':
    signal.signal(signal.SIGPIPE, signal.SIG_DFL)  # piping into head is normal use, not an error
    sys.exit(main())
