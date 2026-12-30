#!/usr/bin/env python3
"""The scheduled T3 on main (#4573, plan on #2048): the whole app test suite on main's head, recorded as a commit status.

Owner decision 2026-11-18: no per-PR simulator runs. Instead .github/workflows/main-t3.yml runs this every 3 hours
and at two fixed ticks before the owner's phone builds, only when main's head has no `main-t3` status yet, and
releases refuse a commit without a green one (#4575). It is the trunk's one simulator run: hosted-integration.yml no
longer runs on a push.

The contract other tools read (#4575's release gate):
- After each run, a commit status on the tested SHA with context `main-t3`: `success` (every test passed), `failure`
  (a real test or build failure) or `error` (a runner fault, nothing proven: no simulator, XCTest never connected, a
  crash flood, a build that could not download its packages). `target_url` is the Actions run; the description is "1870 passed" or "3 failed: Class/testA, ...",
  cut to GitHub's 140 characters. A run in progress leaves `pending`.
- "Main has changed" means main's head SHA has no `main-t3` status yet. Two additions, which only decide when this
  workflow runs: a `pending` older than STALE_PENDING (a job killed too hard to clean up) counts as none, and one
  `error` gets one automatic retry on the next tick (a runner fault proves nothing about main). A `failure` is never
  run again on the same commit (owner, 2026-11-18): verify-tests.py's in-run retries already tell a flake from a real
  failure. A manual dispatch with `force` always runs.

- A push to main also starts a run (#4839), through .github/workflows/main-t3-push.yml: `kick` dispatches main-t3.yml
  unless a main-t3 run did simulator work in the last FLOOR_MINUTES (3 hours), so a busy day costs one run in 3
  hours, as the schedule did. A skipped push is not queued: the next tick finds the head with no status. Every Mac run
  stays in main-t3.yml's one concurrency group, so runs are one at a time and in order, and a dispatched run decides
  like a tick, so it never loses a tick or a release cut it replaces in the queue.

Subcommands:
- decide --sha SHA [--retry-of RUN]: print and write `run=true|false` to $GITHUB_OUTPUT. `--retry-of` comes from
  main-t3.yml's `retry` job, which starts one more run after a runner fault (#5671); it only adds to the reason.
- kick [--floor-minutes N] [--ref REF]: dispatch main-t3.yml unless a run did simulator work inside the floor, or a
  run or re-run is waiting, however old its run (#6898). Reads this workflow's recent and waiting runs and jobs; reads
  and writes no commit status.
- run --sha SHA --run-url URL: set `pending`, run both app plans (AppBehavior and AudioAdapters, every test in them)
  through scripts/lane_t3.py's T3 machinery (moved out of lane-runner.py, #4769) on a fresh simulator clone, set the final status, and on `failure` open or
  update the one open "Main T3 failed on <sha7>" issue (label `regression`, marker MARKER). On `success` it closes
  that issue with a note. Tests that failed and passed on a retry are logged on the flake tally (#2176) as the lane
  does. Exits 0 only on `success`.
- lost --sha SHA --run-url URL: the job died after `pending`; set `error` so the next tick retries.
- retry --sha SHA --run-id ID --t3-result R [--force] [--ref REF]: main-t3.yml's `retry` job after a runner fault (#5671).
  An `abandoned` or `cancelled` result counts only when the job's annotation says no hosted runner took it
  (no_runner.py, #7042): a run
  a person or a newer run cancelled says so instead, and is left alone, as is anything unreadable. Dispatch
  one more run of SHA, marked `retry_of`, unless another main-t3 run is already waiting in the concurrency group: GitHub
  keeps one pending run per group and a new one cancels it, so a dispatch would push out a waiting tick (the 13:30 and
  22:30 UTC runs before the owner's phone builds). The waiting run decides on main's head, and the one-`error` rule
  retries the faulted commit there if it is still the head.

Bisecting a red main is #4574's, in scripts/main_t3_bisect.py: this issue names the failing tests, the previous green
SHA and the merges between; the bisection narrows them to one merge and opens a `ready` + `regression` issue for it.
Environment: GH_TOKEN and GH_REPO (the workflow's). Stdlib only, Python 3.9-compatible.
"""
from __future__ import annotations

import argparse
import datetime
import importlib.util
import json
import os
from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
CONTEXT = 'main-t3'
DESCRIPTION_LIMIT = 140  # GitHub's limit on a commit status description
STALE_PENDING = datetime.timedelta(hours=5)  # main-t3.yml's job limit is 3 h; a pending older than this was lost
ERROR_RETRIES = 1
FLOOR_MINUTES = 180  # #4839: the least time between two push-started runs
RUN_JOB_PREFIX = 'main-t3:'  # the simulator job's name in main-t3.yml; the decide job is not work
RUNS_LOOKED_AT = 40
MARKER = '<!-- main-t3-failure -->'
STATE_MARKER = re.compile(r'<!-- main-t3-state: (\{.*?\}) -->')
ISSUE_LABEL = 'regression'
BOT = 'github-actions[bot]'
TRUSTED_APP_SLUGS = ('spoken-margins-agent',)  # the agents' GitHub App (#4915); kept equal to comment_trust.py's
TRUSTED_ASSOCIATIONS = ('OWNER', 'MEMBER', 'COLLABORATOR')
TARGET_PREFIX = 'SpokenMarginsAppTests/'
PLANS = ('app', 'adapters')  # lane-runner.py's PLANS keys: AppBehavior and AudioAdapters, in that order
BODY_LIMIT = 60000  # GitHub's issue body limit is 65536
FAILURES_SHOWN = 60
MERGES_SHOWN = 40
HISTORY_PAGES = 3  # 300 commits back for the last green
# The whole plans on a 3-core hosted Mac: hosted-integration.yml needed an hour for --plan app alone (#2596). This is
# lane-runner.py's budget for each verify-tests.py run (build, then each plan), replacing its per-PR T3_TIMEOUT.
RUN_TIMEOUT = 100 * 60
VERDICT_STATE = {'PASS': 'success', 'FAIL': 'failure', 'INCONCLUSIVE': 'error'}
# #4664: xcodebuild could not fetch a package or its binary target (a TLS certificate error on
# download.onnxruntime.ai, a dropped connection, a clone that timed out). That is the hosted Mac's network, not main.
PACKAGE_RESOLVE_ERROR = 'Could not resolve package dependencies'
PACKAGE_FETCH_FAULT = re.compile(
    r'failed downloading|downloadError|certificate for this server|Could not resolve host|'
    r'network connection was lost|connection (?:was )?(?:reset|refused|timed out)|operation timed out|'
    r'Failed to clone|could not read from remote repository|unable to access', re.IGNORECASE)
BUILD_LOG_LIMIT = 4_000_000


# ---- Pure logic (scripts/tests/test_main_t3.py) ---------------------------------------------------

def parse_time(stamp: str) -> datetime.datetime:
    return datetime.datetime.strptime(stamp, '%Y-%m-%dT%H:%M:%SZ').replace(tzinfo=datetime.timezone.utc)


# The Release launch check (#6028, scripts/release_launch.py), a second job of the same workflow with its own status.
LAUNCH_CONTEXT = 'release-launch'


def should_run(statuses: list, now: datetime.datetime, force: bool = False, context: str | None = None) -> tuple:
    """(run?, why) for one check (`main-t3`, or `release-launch` #6028) from the commit's statuses as GitHub lists them
    (newest first, any context). Each check decides alone, so a fault or a lost run of one is retried at the next tick
    without running the other again. `context` None means the module's CONTEXT, read at call time."""
    context = context or CONTEXT
    if force:
        return True, 'forced by a manual dispatch'
    ours = sorted((s for s in statuses if s.get('context') == context),
                  key=lambda s: s.get('created_at') or '', reverse=True)
    if not ours:
        return True, f'no {context} status on this commit yet'
    newest = ours[0]
    state = newest.get('state')
    if state == 'pending':
        age = now - parse_time(newest['created_at'])
        if age > STALE_PENDING:
            return True, f'its {context} run has been pending for {int(age.total_seconds() // 3600)} h (lost)'
        return False, f'a {context} run is in progress on this commit'
    if state == 'error':
        errors = sum(1 for s in ours if s.get('state') == 'error')
        if errors <= ERROR_RETRIES:
            return True, f'its {context} run hit a runner fault; one retry'
        return False, f'{errors} {context} runner faults on this commit already; waiting for main to move'
    return False, f'already tested: {context} {state}'


def retry_note(retry_of: str) -> str:
    """What a run started by main-t3.yml's `retry` job adds to its decision (#5671): which run's runner fault it
    retries, so the evidence says this is the one self-retry and not a fresh tick."""
    return f'; the one retry of run {retry_of} after its runner fault (#5671)' if retry_of else ''


WAITING_STATES = ('queued', 'pending', 'waiting', 'requested')  # a run not started yet (GitHub's run `status`)


def waiting_runs(runs: list, current: str = '') -> list:
    """The main-t3 runs that have not started, other than `current`, from the workflow's run listing."""
    return [r for r in runs if r.get('status') in WAITING_STATES and str(r.get('id')) != str(current)]


def waiting_note(runs: list) -> str:
    return ', '.join(f'{r.get("id")} ({r.get("event")})' for r in runs)


def recent_work_start(runs: list, now: datetime.datetime, floor: datetime.timedelta, current: str = ''):
    """When a main-t3 run other than `current` last started its simulator job within `floor`, or None.

    `runs` is [{'id', 'created_at', 'jobs': [{'name', 'status', 'conclusion', 'started_at'}]}] as GitHub lists them.
    A run whose simulator job was skipped (the decide job said no) did no work and does not count; one still queued or
    running does, so two pushes in a row cannot start two runs.
    """
    newest = None
    for run in runs:
        if str(run.get('id')) == str(current):
            continue
        for job in run.get('jobs') or []:
            if not (job.get('name') or '').startswith(RUN_JOB_PREFIX) or job.get('conclusion') in ('skipped', 'cancelled'):
                continue
            started = parse_time(job.get('started_at') or run['created_at'])
            if now - started < floor and (newest is None or started > newest):
                newest = started
    return newest


def package_fetch_fault(log_text: str) -> bool:
    """True when a build log says package resolution failed because a download or clone failed. A resolution error
    with no such cause (a bad Package.resolved, a missing version) is main's own and stays a failure."""
    return PACKAGE_RESOLVE_ERROR in log_text and bool(PACKAGE_FETCH_FAULT.search(log_text))


def fetch_fault_in_builds(evidence: Path) -> bool:
    for log in sorted(evidence.glob('verify-*/build-for-testing.log')):
        try:
            with open(log, errors='replace') as handle:
                if package_fetch_fault(handle.read(BUILD_LOG_LIMIT)):
                    return True
        except OSError:
            continue
    return False


def state_after_build_fault(state: str, results: dict, fetch_fault: bool) -> str:
    """A failure with no test run or failed, whose build could not fetch its packages, is a runner fault: `error`,
    so the next tick retries once (should_run) instead of leaving the commit red until main moves."""
    if state == 'failure' and fetch_fault and not results.get('failed') and not results.get('passed'):
        return 'error'
    return state


UNEXPECTED_SKIP = re.compile(r'Unexpected skip: ([^\s;]+)')
SKIP_LINE = re.compile(r'^\w+: Unexpected skip: ')


def unexpected_skips(details: list) -> list:
    """The tests a run's details name as unexpected skips, in order, once each. verify-tests.py joins a step's errors
    with '; ', so one detail line can name several."""
    found = [m.group(1) for d in details if SKIP_LINE.match(d or '') for m in UNEXPECTED_SKIP.finditer(d)]
    return list(dict.fromkeys(found))


SKIP_STATUS = 'runner fault: unexpected skip: '
SKIP_IN_STATUS = re.compile(r'[Uu]nexpected skip: (\S+)')


def skip_seen_before(earlier: list, skipped: list) -> bool:
    """Whether an earlier main-t3 status on this commit was a runner fault for one of the tests this run skipped (#7016).
    A different test skipping on the retry is no repeat: each may be the runner's state. The status line is cut to
    DESCRIPTION_LIMIT, so the name it gives may be a prefix ending in '...'."""
    names = {short_test(test) for test in skipped}
    for status in earlier:
        if status.get('state') != 'error':
            continue
        for match in SKIP_IN_STATUS.finditer(status.get('description') or ''):
            seen = short_test(match.group(1).rstrip(';')).removesuffix('...')
            if seen and any(name.startswith(seen) for name in names):
                return True
    return False


def state_after_unexpected_skips(state: str, results: dict, details: list, seen_before: bool) -> tuple:
    """(state, results) for a run whose tests ran and which ended INCONCLUSIVE because a test skipped that the plan
    doesn't allow. The first time on a commit it stays `error`: some app tests skip on the runner's state (a wedged voice
    service, heat), and `error` gets its one retry. When the commit's earlier run ended the same way (`seen_before`), the
    skip is in main's tests: `failure`, with the skipped tests named as failed, so the failure issue is filed. #7016: a
    test drawn only in the iPhone SE's window skipped on main-t3's iPhone 17 on every run, and six runs in a row read as
    runner faults that filed nothing."""
    skipped = unexpected_skips(details)
    if state != 'error' or not skipped or not results.get('passed') or not seen_before:
        return state, results
    failed = list(results.get('failed') or [])
    named = {test for test, _ in failed}
    failed += [(test, ['skipped again, and the plan allows no skip on main-t3 (#7016)'])
               for test in skipped if test not in named]
    return 'failure', {**results, 'failed': failed}


def short_test(name: str) -> str:
    return name[len(TARGET_PREFIX):] if name.startswith(TARGET_PREFIX) else name


def pick_manifests(found: dict) -> dict:
    """One manifest per plan from {output folder name: manifest}: an overload rerun (`-retry`) replaces the first run,
    and a fresh-clone rerun (`-fresh`) counts only for its failures (lane-runner.py: it is evidence otherwise)."""
    chosen = {}
    for plan in PLANS:
        base = f'verify-{plan}'
        manifest = found.get(base + '-retry') or found.get(base)
        if manifest is None:
            continue
        fresh = found.get(base + '-fresh')
        chosen[plan] = (manifest, fresh)
    return chosen


def collect_results(chosen: dict) -> dict:
    """Passed count, failing tests with their messages, and tests that passed on a retry."""
    passed, failed, retried = 0, {}, set()
    for manifest, fresh in chosen.values():
        for source in (manifest, fresh):
            if not source:
                continue
            for step in source.get('steps', []):
                retried.update(step.get('passed_on_retry') or [])
                for test, record in (step.get('tests') or {}).items():
                    if source is manifest and record.get('status') == 'passed':
                        passed += 1
                    if record.get('status') == 'failed':
                        failed.setdefault(test, [])
                        for message in record.get('retry_failures') or []:
                            if message and message not in failed[test]:
                                failed[test].append(message)
                    if record.get('passed_on_retry'):
                        retried.add(test)
    return {'passed': passed, 'failed': [(t, failed[t]) for t in sorted(failed)], 'retried': sorted(retried)}


def truncate(text: str, limit: int) -> str:
    text = ' '.join(text.split())
    return text if len(text) <= limit else text[:limit - 3].rstrip() + '...'


# Detail lines that report how long a step took or what was retried, not what went wrong. The lane writes them for every
# run (a passing build says "took 7m44s"), so the status line skips them to name the line that says what failed.
NEUTRAL_DETAIL = re.compile(
    r'^(shared build before simulator boot took |boot of the cloned simulator took |'
    r'template preparation and simulator clone took |test-scope |\w+: passed on retry|'
    r'boot stall on the first clone |tolerated one SpringBoard change |\w+: recovered after 1 startup stall|'
    r'Template retry \(#5469\): )')


def first_problem(details: list, default: str) -> str:
    """The first detail that names a fault; failing that the first detail at all; failing that `default`."""
    named = [d for d in details if d]
    return next((d for d in named if not NEUTRAL_DETAIL.match(d)), named[0] if named else default)


def description(state: str, results: dict, details: list) -> str:
    """The status line: '1870 passed', '3 failed: A/testB, ...', or the runner fault, within 140 characters."""
    passed, failed = results.get('passed', 0), results.get('failed', [])
    if state == 'success':
        retried = len(results.get('retried', []))
        return truncate(f'{passed} passed' + (f', {retried} on retry' if retried else ''), DESCRIPTION_LIMIT)
    if state == 'pending':
        return 'running the whole app suite'
    if state == 'failure':
        if failed:
            return truncate(f'{len(failed)} failed: ' + ', '.join(short_test(t) for t, _ in failed), DESCRIPTION_LIMIT)
        first = first_problem(details, 'the build or a plan failed')
        return truncate(f'failed, no test result: {first}', DESCRIPTION_LIMIT)
    if skipped := unexpected_skips(details):
        # The line names the skip whatever came first, so the retry can tell it repeats (skip_seen_before).
        more = f' (+{len(skipped) - 1} more)' if len(skipped) > 1 else ''
        return truncate(f'{SKIP_STATUS}{short_test(skipped[0])}{more}', DESCRIPTION_LIMIT)
    first = first_problem(details, 'no test result')
    return truncate(f'runner fault: {first}', DESCRIPTION_LIMIT)


def status_payload(state: str, run_url: str, text: str) -> dict:
    if state not in ('success', 'failure', 'error', 'pending'):
        raise ValueError(f'not a commit status state: {state}')
    return {'state': state, 'context': CONTEXT, 'target_url': run_url, 'description': truncate(text, DESCRIPTION_LIMIT)}


def last_green(nodes: list, exclude: str = '') -> str | None:
    """The nearest commit on a history listing's first-parent line whose main-t3 status is a success (GraphQL: oid,
    parents, status.context.state). Nearest by ancestry, never by commit date, which is how GitHub lists it (#6721)."""
    if str(ROOT / 'scripts') not in sys.path:
        sys.path.insert(0, str(ROOT / 'scripts'))
    import main_t3_gate
    line, _ = main_t3_gate.first_parent_line(nodes, exclude)
    for node in line:
        context = ((node.get('status') or {}).get('context') or {})
        if node.get('oid') != exclude and context.get('state') == 'SUCCESS':
            return node['oid']
    return None


def trusted(item: dict) -> bool:
    bots = (BOT,) + tuple(f'{slug}[bot]' for slug in TRUSTED_APP_SLUGS)
    return (item.get('user') or {}).get('login') in bots or item.get('author_association') in TRUSTED_ASSOCIATIONS


def find_open_issue(issues: list) -> dict | None:
    """The open failure issue this script keeps (its marker, from the workflow's bot or a collaborator), oldest first."""
    found = [i for i in issues if 'pull_request' not in i and MARKER in (i.get('body') or '') and trusted(i)]
    return min(found, key=lambda i: i['number']) if found else None


def issue_state(issue: dict | None) -> dict:
    match = STATE_MARKER.search((issue or {}).get('body') or '')
    if not match:
        return {}
    try:
        return json.loads(match.group(1))
    except ValueError:
        return {}


def issue_title(sha: str) -> str:
    return f'Main T3 failed on {sha[:7]}'


def issue_body(sha: str, run_url: str, results: dict, details: list, green: str | None, merges: list,
               first_failed: str | None = None) -> str:
    first_failed = first_failed or sha
    failed = results.get('failed', [])
    state = {'first_failed': first_failed, 'latest': sha, 'last_green': green,
             'failed': [t for t, _ in failed][:200]}
    lines = [MARKER, f'<!-- main-t3-state: {json.dumps(state, sort_keys=True).replace("-->", "")} -->', '',
             f'The scheduled T3 on main (`main-t3`, #4573) failed on `{sha}`: {run_url}', '']
    if first_failed != sha:
        lines += [f'It first failed on `{first_failed}` and is still failing.', '']
    lines.append(f'- Last green `main-t3`: `{green}`' if green else
                 f'- Last green `main-t3`: none in the last {HISTORY_PAGES * 100} commits')
    lines.append(f'- Passed: {results.get("passed", 0)}. Failed: {len(failed)}.')
    if results.get('retried'):
        lines.append(f'- Passed on retry (counted as passes, logged on the flake tally): '
                     f'{", ".join(short_test(t) for t in results["retried"])}')
    lines += ['', f'## Failing tests ({len(failed)})', '']
    if failed:
        for test, messages in failed[:FAILURES_SHOWN]:
            said = ' | '.join(messages)
            lines.append(f'- `{short_test(test)}`' + (f': {truncate(said, 400)}' if said else ': no assertion message kept'))
        if len(failed) > FAILURES_SHOWN:
            lines.append(f'- and {len(failed) - FAILURES_SHOWN} more; the run\'s evidence artifact has them all')
    else:
        lines.append('No single test failed; the build or a plan did. What the run said:')
        lines += [f'- {truncate(d, 400)}' for d in details[:15]]
    if green:
        lines += ['', f'## Merges since the last green ({len(merges)})', '',
                  f'First-parent commits in `{green[:7]}..{sha[:7]}`:', '']
        lines += [f'- {m}' for m in merges[:MERGES_SHOWN]]
        if len(merges) > MERGES_SHOWN:
            lines.append(f'- and {len(merges) - MERGES_SHOWN} more')
    lines += ['', 'Evidence: the run\'s `main-t3-evidence` artifact (logs and manifests). Finding the culprit is '
              '#4574. This issue is updated by each failing run and closed by the first green one.', '',
              '_Posted by scripts/main_t3.py from .github/workflows/main-t3.yml._']
    body = '\n'.join(lines)
    return body if len(body) <= BODY_LIMIT else body[:BODY_LIMIT - 40] + '\n\n(cut to fit GitHub\'s limit)'


def still_failing_note(sha: str, run_url: str, results: dict, previous: list) -> str:
    now = [t for t, _ in results.get('failed', [])]
    new = [short_test(t) for t in now if t not in previous]
    fixed = [short_test(t) for t in previous if t not in now]
    parts = [f'Still failing on `{sha[:7]}` ({run_url}): {len(now)} failed, {results.get("passed", 0)} passed.']
    if new:
        parts.append(f'Newly failing: {", ".join(new[:20])}.')
    if fixed:
        parts.append(f'Now passing: {", ".join(fixed[:20])}.')
    return ' '.join(parts)


# ---- GitHub ---------------------------------------------------------------------------------------

def gh(*args: str, stdin: str | None = None) -> str:
    done = subprocess.run(['gh', *args], input=stdin, capture_output=True, text=True)
    if done.returncode:
        raise RuntimeError(f'gh {" ".join(args[:3])}: {done.stderr.strip()[:300]}')
    return done.stdout


def repo() -> str:
    return os.environ['GH_REPO']


def statuses(sha: str) -> list:
    return json.loads(gh('api', f'repos/{repo()}/commits/{sha}/statuses?per_page=100'))


def recent_runs(now: datetime.datetime, floor: datetime.timedelta) -> list:
    """The workflow's runs created inside the floor (plus the one just before it, which may still be running), each
    with its jobs. A few API calls: the floor holds at most a day's worth of pushes."""
    listing = json.loads(gh('api', f'repos/{repo()}/actions/workflows/main-t3.yml/runs?per_page={RUNS_LOOKED_AT}'))
    found = []
    for run in listing.get('workflow_runs', []):
        if now - parse_time(run['created_at']) > floor + datetime.timedelta(hours=1):
            continue
        jobs = json.loads(gh('api', f'repos/{repo()}/actions/runs/{run["id"]}/jobs?per_page=10'))
        found.append({'id': run['id'], 'created_at': run['created_at'], 'jobs': jobs.get('jobs', [])})
    return found


def listed_waiting_runs(current: str = '') -> list:
    """Every main-t3 run or re-run that has not started, however old. Asked by status, one call each: a re-run keeps its
    run's `created_at`, so a newest-first listing can leave it out while it holds the one pending slot (#6898)."""
    found = {}
    for status in WAITING_STATES:
        listing = json.loads(gh('api', f'repos/{repo()}/actions/workflows/main-t3.yml/runs?status={status}&per_page=20'))
        found.update((r.get('id'), r) for r in waiting_runs(listing.get('workflow_runs', []), current))
    return list(found.values())


def set_status(sha: str, payload: dict) -> None:
    gh('api', '-X', 'POST', f'repos/{repo()}/statuses/{sha}', '--input', '-', stdin=json.dumps(payload))
    print(f'{CONTEXT} on {sha[:7]}: {payload["state"]} ({payload["description"]})', flush=True)


HISTORY_QUERY = '''query($owner: String!, $name: String!, $expr: String!, $after: String) {
  repository(owner: $owner, name: $name) { object(expression: $expr) { ... on Commit {
    history(first: 100, after: $after) { pageInfo { hasNextPage endCursor }
      nodes { oid parents(first: 1) { nodes { oid } } status { context(name: "%s") { state } } } } } } } }''' % CONTEXT


def find_last_green(sha: str) -> str | None:
    owner, name = repo().split('/', 1)
    after = None
    nodes = []
    for _ in range(HISTORY_PAGES):
        args = ['api', 'graphql', '-f', f'query={HISTORY_QUERY}', '-f', f'owner={owner}', '-f', f'name={name}',
                '-f', f'expr={sha}']
        if after:
            args += ['-f', f'after={after}']
        history = json.loads(gh(*args))['data']['repository']['object']['history']
        nodes += history['nodes']  # the pages come by commit date, so the first-parent line is walked over all of them
        found = last_green(nodes, exclude=sha)
        if found or not history['pageInfo']['hasNextPage']:
            return found
        after = history['pageInfo']['endCursor']
    return None


def merges_between(green: str, sha: str) -> list:
    done = subprocess.run(['git', 'log', '--first-parent', '--format=%h %s', f'{green}..{sha}'], cwd=ROOT,
                          capture_output=True, text=True)
    return done.stdout.splitlines() if done.returncode == 0 else [f'(git log failed: {done.stderr.strip()[:200]})']


def open_issues() -> list:
    lines = gh('api', '--paginate', '--jq', '.[] | @json',
               f'repos/{repo()}/issues?state=open&labels={ISSUE_LABEL}&per_page=100')
    return [json.loads(line) for line in lines.splitlines() if line.strip()]


def report_failure(sha: str, run_url: str, results: dict, details: list) -> str:
    try:
        green = find_last_green(sha)
    except (RuntimeError, KeyError, TypeError, ValueError) as error:
        print(f'Could not find the last green {CONTEXT}: {error}', flush=True)
        green = None
    merges = merges_between(green, sha) if green else []
    issue = find_open_issue(open_issues())
    if issue is None:
        body = issue_body(sha, run_url, results, details, green, merges)
        return gh('issue', 'create', '-R', repo(), '--title', issue_title(sha), '--label', ISSUE_LABEL,
                  '--body-file', '-', stdin=body).strip()
    previous = issue_state(issue)
    body = issue_body(sha, run_url, results, details, green, merges, previous.get('first_failed'))
    number = str(issue['number'])
    gh('issue', 'edit', number, '-R', repo(), '--body-file', '-', stdin=body)
    gh('issue', 'comment', number, '-R', repo(), '--body-file', '-',
       stdin=still_failing_note(sha, run_url, results, previous.get('failed') or []))
    return issue['html_url']


def close_on_green(sha: str, run_url: str, results: dict) -> None:
    issue = find_open_issue(open_issues())
    if issue is None:
        return
    gh('issue', 'close', str(issue['number']), '-R', repo(), '--reason', 'completed', '--comment',
       f'`{CONTEXT}` passed on `{sha[:7]}` ({run_url}): {results["passed"]} passed. Closing; the next failing run '
       'opens a new issue.')


# ---- The run --------------------------------------------------------------------------------------

def load_lane_t3():
    spec = importlib.util.spec_from_file_location('lane_t3', ROOT / 'scripts/lane_t3.py')
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def read_manifests(evidence: Path) -> dict:
    found = {}
    for output in evidence.glob('verify-*'):
        try:
            found[output.name] = json.loads((output / 'manifest.json').read_text())
        except (OSError, ValueError):
            continue
    return found


# #5469: the template or clone faults that may get one more template. A fault that names a crash report, a device
# marked unsafe (the watcher's SpringBoard stop, a late report) or a boot stall that boot_with_retry already retried
# on a fresh device is never retried here: a crash that reaches these messages was already judged stop-worthy (lone
# system-process crashes are only warnings), and AGENTS.md says not to switch devices to get around a flood.
RETRYABLE_TEMPLATE_FAULT = re.compile(r'not ready after \d+s|gone from simctl\'s device list after release|'
                                      r'state \w+ after release|no reason recorded|'
                                      # A simctl call that never answered (#4438): on an overloaded hosted Mac
                                      # `simctl shutdown` of the just-booted template timed out after 120 s
                                      # (load 634 and 637 on #4411, 247 on #5559). It names no crash.
                                      r"\['xcrun', 'simctl', '\w+'.*timed out after \d+ seconds")
# lane_t3.py adds this to a simctl timeout when the 1-minute load average was over the overload line.
OVERLOADED_FAULT = 'Runner overloaded:'
UNRETRYABLE_TEMPLATE_FAULT = re.compile(r'crash|\.ips\b|marked unsafe:|Boot stall, then|SpringBoard', re.IGNORECASE)


def template_fault_retry(verdict: str, where: str, details: list, plans_started: bool = False) -> bool:
    """True when a run ended before any test because the template or its clone failed in a way that names no crash:
    such a run gets one more template in the same job (#5469).

    On a fresh hosted Mac the template's first boot timed out or ended unusable twice in a row on the same commit
    (runs 46202525033 and 46203035950, and on 9d1eafa on 2026-11-27), and the next tick's one `error` retry was then
    spent too, so main went unchecked. No app was installed and no test ran, so a second template hides nothing about
    main. `plans_started` (a verify-<plan> folder exists) rules out a fault raised after the tests, such as a
    shutdown that hung at release: those plans must not run twice."""
    if verdict != 'INCONCLUSIVE' or where != 'no simulator' or plans_started:
        return False
    faults = [d for d in details if d.startswith('Template or clone failed:')]
    return bool(faults) and all(RETRYABLE_TEMPLATE_FAULT.search(d) and not UNRETRYABLE_TEMPLATE_FAULT.search(d)
                                for d in faults)


def unsafe_marks() -> set:
    """The simulators lane_sim.py has marked unsafe (a crash, a SpringBoard change, a hung boot)."""
    sys.path.insert(0, str(ROOT / 'scripts'))
    import lane_sim
    return set(lane_sim.unsafe_devices())


def plans_started(evidence: Path) -> bool:
    """A test plan's output folder exists: the run got past the template and clone."""
    return any(p.is_dir() and p.name != 'verify-build' for p in evidence.glob('verify-*'))


def run_suite(sha: str, run_id: str, evidence: Path, grouped: dict | None = None, label: str = 'main',
              log_retries: bool = True):
    """lane_t3.py's T3 on a fresh clone with every test of both plans (no --only-testing), or the `grouped`
    selectors (branch_t3.py, #4839). Returns (verdict, ran, details, crashes, results). `log_retries` False makes no
    GitHub call, for a run that holds no token. A run whose template or clone failed before any test gets one more
    template (template_fault_retry); the build is reused, and the first attempt's clone log is kept beside it."""
    lane = load_lane_t3()
    lane.T3_TIMEOUT = RUN_TIMEOUT
    if grouped is None:
        grouped = {plan: [] for plan in PLANS}  # an empty selector list runs the whole plan
    request = f'{label}-{sha[:7]}-{run_id}'
    unsafe_before = unsafe_marks()
    verdict, where, ran, details, crashes, _ = lane._run_t3_grouped(grouped, request, evidence)
    # A device marked unsafe during this attempt was stopped for a crash, even when a later cleanup call's timeout
    # is what the details show (#4438 audit on 7d4bb58): no second template then.
    marked = unsafe_marks() - unsafe_before
    if marked:
        print(f'{CONTEXT}: marked unsafe during this attempt: {", ".join(sorted(marked))}; no template retry.',
              flush=True)
    if not marked and template_fault_retry(verdict, where, details, plans_started(evidence)):
        first = [d for d in details if d.startswith('Template or clone failed:')][0]
        print(f'{CONTEXT}: {first}. No test ran, so one more template in this job (#5469).', flush=True)
        clone_log = evidence / 'simulator-clone.log'
        if clone_log.exists():
            clone_log.replace(evidence / 'simulator-clone-attempt-1.log')
        waited = ''
        if OVERLOADED_FAULT in first:
            # #4438: a timeout under overload would likely recur at once, so give the load up to
            # lane_t3.OVERLOAD_WAIT to come back under the line first; the retry goes ahead either way.
            seconds, after = lane.wait_for_quiet_runner(lane.overload_line())
            waited = (f' Waited {lane.duration(seconds)} for the load to fall before the retry'
                      + (f' (load then {after:g}).' if after is not None else '.'))
            print(f'{CONTEXT}:{waited}', flush=True)
        verdict, where, ran, details, crashes, _ = lane._run_t3_grouped(grouped, f'{request}-r', evidence)
        details = [*details, f'Template retry (#5469): attempt 1 ended before any test: {first}{waited}']
    results = collect_results(pick_manifests(read_manifests(evidence)))
    if log_retries:
        try:
            lane.log_retry_passes(evidence, repo(), sha, run_id, lane.RepoTally(repo()))
        except Exception as error:  # noqa: BLE001 - the verdict is already decided
            print(f'Could not log the retry-passes: {error!r}', flush=True)
    return verdict, f'{where}; {ran}', details, crashes, results


def write_outputs(**values) -> None:
    path = os.environ.get('GITHUB_OUTPUT')
    if path:
        with open(path, 'a') as out:
            for key, value in values.items():
                out.write(f'{key}={value}\n')


def write_summary(text: str) -> None:
    path = os.environ.get('GITHUB_STEP_SUMMARY')
    if path:
        with open(path, 'a') as out:
            out.write(text + '\n')


def command_decide(args) -> int:
    now = datetime.datetime.now(datetime.timezone.utc)
    found = statuses(args.sha)
    run, why = should_run(found, now, args.force)
    why += retry_note(args.retry_of)
    if args.launch_only:
        # #6028: a dispatch for a commit whose release-launch is missing or faulted re-runs only that check.
        # main-t3 itself still runs when it has no result or a fault, just not forced again (audit on a1695ca).
        run, why = should_run(found, now)
    # A retry dispatch re-tests main-t3's fault; a Release launch already green on the commit is not run again.
    launch, launch_why = should_run(found, now, args.force and not args.retry_of, context=LAUNCH_CONTEXT)
    print(f'{CONTEXT} on {args.sha[:7]}: {"run" if run else "skip"} ({why})')
    print(f'{LAUNCH_CONTEXT} on {args.sha[:7]}: {"run" if launch else "skip"} ({launch_why})')
    write_outputs(run=str(run).lower(), launch=str(launch).lower())
    write_summary(f'{CONTEXT} on `{args.sha[:7]}`: {"run" if run else "skip"}, {why}.\n\n'
                  f'{LAUNCH_CONTEXT}: {"run" if launch else "skip"}, {launch_why}.')
    return 0


def command_kick(args) -> int:
    """A push to main (main-t3-push.yml): dispatch main-t3.yml unless a run did simulator work inside the floor, or a
    run or re-run is waiting: GitHub keeps one pending run per concurrency group and a new one cancels it (#6898). The
    dispatched run decides like a tick, from the head's own status. Never reads or writes a commit status."""
    now = datetime.datetime.now(datetime.timezone.utc)
    floor = datetime.timedelta(minutes=args.floor_minutes)
    started = recent_work_start(recent_runs(now, floor), now, floor)
    if started:
        why = f'a {CONTEXT} run started at {started:%H:%M}Z, inside the {args.floor_minutes}-minute floor; the next tick tests the head'
        print(f'{CONTEXT} push: skip ({why})')
        write_summary(f'{CONTEXT} push: skip, {why}.')
        return 0
    waiting = listed_waiting_runs()  # asked last, closest to the dispatch
    if waiting:
        why = f'run {waiting_note(waiting)} is already waiting and a new run would cancel it'
        print(f'{CONTEXT} push: skip ({why})')
        write_summary(f'{CONTEXT} push: skip, {why} (#6898).')
        return 0
    gh('workflow', 'run', 'main-t3.yml', '-R', repo(), '--ref', args.ref)
    print(f'{CONTEXT} push: dispatched main-t3.yml on {args.ref}')
    write_summary(f'{CONTEXT} push: dispatched main-t3.yml on `{args.ref}`; no run in the last {args.floor_minutes} minutes.')
    return 0


def suite_got_no_runner(run_id: str) -> bool:
    """Whether GitHub dropped this run's suite job without ever giving it a hosted Mac (#7042). The job ran no step, so
    there is no output to read: only its annotation tells this from a cancel. A read that fails says no."""
    if str(ROOT / 'scripts') not in sys.path:
        sys.path.insert(0, str(ROOT / 'scripts'))
    import no_runner
    try:
        jobs = json.loads(gh('api', f'repos/{repo()}/actions/runs/{run_id}/jobs?per_page=100'))['jobs']
        suite = [j for j in jobs if (j.get('name') or '').startswith(RUN_JOB_PREFIX)]
        return bool(suite) and all(no_runner.not_acquired(json.loads(
            gh('api', f'repos/{repo()}/check-runs/{j["id"]}/annotations?per_page=100'))) for j in suite)
    except (RuntimeError, ValueError, KeyError, subprocess.SubprocessError) as error:
        print(f'::warning::Could not read why the suite job of run {run_id} was cancelled: {error}', flush=True)
        return False


def command_retry(args) -> int:
    """One more run after a runner fault (#5671), unless a run is already waiting: never cancel a queued tick."""
    if args.t3_result != 'failure' and not suite_got_no_runner(args.run_id):
        why = f'the suite job on {args.sha[:7]} was cancelled, not dropped for want of a runner; no retry'
        print(f'{CONTEXT}: {why}', flush=True)
        write_summary(f'{CONTEXT}: {why} (#7042).')
        return 0
    waiting = listed_waiting_runs(args.run_id)
    if waiting:
        why = (f'runner fault on {args.sha[:7]}; no retry dispatched, because run {waiting_note(waiting)} is already '
               f'waiting and a new '
               f'run would cancel it. It decides on main\'s head, and retries {args.sha[:7]} if that is still the head')
        print(f'{CONTEXT}: {why}', flush=True)
        write_summary(f'{CONTEXT}: {why} (#5671).')
        return 0
    gh('workflow', 'run', 'main-t3.yml', '-R', repo(), '--ref', args.ref, '-f', f'sha={args.sha}',
       '-f', f'force={"true" if args.force else "false"}', '-f', f'retry_of={args.run_id}')
    why = f'runner fault on {args.sha[:7]}: dispatched one retry of run {args.run_id} on a fresh runner'
    print(f'{CONTEXT}: {why}', flush=True)
    write_summary(f'{CONTEXT}: {why} (#5671). A second fault waits for the next tick.')
    return 0


def command_run(args) -> int:
    os.chdir(ROOT)
    write_outputs(started='true')  # the suite began: a job that dies from here (a timeout) is not retried at once
    evidence = Path(args.evidence)
    evidence.mkdir(parents=True, exist_ok=True)
    set_status(args.sha, status_payload('pending', args.run_url, description('pending', {}, [])))
    try:
        verdict, ran, details, crashes, results = run_suite(args.sha, args.run_id, evidence)
    except Exception as error:  # noqa: BLE001 - a crash in the lane's machinery is a runner fault, not main's
        verdict, ran, details, crashes, results = ('INCONCLUSIVE', 'nothing', [f'main_t3.py stopped: {error!r}'],
                                                   'unknown', {'passed': 0, 'failed': [], 'retried': []})
    state = VERDICT_STATE.get(verdict, 'error')  # a crash flood with no failed test is INCONCLUSIVE there: `error`
    state = state_after_build_fault(state, results, fetch_fault_in_builds(evidence))
    if state == 'error' and unexpected_skips(details):
        try:
            earlier = [s for s in statuses(args.sha) if s.get('context') == CONTEXT]
        except (RuntimeError, ValueError, subprocess.SubprocessError) as error:
            print(f'::warning::Could not read the earlier {CONTEXT} statuses: {error}', flush=True)
            earlier = []
        state, results = state_after_unexpected_skips(state, results, details, skip_seen_before(earlier, unexpected_skips(details)))
    text = description(state, results, details)
    set_status(args.sha, status_payload(state, args.run_url, text))
    write_outputs(state=state)
    (evidence / 'main-t3.json').write_text(json.dumps({'sha': args.sha, 'state': state, 'verdict': verdict,
                                                        'description': text, 'ran': ran, 'crashes': crashes,
                                                        'results': results, 'details': details}, indent=2) + '\n')
    write_summary('\n'.join([f'## {CONTEXT} on `{args.sha[:7]}`: {state}', '', text, '', f'Ran: {ran}',
                             f'Crashes: {crashes}', '', *[f'- {truncate(d, 500)}' for d in details[:40]]]))
    try:
        if state == 'failure':
            print(f'Failure issue: {report_failure(args.sha, args.run_url, results, details)}', flush=True)
        elif state == 'success':
            close_on_green(args.sha, args.run_url, results)
    except (RuntimeError, KeyError, ValueError) as error:
        print(f'::warning::Could not update the {CONTEXT} failure issue: {error}', flush=True)
    return 0 if state == 'success' else 1


def command_lost(args) -> int:
    ours = [s for s in statuses(args.sha) if s.get('context') == CONTEXT]
    newest = max(ours, key=lambda s: s.get('created_at') or '', default=None)
    if newest and newest.get('state') == 'pending':
        set_status(args.sha, status_payload('error', args.run_url, 'runner fault: the job stopped before it reported'))
    return 0


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    sub = parser.add_subparsers(dest='command', required=True)
    decide = sub.add_parser('decide')
    decide.add_argument('--sha', required=True)
    decide.add_argument('--force', action='store_true')
    decide.add_argument('--launch-only', action='store_true', help='decide release-launch alone (#6028)')
    decide.add_argument('--retry-of', default='')
    kick = sub.add_parser('kick')
    kick.add_argument('--floor-minutes', type=int, default=FLOOR_MINUTES)
    kick.add_argument('--ref', default='main')
    run = sub.add_parser('run')
    run.add_argument('--sha', required=True)
    run.add_argument('--run-url', required=True)
    run.add_argument('--run-id', default=os.environ.get('GITHUB_RUN_ID', 'local'))
    run.add_argument('--evidence', default=os.environ.get('SM_LANE_EVIDENCE_DIR', str(ROOT / 'artifacts/main-t3')))
    lost = sub.add_parser('lost')
    lost.add_argument('--sha', required=True)
    lost.add_argument('--run-url', required=True)
    retry = sub.add_parser('retry')
    retry.add_argument('--sha', required=True)
    retry.add_argument('--run-id', required=True)
    retry.add_argument('--t3-result', required=True, help='needs.t3.result in main-t3.yml')
    retry.add_argument('--force', action='store_true')
    retry.add_argument('--ref', default='main')
    args = parser.parse_args(argv)
    if args.command != 'kick' and not re.fullmatch(r'[0-9a-f]{40}', args.sha):
        parser.error('--sha must be a full 40-character commit SHA')
    return {'decide': command_decide, 'kick': command_kick, 'run': command_run, 'lost': command_lost,
            'retry': command_retry}[args.command](args)


if __name__ == '__main__':
    sys.exit(main())
