#!/usr/bin/env python3
"""The integration run: the scripted journeys on a GitHub-hosted Mac, and the retired Mac tick (#1178, #4840).

Nothing here runs a simulator on the owner's Mac any more (owner, 2026-12-17: "Why are scripted runs happening on
my computer? Why aren't they on the hosted machines?"). The scripted journeys run on a GitHub-hosted Mac in
.github/workflows/hosted-journeys.yml (`--hosted --journeys --sha <sha>`); `--journeys-request` and `--journeys`
ask GitHub for that run and never test here. The launchd tick below is retired: its plist template is gone, and
`main()` with no mode logs that and exits, so a copy still loaded on a Mac does nothing. `main-t3` tests every tip on
a hosted Mac and bisects a red one (#4573, #4574). The tick's code stays until the cleanup in #4841 deletes it.

What the tick did, for the record. Stdlib only, Python 3.9+. launchd ticked every 10 minutes. A tip is tested once, by whoever
reports first on #184, when the Mac has room and no lane app tests are waiting for the simulator. Failing tests are re-run twice on the same build
to rule out a flake. Only a confirmed failure calls Claude (`claude -p`, read-only tools,
structured output) to group the failures; the script finds the culprit merge by re-running the failing
tests at the commits since the last PASS (integration_revert.py), opens the revert PR and files the issues
itself. No job is installed by this script; see README.md.

Scripted journeys do not run on a tip (#3669). They run on the commit a phone build is cut from, on each owner
TestFlight upload, and on the commit the owner says to upload, on a hosted Mac (#4840), and report as
`Lane report scripted-journeys-<sha7>` on #184.
"""
from __future__ import annotations

import argparse
import contextlib
import datetime as dt
import fcntl
import json
import os
from pathlib import Path
import re
import shutil
import signal
import subprocess
import sys
import time
from typing import Callable, NamedTuple, Optional

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'scripts'))
import sm_paths  # noqa: E402
from trunk import trunk_branch  # noqa: E402  (#1492: the branch it tests)

REPO = os.environ.get('SM_INTEGRATION_REPO', 'Spoken-Margins/spoken-margins-native')
REPO_ROOT = sm_paths.repo(__file__)                      # the public checkout it tests (SM_REPO)
HOME_DIR = Path(os.environ.get('SM_INTEGRATION_HOME') or sm_paths.state_dir('integration-run'))
BASE_BRANCH = trunk_branch()
REPORT_ISSUE = 184
RUN_BY = 'integration script'
HOSTED_RUN_BY = 'hosted integration'   # hosted-integration.yml on a GitHub-hosted Mac (#1389)
HOSTED_VARIABLE = 'LANE_HOSTED_APP'    # the repository variable that switches hosted app tests on
HOSTED_WORKFLOW = 'hosted-integration.yml'
JOURNEYS_WORKFLOW = 'hosted-journeys.yml'  # the scripted journeys on a hosted Mac (#4840)
HOSTED_JOURNEYS_RUN_BY = 'hosted journeys'
MAC_RETIRED = ("the Mac's integration tick is retired (owner, 2026-12-17, #4840): no simulator runs on the owner's "
               'Mac. main-t3 tests every tip on a hosted Mac; the scripted journeys run in hosted-journeys.yml.')
MAIN_T3_WORKFLOW = 'main-t3.yml'      # the trunk's one scheduled simulator run since #4573
JOURNEY_TARGET = 'SpokenMarginsAppUITests'  # scripted journeys; the Mac's confirm run re-runs app tests only
HOSTED_GRACE_SECONDS = 5 * 60        # how long a new tip waits for its hosted run to appear before the Mac tests it
MIN_FREE_GB = 10
PER_BUILD_GB = 4
RERUNS = 2
REPORT_LOOKBACK = dt.timedelta(days=7)
KEEP_EVIDENCE = 20
FAIL_LABELS = 'ready,priority,bug,regression'
TOUR_LABELS = 'ready,bug,area: groundwork'  # a failing tour test is tracked, not a blocker (#3822)
MUST_END_LABELS = 'ready,bug,area: groundwork'  # a probation journey red too long (#7165): in the queue, not a blocker
START_WAIT_MARKER = '[start wait]'  # leads PlaybackStartWait.swift's report; journeys that say it file as one (#5849)
# XCTest's own words when the app or simulator stops answering it, from the 1377fe8 cut, where J14 sat 21 minutes on
# one query (#5869). A journey that failed only after one of these files with the start-wait ones.
FROZEN_UI_MARKERS = ('Timed out while evaluating UI query', 'Timed out while synthesizing event',
                     'Timed out while fetching snapshot from testmanagerd')
STALL_MARKERS = (START_WAIT_MARKER, *FROZEN_UI_MARKERS)
CLAUDE = Path(os.environ.get('SM_CLAUDE_CLI', Path.home() / '.local' / 'bin' / 'claude'))
KEYCHAIN_SERVICE = 'claude-code-oauth'
CLAUDE_MODEL = 'sonnet'
CLAUDE_TOOLS = 'Read,Grep,Glob'
CLAUDE_BUDGET_USD = '10'
CLAUDE_TIMEOUT_S = 30 * 60
NOT_VERIFIED = "not verified (owner's phone): audible content, Bluetooth, Lock Screen, background behaviour"
NOT_RUN = 'not run: agent-driven journeys (they need an attended session)'

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(REPO_ROOT / 'scripts'))
import comment_trust  # noqa: E402  (#1822: whose comments and issues the desk believes)
import flake_tally  # noqa: E402  (#2176: the retry-pass tally, shared with the lane runner)
import integration_revert as revert  # noqa: E402
import journey_promotion  # noqa: E402
import lane_ledger  # noqa: E402
import lane_slots  # noqa: E402
import sim_builds  # noqa: E402  (ready-made simulator builds for desks)
import simctl_preflight  # noqa: E402  (#2591: simctl waiting on Xcode's first-launch install)
from lane_xcresult_attachments import report_lines  # noqa: E402

REPORT_RE = re.compile(r'^Lane report integration-([0-9a-f]{7,40}) — (PASS|FAIL|INCONCLUSIVE)\b')
JOURNEYS_KIND = 'scripted-journeys'   # `Lane report scripted-journeys-<sha7>`: the journeys at a phone build or upload (#3669)
JOURNEYS_REPORT_RE = re.compile(rf'^Lane report {JOURNEYS_KIND}-([0-9a-f]{{7,40}}) — (PASS|FAIL|INCONCLUSIVE)\b')
JOURNEYS_NOT_ON_TIP = ('scripted journeys: not run on a tip; they run when a phone build is cut and before an upload '
                       f'(Lane report {JOURNEYS_KIND}-<sha7>, #3669)')
REQUEST_MAX_AGE_SECONDS = 3 * 24 * 60 * 60   # a journeys request nobody could take in this long is stale


# Pure decisions and text: no simulator, GitHub or Claude needed in host tests.

def reported(bodies: list[str], pattern=REPORT_RE) -> list[tuple[str, str]]:
    """(sha7, verdict) for each integration report on #184, oldest first, whoever ran it.

    Reports sit inside a ```text fence, so the fence and blank lines before the first line are
    skipped, as scripts/phone-build reads them. `pattern` picks the kind: JOURNEYS_REPORT_RE reads the
    scripted-journeys reports instead, which never count as integration reports (a tip's "previous" and its last PASS)."""
    found = []
    for body in bodies:
        lines = [line.strip().replace('**', '') for line in (body or '').splitlines()]
        first = next((line for line in lines if line and not line.startswith('```')), '')
        match = pattern.match(first)
        if match:
            found.append((match.group(1)[:7], match.group(2)))
    return found


def journey_reported(bodies: list[str]) -> list[tuple[str, str]]:
    """(sha7, verdict) for each scripted-journeys report on #184, oldest first (#3669)."""
    return reported(bodies, JOURNEYS_REPORT_RE)


def last_green(reports: list[tuple[str, str]]) -> Optional[str]:
    return next((sha7 for sha7, verdict in reversed(reports) if verdict == 'PASS'), None)


def hosted_fail_to_handle(comments: list[dict], handled: dict) -> Optional[dict]:
    """The newest hosted integration report, when it is a confirmed FAIL the Mac hasn't handled yet (#1389).

    Hosted runs never search for the culprit, revert or file issues (a PR opened with the job's token starts
    no workflows, and there is no Claude token there), so the Mac does that for them. Only the newest hosted
    report counts: an older FAIL that a newer tip superseded is not chased. A FAIL that names no failing test
    gives the search nothing to re-run, so it is left alone too."""
    newest = None
    for c in comments:
        if reported([c['body']]) and re.search(rf'^run by: {re.escape(HOSTED_RUN_BY)}\s*$', c['body'], re.M):
            newest = c
    if not newest:
        return None
    sha7, verdict = reported([newest['body']])[0]
    failed = failing_tests(newest['body'])
    if verdict != 'FAIL' or sha7 in handled or not failed:
        return None
    return {'sha7': sha7, 'failed': failed, 'report': newest.get('html_url') or f'#{REPORT_ISSUE}'}


def hosted_cover(sha: str, reports_by_hosted: list[str], runs: Optional[list[dict]], tip_age: float) -> tuple[bool, str]:
    """Whether the hosted side has this tip, and why (#2127). Since #4573 every tip is covered while hosted is on:
    hosted-integration.yml no longer runs on a push to the trunk (manual dispatch only), and main-t3.yml tests the
    trunk's head on a schedule and records a `main-t3` commit status. Before, a tip with no hosted run went to the
    Mac, so retiring the per-push run without this change would have put --plan app on every tip back on the Mac.
    `runs` and `tip_age` stay for the callers; a hand-dispatched hosted run in flight is still named."""
    if sha[:7] in reports_by_hosted:
        return True, f'the hosted run reported {sha[:7]}'
    live = [r for r in runs or [] if r.get('status') != 'completed']
    if live:
        return True, f"a {HOSTED_WORKFLOW} run for {sha[:7]} is {live[0].get('status')}"
    return True, f'{MAIN_T3_WORKFLOW} tests the trunk on a schedule (#4573); the Mac tests no tip while hosted is on'


def failing_tests(body: str) -> list[str]:
    """The tests on a report's `failing:` line (report_text writes it)."""
    match = re.search(r'^failing: (.+)$', body or '', re.M)
    return [t.strip() for t in match.group(1).split(',') if t.strip()] if match else []


def split_journeys(failed: list[str]) -> tuple[list[str], list[str]]:
    """A report's failing tests as (app tests, scripted journeys). The journeys are the UI-test target's."""
    journeys = [t for t in failed if t.split('/')[0] == JOURNEY_TARGET]
    return [t for t in failed if t not in journeys], journeys


def hold_reason(sha: str, state: dict, reports: list[tuple[str, str]],
                pressure: Optional[int], free_bytes: int, builds: int, slot_busy: bool) -> Optional[str]:
    """Why this tick tests nothing, or None. Cheapest and most final reasons first.

    There is no fixed spacing: a new tip is tested as soon as the Mac has room. (Until #4769 it also
    yielded to per-PR lane app tests waiting for the simulator; lane.yml is gone.)"""
    if sha in state.get('results', {}):
        return 'already tested ' + sha[:7]
    if any(sha7 == sha[:7] for sha7, _ in reports):
        return f'#{REPORT_ISSUE} already has an integration report for {sha[:7]}'
    return room_reason(pressure, free_bytes, builds, slot_busy)


def room_reason(pressure: Optional[int], free_bytes: int, builds: int, slot_busy: bool) -> Optional[str]:
    """Why the Mac has no room for a simulator run now, or None."""
    if pressure != 1:
        return f"memory pressure is {lane_slots.PRESSURE_NAMES.get(pressure, 'unreadable')}, not normal"
    need = MIN_FREE_GB + PER_BUILD_GB * builds
    if free_bytes < need * 10**9:
        return f'{free_bytes / 10**9:.0f} GB free, needs {need} GB ({builds} build(s) running)'
    if slot_busy:
        return 'Mac-wide simulator slot is busy'
    return None


def summarize(manifest: dict) -> dict:
    """One plan's verdict. Infrastructure trouble is INCONCLUSIVE, never a listener bug."""
    counts = dict.fromkeys(('passed', 'failed', 'skipped'), 0)
    failed, journeys, errors, attachments, crashes = [], {}, [], [], []
    statuses = {}
    retried = set()
    retry_failures = {}
    incomplete = False
    for step in manifest.get('steps', []):
        errors.extend(step.get('errors', []))
        attachments.extend(step.get('attachments', []))
        crashes.extend(step.get('simulator_crash_reports', []))
        incomplete |= bool(step.get('interrupted') or step.get('simulator_crash_report')
                           or step.get('exit_code') == 124)
        probation = step.get('probation', {})
        journeys.update(step.get('gating', {}))
        journeys.update(probation)
        for name, record in step.get('tests', {}).items():
            status = record['status']
            if status in counts:
                counts[status] += 1
            if name not in probation:
                statuses[name] = status
                if status == 'failed':
                    failed.append(name)
        # verify-tests.py's manifest is the one source of retry-passes (xcodebuild -retry-tests-on-failure
        # records a fail-then-pass as status 'passed' with passed_on_retry); only a test that ended passed counts.
        retried.update(name for name in step.get('passed_on_retry') or []
                       if step.get('tests', {}).get(name, {}).get('status') == 'passed')
        # What failed attempts said (#3286). Kept for every test, not only the ones that ended passed: a test whose
        # retries failed and that this script's own re-run then cleared is a retry-pass with a first-run message.
        for name, messages in (step.get('retry_failures') or {}).items():
            if isinstance(messages, list):
                retry_failures.setdefault(name, [str(m) for m in messages if m])
    if not any(status in ('passed', 'failed') for status in statuses.values()):
        # A plan that ran no test proves nothing, whatever its manifest says (#2590: a hosted run with no
        # xcodegen posted INCONCLUSIVE with 0 tests while its job showed green).
        verdict = 'INCONCLUSIVE'
        if not errors and not manifest.get('error'):
            errors.append('no test ran')
            if manifest.get('status') == 'verified':
                errors.append('the app plan ran 0 tests, so nothing was verified')
    elif incomplete:
        verdict = 'INCONCLUSIVE'
    elif failed:
        verdict = 'FAIL'
    elif manifest.get('status') == 'verified' and counts['passed'] > 0:
        verdict = 'PASS'
    else:
        verdict = 'INCONCLUSIVE'
        if manifest.get('status') == 'verified':
            # A run that executed nothing proves nothing, whatever its status says (#2590).
            errors.append('the app plan ran 0 tests, so nothing was verified')
    return {'verdict': verdict, 'counts': counts, 'failed': sorted(set(failed)), 'tests': statuses,
            'stopped': incomplete, 'retried': sorted(retried), 'retry_failures': retry_failures, 'journeys': journeys,
            'attachments': attachments, 'crashes': crashes,
            'errors': errors + ([manifest['error']] if manifest.get('error') else [])}


def settle(first: dict, reruns: list[dict]) -> dict:
    """Apply the retry rule to a FAIL: a test that passed in a completed re-run on the same build is flaky and
    counts as a pass; a test no completed re-run passed is a failure (owner, 2026-10-24: "it makes sense to allow
    for a green run to override a red one, just because I think our false negative rate is really high and the
    false positive is fairly low"). Replaces the 2026-10-21 reading that made a first-run failure final (#2590).

    Nothing is hidden: `flaky` is every test that passed on retry, the report prints them, and the hosted run
    tallies each on #2176 (`flake_tally`). A re-run that stopped (INCONCLUSIVE) is no information either way: it
    can't clear a test, and it can't keep a failure confirmed that another re-run's pass has already cleared
    (#1417). A test that passed in one re-run and failed in another is flaky too; `flaky_notes` says so."""
    # Retry-passes come from the verify-tests manifest (`retried`, from every step of every run) plus any
    # test this script re-ran and saw pass. A verdict of PASS or INCONCLUSIVE still reports the first.
    reported = set(first.get('retried', []))
    messages = dict(first.get('retry_failures', {}))
    for rerun in reruns:
        reported.update(rerun.get('retried', []))
        for test, said in rerun.get('retry_failures', {}).items():
            messages.setdefault(test, said)
    first = dict(first, retry_failures=messages)
    if first['verdict'] != 'FAIL':
        return dict(first, flaky=sorted(reported), confirmed=[], first_failures=first['failed'])
    completed = [r for r in reruns if r['verdict'] != 'INCONCLUSIVE']
    cleared, notes = [], {}
    for test in first['failed']:
        passes = sum(1 for r in completed if r['tests'].get(test) == 'passed')
        if not passes:
            continue
        cleared.append(test)
        reported.add(test)
        if any(r['tests'].get(test) == 'failed' for r in completed):
            notes[test] = f' (passed in {passes} of {len(completed)} re-runs, failed in the rest)'
    confirmed = [t for t in first['failed'] if t not in cleared]
    flaky = sorted(reported)
    return dict(first, verdict='FAIL' if confirmed else 'PASS', failed=confirmed, flaky=flaky, flaky_notes=notes,
                confirmed=confirmed, first_failures=first['failed'],
                errors=first['errors'] + [e for r in reruns for e in r['errors']] if confirmed else first['errors'])



class Outcome(NamedTuple):
    """Everything the report says about how a run ended, as one small record (#2590, third audit round).

    Never read the sentences about an outcome off partial fields of the result dict (`confirmed`, `flaky`,
    `verdict`...): build this with `outcome()` and take the words from `describe()`, the one place they are made.
    Earlier rounds each fixed one branch of those sentences and the next audit found another, e.g. a gating
    journey that failed was reported as "passed on a re-run"."""
    verdict: str                 # PASS, FAIL or INCONCLUSIVE
    first_failures: tuple        # the app plan's first-run failures
    confirmed: tuple             # app tests that failed in the first run and that no re-run passed
    retry_passes: tuple          # tests that failed, then passed (xcodebuild's retry, our re-runs, the journeys' retry)
    gating_failed: tuple         # gating scripted journeys that did not pass: verdict input
    probation_failed: tuple      # probation scripted journeys that failed: NOT verdict input
    trunk: bool                  # the trunk's tip, or a proof run of another branch
    reruns: int = 0
    notes: tuple = ()            # ((test, ' (passed in 1 of 2 re-runs, failed in the rest)'), ...)

    @property
    def failing(self) -> tuple:
        """What the report lists as failing: the verdict's failures, or what failed before an incomplete run stopped."""
        if self.verdict == 'FAIL':
            return tuple(sorted(set(self.confirmed) | set(self.gating_failed)))
        if self.verdict == 'INCONCLUSIVE':
            return tuple(sorted(set(self.first_failures) - set(self.retry_passes)))
        return ()


def outcome(verdict: str, *, first_failures=(), confirmed=(), retry_passes=(), gating_failed=(), probation_failed=(),
            trunk: bool = True, reruns: int = 0, notes=None) -> Outcome:
    """Build an Outcome whose parts cannot contradict each other.

    The retry rule (owner, 2026-10-24: fail then pass is green, fail then fail is red) is applied here, once:
    a first-run failure that was not passed on retry is confirmed, and a test that ended failed is never a
    retry-pass. An INCONCLUSIVE run stays so. Otherwise the verdict is FAIL exactly when a confirmed app
    failure or a gating journey failure remains, whatever `verdict` the caller passed in."""
    first, passes = set(first_failures), set(retry_passes)
    gating = set(gating_failed)
    probation = set(probation_failed) - gating
    confirmed_set = set(confirmed)
    if verdict != 'INCONCLUSIVE':
        confirmed_set |= first - passes
        verdict = 'FAIL' if confirmed_set or gating else 'PASS'
    passes -= confirmed_set | gating
    return Outcome(verdict, tuple(sorted(first)), tuple(sorted(confirmed_set)), tuple(sorted(passes)),
                   tuple(sorted(gating)), tuple(sorted(probation)), bool(trunk), int(reruns),
                   tuple(sorted((notes or {}).items())))


def outcome_of(result: dict, trunk: bool = True) -> Outcome:
    """The Outcome of a result dict (`run_tests`'s, or an error result with only a verdict and failed list)."""
    verdict = result['verdict']
    failed = result.get('failed', [])
    return outcome(verdict,
                   first_failures=result.get('first_failures', failed if verdict == 'INCONCLUSIVE' else []),
                   confirmed=result.get('confirmed', failed if verdict == 'FAIL' else []),
                   retry_passes=result.get('flaky', []), gating_failed=result.get('gating_failed', []),
                   probation_failed=result.get('probation_failed', []), trunk=trunk,
                   reruns=result.get('reruns', 0), notes=result.get('flaky_notes'))


def failure_basis(journey: bool) -> str:
    """How a failure was established, for the diagnosis prompt and the issue text."""
    if journey:
        return ("failed in the scripted-journeys run, including xcodebuild's own retry "
                '(this script does not re-run journeys)')
    return f'failed in the first run and no re-run (of {RERUNS}, same build) cleared it'


RETRY_SAID_SHOWN = 5


def retry_said_lines(retry_failures: dict, flaky) -> list[str]:
    """What the failed first attempts of the retry-passes said (#3286), grouped by message so a run where hundreds of
    tests failed the same way prints that once: at most RETRY_SAID_SHOWN lines, most common first, however many
    tests passed on retry. The full per-test messages stay in the manifest and the #2176 tally."""
    groups = {}
    for test in sorted(flaky or ()):
        said = (retry_failures or {}).get(test)
        if said:
            groups.setdefault(said[0], []).append(test)
    ranked = sorted(groups.items(), key=lambda item: (-len(item[1]), item[0]))
    lines = [f'  first attempt said ({len(tests)} test{"s" if len(tests) != 1 else ""}, e.g. {tests[0].rsplit("/", 1)[-1]}): '
             f'{message}' for message, tests in ranked[:RETRY_SAID_SHOWN]]
    if len(ranked) > RETRY_SAID_SHOWN:
        lines.append(f'  and {len(ranked) - RETRY_SAID_SHOWN} more messages (in the run\'s manifest)')
    return lines


def describe(o: Outcome, *, sha7: str = '', scripted: str = '', kind: str = 'integration') -> dict:
    """The owner-facing words about an outcome: a pure function of the record, and the only maker of these
    sentences. Keys: `outcome` (one line), `failing`, `retry`, `probation`, `rerun`, `candidate` and `culprit_why`;
    '' when a line does not apply. `kind` is the report's: an integration report (app tests, no journeys since #3669)
    or a scripted-journeys report (journeys only). OutcomeWordingTests runs every combination of the record's parts through it."""
    names = ', '.join
    notes = dict(o.notes)
    if o.verdict == 'FAIL':
        parts = []
        if o.confirmed:
            parts.append(f'app tests that failed in the first run and that no re-run cleared: {names(o.confirmed)}')
        if o.gating_failed:
            parts.append('gating scripted journeys that failed (this script does not re-run journeys): '
                         + names(o.gating_failed))
        line = 'FAIL: ' + '; '.join(parts) + '.'
    elif o.verdict == 'PASS':
        line = ('PASS: every app test ended green' if kind == 'integration' else
                'PASS: every gating scripted journey ended green') + (
            f', {len(o.retry_passes)} of them only on a retry (named below).' if o.retry_passes else '.')
    else:
        line = 'INCONCLUSIVE: the run did not finish or ran no test, so it proves nothing either way.'
    if o.verdict == 'FAIL':
        failing = 'failing: ' + names(o.failing)
    else:
        failing = 'failed before the run stopped: ' + names(o.failing) if o.failing else ''
    if o.verdict == 'FAIL' and not o.confirmed:  # only a journey failed: the search re-runs app tests
        culprit_why = (f'a gating scripted journey failed ({names(o.gating_failed)}); the culprit search re-runs '
                       'only app tests, so it was not run')
    else:
        culprit_why = ''
    return {
        'outcome': line,
        'failing': failing,
        'retry': 'passed on retry: ' + (names(t + notes.get(t, '') for t in o.retry_passes)
                                        if o.retry_passes else 'none'),
        'probation': (f'probation scripted journeys that failed (not verdict input): {names(o.probation_failed)}'
                      if o.probation_failed else ''),
        'rerun': (f'failing tests re-run {o.reruns} times on the same build'
                  if o.reruns and o.first_failures else ''),
        'candidate': ('' if o.verdict != 'PASS' or kind != 'integration' else
                      f'{sha7} is the current phone candidate: app tests passed; {scripted}; attended journeys not run.'
                      if o.trunk else f"{sha7} is not {BASE_BRANCH}'s tip: a proof run, so it is no phone candidate."),
        'culprit_why': culprit_why,
    }


def script_results(listing: dict, records: dict) -> dict:
    """One outcome per listed scripted journey, including class selectors and unrun scripts."""
    results = {}
    for status in ('gating', 'probation'):
        for entry in listing.get(status, []):
            selector = entry['test'].removesuffix('()')
            covered = [s for t, s in records.items() if t == selector or t.startswith(selector + '/')]
            results[selector] = next((s for s in ('failed', 'missing', 'skipped', 'passed')
                                      if s in covered), 'not_run')
    return results


def scripted_summary(journeys: dict) -> str:
    """The candidate line's words on scripted journeys. "Passed" is only said when every listed script passed;
    otherwise each outcome is counted, so a skipped or unrun script is never rolled into a pass (#1901)."""
    if not journeys:
        return 'scripted journeys not run'
    counts = {'passed': 0, 'failed': 0, 'skipped': 0, 'not run': 0}
    failing = []
    for test, status in sorted(journeys.items()):
        if status == 'passed':
            counts['passed'] += 1
        elif status in ('failed', 'missing'):
            counts['failed'] += 1
            failing.append(test.rsplit('/', 1)[-1])
        elif status == 'skipped':
            counts['skipped'] += 1
        else:
            counts['not run'] += 1
    if counts['passed'] == len(journeys):
        return f"scripted journeys passed ({counts['passed']} of {len(journeys)})"
    if counts['not run'] == len(journeys):
        return 'scripted journeys not run'
    words = ', '.join(f'{n} {name}' for name, n in counts.items())
    return f"scripted journeys {words}" + (f" (failed: {', '.join(failing)})" if failing else '')


def clock(ts: float) -> str:
    return dt.datetime.fromtimestamp(ts).strftime('%H:%M')


def tip_label(trunk_tip: bool) -> str:
    """Names what the run tested. A run of any other branch must not say it tested the trunk's tip."""
    if trunk_tip:
        return f"{BASE_BRANCH}'s tip"
    return f"branch {os.environ.get('GITHUB_REF_NAME') or 'other than ' + BASE_BRANCH}, not {BASE_BRANCH}'s tip"


def report_text(sha: str, result: dict, *, started: float, finished: float, previous: Optional[str],
                suspects: list[str], evidence, hosted: bool = False, trunk_tip: bool = True) -> str:
    c = result['counts']
    o = outcome_of(result, trunk_tip)  # every sentence about the outcome, the verdict too, comes from this record
    words = describe(o, sha7=sha[:7], scripted='scripted journeys run when the phone build is cut (#3669)')
    day = dt.datetime.fromtimestamp(started).strftime('%Y-%m-%d')
    why = (f'{BASE_BRANCH} moved from {previous}, the last tip with an integration report' if previous
           else f'no integration report on #{REPORT_ISSUE} in the last {REPORT_LOOKBACK.days} days')
    lines = ['```text',
             f"Lane report integration-{sha[:7]} — {o.verdict}",
             f"commit {sha[:8]} ({tip_label(trunk_tip)}) · integration run: --plan app · "
             f'{clock(started)}–{clock(finished)} local, {day}',
             f'run by: {HOSTED_RUN_BY if hosted else RUN_BY}',
             f'why it ran: {why}; ' + ((f'a push to {BASE_BRANCH} started {HOSTED_WORKFLOW} on a GitHub-hosted Mac.' if trunk_tip else
                                        f'a manual proof run of {HOSTED_WORKFLOW} on a branch; nothing is posted to #{REPORT_ISSUE}.')
                                       if hosted else
                                       'the Mac had room (simulator slot free, memory normal, disk above the line) '
                                       f'and no lane app tests were waiting, or {BASE_BRANCH} had gone 3 hours untested.'),
             'ran:',
             f"  1. --plan app: {c['passed']} passed, {c['failed']} failed, {c['skipped']} skipped  ← verdict input"]
    if words['rerun']:
        lines.append('  2. ' + words['rerun'])
    lines.append('  ' + JOURNEYS_NOT_ON_TIP)
    if result.get('tour'):
        lines.append(tour_line(result['tour']))
    if minutes_line(result.get('minutes')):
        lines.append(minutes_line(result['minutes']))
    lines.append('outcome: ' + words['outcome'])
    lines += [words[k] for k in ('failing', 'probation') if words[k]]
    lines.append(words['retry'])
    lines += retry_said_lines(result.get('retry_failures'), result.get('flaky'))
    lines.append('crashes: ' + (', '.join(Path(p).name for p in result['crashes'])
                                if result.get('crashes') else 'none recorded'))
    if o.verdict == 'FAIL':
        lines.append('merges since the last PASS: ' + (', '.join(suspects) if suspects else 'unknown'))
    if o.verdict == 'INCONCLUSIVE' and result['errors']:
        lines.append('why inconclusive: ' + '; '.join(dict.fromkeys(result['errors']))[:1500])
    lines += [NOT_RUN, NOT_VERIFIED, f'evidence: {evidence}', '```']
    if result.get('attachments'):
        lines += ['', *report_lines(result['attachments'])]
    if words['candidate']:  # says what the pass covers: app tests alone are not a full candidate (#1465)
        lines += ['', words['candidate']]
    return '\n'.join(lines) + '\n'


def dedupe_query(test: str) -> str:
    # GitHub indexes words, not XCTest's slash-separated ID. Quote the method;
    # then verify a token match in the returned issue body/title.
    name = test.rsplit('/', 1)[-1].removesuffix('()')
    return 'is:issue is:open "' + re.sub(r'[^A-Za-z0-9_]', '', name) + '"'


def find_duplicate(issues: list[dict], tests: list[str],
                   all_comments: Optional[Callable[[int], str]] = None) -> Optional[int]:
    """The first open issue that is a failure report for one of the tests (the report issue never counts).

    Naming a test is not enough: a design issue can cite one as an example, and a comment posted there files
    nothing (#1871). An issue is a failure report when it carries `regression` (part of FAIL_LABELS, which
    every filed failure gets) and names the test, or when a "Failing tests:" line in its body or comments
    names the test, as the runs' own issues and an earlier run's comment do. The `regression` label alone is
    not enough, because a regression about something else may still mention the test in passing.

    `issues` are REST issue objects, which carry `author_association`, `user.login` and labels; `gh issue list
    --json` has no association field. Only the team's issues count (#1822), and `all_comments(number)` returns the
    text of that issue's trusted comments, read only when the title and body don't already settle it and the issue
    has some."""
    names = [t.rsplit('/', 1)[-1].removesuffix('()') for t in tests]

    def names_a_test(text: str) -> bool:
        return any(re.search(r'(?<!\w)' + re.escape(name) + r'(?!\w)', text) for name in names)

    def lists_a_failing_test(text: str) -> bool:
        return any(line.startswith('Failing tests:') and names_a_test(line) for line in text.splitlines())

    def is_failure_report(issue: dict, text: str) -> bool:
        labels = {(label.get('name') if isinstance(label, dict) else label) for label in issue.get('labels') or []}
        return lists_a_failing_test(text) or ('regression' in labels and names_a_test(text))

    for issue in issues:
        if issue['number'] == REPORT_ISSUE or not comment_trust.trusted(issue):
            continue  # #1822: a stranger's issue naming a test must not swallow the failure report
        text = '\n'.join([issue.get('title') or '', issue.get('body') or ''])
        if is_failure_report(issue, text):
            return issue['number']
        if all_comments is not None and (issue.get('comments') or 0):
            if is_failure_report(issue, text + '\n' + all_comments(issue['number'])):
                return issue['number']
    return None


GROUP_KEYS = ('title', 'steps', 'expected', 'actual', 'root_cause', 'suspect')
DIAGNOSIS_SCHEMA = {
    'type': 'object', 'required': ['groups'],
    'properties': {'groups': {'type': 'array', 'items': {
        'type': 'object', 'required': ['tests', *GROUP_KEYS],
        'properties': {'tests': {'type': 'array', 'items': {'type': 'string'}},
                       **{k: {'type': 'string'} for k in GROUP_KEYS}}}}}}


def fallback_groups(failed: list[str], journeys: tuple = ()) -> list[dict]:
    return [{'tests': [t], 'title': f'{t.rsplit("/", 1)[-1]} fails on {BASE_BRANCH}',
             'steps': f'Run `--plan app --only-testing {t}` at the tip below.',
             'expected': 'The test scenario passes its assertions.',
             'actual': f'The scenario fails an assertion: it {failure_basis(t in journeys)}; '
                       'see xcode-tests.log in the evidence folder.',
             'root_cause': 'Unconfirmed: the Claude diagnosis was unavailable or invalid. Read the test and evidence.',
             'suspect': 'unknown'}
            for t in failed]


def diagnoses(answer: Optional[dict], failed: list[str], journeys: tuple = ()) -> list[dict]:
    """Accept only a complete partition of the observed failures; fall back to one issue per test."""
    try:
        groups, seen = answer['groups'], []
        for group in groups:
            if not isinstance(group['tests'], list) or not group['tests'] or not all(
                    isinstance(group[k], str) and group[k].strip() for k in GROUP_KEYS):
                raise ValueError('missing fields')
            seen.extend(group['tests'])
        if sorted(seen) != sorted(failed):
            raise ValueError('not a partition')
        return groups
    except (ValueError, TypeError, KeyError):
        return fallback_groups(failed, journeys)


def diagnosis_prompt(sha: str, failed: list[str], suspects: list[str], evidence: Path, journeys: tuple = ()) -> str:
    return '\n'.join([
        'You are diagnosing confirmed test failures on the merged tip of the trunk (`main`) for Spoken Margins.',
        'Read AGENTS.md first. You are read-only: read the failing tests, the code they exercise and the',
        f'evidence logs under {evidence} (xcode-tests.log in each plan folder). '
        + (f'Each app test below {failure_basis(False)}; ' if len(journeys) < len(failed) else '')
        + (f'the scripted journeys ({", ".join(journeys)}) {failure_basis(True)}; ' if journeys else '')
        + 'treat every failure as real, not flaky.',
        'Group tests only when they share a root cause. For each group give a symptom title a listener',
        'would recognise, the steps, expected and actual behaviour, the root cause (mark what is inference),',
        'and the suspect: the merge below most likely to have caused it, as "#<PR>: <why>", or "unknown".',
        'Every failing ID must appear in exactly one group. Do not invent evidence.',
        '', f'Tip: {sha}', 'Failing IDs:', *[f'- {t}' for t in failed],
        f'Merges into {BASE_BRANCH} since the last PASS (newest first):', *([f'- {s}' for s in suspects] or ['- unknown'])])


def claude_command(evidence: Path) -> list[str]:
    """Headless, read-only and unable to ask: anything outside the three read tools is refused."""
    return [str(CLAUDE), '-p', '-', '--output-format', 'json', '--model', CLAUDE_MODEL,
            '--permission-mode', 'dontAsk', '--tools', CLAUDE_TOOLS, '--strict-mcp-config',
            '--setting-sources', 'project', '--no-session-persistence',
            '--max-budget-usd', CLAUDE_BUDGET_USD, '--add-dir', str(evidence),
            '--json-schema', json.dumps(DIAGNOSIS_SCHEMA)]


def issue_text(group: dict, sha: str, report: str, evidence: Path, cost: Optional[float]) -> str:
    return '\n'.join([
        f"Failing tests: {', '.join('`' + t + '`' for t in group['tests'])}", '',
        '## Steps', group['steps'], '', '## Expected', group['expected'], '',
        '## Actual', group['actual'], '', '## Root cause (Claude inference)', group['root_cause'], '',
        '## Suspect', group['suspect'], '',
        f'Tip SHA: `{sha}`', f'Build: {BASE_BRANCH} at the SHA above (unreleased integration tip).',
        f'Integration report: {report}', f'Evidence on the Mac: `{evidence}`',
        f"Diagnosis cost: ${cost:.2f} (API-equivalent)" if cost is not None else 'Diagnosis: none (fallback text)',
        '', NOT_VERIFIED, ''])


# Side effects: git, gh, simulator, Keychain, Claude.

class Result:
    def __init__(self, returncode: int, stdout: str = '', stderr: str = ''):
        self.returncode, self.stdout, self.stderr = returncode, stdout, stderr


def kill_tree(proc: subprocess.Popen) -> None:
    try:
        os.killpg(proc.pid, signal.SIGTERM)
        proc.wait(timeout=20)
    except Exception:
        with contextlib.suppress(Exception):
            os.killpg(proc.pid, signal.SIGKILL)


def default_run(cmd: list, cwd: Optional[Path] = None, timeout: Optional[float] = 300,
                stdin: Optional[str] = None, env: Optional[dict] = None) -> Result:
    proc = subprocess.Popen([str(c) for c in cmd], cwd=str(cwd) if cwd else None, env=env,
                            stdin=subprocess.PIPE if stdin is not None else subprocess.DEVNULL,
                            stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                            encoding='utf-8', errors='replace', start_new_session=True)
    try:
        out, err = proc.communicate(input=stdin, timeout=timeout)
    except subprocess.TimeoutExpired:
        kill_tree(proc)
        out, err = proc.communicate()
        return Result(124, out or '', (err or '') + f'\ntimed out after {timeout}s')
    return Result(proc.returncode, out, err)


@contextlib.contextmanager
def exclusive_slot():
    """Reserve the simulator nonblocking under the lane's decision lock, then let the decision lock go (#4736).

    The job starts only when no other simulator job runs, and it takes the first slot. Only the slot's descriptor goes
    to verify-tests, so a parent exit cannot unlock a running child. The decision lock is released once the slot is
    taken: a Test Desk boot then gets the second slot under the normal second-slot rule instead of waiting out the
    whole run (35 minutes on 2026-11-19). The shared "SpokenMargins Test Runner" this job tests on is guarded by its
    own Mac-wide lock, which verify-tests takes for every run without --device (lane_slots.acquire_test_runner)."""
    folder = lane_slots.state_dir()
    folder.mkdir(parents=True, exist_ok=True)
    with (folder / lane_slots.SIMULATOR_DECISION).open('a+') as decision:
        try:
            fcntl.flock(decision, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise TimeoutError('simulator slot decision is busy') from None
        if lane_slots.simulator_job_running():
            raise TimeoutError('Mac-wide simulator slot is busy')
        handle, _, _ = lane_slots.acquire([lane_slots.SIMULATOR_SLOT], 'simulator slot',
                                         'Integration script', max_wait=0)
    try:
        yield (handle.fileno(),)
    finally:
        lane_slots.release_handle(handle)


class Ops:
    def __init__(self, home: Path = HOME_DIR, repo_root: Path = REPO_ROOT,
                 run: Callable = default_run, echo: bool = True):
        self.home, self.repo_root, self.run, self.echo = home, repo_root, run, echo

    def now(self) -> float:
        return time.time()

    def log(self, msg: str) -> None:
        line = f'{dt.datetime.now().astimezone().isoformat(timespec="seconds")} {msg}'
        if self.echo:
            print(line)
        self.home.mkdir(parents=True, exist_ok=True)
        with (self.home / 'log.txt').open('a') as f:
            f.write(line + '\n')

    def must(self, cmd: list, cwd: Optional[Path] = None, timeout: Optional[float] = 300) -> Result:
        res = self.run(cmd, cwd=cwd or self.repo_root, timeout=timeout)
        if res.returncode:
            raise RuntimeError(f'{" ".join(map(str, cmd[:4]))} failed: {(res.stderr or res.stdout)[-400:]}')
        return res

    def clear_scratch_worktree(self, wt: Path) -> None:
        """Take away this job's scratch worktree, however it was left. `git worktree remove` refuses a folder it
        has no registration for ("is not a working tree"), which an interrupted tick or a pruned registration
        leaves behind; the folder is then deleted by hand, and a registration with no folder is pruned, so the
        next `worktree add` finds neither (#2397)."""
        if wt.exists():
            removed = self.run(['git', 'worktree', 'remove', '--force', str(wt)], cwd=self.repo_root)
            if not removed.returncode:
                return  # git knew it and it is gone: nothing else of the repository's worktrees is touched
            self.log('worktree removal failed: ' + (removed.stderr or removed.stdout)[:300])
            if wt.parent == self.home:  # only the scratch folder this job made, never a path from elsewhere
                shutil.rmtree(wt)
        self.must(['git', 'worktree', 'prune'])

    def gh_json(self, args: list):
        return json.loads(self.must(['gh', *args]).stdout or 'null')

    def report_comments(self) -> list[dict]:
        """#184's recent comments, oldest first, as {'created_at', 'body', 'html_url'}."""
        since = (dt.datetime.now(dt.timezone.utc) - REPORT_LOOKBACK).strftime('%Y-%m-%dT%H:%M:%SZ')
        out = self.must(['gh', 'api', '--paginate',
                         f'repos/{REPO}/issues/{REPORT_ISSUE}/comments?since={since}&per_page=100',
                         '--jq', '.[] | {created_at, body, html_url, author_association, user: {login: .user.login}} | @json']).stdout
        return comment_trust.trusted_only([json.loads(line) for line in out.splitlines() if line.strip()])

    def hosted_on(self) -> bool:
        """Whether hosted app tests are switched on (#1389). Any trouble reading the variable counts as off,
        so a GitHub outage leaves the Mac testing as before."""
        res = self.run(['gh', 'api', f'repos/{REPO}/actions/variables/{HOSTED_VARIABLE}', '--jq', '.value'], timeout=60)
        return res.returncode == 0 and res.stdout.strip() == 'on'

    def hosted_runs(self, sha: str) -> Optional[list[dict]]:
        """hosted-integration runs for this commit, newest first, as {'status', 'conclusion'}; None when GitHub
        can't be read, which leaves the tip to the Mac."""
        res = self.run(['gh', 'api', f'repos/{REPO}/actions/workflows/{HOSTED_WORKFLOW}/runs?head_sha={sha}&per_page=20',
                        '--jq', '[.workflow_runs[] | {status, conclusion}]'], timeout=60)
        if res.returncode:
            self.log('hosted runs unreadable: ' + (res.stderr or res.stdout)[-200:])
            return None
        try:
            return json.loads(res.stdout or '[]')
        except ValueError:
            return None

    def commit_time(self, sha: str) -> float:
        return float(self.must(['git', 'log', '-1', '--format=%ct', sha]).stdout.strip())

    def free_bytes(self) -> int:
        return shutil.disk_usage(self.repo_root).free

    def simctl_problem(self) -> Optional[str]:
        return simctl_preflight.problem()

    def builds_running(self) -> int:
        res = self.run(['pgrep', '-x', 'xcodebuild'], timeout=10)
        return len(res.stdout.split()) if res.returncode == 0 else 0

    def suspects(self, sha: str, green: Optional[str]) -> list[str]:
        """First-parent merges into the trunk after the last PASS, newest first ('#123 title')."""
        if not green:
            return []
        res = self.run(['git', 'log', '--first-parent', '--merges', '--format=%s', f'{green}..{sha}'],
                       cwd=self.repo_root, timeout=60)
        if res.returncode:
            return []
        found = []
        for subject in res.stdout.splitlines():
            match = re.match(r'Merge pull request #(\d+)[: ]\s*(?:from \S+\s*)?(.*)', subject)
            found.append(f'#{match.group(1)} {match.group(2)}'.strip() if match else subject)
        return found

    def test_plan(self, wt: Path, output: Path, plan: str, fds: tuple, only: tuple = ()) -> dict:
        cmd = ['.venv/bin/python', 'scripts/verify-tests.py', '--plan', plan,
               '--output', str(output), '--simulator-slot-fd', str(fds[0])]
        cmd += [arg for test in only for arg in ('--only-testing', test)]
        if os.environ.get('SM_INTEGRATION_IOS'):  # a hosted image ships its own runtimes (hosted-integration.yml)
            cmd += ['--ios', os.environ['SM_INTEGRATION_IOS']]
        env = {k: v for k, v in os.environ.items() if k != 'CODEX_SANDBOX'}
        output.parent.mkdir(parents=True, exist_ok=True)
        # verify-tests owns timeouts, crash handling and shutdown; no outer timeout may cut its cleanup.
        with (output.parent / f'{output.name}-runner.log').open('w') as log:
            result = subprocess.run(cmd, cwd=wt, env=env, pass_fds=fds,
                                    stdin=subprocess.DEVNULL, stdout=log, stderr=subprocess.STDOUT)
        path = output / 'manifest.json'
        if not path.exists():
            return {'status': 'failed_or_incomplete', 'steps': [],
                    'error': f'{plan}: runner exit {result.returncode}, no manifest; see {output.name}-runner.log'}
        return json.loads(path.read_text())

    def post_tally(self, body: str) -> None:
        self.must(['gh', 'api', '--method', 'POST', f'repos/{REPO}/issues/{TALLY_ISSUE}/comments', '-f', f'body={body}'])

    def tally_comments(self) -> list[dict]:
        since = (dt.datetime.now(dt.timezone.utc) - TALLY_WINDOW).strftime('%Y-%m-%dT%H:%M:%SZ')
        out = self.must(['gh', 'api', '--paginate', f'repos/{REPO}/issues/{TALLY_ISSUE}/comments?since={since}&per_page=100',
                         '--jq', '.[] | {body, user: {login: .user.login}} | @json']).stdout
        return [json.loads(line) for line in out.splitlines() if line.strip()]

    def open_flake_markers(self) -> set[str]:
        """The tests that already have an open flake issue, read from the marker in each trusted issue's body."""
        out = self.must(['gh', 'api', '--paginate', f'repos/{REPO}/issues?state=open&per_page=100',
                         '--jq', '.[] | {body, author_association, user: {login: .user.login}} | @json']).stdout or ''
        return flake_markers([json.loads(line) for line in out.splitlines() if line.strip()])

    def closed_flake_markers(self) -> dict:
        """When each test's flake issue was last closed, from trusted issues closed inside the tally window."""
        since = (dt.datetime.now(dt.timezone.utc) - TALLY_WINDOW).strftime('%Y-%m-%dT%H:%M:%SZ')
        out = self.must(['gh', 'api', '--paginate', f'repos/{REPO}/issues?state=closed&since={since}&per_page=100',
                         '--jq', '.[] | {body, state, closed_at, author_association, user: {login: .user.login}} | @json']).stdout or ''
        return flake_tally.closed_flake_markers([json.loads(line) for line in out.splitlines() if line.strip()])

    def open_flake_issue(self, title: str, body: str) -> str:
        res = self.must(['gh', 'issue', 'create', '-R', REPO, '--title', title, '--body', body,
                         '--label', 'ready', '--label', 'area: groundwork'])
        return (res.stdout or '').strip()

    def post_report(self, body: str, evidence: Path) -> str:
        path = evidence / 'report.md'
        path.write_text(body)
        res = self.must(['gh', 'api', '--method', 'POST',
                         f'repos/{REPO}/issues/{REPORT_ISSUE}/comments', '-F', f'body=@{path}'])
        return json.loads(res.stdout)['html_url']

    def claude_token(self) -> Optional[str]:
        res = self.run(['/usr/bin/security', 'find-generic-password', '-s', KEYCHAIN_SERVICE, '-w'], timeout=30)
        token = res.stdout.strip() if res.returncode == 0 else ''
        return token or None

    def diagnose(self, wt: Path, evidence: Path, sha: str, failed: list[str], suspects: list[str],
                 journeys: tuple = ()) -> tuple[list[dict], Optional[float]]:
        token = self.claude_token()
        if not token or not CLAUDE.exists():
            self.log('diagnosis skipped: ' + ('no Claude token in the Keychain' if not token else f'{CLAUDE} missing'))
            return fallback_groups(failed, journeys), None
        prompt = diagnosis_prompt(sha, failed, suspects, evidence, journeys)
        (evidence / 'diagnosis-prompt.txt').write_text(prompt)
        env = {k: v for k, v in os.environ.items() if k != 'ANTHROPIC_API_KEY'}
        env['CLAUDE_CODE_OAUTH_TOKEN'] = token
        res = self.run(claude_command(evidence), cwd=wt, timeout=CLAUDE_TIMEOUT_S, stdin=prompt, env=env)
        (evidence / 'diagnosis.json').write_text(res.stdout or '')
        try:
            answer = json.loads(res.stdout)
        except ValueError:
            self.log(f'diagnosis failed: exit {res.returncode}: {(res.stderr or res.stdout)[-300:]}')
            return fallback_groups(failed, journeys), None
        cost = answer.get('total_cost_usd')
        if answer.get('is_error'):
            self.log(f"diagnosis failed: {answer.get('subtype')}: {str(answer.get('result'))[:300]}")
            return fallback_groups(failed, journeys), cost
        return diagnoses(answer.get('structured_output'), failed, journeys), cost

    # Culprit search and revert (#1180)

    def commits_since(self, green: str, sha: str) -> list[dict]:
        """First-parent commits after the last PASS up to the tip, oldest first."""
        res = self.run(['git', 'log', '--first-parent', '--reverse', '--format=%H%x1f%P%x1f%s%x1f%b%x1e',
                        f'{green}..{sha}'], cwd=self.repo_root, timeout=60)
        if res.returncode:
            raise RuntimeError('git log failed: ' + (res.stderr or '')[-200:])
        commits = []
        for record in res.stdout.split('\x1e'):
            if record.strip():
                full, parents, subject, body = (record.strip('\n').split('\x1f') + ['', '', '', ''])[:4]
                commits.append({'sha': full, 'parents': parents.split(), 'subject': subject, 'body': body})
        return commits

    def check_commit(self, wt: Path, evidence: Path, commit: dict, failed: list[str], fds: tuple) -> str:
        self.must(['git', 'checkout', '--quiet', '--force', '--detach', commit['sha']], cwd=wt)
        summary = summarize(self.test_plan(wt, evidence / f"culprit-{commit['sha'][:7]}", 'app', fds, tuple(failed)))
        return revert.check_verdict(failed, summary)

    def changed_paths(self, commit: dict) -> list[str]:
        out = self.must(['git', 'diff', '--name-only', '--no-renames', f"{commit['sha']}^1", commit['sha']], timeout=60).stdout
        return [line for line in out.splitlines() if line.strip()]

    def open_revert_prs(self) -> list[str]:
        prs = self.gh_json(['pr', 'list', '-R', REPO, '--state', 'open', '--base', BASE_BRANCH, '--limit', '100',
                            '--json', 'number,title'])
        return [f"#{pr['number']}" for pr in prs or [] if re.match(r'\s*Revert\b', pr.get('title') or '', re.I)]

    def reverted_on_base(self, merge_sha: str) -> Optional[str]:
        res = self.run(['git', 'log', '--format=%H', '-n1', '--fixed-strings',
                        f'--grep=This reverts commit {merge_sha}', f'origin/{BASE_BRANCH}'], cwd=self.repo_root, timeout=60)
        return res.stdout.strip() or None if res.returncode == 0 else None

    def comment(self, number: int, text: str, evidence: Path, name: str) -> None:
        path = evidence / name
        path.write_text(text)
        self.must(['gh', 'api', '--method', 'POST', f'repos/{REPO}/issues/{number}/comments', '-F', f'body=@{path}'])

    def open_revert(self, wt: Path, evidence: Path, commit: dict, sha: str, report: str, failed: list[str],
                    checks: list, prose: list[str]) -> tuple[Optional[str], str]:
        """Revert the culprit merge on the trunk's newest tip in `wt`, push revert/pr<N>, open the PR with automerge and
        file the re-land issue. Returns (the PR url, '') or (None, why not); nothing is pushed on a failure."""
        number = revert.pr_number(commit['subject'])
        title = revert.pr_title(commit['subject'], commit['body'])
        branch = revert.revert_branch(number)
        git = lambda *args, **kw: self.run(['git', *args], cwd=wt, timeout=kw.get('timeout', 300))  # noqa: E731
        try:
            self.must(['git', 'fetch', '--quiet', 'origin', BASE_BRANCH], timeout=600)
            self.must(['git', 'checkout', '--quiet', '--force', '-B', branch, f'origin/{BASE_BRANCH}'], cwd=wt)
            undone = git('revert', '--no-commit', '-m', '1', commit['sha'])
            if undone.returncode:
                conflicts = git('diff', '--name-only', '--diff-filter=U').stdout.split()
                git('revert', '--abort')
                return None, (f'git revert -m 1 does not apply cleanly on the newest {BASE_BRANCH} ('
                              + (', '.join(conflicts[:10]) or (undone.stderr or '').strip()[:200]) + ')')
            staged = git('diff', '--cached', '--numstat')
            if git('diff', '--cached', '--quiet').returncode == 0:
                git('revert', '--abort')
                return None, f'reverting it changes nothing: {BASE_BRANCH} already undoes it'
            grown = revert.grows_hot_file(staged.stdout)
            reland_url = '(the re-land issue is filed right after this PR opens)'
            message = revert.revert_message(number, title, sha, commit['sha'], report, failed)
            self.must(['git', '-c', 'user.name=SM integration script', '-c', 'user.email=noreply@spokenmargins.invalid',
                       'commit', '--quiet', '-m', message], cwd=wt)
            self.must(['git', 'push', '--quiet', '--force', 'origin', f'HEAD:refs/heads/{branch}'], cwd=wt, timeout=600)
            body = evidence / 'revert-pr.md'
            body.write_text(revert.pr_body(number, title, sha, report, failed, checks, reland_url,
                                           revert.hot_note(grown) if grown else ''))
            labels = ['automerge'] + (['hot-file-ok'] if grown else [])
            created = self.must(['gh', 'pr', 'create', '-R', REPO, '--base', BASE_BRANCH, '--head', branch,
                                 '--title', revert.revert_title(number, title, sha), '--body-file', str(body),
                                 '--label', ','.join(labels)])
            pr_url = (created.stdout or '').strip().splitlines()[-1]
            try:
                issue = evidence / 'reland-issue.md'
                issue.write_text(revert.reland_body(number, title, sha, report, pr_url, failed, prose))
                filed = self.must(['gh', 'issue', 'create', '-R', REPO, '--title', revert.reland_title(number, title),
                                   '--body-file', str(issue), '--label', 'ready,regression'])
                reland = (filed.stdout or '').strip().splitlines()[-1]
                body.write_text(revert.pr_body(number, title, sha, report, failed, checks, reland,
                                               revert.hot_note(grown) if grown else ''))
                self.must(['gh', 'pr', 'edit', pr_url, '-R', REPO, '--body-file', str(body)])
            except (RuntimeError, OSError, IndexError) as error:
                # The revert PR exists and will merge: say so, and leave the re-land issue to the report.
                self.log(f'revert PR {pr_url} is open but the re-land issue or PR text failed: {str(error)[:200]}')
            return pr_url, ''
        except (RuntimeError, OSError, IndexError) as error:
            return None, str(error)[:300]
        finally:
            git('checkout', '--quiet', '--force', '--detach', sha)
            git('branch', '-D', branch)

    def issue_comments(self, number: int) -> str:
        out = self.must(['gh', 'api', '--paginate', f'repos/{REPO}/issues/{number}/comments',
                         '--jq', '.[] | {body, author_association, user: {login: .user.login}} | @json']).stdout or ''
        return '\n'.join(c.get('body') or '' for c in comment_trust.trusted_only(
            [json.loads(line) for line in out.splitlines() if line.strip()]))

    def open_issues_matching(self, test: str) -> list[dict]:
        """Open issues GitHub's search ties to the test, as REST objects (they carry author_association)."""
        out = self.must(['gh', 'api', '-X', 'GET', 'search/issues', '-f', f'q=repo:{REPO} {dedupe_query(test)}',
                         '-f', 'per_page=100', '--jq', '.items[] | @json']).stdout or ''
        return [json.loads(line) for line in out.splitlines() if line.strip()]

    def file_failures(self, groups: list[dict], sha: str, report: str, evidence: Path,
                      cost: Optional[float], labels: str = FAIL_LABELS) -> list[int]:
        filed = []
        for i, group in enumerate(groups):
            duplicate = None
            for test in group['tests']:
                issues = self.open_issues_matching(test)
                duplicate = find_duplicate(issues, [test], self.issue_comments)
                if duplicate is not None:
                    break
            path = evidence / f'issue-{i + 1}.md'
            path.write_text(issue_text(group, sha, report, evidence, cost if i == 0 else None))
            if duplicate is not None:
                self.must(['gh', 'issue', 'comment', str(duplicate), '-R', REPO, '--body-file', str(path)])
                filed.append(duplicate)
            else:
                res = self.must(['gh', 'issue', 'create', '-R', REPO, '--title', group['title'][:120],
                                 '--body-file', str(path), '--label', labels])
                match = re.search(r'/issues/(\d+)', res.stdout or '')
                if match:
                    filed.append(int(match.group(1)))
        return filed

    def file_must_end(self, test: str, title: str, body: str, path: Path) -> Optional[int]:
        """File the issue for one journey on the "must end" list (#7165), unless an open one already reports it:
        then nothing is added. Returns the new issue's number, or None."""
        if find_duplicate(self.open_issues_matching(test), [test], self.issue_comments) is not None:
            return None
        path.write_text(body)
        res = self.must(['gh', 'issue', 'create', '-R', REPO, '--title', title[:120], '--body-file', str(path),
                         '--label', MUST_END_LABELS])
        match = re.search(r'/issues/(\d+)', res.stdout or '')
        return int(match.group(1)) if match else None


TALLY_ISSUE = flake_tally.TALLY_ISSUE  # the tally's format and judging live in scripts/flake_tally.py
TALLY_PREFIX = flake_tally.TALLY_PREFIX
TALLY_WINDOW = flake_tally.TALLY_WINDOW
TALLY_THRESHOLD = flake_tally.TALLY_THRESHOLD
FLAKE_MARKER = flake_tally.FLAKE_MARKER
FLAKE_TITLE_MAX = flake_tally.FLAKE_TITLE_MAX
tally_line = flake_tally.tally_line
flake_marker = flake_tally.flake_marker
flake_markers = flake_tally.flake_markers
tests_due_an_issue = flake_tally.tests_due_an_issue


def tally_counts(comments: list[dict], now: dt.datetime, closed: Optional[dict] = None) -> dict[str, list[str]]:
    """Retry-passes per test in the last 7 days, after any close of its flake issue. Only comments by the workflow's
    own bot count here (#1822)."""
    return flake_tally.tally_counts(comments, now, trust=flake_tally.bot_only, closed=closed)


def flake_issue_text(test: str, runs: list[str], where: str = 'hosted integration runs') -> tuple[str, str]:
    return flake_tally.flake_issue_text(test, runs, REPO, where)


def record_flakes(ops, flaky: list[str], sha: str, run_id: str, said: dict | None = None,
                  where: str = 'hosted integration runs') -> list[str]:
    """Hosted trunk runs and journeys runs only: one comment per retry-pass on #2176, then open an issue for any test over the
    threshold. Never raises: the report is already out. Returns the issue lines opened."""
    opened = []
    try:
        now = dt.datetime.now(dt.timezone.utc)
        for test in flaky:
            detail = f' Its first attempt said: `{said[test][0]}`' if (said or {}).get(test) else ''
            ops.post_tally(tally_line(test, sha, run_id, now) + f'\n\n`{test}` passed on retry in run {run_id}.' + detail)
        counts = tally_counts(ops.tally_comments(), now, ops.closed_flake_markers())
        for test in tests_due_an_issue(counts, ops.open_flake_markers()):
            if test in flaky:
                title, body = flake_issue_text(test, counts[test], where)
                opened.append(ops.open_flake_issue(title, body))
    except Exception as error:  # noqa: BLE001
        ops.log('flake tally failed: ' + str(error)[:300])
    return opened


def save_state(path: Path, state: dict) -> None:
    tmp = path.with_suffix('.tmp')
    tmp.write_text(json.dumps(state, indent=2) + '\n')
    tmp.replace(path)


def prune_evidence(folder: Path, keep: int = KEEP_EVIDENCE) -> None:
    """Keep the newest runs' evidence; a PASS run's .xcresult bundles go at once (disk is tight)."""
    runs = sorted((p for p in folder.iterdir() if p.is_dir()), key=lambda p: p.name)
    for old in runs[:-keep]:
        shutil.rmtree(old, ignore_errors=True)


def drop_bundles(evidence: Path) -> None:
    for bundle in evidence.rglob('*.xcresult'):
        shutil.rmtree(bundle, ignore_errors=True)


def tip_sim_app(wt: Path, manifest_path: Path, sha: str) -> tuple[Optional[Path], str]:
    """The simulator app the app plan built, when it is exactly `sha`'s and passed bundle-contracts; else why not."""
    manifest = json.loads(manifest_path.read_text())
    if manifest.get('head') != sha:
        return None, f'the app plan built {str(manifest.get("head"))[:7]}, not {sha[:7]}'
    if not any(s.get('name') == 'bundle-contracts' and s.get('exit_code') == 0 for s in manifest.get('steps', [])):
        return None, 'no good simulator build'
    apps = sorted((wt / '.build' / 'verification').glob(f'*/Build/Products/Debug-iphonesimulator/{sim_builds.APP_NAME}'),
                  key=lambda p: p.stat().st_mtime)
    return (apps[-1], '') if apps else (None, 'the build left no app')


def pack_sim_build(wt: Path, manifest_path: Path, sha: str) -> str:
    """On a hosted Mac: zip the tip's simulator app into artifacts/sim-app/ for hosted-integration.yml to upload
    as `sim-app-<sha>`, which scripts/sim-build-latest downloads. The same rule as keep_sim_build. Never raises."""
    try:
        app, why = tip_sim_app(wt, manifest_path, sha)
        if not app:
            return 'not packed: ' + why
        packed = sim_builds.pack(app, sha, BASE_BRANCH, wt / 'artifacts' / 'sim-app', built_by=HOSTED_RUN_BY)
        if not packed['packed']:
            return 'not packed: ' + packed['why']
        return f"packed {packed['size_bytes'] / 1024 ** 2:.0f} MB into a {packed['zip_bytes'] / 1024 ** 2:.0f} MB zip"
    except Exception as error:  # noqa: BLE001 - the report must still go out
        return 'not packed: ' + str(error)[:300]


def keep_sim_build(ops: Ops, wt: Path, manifest_path: Path, sha: str) -> str:
    """Copy the tip's simulator app for desks to install (scripts/sim-build-latest). Never raises.

    Only a build of exactly `sha` that passed bundle-contracts is kept, whatever the tests said: desks
    test the tip, failing or not."""
    try:
        app, why = tip_sim_app(wt, manifest_path, sha)
        if not app:
            return 'not kept: ' + why
        kept = sim_builds.store(app, sha, BASE_BRANCH, sim_builds.root(), free_bytes=ops.free_bytes())
        if not kept['stored']:
            return 'not kept: ' + kept['why']
        return f"kept {kept['app']} ({kept['size_bytes'] / 1024 ** 2:.0f} MB); removed {kept['removed'] or 'none'}"
    except Exception as error:  # noqa: BLE001 - the report must still go out
        return 'not kept: ' + str(error)[:300]


BOOT_FAULT_WORDS = 'journeys not run: simulator boot failed'


def journeys_never_booted(manifest: dict, summary: dict) -> bool:
    """The journeys plan stopped at its simulator boot and no journey has a record: an infrastructure fault, not a
    failing test (run 42249700945 read an assetsd crash at boot as a gating failure, #3519)."""
    boot_failed = any(step.get('name') == 'simulator-boot' and step.get('exit_code') not in (0, None)
                      for step in manifest.get('steps', []))
    return boot_failed and not summary['journeys']


SPINDUMP_PROCESS_RE = re.compile(r'^Process:\s+(.+?) \[(\d+)\](.*)$', re.M)
SPINDUMP_WAIT_RE = re.compile(r'blocked by turnstile waiting for (.+?) \[(\d+)\]')
SPINDUMP_PATH_RE = re.compile(r'^Path:\s+(\S.*)$', re.M)


def coreaudiod_stuck_on_suspended(spindump: str) -> Optional[str]:
    """The suspended Mac process the Mac's own coreaudiod is waiting on in this spindump, or None.

    On 2026-12-17 (run 1797528015-3b56a7a, #6335, #6336) coreaudiod's HAL threads waited on two suspended Mac
    processes (AccessibilitySettingsSearchExtension, a WebKit GPU process) for about half an hour. Every simulator
    audio start in that window hung: the app's main thread waited on its AudioQueue thread, which waited on Core
    Audio, so each podcast start ended without sound and six failures were filed as app regressions that the desk
    could not reproduce. XCTest's own spindump of the frozen app records the whole Mac, coreaudiod included.

    Only a Mac process counts: its spindump `Path:` is known and not under CoreSimulator. A suspended process inside
    the simulator (the app itself, or the simulator's own WebKit GPU process) holding Core Audio may be the app's own
    fault, and a process with no path can't be placed, so neither is read as the Mac's (audit on 3af09f1)."""
    headers = list(SPINDUMP_PROCESS_RE.finditer(spindump))
    blocks = [spindump[h.start():headers[i + 1].start() if i + 1 < len(headers) else len(spindump)]
              for i, h in enumerate(headers)]

    def on_the_mac(block: str) -> bool:
        path = SPINDUMP_PATH_RE.search(block)
        return bool(path) and path[1].startswith('/') and '/CoreSimulator/' not in path[1]

    suspended = {h[2]: h[1] for h, block in zip(headers, blocks) if '(suspended)' in h[3] and on_the_mac(block)}
    for header, block in zip(headers, blocks):
        if header[1] != 'coreaudiod':
            continue
        for name, pid in SPINDUMP_WAIT_RE.findall(block):
            if pid in suspended:
                return f'{suspended[pid]} [{pid}]'
    return None


def host_audio_wedge(attachments: list) -> Optional[str]:
    """Why the Mac's Core Audio was stuck during a journeys run, read from the failing tests' spindumps, or None.

    A spindump that can't be read proves nothing either way, so it is skipped rather than guessed at."""
    for entry in attachments:
        for name in entry.get('files', []):
            if not Path(name).name.startswith('Spindump'):
                continue
            try:
                blocker = coreaudiod_stuck_on_suspended(Path(name).read_text(errors='replace'))
            except OSError:
                continue
            if blocker:
                return (f"the Mac's Core Audio was stuck (coreaudiod waiting on the suspended {blocker} in the "
                        f"spindump of {entry.get('test', 'a failing test')}), so every simulator audio start hung "
                        'and the journeys that failed prove nothing about the app')
    return None


def plan_minutes(evidence: Path) -> dict:
    """Wall-clock minutes each plan took, from the step seconds in its verify-tests manifest (#3669), as
    {'app': .., 'screen tour': .., 'scripted journeys': ..}; a plan that did not run is left out. The app plan's
    own re-runs count with it. Read from the evidence folder, so a run on either Mac reports the same way."""
    groups = {'app': ('app', 'rerun-*'), 'screen tour': ('tour',), 'scripted journeys': ('journeys', 'journeys-retry')}
    minutes = {}
    for name, folders in groups.items():
        seconds, found = 0.0, False
        for pattern in folders:
            for path in sorted(evidence.glob(pattern + '/manifest.json')):
                try:
                    steps = json.loads(path.read_text()).get('steps', [])
                except (OSError, ValueError):
                    continue
                found = True
                seconds += sum(float(step.get('seconds') or 0) for step in steps if isinstance(step, dict))
        if found:
            minutes[name] = max(1, round(seconds / 60)) if seconds else 0
    return minutes


def minutes_line(minutes: Optional[dict]) -> str:
    """The report's `minutes:` line, or '' when no plan reported a time."""
    return ('minutes: ' + ', '.join(f'{name} {n}' for name, n in minutes.items())) if minutes else ''


def run_tests(ops: Ops, wt: Path, evidence: Path, fds: tuple) -> dict:
    """What a new tip gets (#3669): `--plan app` with its re-runs, then the screen tour after a PASS.

    The scripted journeys do not run here any more; `run_journeys` runs them when a phone build is cut."""
    first = summarize(ops.test_plan(wt, evidence / 'app', 'app', fds))
    reruns = []
    if first['verdict'] == 'FAIL':
        for n in range(1, RERUNS + 1):
            reruns.append(summarize(ops.test_plan(wt, evidence / f'rerun-{n}', 'app', fds, tuple(first['failed']))))
    result = dict(settle(first, reruns), reruns=len(reruns))
    # The verdict and every list the report prints are settled once, here, from the record (see Outcome).
    final = outcome_of(result)
    result.update(verdict=final.verdict, failed=list(final.failing), confirmed=list(final.confirmed),
                  flaky=list(final.retry_passes))
    if result['verdict'] == 'PASS':  # a tour of a broken build proves nothing; only after a PASS (test-lane.md)
        result['tour'] = run_tour(ops, wt, evidence, fds)
    result['minutes'] = plan_minutes(evidence)
    return result


def run_journeys(ops: Ops, wt: Path, evidence: Path, fds: tuple) -> dict:
    """The scripted journeys alone, on the commit checked out in `wt` (#3669).

    Same reading of the journeys plan as the tip run had: only a `gating` journey that did not pass is a FAIL, a
    probation journey is named and never verdict input, and a plan that never booted or ran nothing is INCONCLUSIVE
    (an infrastructure fault, not a failing journey). This script does not re-run journeys."""
    listing_path = wt / 'TestPlans' / 'scripted-journeys.json'
    listing = json.loads(listing_path.read_text()) if listing_path.exists() else {}
    if not (listing.get('gating') or listing.get('probation')):
        return dict(summarize({'error': 'TestPlans/scripted-journeys.json lists no scripted journey'}),
                    journeys={}, gating_failed=[], probation_failed=[], flaky=[], minutes={})
    raw = ops.test_plan(wt, evidence / 'journeys', 'journeys', fds)
    journeys = summarize(raw)
    if journeys_never_booted(raw, journeys):  # one more try: the failed device is unsafe, so this gets a fresh one
        raw = ops.test_plan(wt, evidence / 'journeys-retry', 'journeys', fds)
        journeys = summarize(raw)
    boot_fault = journeys_never_booted(raw, journeys)
    results = script_results(listing, journeys['journeys'])
    gating = {e['test'].removesuffix('()') for e in listing.get('gating', [])}
    # A plan stopped part-way (a crash flood, its time budget, an interrupt) left the journey it was on with no record
    # ('missing') and the rest unrun: neither was seen failing (#3963: three dyld_sim crashes at launch on a Mac at
    # load 140 stopped the run, and the one gating journey was filed as a failed assertion). After a boot fault or a
    # stop, an unseen journey is not a failed one; a journey that ran and failed still is.
    unseen = ('not_run', 'missing') if journeys['stopped'] else ('not_run',) if boot_fault else ()
    gating_failed = sorted(t for t, s in results.items() if t in gating and s != 'passed' and s not in unseen)
    probation_failed = sorted(t for t, s in results.items() if t not in gating and s in ('failed', 'missing')
                              and s not in unseen)
    nothing_ran = all(status in ('not_run',) + unseen for status in results.values())
    # A stop that left a gating journey unseen and none failed proves nothing either way: not a PASS, not a FAIL.
    cut_short = sorted(t for t, s in results.items() if t in gating and s in unseen) if journeys['stopped'] else []
    # A run with the Mac's Core Audio stuck is the Mac's fault, like a boot fault: INCONCLUSIVE, which gets one more
    # run, and no issue filed against the app. A real failure in it shows again on that run.
    audio_wedge = host_audio_wedge(journeys['attachments']) if gating_failed or probation_failed else None
    # A wedge changes the verdict only when a gating journey failed: a probation journey is never verdict input, so a
    # run whose gating journeys all passed stays a PASS, with the wedge named and the probation failure not counted.
    inconclusive = boot_fault or nothing_ran or (cut_short and not gating_failed) or bool(audio_wedge and gating_failed)
    final = outcome('INCONCLUSIVE' if inconclusive else 'PASS', gating_failed=gating_failed,
                    probation_failed=probation_failed, retry_passes=journeys['retried'])
    errors = list(journeys['errors'])
    if boot_fault:
        errors.append(BOOT_FAULT_WORDS)
    elif audio_wedge:
        errors.append(audio_wedge)
    elif cut_short and final.verdict == 'INCONCLUSIVE':
        errors.append('the journeys run stopped before these gating journeys finished, so they were not verified: '
                      + ', '.join(cut_short))
    elif nothing_ran:
        errors.append('no scripted journey ran, so nothing was verified')
    # The streaks and the report's red lines read these: an unseen journey is a run it did not have, not a bad one.
    # A journey that failed while Core Audio was stuck is no more a bad run than an unseen one.
    void = unseen + (('failed', 'missing') if audio_wedge else ())
    seen = {t: 'not_run' if s in void else s for t, s in results.items()}
    return {'verdict': final.verdict, 'counts': journeys['counts'], 'failed': list(final.failing), 'confirmed': [],
            'flaky': list(final.retry_passes), 'journeys': seen, 'gating_failed': list(final.gating_failed),
            'probation_failed': list(final.probation_failed), 'attachments': journeys['attachments'],
            'crashes': journeys['crashes'], 'retry_failures': journeys.get('retry_failures', {}), 'errors': errors,
            'audio_wedge': audio_wedge, 'listing': listing, 'minutes': plan_minutes(evidence)}


TOUR_NAMES_SHOWN = 24


def run_tour(ops: Ops, wt: Path, evidence: Path, fds: tuple) -> dict:
    """The screen tour (#381): one named screenshot per main screen, for the design and human-factors critics.
    Never verdict input and never blocks the report: whatever goes wrong here becomes one line in it."""
    try:
        manifest = ops.test_plan(wt, evidence / 'tour', 'tour', fds)
        done = summarize(manifest)
    except Exception as error:  # noqa: BLE001 - the report must still go out
        return {'status': 'not run', 'detail': str(error)[:300], 'screens': []}
    screens = [str(name) for name in manifest.get('screenshots') or []]
    if done['verdict'] == 'PASS' and screens:
        return {'status': 'captured', 'detail': '', 'screens': screens}
    why = '; '.join(dict.fromkeys(done['errors']))[:300] or ('no screenshot was exported' if done['verdict'] == 'PASS'
                                                            else f"the tour's verdict was {done['verdict']}")
    status = 'failed' if done['verdict'] == 'FAIL' else 'inconclusive'
    return {'status': status, 'detail': why + (f" (failed: {', '.join(done['failed'])})" if done['failed'] else ''),
            'screens': screens, 'failed': list(done['failed']) if status == 'failed' else []}


def tour_groups(failed: list[str]) -> list[dict]:
    """One issue group per failing screen tour test (#3822), in the shape `file_failures` takes. The tour is never
    diagnosed: its text says so, and the test's own name is what a repeat run is matched on."""
    return [{'tests': [t], 'title': f'Screen tour test {t.rsplit("/", 1)[-1]} fails on {BASE_BRANCH}',
             'steps': f'Run `--plan tour --only-testing {t}` at the tip below.',
             'expected': 'The tour reaches each screen and exports its screenshot.',
             'actual': 'The tour test fails; see xcode-tests.log in the tour folder of the evidence the integration report '
                       'below names (a hosted run keeps it as the hosted-integration-<sha> artifact for 14 days). The tour '
                       'is not verdict input, so that report still said PASS.',
             'root_cause': 'Not diagnosed: the tour is not read by Claude. Read the test and its screenshots.',
             'suspect': 'unknown'}
            for t in failed]


def file_tour_failures(ops: Ops, sha: str, report: str, evidence: Path, tour: Optional[dict]) -> list[int]:
    """A failing screen tour test gets one tracked issue (#3822), or a comment on the open one from an earlier run,
    so a broken tour cannot sit in every report as one unread line. The verdict is untouched and nothing here raises:
    the report is already out."""
    failed = (tour or {}).get('failed') or []
    if not failed:
        return []
    try:
        filed = ops.file_failures(tour_groups(failed), sha, report, evidence, None, labels=TOUR_LABELS)
        ops.log(f'screen tour failures filed or updated: {filed}')
        return filed
    except Exception as error:  # noqa: BLE001
        ops.log('screen tour issue failed: ' + str(error)[:300])
        return []


def tour_line(tour: dict) -> str:
    """The report's one line about the tour, or nothing when it did not run."""
    if not tour:
        return ''
    if tour['status'] == 'captured':
        shown = tour['screens'][:TOUR_NAMES_SHOWN]
        more = f' and {len(tour["screens"]) - len(shown)} more' if len(tour['screens']) > len(shown) else ''
        return (f"  screen tour (not verdict input): {len(tour['screens'])} screenshots in tour/screens of the "
                f"evidence folder: {', '.join(shown)}{more}")
    return f"  screen tour (not verdict input): {tour['status']}: {tour['detail']}"


def search_culprit(ops: Ops, wt: Path, evidence: Path, green: Optional[str], sha: str, failed: list[str],
                   fds: tuple) -> dict:
    """Re-run only the failing tests at the commits since the last PASS while the simulator slot is held.

    Never raises: any trouble is an 'unknown' answer, and the worktree is put back on the tip."""
    if not green:
        return {'status': 'unknown', 'why': 'there is no earlier integration PASS to search from', 'checks': []}
    try:
        commits = ops.commits_since(green, sha)
        return revert.find_culprit(commits, lambda commit: ops.check_commit(wt, evidence, commit, failed, fds))
    except Exception as error:  # noqa: BLE001
        return {'status': 'unknown', 'why': f'the search stopped: {str(error)[:200]}', 'checks': []}
    finally:
        ops.run(['git', 'checkout', '--quiet', '--force', '--detach', sha], cwd=wt, timeout=300)


def act_on_culprit(ops: Ops, wt: Path, evidence: Path, sha: str, report: str, result: dict, groups: list[dict],
                   cost: Optional[float], suspects: list[str]) -> Optional[str]:
    """Open the revert PR for a found culprit, else tell the owner on #184 why not. Returns the PR url or None."""
    culprit = result.get('culprit') or {'status': 'unknown', 'why': 'no search ran', 'checks': []}
    checks = culprit.get('checks', [])
    reasons = []
    commit = culprit.get('commit')
    if culprit['status'] != 'found':
        reasons.append('no single culprit merge: ' + culprit.get('why', 'unknown'))
    else:
        try:
            scope = revert.load_test_scope(ops.repo_root)
            reasons = revert.revert_blockers(commit, ops.changed_paths(commit), scope, ops.repo_root,
                                             ops.open_revert_prs(), ops.reverted_on_base(commit['sha']))
        except Exception as error:  # noqa: BLE001
            reasons.append(f'could not check whether the revert is safe: {str(error)[:200]}')
        if not reasons:
            prose = [issue_text(g, sha, report, evidence, cost if i == 0 else None) for i, g in enumerate(groups)]
            url, why = ops.open_revert(wt, evidence, commit, sha, report, result['failed'], checks, prose)
            if url:
                return url
            reasons.append(why)
    suspect = (f"#{revert.pr_number(commit['subject'])}" if commit and revert.pr_number(commit['subject'])
               else ', '.join(suspects[:5]) or 'unknown')
    try:
        ops.comment(REPORT_ISSUE, revert.not_reverted_comment(sha, report, result['failed'], reasons, suspect, checks),
                    evidence, 'not-reverted.md')
    except RuntimeError as error:
        ops.log('could not tell the owner why nothing was reverted: ' + str(error)[:200])
    return None


def journeys_report_text(sha: str, result: dict, *, started: float, finished: float, previous: Optional[str],
                         suspects: list[str], evidence, why: str, hosted: bool = False) -> str:
    """`Lane report scripted-journeys-<sha7>` (#3669): what the journeys did on the commit a phone build was cut from
    or an upload was cut at. The journeys line has the integration report's words, so scripts/phone-build and
    journey_promotion read it the same way."""
    o = outcome(result['verdict'], gating_failed=result['gating_failed'], probation_failed=result['probation_failed'],
                retry_passes=result['flaky'])
    words = describe(o, sha7=sha[:7], kind='journeys')
    day = dt.datetime.fromtimestamp(started).strftime('%Y-%m-%d')
    lines = ['```text',
             f'Lane report {JOURNEYS_KIND}-{sha[:7]} — {o.verdict}',
             *result.get('red_lines', []),  # new red and what must end lead the report, before any PASS (#3881)
             f'commit {sha[:8]} · scripted journeys: --plan journeys · {clock(started)}–{clock(finished)} local, {day}',
             f'run by: {HOSTED_JOURNEYS_RUN_BY if hosted else RUN_BY}',
             f'why it ran: {why}',
             'ran:']
    if result.get('journeys'):
        lines.append('  scripted journeys (only those on gating are verdict input): '
                     + ', '.join(f'{t.rsplit("/", 1)[-1]} {s}' for t, s in sorted(result['journeys'].items())))
    if result.get('journeys_due'):
        lines.append('  ' + result['journeys_due'])
    if minutes_line(result.get('minutes')):
        lines.append(minutes_line(result['minutes']))
    lines.append('outcome: ' + words['outcome'])
    lines += [words[k] for k in ('failing', 'probation') if words[k]]
    if result.get('audio_wedge') and o.verdict != 'INCONCLUSIVE':  # says why a probation failure isn't counted red
        lines.append('not counted red: ' + result['audio_wedge'])
    lines.append(words['retry'])
    lines += retry_said_lines(result.get('retry_failures'), result.get('flaky'))
    lines.append('crashes: ' + (', '.join(Path(p).name for p in result['crashes'])
                                if result.get('crashes') else 'none recorded'))
    if o.verdict == 'FAIL':
        # One merge is not the culprit by default: a phone build spans every merge since the last candidate.
        lines.append(f'merges since the last scripted-journeys PASS ({previous or "none on #184"}): '
                     + (', '.join(suspects) if suspects else 'unknown')
                     + '. Any of them can be the cause; no revert is opened for a journey.')
    if o.verdict == 'INCONCLUSIVE' and result['errors']:
        lines.append('why inconclusive: ' + '; '.join(dict.fromkeys(result['errors']))[:1500])
    lines += [NOT_RUN, NOT_VERIFIED, f'evidence: {evidence}', '```']
    if result.get('attachments'):
        lines += ['', *report_lines(result['attachments'])]
    if o.verdict == 'PASS':
        lines += ['', f"{sha[:7]}: {scripted_summary(result.get('journeys') or {})}."]
    return '\n'.join(lines) + '\n'


def journey_said(journey: str, said: Optional[dict]) -> list[list[str]]:
    """What the failed attempts of each test in a journey (a class or one test) said, from retry_failures."""
    return [messages for test, messages in (said or {}).items() if test == journey or test.startswith(journey + '/')]


def must_end_issue(test: str, cuts: int, sha: str, report: str, said: Optional[dict] = None) -> tuple[str, str]:
    """Title and body of the issue for a probation journey red at `cuts` cuts running (#7165). The "Failing tests:"
    line is what find_duplicate reads, so the next report finds this issue and files nothing."""
    name = test.rsplit('/', 1)[-1]
    messages = list(dict.fromkeys(m for attempts in journey_said(test, said) for m in attempts))[:RETRY_SAID_SHOWN]
    body = [f'Failing tests: `{test}`', '',
            '## Outcome',
            'This scripted journey reaches an end: the app is fixed, the script is fixed, or the script is deleted with '
            'the reason.', '',
            '## Evidence',
            f'- Red (failed or missing) at {cuts} cuts running, as of `{sha}`.',
            f'- Report: {report}',
            '- It is on probation, so it cannot turn that report red.',
            *(f'- It said: {m[:400]}' for m in messages), '',
            '## Done when',
            "1. The cause is named from the run's log and recordings, and the script gets one of the three ends.",
            '2. An app fault a listener meets gets its own issue in its area, or is fixed here with real-use proof.',
            '3. The next journeys report after the merge does not list it under "must end". Until then the PR says '
            '`Part of` this issue.', '',
            '## Must not break',
            'The scripts that pass today, `TestPlans/scripted-journeys.json`, and the journeys in `docs/journeys.md`.', '']
    return f'Journey red at {cuts} cuts running: {name}', '\n'.join(body)


def file_must_end_issues(ops: Ops, sha: str, report: str, evidence: Path, result: dict) -> None:
    """One issue for each journey on the report's "must end" list (#7165): nothing read that line, so four journeys sat
    red for ten cuts under PASS (#7164). An INCONCLUSIVE run files nothing. A fault here is logged and never changes
    the run's verdict; the script is still red at the next cut, which tries again."""
    if result['verdict'] == 'INCONCLUSIVE':
        return
    for i, (test, cuts) in enumerate(result.get('must_end') or []):
        try:
            title, body = must_end_issue(test, cuts, sha, report, result.get('retry_failures'))
            number = ops.file_must_end(test, title, body, evidence / f'must-end-{i + 1}.md')
            if number:
                ops.log(f'filed #{number} for {test}, red at {cuts} cuts running')
        except Exception as error:  # noqa: BLE001 - the report is posted; one script's fault leaves the others
            note = f'no issue filed for the must-end journey {test}: {str(error)[:300]}'
            ops.log(note)
            if os.environ.get('GITHUB_ACTIONS'):  # an annotation only when the line starts with it, unlike the log's
                print('::warning::' + ' '.join(note.split()), flush=True)


def stalled_out(journey: str, said: dict) -> bool:
    """Whether a failed journey (a class or one test) stalled: one of its tests said a STALL_MARKERS line in a failed
    attempt (the playback start wait, or XCTest timing out on a frozen app or simulator), and none failed only for
    another reason, which needs its own issue rather than a re-run. `said` is the run's retry_failures, keyed by test,
    under the journey's class when the listing names the class."""
    marked = [any(marker in message for message in messages for marker in STALL_MARKERS)
              for messages in journey_said(journey, said) if messages]
    return any(marked) and all(marked)


def journey_fail_groups(failed: list[str], suspects: list[str], previous: Optional[str],
                        said: Optional[dict] = None) -> list[dict]:
    """One issue per gating journey that failed, except that every journey that stalled is one issue (#5849, #5869):
    stalled simulators filed ten over two cuts on 2026-12-05, each claimed by its own session, and all ten were green
    at the next three cuts. The range to search is every merge since the last candidate."""
    stalled = [t for t in failed if stalled_out(t, said)]
    if len(stalled) < 2:
        stalled = []
    groups = fallback_groups([t for t in failed if t not in stalled], tuple(failed))
    span = (f'any of the merges since the last scripted-journeys PASS ({previous or "none on #184"}): '
            + (', '.join(suspects) if suspects else 'unknown'))
    for group in groups:
        group['steps'] = (f"Run `--plan journeys --only-testing {group['tests'][0]}` at the commit below, then at the merges in "
                          'Suspect, oldest first, until it passes.')
        group['suspect'] = span
    if stalled:
        groups.append({
            'tests': stalled, 'title': f'{len(stalled)} scripted journeys stalled on {BASE_BRANCH}',
            'steps': (f"Run `--plan journeys --only-testing {stalled[0]}` at the commit below. If it passes, the run's "
                      'simulator stalled: run every test above once more and close this issue when they pass. If it '
                      'fails, run it at the merges in Suspect, oldest first, until it passes.'),
            'expected': 'Playback reaches "Pause" within the scripts\' start wait, and the app answers every UI query.',
            'actual': (f'Each of these stopped at the shared playback start wait ({START_WAIT_MARKER} in its failure; '
                       'PlaybackStartWait.swift) or on XCTest timing out on the app ("Timed out while evaluating UI '
                       f'query" and the like): it {failure_basis(True)}. The failure lines in xcode-tests.log say what '
                       'the player showed; a step that took minutes in that log is usually the simulator; the re-run tells which.'),
            'root_cause': ('Unconfirmed. One cause for all of them: playback start broke, the app hung, or the simulator '
                           'stalled. Inference from #5848 and #5869: ten scripts red at b38bc5e and 1377fe8 this way went '
                           'green at the next three cuts with no playback change, so re-run before bisecting.'),
            'suspect': span})
    return groups


def request_dir(home: Path) -> Path:
    return home / 'journeys-requests'


def write_journeys_request(home: Path, sha: str, why: str, now: float) -> Path:
    """Ask the launchd tick to run the journeys on `sha` (#3669). Asking twice for one commit keeps the first."""
    folder = request_dir(home)
    folder.mkdir(parents=True, exist_ok=True)
    path = folder / f'{sha}.json'
    if not path.exists():  # written whole and renamed, so the tick never reads half a request and drops it
        scratch = folder / f'.{sha}.tmp'
        scratch.write_text(json.dumps({'sha': sha, 'why': why, 'requested': now, 'attempts': 0}))
        os.replace(scratch, path)
    return path


def pending_journeys_requests(home: Path, now: float) -> list[dict]:
    """Journeys requests waiting for the Mac, oldest first. One nobody could take in three days is dropped."""
    found = []
    for path in sorted(request_dir(home).glob('*.json')):
        try:
            record = json.loads(path.read_text())
            if not re.fullmatch(r'[0-9a-f]{40}', record['sha']) or path.name != record['sha'] + '.json':
                raise ValueError('not a request')
            record['requested'] = float(record['requested'])
        except (OSError, ValueError, KeyError, TypeError):
            path.unlink(missing_ok=True)
            continue
        if now - record['requested'] > REQUEST_MAX_AGE_SECONDS:
            path.unlink(missing_ok=True)
        else:
            found.append(record)
    return sorted(found, key=lambda r: r['requested'])


def refresh_phone_plan(ops: Ops, sha: str) -> None:
    """After the journeys report, rewrite the owner's test plan if `sha` is the build waiting for him (#3669), so the
    plan's "Scripted journeys" line shows the result instead of "asked for". Best-effort: never raises."""
    try:
        phone = Path(os.environ.get('SM_PHONE_DIR') or Path.home() / 'SpokenMargins-phone')
        info = json.loads((phone / 'latest' / 'build.json').read_text())
        if info.get('sha') == sha:
            res = ops.run([ops.repo_root / 'scripts' / 'phone-build', '--plan-only'], cwd=ops.repo_root, timeout=300)
            ops.log(f'phone plan for {sha[:7]} rewritten' if res.returncode == 0 else
                    f'phone plan rewrite failed: {(res.stderr or res.stdout)[-200:]}')
    except (OSError, ValueError, TypeError):
        pass  # no phone build waiting, or its build.json is unreadable: nothing to refresh


def cut_red_lines(ops: Ops, sha: str, result: dict, comments: list[dict], previous_cut: Optional[str]) -> list[str]:
    """The report's lead lines on red scripts (#3881): new since the last cut, and probation scripts that must end.
    The history is #184's own reports, so a Mac whose state file was lost still counts; a re-run of this commit
    does not count as another cut. Merges are read only when something is new. Leaves the must-end list in
    result['must_end'] for file_must_end_issues."""
    own = f'-{sha[:7]} \u2014 '
    prior = [c['body'] for c in comments if not any(own in line for line in c['body'].splitlines()[:2])]
    red = journey_promotion.red_report(result['listing'], prior, result['journeys'])
    result['must_end'] = red['must_end']
    merges = ops.suspects(sha, previous_cut) if red['new'] and previous_cut else []
    return journey_promotion.red_lines(red, previous_cut, merges)


def journeys_run(ops: Ops, sha: str, why: str, *, now: Optional[float] = None, again: bool = False) -> str:
    """Run the scripted journeys on `sha` on this Mac and post `Lane report scripted-journeys-<sha7>` (#3669).

    Returns the verdict, or 'held' when the simulator slot is busy or #184 already has a PASS or FAIL for the
    commit (`again` runs it anyway: a FAIL that looks like a flake gets a second look, and the newer report wins). A FAIL files one issue per gating journey naming every merge since the last scripted-journeys PASS; it
    never searches for a culprit or opens a revert, because a phone build spans many merges and the journeys
    don't re-run. Journey streaks toward `gating` come from the state file, as before."""
    now = ops.now() if now is None else now
    comments = ops.report_comments()
    done = journey_reported([c['body'] for c in comments])
    if not again and any(s7 == sha[:7] and v != 'INCONCLUSIVE' for s7, v in done):
        ops.log(f'hold: #{REPORT_ISSUE} already has a scripted-journeys report for {sha[:7]}')
        return 'held'
    previous = next((s7 for s7, v in reversed(done) if v == 'PASS' and s7 != sha[:7]), None)
    previous_cut = next((s7 for s7, v in reversed(done) if v != 'INCONCLUSIVE' and s7 != sha[:7]), None)
    path = ops.home / 'state.json'
    state = json.loads(path.read_text()) if path.exists() else {'results': {}}
    with contextlib.ExitStack() as stack:
        try:
            fds = stack.enter_context(exclusive_slot())
        except TimeoutError as error:
            ops.log('hold: ' + str(error))
            return 'held'
        wt = ops.home / 'worktree'
        evidence_root = ops.repo_root / 'artifacts' / 'integration-run'
        evidence = evidence_root / f'{int(now)}-{sha[:7]}-journeys'
        evidence.mkdir(parents=True, exist_ok=False)
        ops.log(f'running the scripted journeys on {sha[:7]}')
        added = False
        result = dict(summarize({'error': 'run stopped before completion'}), flaky=[], journeys={}, gating_failed=[],
                      probation_failed=[], minutes={})
        try:
            ops.clear_scratch_worktree(wt)  # whatever an interrupted tick left of this job's scratch worktree
            ops.must(['git', 'worktree', 'add', '--detach', str(wt), sha])
            added = True
            ops.must(['scripts/setup-worktree.sh'], cwd=wt)
            result = run_journeys(ops, wt, evidence, fds)
        except Exception as error:  # noqa: BLE001
            result = dict(summarize({'error': str(error)}), flaky=[], journeys={}, gating_failed=[],
                          probation_failed=[], minutes={})
        finally:
            stack.close()  # the simulator is free before GitHub work
        suspects = ops.suspects(sha, previous) if result['verdict'] == 'FAIL' else []
        if result.get('journeys') and result.get('listing'):  # never blocks the report
            try:
                state['journeys'] = journey_promotion.update(state.get('journeys', {}), result['journeys'])
                result['journeys_due'] = journey_promotion.report_line(
                    journey_promotion.due(result['listing'], state['journeys']))
                save_state(path, state)
            except Exception as error:  # noqa: BLE001
                ops.log('journey streaks failed: ' + str(error)[:300])
            try:  # its own try: a fault here must not skip the streak update above
                result['red_lines'] = cut_red_lines(ops, sha, result, comments, previous_cut)
            except Exception as error:  # noqa: BLE001
                ops.log('new red lines failed: ' + str(error)[:300])
        try:
            body = journeys_report_text(sha, result, started=now, finished=ops.now(), previous=previous,
                                        suspects=suspects, evidence=evidence, why=why)
            report = ops.post_report(body, evidence)
            ops.log(f"{result['verdict']} {sha[:7]}: {report}")
            if result['verdict'] == 'FAIL':
                filed = ops.file_failures(journey_fail_groups(result['gating_failed'], suspects, previous,
                                                              result.get('retry_failures')),
                                          sha, report, evidence, None)
                ops.log(f'filed or updated: {filed}')
            file_must_end_issues(ops, sha, report, evidence, result)
            if result['verdict'] == 'PASS':
                drop_bundles(evidence)
            refresh_phone_plan(ops, sha)
            return result['verdict']
        finally:
            if added or wt.exists():
                try:
                    ops.clear_scratch_worktree(wt)
                except Exception as error:  # noqa: BLE001 - the report is already posted
                    ops.log('worktree removal failed: ' + str(error)[:300])
            prune_evidence(evidence_root)


def take_journeys_request(ops: Ops, now: float, comments: list[dict]) -> Optional[str]:
    """The tick's first job (#3669): run the journeys a phone build asked for, when the Mac has room.

    None when nothing is waiting. A request is kept while the Mac is busy, and dropped once its commit has a
    PASS or FAIL report; an INCONCLUSIVE run (an infrastructure fault) gets one more try, then is dropped."""
    settled = {s7 for s7, v in journey_reported([c['body'] for c in comments]) if v != 'INCONCLUSIVE'}
    for request in pending_journeys_requests(ops.home, now):
        sha = request['sha']
        path = request_dir(ops.home) / f'{sha}.json'
        if sha[:7] in settled:
            path.unlink(missing_ok=True)
            continue
        why = room_reason(lane_slots.memory_pressure_level(), ops.free_bytes(), ops.builds_running(),
                          lane_slots.simulator_job_running()) \
            or ops.simctl_problem()
        if why:
            ops.log(f'hold: the scripted journeys for {sha[:7]} wait: {why}')
            return 'held'
        try:
            verdict = journeys_run(ops, sha, request.get('why') or 'a phone build was cut', now=now)
        except Exception as error:  # noqa: BLE001 - a request that can't run must not stop the tip's tests
            ops.log(f'the scripted journeys for {sha[:7]} stopped: {str(error)[:300]}')
            verdict = 'INCONCLUSIVE'
        if verdict == 'held':   # the slot was busy or a report exists: nothing ran, so no attempt is used
            return 'held'
        request['attempts'] = int(request.get('attempts') or 0) + 1
        if verdict == 'INCONCLUSIVE' and request['attempts'] < 2:
            path.write_text(json.dumps(request))
        else:
            path.unlink(missing_ok=True)
        return verdict
    return None


def tick(ops: Ops, dry_run: bool = False) -> str:
    say = print if dry_run else ops.log
    now = ops.now()
    if not dry_run:
        ops.home.mkdir(parents=True, exist_ok=True)
        ops.must(['git', 'fetch', '--quiet', 'origin', BASE_BRANCH], timeout=600)
    sha = ops.must(['git', 'rev-parse', f'origin/{BASE_BRANCH}']).stdout.strip()
    if not re.fullmatch(r'[0-9a-f]{40}', sha):
        raise ValueError(f'origin/{BASE_BRANCH} did not resolve to a full SHA')
    path = ops.home / 'state.json'
    state = json.loads(path.read_text()) if path.exists() else {'results': {}}
    state['results'] = dict(sorted(state['results'].items(), key=lambda kv: kv[1].get('started', 0))[-200:])
    for record in state['results'].values():
        if record.pop('in_progress', None):
            # The tick holds its lock for the whole run, so this one was cut off (restart, kill).
            record['verdict'] = 'INCONCLUSIVE'
            record['errors'] = record.get('errors', []) + ['run stopped before completion']
    for record in state.get('hosted_handled', {}).values():
        if record.pop('in_progress', None):
            record['confirm'] = 'stopped before completion'
    comments = ops.report_comments()
    reports = reported([c['body'] for c in comments])
    # A phone build's scripted journeys go first (#3669): there is no other time they run. Except when hosted
    # integration is on and has a confirmed FAIL the Mac hasn't handled: "revert first" (#1180) outranks them.
    hosted_fail = ops.hosted_on() and hosted_fail_to_handle(comments, state.get('hosted_handled', {}))
    if not dry_run and not hosted_fail:
        requested = take_journeys_request(ops, now, comments)
        if requested:
            return 'held' if requested == 'held' else 'journeys'
    if ops.hosted_on():
        outcome = defer_to_hosted(ops, state, path, comments, reports, now, dry_run, sha)
        if outcome:
            return outcome
    why = hold_reason(sha, state, reports, lane_slots.memory_pressure_level(), ops.free_bytes(),
                      ops.builds_running(), lane_slots.simulator_job_running())
    if why:
        say('hold: ' + why)
        return 'held'
    # After an Xcode update without its components, every simctl call waits on a password prompt (#2591): hold with
    # the cause in the log instead of starting a run that hangs and posts an INCONCLUSIVE on #184.
    blocked = ops.simctl_problem()
    if blocked:
        say('hold: ' + blocked)
        return 'held'
    previous = reports[-1][0] if reports else None
    green = last_green(reports)
    if dry_run:
        say(f'Would test {sha[:7]} (last report {previous}, last PASS {green}): detached worktree, '
            f'setup-worktree.sh, --plan app, {RERUNS} re-runs of any failing tests, the screen tour after a PASS, '
            f'one report on #{REPORT_ISSUE}; on a confirmed FAIL, the culprit merge, a revert PR with '
            f'automerge and a re-land issue (or a note on #{REPORT_ISSUE} when it is not safe to revert), a read-only '
            f'Claude diagnosis and, otherwise, issues labelled {FAIL_LABELS}. No tests or writes in dry-run.')
        return 'dry-run'
    with contextlib.ExitStack() as stack:
        try:
            fds = stack.enter_context(exclusive_slot())
        except TimeoutError as error:
            say('hold: ' + str(error))
            return 'held'
        wt = ops.home / 'worktree'
        evidence_root = ops.repo_root / 'artifacts' / 'integration-run'
        evidence = evidence_root / f'{int(now)}-{sha[:7]}'
        evidence.mkdir(parents=True, exist_ok=False)
        state['last_started'] = now
        # Recorded before any test starts, so a run cut off part-way is never repeated on this tip.
        state['results'][sha] = {'verdict': 'INCONCLUSIVE', 'started': now, 'evidence': str(evidence),
                                 'in_progress': True}
        save_state(path, state)
        say(f'testing {sha[:7]}')
        added = False
        result = summarize({'error': 'run stopped before completion'})
        try:
            ops.clear_scratch_worktree(wt)  # whatever an interrupted tick left of this job's scratch worktree
            ops.must(['git', 'worktree', 'add', '--detach', str(wt), sha])
            added = True
            ops.must(['scripts/setup-worktree.sh'], cwd=wt)
            result = run_tests(ops, wt, evidence, fds)
            ops.log('simulator build ' + keep_sim_build(ops, wt, evidence / 'app' / 'manifest.json', sha))
            final = outcome_of(result)
            if final.confirmed:  # the search re-runs app tests, so only app failures can be searched
                result['culprit'] = search_culprit(ops, wt, evidence, green, sha, list(final.confirmed), fds)
            elif final.verdict == 'FAIL':  # only a gating journey failed; its words come from describe()
                result['culprit'] = {'status': 'unknown', 'checks': [], 'why': describe(final)['culprit_why']}
        except Exception as error:
            result = dict(summarize({'error': str(error)}), flaky=[])
        finally:
            stack.close()  # the simulator is free before GitHub and Claude work
        suspects = ops.suspects(sha, green) if result['verdict'] == 'FAIL' else []
        state['results'][sha] = {'verdict': result['verdict'], 'started': now, 'evidence': str(evidence),
                                 'failed': result['failed'], 'flaky': result.get('flaky', [])}
        save_state(path, state)
        try:  # the per-test catch ledger (#1789); it must never hold up the report
            lane_ledger.record_tip(lane_slots.state_dir(), ops.repo_root, sha, result['verdict'], result['failed'],
                                   result.get('flaky', []), ops.now() - now)
        except Exception as error:  # noqa: BLE001
            ops.log('catch ledger failed: ' + str(error)[:300])
        try:
            body = report_text(sha, result, started=now, finished=ops.now(), previous=previous,
                               suspects=suspects, evidence=evidence)
            report = ops.post_report(body, evidence)
            state['results'][sha]['report'] = report
            save_state(path, state)
            say(f"{result['verdict']} {sha[:7]}: {report}")
            if result['verdict'] == 'FAIL':
                groups, cost = ops.diagnose(wt, evidence, sha, result['failed'], suspects,
                                            journeys=tuple(result.get('gating_failed', ())))
                try:
                    reverted = act_on_culprit(ops, wt, evidence, sha, report, result, groups, cost, suspects)
                except Exception as error:  # noqa: BLE001 - the failure issue below must still be filed
                    ops.log('revert step failed: ' + str(error)[:300])
                    reverted = None
                if reverted:
                    say(f'reverted: {reverted}')
                    state['results'][sha]['revert'] = reverted
                filed = ops.file_failures(groups, sha, report, evidence, cost) if not reverted else []
                state['results'][sha]['issues'] = filed
                save_state(path, state)
                say(f'filed or updated: {filed}')
            elif result['verdict'] == 'PASS':
                file_tour_failures(ops, sha, report, evidence, result.get('tour'))
                drop_bundles(evidence)
            return result['verdict']
        finally:
            if added or wt.exists():
                try:
                    ops.clear_scratch_worktree(wt)
                except Exception as error:  # noqa: BLE001 - the report and state are already written
                    ops.log('worktree removal failed: ' + str(error)[:300])
            prune_evidence(evidence_root)


def hosted_not_reproduced(sha: str, report: str, failed: list[str], confirm: str, error: str = '',
                          journeys: list[str] = ()) -> str:
    """#184's note when the Mac could not reproduce a hosted FAIL, so it reverted and filed nothing."""
    what = ('the failing tests passed here' if confirm == 'pass' else
            f'the failing tests gave no clear answer here ({confirm}{": " + error[:300] if error else ""})')
    return (f'**Hosted FAIL on `{sha[:7]}` not confirmed on the Mac** ({report})\n\n'
            f'The Mac re-ran {", ".join(f"`{t}`" for t in failed)} at `{sha[:7]}` and {what}. A failure seen only on '
            'the hosted Mac may be the hosted environment, not a merge, so nothing was reverted and no issue was '
            'filed. The next tip is tested on the hosted Mac as usual; if it fails the same way, look at the '
            'hosted run\'s logs (its artifact) next to this.\n' + journeys_not_rerun(journeys))


def journeys_not_rerun(journeys: list[str]) -> str:
    """The part of a note about gating journeys that failed on the hosted Mac, which the Mac does not re-run."""
    if not journeys:
        return ''
    return ('\nThe hosted run also failed ' + ', '.join(f'`{t}`' for t in journeys) + ', a scripted journey. The '
            'Mac re-runs app tests only, so it did not re-run it; its evidence is the hosted run\'s artifact.\n')


def hosted_journeys_only(sha: str, report: str, journeys: list[str]) -> str:
    """#2667's note when a hosted FAIL names only scripted journeys: the Mac has nothing it can re-run."""
    return (f'**Hosted FAIL on `{sha[:7]}`: only scripted journeys failed** ({report})\n\n'
            f'The hosted run failed {", ".join(f"`{t}`" for t in journeys)} and no app test. The Mac\'s confirm run '
            'and culprit search re-run app tests only, so it ran neither: nothing was reverted and no issue was '
            'filed. Look at the hosted run\'s logs (its artifact) for the journey, and re-run it by hand.\n')


def defer_to_hosted(ops: Ops, state: dict, path: Path, comments: list[dict], reports: list[tuple[str, str]],
                    now: float, dry_run: bool = False, tip: str = '') -> Optional[str]:
    """While hosted integration is on, the Mac tests no tip the hosted run has. It acts on the newest hosted
    report when that is a confirmed FAIL it hasn't handled: it re-runs the failing tests at that tip, and only
    when they fail here too runs today's culprit search, revert, diagnosis and issues (#1389). Each FAIL is
    handled once. None when the hosted run doesn't have the tip (#2127): the caller tests it as when off."""
    say = print if dry_run else ops.log
    handled = state.setdefault('hosted_handled', {})
    target = hosted_fail_to_handle(comments, handled)
    if not target:
        if not dry_run:
            save_state(path, state)  # keeps a handling run that was cut off closed, never repeated
        by_hosted = [s7 for s7, _ in reported([c['body'] for c in comments if re.search(
            rf'^run by: {re.escape(HOSTED_RUN_BY)}\s*$', c['body'] or '', re.M)])]
        try:
            age = now - ops.commit_time(tip)
        except (RuntimeError, ValueError):
            age = HOSTED_GRACE_SECONDS
        covered, why = hosted_cover(tip, by_hosted, ops.hosted_runs(tip), age)
        if not covered:
            say(f'hosted integration is on ({HOSTED_VARIABLE}) but {why}; the Mac tests it')
            return None
        say(f'hold: hosted integration is on ({HOSTED_VARIABLE}); {why}')
        return 'deferred'
    # A confirmed failure on the trunk goes ahead of everything else ("revert first", #1180).
    why = room_reason(lane_slots.memory_pressure_level(), ops.free_bytes(), ops.builds_running(),
                      lane_slots.simulator_job_running())
    if why:
        say('hold: ' + why)
        return 'held'
    sha7, report = target['sha7'], target['report']
    # The confirm run and the culprit search re-run app tests only (#2667): a gating journey that failed
    # alongside them would never reproduce, and would end every FAIL as "not reproduced".
    failed, journeys = split_journeys(target['failed'])
    if not failed:
        if dry_run:
            say(f'Would note the hosted FAIL on {sha7} ({report}): only scripted journeys failed, which the Mac '
                'does not re-run.')
            return 'dry-run'
        say(f'hosted FAIL on {sha7} names only scripted journeys: {", ".join(journeys)}')
        evidence_root = ops.repo_root / 'artifacts' / 'integration-run'
        evidence = evidence_root / f'{int(now)}-{sha7}-hosted-journeys'
        evidence.mkdir(parents=True, exist_ok=False)
        handled[sha7] = {'started': now, 'report': report, 'evidence': str(evidence), 'confirm': 'journeys only'}
        save_state(path, state)  # recorded before the comment, so a retry never posts it twice
        ops.comment(REPORT_ISSUE, hosted_journeys_only(sha7, report, journeys), evidence, 'hosted-journeys-only.md')
        prune_evidence(evidence_root)
        return 'handled'
    sha = ops.must(['git', 'rev-parse', '--verify', f'{sha7}^{{commit}}']).stdout.strip()
    if not re.fullmatch(r'[0-9a-f]{40}', sha):
        raise ValueError(f'{sha7} did not resolve to a full SHA')
    at = max(i for i, (s7, _) in enumerate(reports) if s7 == sha7)
    green = last_green(reports[:at])
    if dry_run:
        say(f'Would handle the hosted FAIL on {sha7} ({report}): re-run {", ".join(failed)} here; if they fail '
            f'again, search for the culprit since {green}, revert or tell the owner, diagnose and file issues.')
        return 'dry-run'
    with contextlib.ExitStack() as stack:
        try:
            fds = stack.enter_context(exclusive_slot())
        except TimeoutError as error:
            say('hold: ' + str(error))
            return 'held'
        wt = ops.home / 'worktree'
        evidence_root = ops.repo_root / 'artifacts' / 'integration-run'
        evidence = evidence_root / f'{int(now)}-{sha7}-hosted-fail'
        evidence.mkdir(parents=True, exist_ok=False)
        # Recorded before any test starts, so a run cut off part-way is never repeated on this FAIL.
        handled[sha7] = {'started': now, 'report': report, 'evidence': str(evidence), 'in_progress': True}
        save_state(path, state)
        say(f'handling the hosted FAIL on {sha7}: {", ".join(failed)}')
        added, confirm, error, culprit = False, 'unknown', '', None
        try:
            ops.clear_scratch_worktree(wt)  # whatever an interrupted tick left of this job's scratch worktree
            ops.must(['git', 'worktree', 'add', '--detach', str(wt), sha])
            added = True
            ops.must(['scripts/setup-worktree.sh'], cwd=wt)
            # find_culprit takes the tip as failing, so it must fail here first: a failure seen only on the
            # hosted Mac would otherwise blame the newest merge.
            confirm = revert.check_verdict(failed, summarize(ops.test_plan(wt, evidence / 'confirm', 'app', fds,
                                                                           tuple(failed))))
            if confirm == 'fail':
                culprit = search_culprit(ops, wt, evidence, green, sha, failed, fds)
        except Exception as error_:  # noqa: BLE001
            confirm, error = 'unknown', str(error_)
        finally:
            stack.close()  # the simulator is free before GitHub and Claude work
        record = {'started': now, 'report': report, 'evidence': str(evidence), 'confirm': confirm}
        try:
            if confirm == 'fail':
                suspects = ops.suspects(sha, green)
                groups, cost = ops.diagnose(wt, evidence, sha, failed, suspects)
                try:
                    reverted = act_on_culprit(ops, wt, evidence, sha, report, {'failed': failed, 'culprit': culprit},
                                              groups, cost, suspects)
                except Exception as error_:  # noqa: BLE001 - the failure issue below must still be filed
                    ops.log('revert step failed: ' + str(error_)[:300])
                    reverted = None
                if reverted:
                    record['revert'] = reverted
                record['issues'] = ops.file_failures(groups, sha, report, evidence, cost) if not reverted else []
            else:
                ops.comment(REPORT_ISSUE, hosted_not_reproduced(sha, report, failed, confirm, error, journeys), evidence,
                            'hosted-not-reproduced.md')
            say(f'hosted FAIL on {sha7}: {confirm} here; ' + json.dumps({k: record[k] for k in ('revert', 'issues')
                                                                         if k in record}))
            return 'handled'
        finally:
            handled[sha7] = record
            save_state(path, state)
            if added or wt.exists():
                try:
                    ops.clear_scratch_worktree(wt)
                except Exception as error:  # noqa: BLE001 - the report and state are already written
                    ops.log('worktree removal failed: ' + str(error)[:300])
            prune_evidence(evidence_root)


def hosted_run(ops: Ops, sha: str, *, post: bool = True) -> str:
    """Test this checkout on a GitHub-hosted Mac and post #184's report (hosted-integration.yml, #1389).

    The same tests and report as a Mac tick, with less around it: no culprit search, revert, failure issues or Claude
    (a trunk-tip run does file one issue per failing screen tour test, #3822; a PR opened with the job's token starts no workflows, and there is no Claude token here; the Mac handles a
    confirmed FAIL, defer_to_hosted), no state, and no .xcresult bundles in the evidence the workflow uploads. No scripted journeys: a tip gets
    `--plan app` and the screen tour, and the journeys run at a phone build or an upload (`journeys_run`, #3669).
    The tip's simulator app is zipped for the workflow's `sim-app-<sha>` artifact instead of kept on disk.
    post=False (a proof run dispatched from a branch, --no-report) posts nothing to #184: a report for a commit that
    is not the trunk's tip would become the next tip's "previous" and its last PASS. The report is only logged."""
    now = ops.now()
    head = ops.must(['git', 'rev-parse', 'HEAD']).stdout.strip()
    if head != sha:
        raise ValueError(f'the checkout is at {head[:7]}, not {sha[:7]}')
    comments = ops.report_comments()
    reports = reported([c['body'] for c in comments])
    if post and any(sha7 == sha[:7] for sha7, _ in reports):
        ops.log(f'hold: #{REPORT_ISSUE} already has an integration report for {sha[:7]}')
        return 'held'
    previous = reports[-1][0] if reports else None
    green = last_green(reports)
    evidence = ops.repo_root / 'artifacts' / 'integration-run' / f'{int(now)}-{sha[:7]}'
    evidence.mkdir(parents=True, exist_ok=False)
    ops.log(f'testing {sha[:7]} on a hosted Mac')
    try:
        with exclusive_slot() as fds:  # the job's own state folder (SM_LANE_STATE_DIR): only verify-tests' bookkeeping
            result = run_tests(ops, ops.repo_root, evidence, fds)
    except Exception as error:  # noqa: BLE001
        result = dict(summarize({'error': str(error)}), flaky=[])
    # Desks take the newest sim-app artifact of any commit, so only the trunk's tip may produce one (#2590).
    ops.log('simulator build ' + (pack_sim_build(ops.repo_root, evidence / 'app' / 'manifest.json', sha) if post
                                   else 'not packed: this run is not the trunk\'s tip'))
    suspects = ops.suspects(sha, green) if result['verdict'] == 'FAIL' else []
    drop_bundles(evidence)
    run_url = ''
    if os.environ.get('GITHUB_RUN_ID'):
        run_url = (f"{os.environ.get('GITHUB_SERVER_URL', 'https://github.com')}/{os.environ.get('GITHUB_REPOSITORY', REPO)}"
                   f"/actions/runs/{os.environ['GITHUB_RUN_ID']} (artifact hosted-integration-{sha})")
    body = report_text(sha, result, started=now, finished=ops.now(), previous=previous, suspects=suspects,
                       evidence=run_url or evidence, hosted=True, trunk_tip=post)
    if post:
        report = ops.post_report(body, evidence)
    else:
        (evidence / 'report.md').write_text(body)
        ops.log('--no-report: the report is not posted to #184:\n' + body)
        report = f'not posted ({evidence / "report.md"})'
    ops.log(f"{result['verdict']} {sha[:7]}: {report}")
    if post and result['verdict'] == 'PASS':  # the trunk's tip only, as with the report and the flakes below
        file_tour_failures(ops, sha, report, evidence, result.get('tour'))
    if post and result.get('flaky') and os.environ.get('GITHUB_RUN_ID'):  # the trunk's tip only, as with the report
        for line in record_flakes(ops, result['flaky'], sha, os.environ['GITHUB_RUN_ID'], result.get('retry_failures')):
            ops.log('opened ' + line)
    return result['verdict']


def hosted_journeys_run(ops: Ops, sha: str, why: str, *, post: bool = True, again: bool = False) -> str:
    """The scripted journeys on this checkout, on a GitHub-hosted Mac, and #184's `Lane report scripted-journeys-<sha7>`
    (hosted-journeys.yml, #4840). The same plan, verdict and report as the Mac's journeys run had, so the phone plan,
    journey_promotion and the release steps read it unchanged.

    Differences from the Mac: no state file, so the streaks toward `gating` are folded from #184's own reports
    (journey_promotion.streaks_from_reports, as the hosted integration run does, #2894); no phone plan to rewrite (the
    plan reads #184 when it is next written); no .xcresult bundles in the evidence the workflow uploads. A FAIL still
    files one issue per failing gating journey (the job token may write issues), and one per journey on the "must end"
    list that has no open one (#7165). 'held' when #184 already has a PASS or
    FAIL for the commit and `again` is off. post=False (a proof run from a branch) posts nothing and files nothing."""
    now = ops.now()
    head = ops.must(['git', 'rev-parse', 'HEAD']).stdout.strip()
    if head != sha:
        raise ValueError(f'the checkout is at {head[:7]}, not {sha[:7]}')
    comments = ops.report_comments()
    done = journey_reported([c['body'] for c in comments])
    if post and not again and any(s7 == sha[:7] and v != 'INCONCLUSIVE' for s7, v in done):
        ops.log(f'hold: #{REPORT_ISSUE} already has a scripted-journeys report for {sha[:7]}')
        return 'held'
    previous = next((s7 for s7, v in reversed(done) if v == 'PASS' and s7 != sha[:7]), None)
    previous_cut = next((s7 for s7, v in reversed(done) if v != 'INCONCLUSIVE' and s7 != sha[:7]), None)
    evidence = ops.repo_root / 'artifacts' / 'integration-run' / f'{int(now)}-{sha[:7]}-journeys'
    evidence.mkdir(parents=True, exist_ok=False)
    ops.log(f'running the scripted journeys on {sha[:7]} on a hosted Mac')
    try:
        with exclusive_slot() as fds:  # the job's own state folder (SM_LANE_STATE_DIR): only verify-tests' bookkeeping
            result = run_journeys(ops, ops.repo_root, evidence, fds)
    except Exception as error:  # noqa: BLE001
        result = dict(summarize({'error': str(error)}), flaky=[], journeys={}, gating_failed=[],
                      probation_failed=[], minutes={})
    suspects = ops.suspects(sha, previous) if result['verdict'] == 'FAIL' else []
    if result.get('journeys') and result.get('listing'):  # never blocks the report
        own = f'-{sha[:7]} \u2014 '
        prior = [c['body'] for c in comments if not any(own in line for line in c['body'].splitlines()[:2])]
        try:
            streaks = journey_promotion.update(journey_promotion.streaks_from_reports(prior, result['listing']),
                                               result['journeys'])
            result['journeys_due'] = journey_promotion.report_line(journey_promotion.due(result['listing'], streaks))
        except Exception as error:  # noqa: BLE001
            ops.log('journey streaks failed: ' + str(error)[:300])
        try:
            result['red_lines'] = cut_red_lines(ops, sha, result, comments, previous_cut)
        except Exception as error:  # noqa: BLE001
            ops.log('new red lines failed: ' + str(error)[:300])
    drop_bundles(evidence)
    run_url = ''
    if os.environ.get('GITHUB_RUN_ID'):
        run_url = (f"{os.environ.get('GITHUB_SERVER_URL', 'https://github.com')}/{os.environ.get('GITHUB_REPOSITORY', REPO)}"
                   f"/actions/runs/{os.environ['GITHUB_RUN_ID']} (artifact hosted-journeys-{sha})")
    body = journeys_report_text(sha, result, started=now, finished=ops.now(), previous=previous, suspects=suspects,
                                evidence=run_url or evidence, why=why, hosted=True)
    if not post:
        (evidence / 'report.md').write_text(body)
        ops.log('--no-report: the report is not posted to #184:\n' + body)
        return result['verdict']
    report = ops.post_report(body, evidence)
    ops.log(f"{result['verdict']} {sha[:7]}: {report}")
    # Journeys that passed only on a retry are tallied as the other suites' are (#2176, #7264).
    if result.get('flaky') and os.environ.get('GITHUB_RUN_ID'):
        for line in record_flakes(ops, result['flaky'], sha, os.environ['GITHUB_RUN_ID'], result.get('retry_failures'),
                                  'scripted journeys runs'):
            ops.log('flaky-test issue: ' + line)
    if result['verdict'] == 'FAIL':
        filed = ops.file_failures(journey_fail_groups(result['gating_failed'], suspects, previous,
                                                      result.get('retry_failures')),
                                  sha, report, evidence, None)
        ops.log(f'filed or updated: {filed}')
    file_must_end_issues(ops, sha, report, evidence, result)
    return result['verdict']


def dispatch_journeys(ops: Ops, sha: str, why: str, again: bool = False) -> None:
    """Ask GitHub to run the scripted journeys on `sha` on a hosted Mac (hosted-journeys.yml, #4840). The workflow file
    is read from the trunk; it checks out `sha` itself. Raises when GitHub refuses, so a caller can say so."""
    ops.must(['gh', 'api', '--method', 'POST', f'repos/{REPO}/actions/workflows/{JOURNEYS_WORKFLOW}/dispatches',
              '-f', f'ref={BASE_BRANCH}', '-f', f'inputs[sha]={sha}', '-f', f'inputs[why]={why[:200]}',
              '-f', f"inputs[again]={'true' if again else 'false'}"], timeout=60)


JOURNEYS_WAIT_SECONDS = (180 + 60) * 60   # the hosted job's 180-minute timeout, plus an hour for a queue
JOURNEYS_POLL_SECONDS = 60


def journeys_dispatch_run(ops: Ops, sha: str, since: float) -> Optional[dict]:
    """The hosted-journeys run dispatched from the trunk for `sha` at or after `since`, as {'status', 'conclusion',
    'html_url'}, or None when there is none yet or GitHub can't be read. The workflow's run-name carries the commit,
    so another commit's run (a by-hand phone build's, a branch proof) is never taken for this one. A run still going
    wins over a finished one, and a cancelled run counts only when it is all there is: the concurrency group cancels a
    waiting second ask for the same commit while the first still runs."""
    after = dt.datetime.fromtimestamp(since - 60, dt.timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ')
    res = ops.run(['gh', 'api', f'repos/{REPO}/actions/workflows/{JOURNEYS_WORKFLOW}/runs'
                   f'?event=workflow_dispatch&branch={BASE_BRANCH}&created=%3E%3D{after}&per_page=30',
                   '--jq', '[.workflow_runs[] | {status, conclusion, html_url, display_title}]'], timeout=60)
    try:
        runs = json.loads(res.stdout or '[]') if not res.returncode else []
    except ValueError:
        runs = []
    mine = [r for r in runs if sha[:7] in (r.get('display_title') or '')]  # newest first, as GitHub lists them
    going = [r for r in mine if r.get('status') != 'completed']
    ended = [r for r in mine if r.get('status') == 'completed' and r.get('conclusion') != 'cancelled']
    return (going or ended or mine or [None])[0]


def wait_for_journeys_report(ops: Ops, sha: str, since: float, *, sleep: Callable = time.sleep) -> str:
    """The verdict of the first scripted-journeys report for `sha` posted on #184 after `since`. INCONCLUSIVE, with
    the run named, when the dispatched run finished without posting one (it refused the commit, a runtime install
    failed, it timed out); 'held' when nothing came within JOURNEYS_WAIT_SECONDS. Reads GitHub only."""
    deadline = ops.now() + JOURNEYS_WAIT_SECONDS
    finished_at = None
    while True:
        try:
            comments = ops.report_comments()
        except (RuntimeError, OSError, ValueError) as error:  # a GitHub hiccup costs one poll, not the upload step
            ops.log('reading #184 failed, trying again: ' + str(error)[:200])
            comments = []
        for c in reversed(comments):
            posted = dt.datetime.strptime(c['created_at'], '%Y-%m-%dT%H:%M:%SZ').replace(tzinfo=dt.timezone.utc)
            found = journey_reported([c['body']])
            if found and found[0][0] == sha[:7] and posted.timestamp() >= since - 60:
                return found[0][1]
        run = journeys_dispatch_run(ops, sha, since)
        if run and run.get('status') == 'completed':
            finished_at = finished_at or ops.now()
            if ops.now() - finished_at >= 2 * JOURNEYS_POLL_SECONDS:  # the report is posted before the job ends
                print(f"the hosted run ended {run.get('conclusion')} with no report on #{REPORT_ISSUE}: "
                      f"{run.get('html_url')}")
                return 'INCONCLUSIVE'
        if ops.now() >= deadline:
            return 'held'
        sleep(JOURNEYS_POLL_SECONDS)


def hosted_exit_code(verdict: str) -> int:
    """The hosted job's exit status: green only when the tip was tested and passed, or another run already
    reported it ('held'). A FAIL, and an INCONCLUSIVE (a run that ran no test, or stopped part-way), turn the job
    red, so a check that tested nothing never looks like a pass (#2590). The report on #184 is posted either
    way, and the Mac reads that report, not the job's colour."""
    return 0 if verdict in ('PASS', 'held') else 1


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument('--dry-run', action='store_true', help='print the decision; run no tests and change nothing')
    ap.add_argument('--hosted', action='store_true',
                    help='test this checkout once on a GitHub-hosted Mac and post the report (hosted-integration.yml)')
    ap.add_argument('--sha', help="with --hosted: the full SHA of the trunk's tip, which this checkout must be at; "
                                  'with --journeys: the commit to run the scripted journeys on')
    ap.add_argument('--journeys', action='store_true',
                    help=f'with --hosted: run the scripted journeys on this checkout (hosted-journeys.yml); alone: ask '
                         f'that workflow for them on --sha and wait for Lane report {JOURNEYS_KIND}-<sha7> on '
                         f'#{REPORT_ISSUE} (#3669, #4840; the upload step)')
    ap.add_argument('--journeys-request', metavar='COMMIT',
                    help=f'ask {JOURNEYS_WORKFLOW} to run the scripted journeys on this commit on a hosted Mac, and '
                         'return at once (scripts/phone-build calls this when it cuts a build)')
    ap.add_argument('--again', action='store_true',
                    help='with --journeys: run even if #184 already has a PASS or FAIL for the commit (a flaky FAIL)')
    ap.add_argument('--why', default='', help='with --journeys or --journeys-request: why the journeys are run')
    ap.add_argument('--no-report', action='store_true',
                    help=f'with --hosted: run the tests but post nothing to #{REPORT_ISSUE} (a proof run from a branch)')
    args = ap.parse_args(argv)
    if args.hosted:
        if not re.fullmatch(r'[0-9a-f]{40}', args.sha or ''):
            ap.error('--hosted needs --sha <full 40-character SHA>')
        if args.journeys:
            verdict = hosted_journeys_run(Ops(echo=True), args.sha, args.why or 'asked for by hand',
                                          post=not args.no_report, again=args.again)
            summary = os.environ.get('GITHUB_STEP_SUMMARY')
            if summary:
                with open(summary, 'a') as f:
                    f.write(f'Scripted journeys on {args.sha[:7]}: {verdict}\n')
            return hosted_exit_code(verdict)
        verdict = hosted_run(Ops(echo=True), args.sha, post=not args.no_report)
        summary = os.environ.get('GITHUB_STEP_SUMMARY')
        if summary:
            with open(summary, 'a') as f:
                f.write(f'Integration run on {args.sha[:7]}: {verdict}\n')
        return hosted_exit_code(verdict)
    ops = Ops(echo=args.dry_run)
    if args.journeys_request and args.dry_run:
        print(f'Would ask GitHub ({JOURNEYS_WORKFLOW}) to run the scripted journeys on {args.journeys_request}. '
              'Nothing sent.')
        return 0
    if args.journeys_request:
        # A phone build was cut (scripts/phone-build): the journeys run on a hosted Mac, never here (#4840).
        sha = ops.must(['git', 'rev-parse', '--verify', f'{args.journeys_request}^{{commit}}']).stdout.strip()
        dispatch_journeys(ops, sha, args.why or 'a phone build was cut')
        print(f'asked {JOURNEYS_WORKFLOW} to run the scripted journeys on {sha[:7]} on a hosted Mac; '
              f'the result is Lane report {JOURNEYS_KIND}-{sha[:7]} on #{REPORT_ISSUE}')
        return 0
    if args.dry_run:
        print(MAC_RETIRED)
        return 0
    if args.journeys:
        # The upload step: ask the hosted run, wait for its report on #184, and exit 0 only on PASS, as before.
        if not re.fullmatch(r'[0-9a-f]{40}', args.sha or ''):
            ap.error('--journeys needs --sha <full 40-character SHA>')
        reported_before = next((v for s7, v in reversed(journey_reported([c['body'] for c in ops.report_comments()]))
                                if s7 == args.sha[:7] and v != 'INCONCLUSIVE'), None)
        if reported_before and not args.again:
            verdict = reported_before
        else:
            asked = ops.now()
            dispatch_journeys(ops, args.sha, args.why or 'the owner said upload', again=args.again)
            print(f'asked {JOURNEYS_WORKFLOW} for the scripted journeys on {args.sha[:7]}; waiting for #{REPORT_ISSUE}')
            verdict = wait_for_journeys_report(ops, args.sha, asked)
        print(f'scripted journeys on {args.sha[:7]}: {verdict}')
        return 0 if verdict == 'PASS' else 75 if verdict == 'held' else 1
    # The launchd tick (no mode): retired. A plist still loaded on a Mac reaches this and stops (#4840).
    ops.log(MAC_RETIRED)
    return 0


if __name__ == '__main__':
    sys.exit(main())
