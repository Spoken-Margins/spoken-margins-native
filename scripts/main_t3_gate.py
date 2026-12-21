#!/usr/bin/env python3
"""The release gate on main's scheduled app tests (#4575, plan on #2048): no phone build or App Store Connect upload of
a commit without a green `main-t3` status and a green `release-launch` status on that exact SHA.

`release-launch` (#6028, scripts/release_launch.py) is the Release half: main-t3.yml compiles the commit in Release,
runs the screen-opening app tests in Release under the iPhone's 1 MB main-stack limit, and opens the plain Release app
on a fresh simulator. Owner, 2026-12-08, after two crashes reached his phone on commits main-t3 had passed or never
finished: "we should just compile before it hits my device or is sent to appstoreconnect."

Owner decision 2026-11-18: no per-PR simulator runs; main is tested on a schedule (scripts/main_t3.py,
.github/workflows/main-t3.yml), and a release takes only a commit that run passed. main_t3.py writes the contract this
reads: a commit status with context `main-t3` whose state is `success` only when every app test passed.

Who reads it:
- scripts/phone-build. A build of the trunk takes the nearest commit on the tip's first-parent line that main-t3 passed, not the
  tip itself, and says so when they differ; with none in reach it builds nothing. A build of a named commit (--commit)
  or a hosted build of a commit without a green main-t3 is refused with a line naming the SHA, and phone-build starts
  a main-t3 run on that commit itself (`request`) when it is on main and has no result or a runner fault, so a build
  can follow once it passes.
- The upload steps (AGENTS.md "Releasing a build"): `scripts/main_t3_gate.py check --sha <archived commit>` before an
  upload, which exits 1 and names the SHA when the commit has no green run. `--request` also starts one.

Usage:
  scripts/main_t3_gate.py check --sha SHA [--request]
  scripts/main_t3_gate.py request --sha SHA

`check` exits 0 when main-t3 and release-launch passed on SHA, 1 when either did not (the line says what it found: no run, in progress,
failed, a runner fault), 2 when GitHub could not be read. `--request` starts a run only for no result or a runner
fault, not for a real failure. `request` dispatches main-t3.yml for SHA with `force` (a run starts even if the commit
has a status already) and exits 0 when GitHub took it; main-t3 tests only a commit on main. SHA is the full 40
characters.
Environment: GH_REPO (default Spoken-Margins/spoken-margins-native), SM_GATE_GH (the gh command, for tests).
Stdlib only, Python 3.9-compatible: launchd runs phone-build under /usr/bin/python3.
"""
from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys
from typing import Callable, Optional

CONTEXT = 'main-t3'
LAUNCH_CONTEXT = 'release-launch'
CONTEXTS = (CONTEXT, LAUNCH_CONTEXT)
WORKFLOW = 'main-t3.yml'
DEFAULT_REPO = 'Spoken-Margins/spoken-margins-native'
# How far back in the tip's history a trunk build looks for a commit both checks passed. The history is read a page at
# a time, newest first, until a green commit turns up. One page was not enough (#6704): on 2026-12-19 a green e5d3b98
# sat 145 commits behind the tip after a busy day, and the owner build and the phone build found nothing for 36 hours.
# HISTORY_MAX_PAGES only stops a runaway read; reaching it is logged.
HISTORY_PAGE = 100
HISTORY_MAX_PAGES = 10
HISTORY_DEPTH = HISTORY_PAGE * HISTORY_MAX_PAGES

Gh = Callable[..., Optional[str]]

# $cursor is left out on the first page (null), then set to the last page's endCursor.
HISTORY_QUERY = '''query($owner: String!, $name: String!, $expr: String!, $cursor: String) {
  repository(owner: $owner, name: $name) { object(expression: $expr) { ... on Commit {
    history(first: %d, after: $cursor) { pageInfo { hasNextPage endCursor }
      nodes { oid parents(first: 1) { nodes { oid } }
        status { t3: context(name: "%s") { state } launch: context(name: "%s") { state } } }
    } } } } }''' % (HISTORY_PAGE, CONTEXT, LAUNCH_CONTEXT)
# The GraphQL alias each context is read under in HISTORY_QUERY.
ALIASES = {CONTEXT: 't3', LAUNCH_CONTEXT: 'launch'}

FULL_SHA = re.compile(r'[0-9a-f]{40}')
# A run is worth starting only when the commit has no result or a runner fault: a `failure` is a real test failure
# that main_t3.py already retried, so another ~80-minute run would fail the same way (start one by hand with `request`).
WORTH_A_RUN = (None, 'error')

WORDS = {
    None: 'no {check} run on it yet',
    'pending': 'its {check} run is still going',
    'failure': '{check} failed on it',
    'error': 'its {check} run hit a runner fault, which proves nothing',
}
# Which state speaks for the pair: a real failure of either check first (no rerun would help), then a fault (worth a
# run), then a run still going, then a check that never ran. Green only when both are green.
PRECEDENCE = ('failure', 'error', 'pending', None)


def combine(states: dict) -> tuple[Optional[str], str]:
    """(the pair's state, the check that decided it) from {context: state}; ('success', '') when every check passed."""
    for state in PRECEDENCE:
        for context in CONTEXTS:
            if states.get(context) == state:
                return state, context
    return 'success', ''


def newest_state(statuses, context: str = CONTEXT) -> tuple[Optional[str], Optional[str]]:
    """(state, target_url) of the newest `context` status in a commit's statuses list; (None, None) with none."""
    ours = sorted((s for s in statuses or [] if isinstance(s, dict) and s.get('context') == context),
                  key=lambda s: s.get('created_at') or '', reverse=True)
    if not ours:
        return None, None
    return (ours[0].get('state') or None), (ours[0].get('target_url') or None)


def first_parent(node) -> Optional[str]:
    """The oid of a history node's first parent (`parents` in HISTORY_QUERY), or None for a root or a node read without parents."""
    parents = (((node or {}).get('parents') or {}).get('nodes')) or []
    return ((parents[0] or {}).get('oid') or None) if parents else None


def first_parent_line(nodes, tip: str = '') -> tuple[list, bool]:
    """(the nodes on `tip`'s first-parent line (the first node's when `tip` is empty or a prefix of none), in ancestry order; whether that line ended in `nodes`).

    GitHub's `history` lists every ancestor ordered by commit date, not by ancestry (#6721): a commit whose clock ran
    ahead sorts above its own descendants, and commits from merged branches sit between main's own. So the line is
    walked by parent links instead: the first node is the commit itself, each next one its first parent. The line
    ended when it reached a root; it did not when the next parent is not among `nodes` yet (a later page has it)."""
    nodes = [n for n in nodes or [] if isinstance(n, dict) and n.get('oid')]
    if not nodes:
        return [], True
    by_oid = {n['oid']: n for n in nodes}
    # GitHub lists the commit asked for first, but the walk starts from it by name rather than trust that order.
    start = next((n for n in nodes if tip and n['oid'].startswith(tip)), nodes[0])
    line, node, seen = [], start, set()
    while node is not None and node['oid'] not in seen:
        seen.add(node['oid'])
        line.append(node)
        if 'parents' not in node:
            return line, False  # read without parent links: where the line goes is unknown
        parent = first_parent(node)
        if parent is None:
            return line, True
        node = by_oid.get(parent)
    return line, node is not None


def is_green(node) -> bool:
    """Both checks passed on a history node."""
    status = (node or {}).get('status') or {}
    return all(((status.get(ALIASES[c]) or {}).get('state') or '').lower() == 'success' for c in CONTEXTS)


def newest_green(nodes) -> Optional[str]:
    """The oid of the nearest commit on the first node's first-parent line (the commit itself first) that both checks
    passed, or None. Nearest by ancestry, never by commit date (#6721)."""
    line, _ = first_parent_line(nodes)
    return next((n['oid'] for n in line if is_green(n)), None)


def pair_state(statuses) -> tuple[Optional[str], Optional[str], str]:
    """(the pair's state, the deciding check's target_url, the deciding check) from a commit's statuses list."""
    found = {context: newest_state(statuses, context) for context in CONTEXTS}
    state, context = combine({c: s for c, (s, _) in found.items()})
    return state, (found[context][1] if context else found[CONTEXT][1]), context


def state_of(gh: Gh, repo: str, sha: str) -> tuple[Optional[str], Optional[str], bool]:
    """(state, target_url, read) of the pair (`main-t3` and `release-launch`): `success` only when both passed.
    `read` is False when GitHub could not be read, so nothing is known."""
    state, url, _, read = state_and_check(gh, repo, sha)
    return state, url, read


def state_and_check(gh: Gh, repo: str, sha: str) -> tuple[Optional[str], Optional[str], str, bool]:
    """state_of plus the check that decided the state ('' when green or unread)."""
    raw = gh('api', f'repos/{repo}/commits/{sha}/statuses?per_page=100')
    if raw is None:
        return None, None, '', False
    try:
        statuses = json.loads(raw)
    except ValueError:
        return None, None, '', False
    if not isinstance(statuses, list):
        return None, None, '', False
    state, url, check = pair_state(statuses)
    return state, url, check, True


def green_in_history(gh: Gh, repo: str, sha: str) -> tuple[Optional[str], bool]:
    """(the nearest commit on `sha`'s first-parent line that both checks passed, read). `read` is False when GitHub could not be read."""
    owner, name = repo.split('/', 1)
    cursor = None
    nodes = []
    for _ in range(HISTORY_MAX_PAGES):
        args = ['api', 'graphql', '-f', f'query={HISTORY_QUERY}', '-f', f'owner={owner}', '-f', f'name={name}',
                '-f', f'expr={sha}']
        if cursor:
            args += ['-f', f'cursor={cursor}']
        raw = gh(*args)
        if raw is None:
            return None, False
        try:
            history = json.loads(raw)['data']['repository']['object']['history']
            nodes += history['nodes']
        except (ValueError, KeyError, TypeError):
            return None, False
        # The pages come in commit-date order, so the line is walked again over everything read so far (#6721).
        line, ended = first_parent_line(nodes, sha)
        green = next((n['oid'] for n in line if is_green(n)), None)
        if green:
            return green, True
        page = history.get('pageInfo') or {}
        cursor = page.get('endCursor') if page.get('hasNextPage') else None
        if ended or not cursor:
            return None, True
    print(f'main_t3_gate: read {HISTORY_DEPTH} commits of {sha[:7]}\'s history (the cap) and found no commit with '
          f'{CONTEXT} and {LAUNCH_CONTEXT} green; older commits were not read (#6704)', file=sys.stderr)
    return None, True


def refusal(sha: str, state: Optional[str], read: bool = True, check: str = '') -> str:
    """The plain line for a commit the gate refuses. `check` names the check that decided it; without it the line
    names both."""
    if not read:
        return f'refused {sha}: GitHub could not be read, so whether main-t3 and release-launch passed on it is unknown'
    name = check or 'main-t3 or release-launch'
    said = WORDS[state].format(check=name) if state in WORDS else f'its {name} status is {state}'
    return f'refused {sha}: {said}, and a release needs main-t3 and release-launch green on it (#4575, #6028)'


def request(gh: Gh, repo: str, sha: str, launch_only: bool = False) -> bool:
    """Starts main-t3.yml on `sha` (workflow_dispatch with `force`), which runs both checks, or with `launch_only` just
    the Release launch check (#6028), so a commit main-t3 already passed is not run through the whole suite again.
    True when GitHub took it.

    The workflow tests only a full SHA on main and ends at once otherwise, so callers pass a full SHA they know is on
    main; a short one is refused here rather than "started"."""
    if not FULL_SHA.fullmatch(sha):
        return False
    extra = ['-f', 'launch_only=true'] if launch_only else []
    return gh('workflow', 'run', WORKFLOW, '--repo', repo, '-f', f'sha={sha}', '-f', 'force=true', *extra) is not None


def launch_only_wanted(check: str) -> bool:
    """Whether a request should re-run only the Release launch: when that is the check refusing the commit. Under
    launch_only the workflow's decide still runs a main-t3 that has no result or a fault, just unforced, so a commit
    missing both is not left half tested (Claude audit on a1695ca)."""
    return check == LAUNCH_CONTEXT


def full_sha(value: str) -> str:
    """argparse type: the full 40-character SHA main-t3's status and dispatch are keyed by."""
    value = value.strip().lower()
    if not FULL_SHA.fullmatch(value):
        raise argparse.ArgumentTypeError(f'{value!r} is not a full 40-character commit SHA')
    return value


def default_gh(*args) -> Optional[str]:
    command = os.environ.get('SM_GATE_GH', 'gh').split()
    try:
        done = subprocess.run([*command, *args], capture_output=True, text=True, timeout=120)
    except (OSError, subprocess.TimeoutExpired):
        return None
    return done.stdout if done.returncode == 0 else None


def main(argv=None, gh: Gh = default_gh) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split('\n\n')[0])
    parser.add_argument('command', choices=['check', 'request'])
    parser.add_argument('--sha', required=True, type=full_sha, help='the full commit SHA (on main)')
    parser.add_argument('--request', action='store_true',
                        help='check: also start a main-t3 run when the commit has none or a runner fault')
    args = parser.parse_args(argv)
    repo = os.environ.get('GH_REPO') or DEFAULT_REPO
    if args.command == 'request':
        if request(gh, repo, args.sha):
            print(f'started a main-t3 run on {args.sha}')
            return 0
        print(f'could not start a main-t3 run on {args.sha}', file=sys.stderr)
        return 2
    state, url, check, read = state_and_check(gh, repo, args.sha)
    if state == 'success':
        print(f'allowed {args.sha}: main-t3 and release-launch passed on it' + (f' ({url})' if url else ''))
        return 0
    print(refusal(args.sha, state, read, check), file=sys.stderr)
    if not read:
        return 2
    if args.request and state in WORTH_A_RUN:
        print(('started' if request(gh, repo, args.sha, launch_only=launch_only_wanted(check)) else 'could not start')
              + f' a {check or CONTEXT} run on {args.sha}',
              file=sys.stderr)
    elif args.request and state == 'failure':
        print(f'started no run: {check} failed on {args.sha} and would fail again; '
              f'`{sys.argv[0]} request --sha {args.sha}` forces one', file=sys.stderr)
    return 1


if __name__ == '__main__':
    sys.exit(main())
