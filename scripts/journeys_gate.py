#!/usr/bin/env python3
"""An upload to outside testers waits for the scripted journeys, and a red gating script holds it (#7267).

testflight-upload.yml runs `journeys_gate.py check --sha <the commit it would archive>` before anyone is asked to
approve. Until now the journeys ran on a tag pushed after each upload and nothing read what they said.

The answer comes from #184's `Lane report scripted-journeys-<sha7>` comments, as github-actions[bot] posts them from
hosted-journeys.yml. Only the bot's count: agents comment under the owner's login, so a hand-written PASS from there
proves nothing.

- The newest PASS or FAIL for the commit decides. A PASS lets the upload go on (a probation script can't turn a report
  red). A FAIL refuses, naming the failing gating scripts and the report.
- A run that is still going is waited for.
- With no PASS or FAIL yet, it starts a journeys run and waits. An INCONCLUSIVE report, or a run that ended with no
  report (a runner fault), is not a FAIL: it gets one re-run. A second one refuses, because nothing was verified;
  starting the upload again starts a fresh journeys run.

Exit 0: upload. Exit 1: refused. Environment: GH_REPO, GH_TOKEN (actions: write to start a run, issues: read).
Stdlib only.
"""
from __future__ import annotations

import argparse
import datetime as dt
import json
import os
import re
import subprocess
import sys
import time
from pathlib import Path
from typing import Callable, Optional

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'ops' / 'testdesk'))
import sm_integration_run as journeys_run  # noqa: E402  (the report's own words, so the two can't drift)

DEFAULT_REPO = 'Spoken-Margins/spoken-margins-native'
WORKFLOW = journeys_run.JOURNEYS_WORKFLOW
REPORT_ISSUE = journeys_run.REPORT_ISSUE
REPORTER = 'github-actions[bot]'
TRUNK = 'main'
LOOKBACK = dt.timedelta(days=30)
POLL_SECONDS = 60
APPEAR_SECONDS = 600              # how long a run just started may take to show in GitHub's list
DEADLINE_SECONDS = 330 * 60       # under the job's own timeout, so the refusal is said in words

Gh = Callable[..., Optional[str]]


def default_gh(*args) -> Optional[str]:
    try:
        done = subprocess.run(['gh', *args], capture_output=True, text=True, timeout=120)
    except (OSError, subprocess.TimeoutExpired):
        return None
    return done.stdout if done.returncode == 0 else None


def rows(raw: Optional[str]) -> Optional[list]:
    if raw is None:
        return None
    try:
        return [json.loads(line) for line in raw.splitlines() if line.strip()]
    except ValueError:
        return None


def reports_for(gh: Gh, repo: str, sha: str, now: float) -> Optional[list]:
    """[(verdict, comment)] for the commit's journeys reports, oldest first; None when GitHub can't be read."""
    since = (dt.datetime.fromtimestamp(now, dt.timezone.utc) - LOOKBACK).strftime('%Y-%m-%dT%H:%M:%SZ')
    found = rows(gh('api', '--paginate', f'repos/{repo}/issues/{REPORT_ISSUE}/comments?since={since}&per_page=100',
                    '--jq', '.[] | {body, html_url, login: .user.login} | @json'))
    if found is None:
        return None
    result = []
    for comment in found:
        if comment.get('login') != REPORTER:
            continue
        for sha7, verdict in journeys_run.journey_reported([comment.get('body') or '']):
            if sha.startswith(sha7):
                result.append((verdict, comment))
    return result


def runs_for(gh: Gh, repo: str, sha: str) -> Optional[list]:
    """The hosted-journeys runs that post a report for this commit: a tag's, or a dispatch from main. A branch's
    proof run posts nothing, so it never counts. Cancelled runs tested nothing and are left out."""
    found = rows(gh('api', f'repos/{repo}/actions/workflows/{WORKFLOW}/runs?per_page=100', '--jq',
                    '.workflow_runs[] | {id, status, conclusion, event, head_branch, display_title, html_url} | @json'))
    if found is None:
        return None
    return [r for r in found
            if (r.get('display_title') or '').endswith(' ' + sha)
            and (r.get('event') == 'push' or r.get('head_branch') == TRUNK)
            and r.get('conclusion') != 'cancelled']


def start_run(gh: Gh, repo: str, sha: str) -> bool:
    # `again`: the gate asks only when the bot has no PASS or FAIL, so a comment by anyone else must not hold the run.
    return gh('api', '--method', 'POST', f'repos/{repo}/actions/workflows/{WORKFLOW}/dispatches', '-f', f'ref={TRUNK}',
              '-f', f'inputs[sha]={sha}', '-f', 'inputs[why]=an upload to testers is waiting for this result',
              '-f', 'inputs[again]=true') is not None


def refusal(sha: str, comment: dict) -> str:
    failing = journeys_run.failing_tests(comment.get('body') or '')
    names = ', '.join(t.rsplit('/', 1)[-1] for t in failing) or 'a gating script (the report names it)'
    return (f'refused {sha[:9]}: the scripted journeys are red on it. Failing gating script(s): {names}. '
            f'Report: {comment.get("html_url")}')


def check(gh: Gh, repo: str, sha: str, *, sleep: Callable = time.sleep, clock: Callable = time.time,
          say: Callable = print) -> int:
    deadline = clock() + DEADLINE_SECONDS
    allowed: Optional[int] = None   # runs this gate may start: two, or one when a run had already ended with nothing
    started = 0
    waiting_for: Optional[tuple] = None  # (run ids before the start, when)
    while True:
        # Runs first, then reports: a run posts its report before it ends, so an ended run's report is then readable.
        runs = runs_for(gh, repo, sha)
        reports = reports_for(gh, repo, sha, clock())
        if runs is None or reports is None:
            say('GitHub could not be read; trying again')
        else:
            ids = {r.get('id') for r in runs}
            going = [r for r in runs if r.get('status') != 'completed']
            decided = [(v, c) for v, c in reports if v != 'INCONCLUSIVE']
            if allowed is None:
                allowed = 2 - min(len(runs), 1)  # a run already there, ended or going, was the first try
            if waiting_for and (ids - waiting_for[0] or clock() - waiting_for[1] >= APPEAR_SECONDS):
                waiting_for = None
            # A run still going may overturn the result that is there (a re-run of a FAIL or a PASS), so it goes first.
            if going:
                say(f'waiting for the journeys run on {sha[:9]}: {going[0].get("html_url")}')
            elif decided:
                verdict, comment = decided[-1]
                if verdict == 'PASS':
                    say(f'allowed {sha[:9]}: the scripted journeys passed on it ({comment.get("html_url")})')
                    return 0
                say(refusal(sha, comment))
                return 1
            elif waiting_for is None:
                if started >= allowed:
                    last = runs[0].get('html_url') if runs else 'none appeared'
                    say(f'refused {sha[:9]}: the scripted journeys never finished with a result (INCONCLUSIVE or a '
                        f'runner fault, twice). That is not a FAIL, but nothing was verified. Start the upload again '
                        f'to try once more. Last run: {last}')
                    return 1
                if start_run(gh, repo, sha):
                    started += 1
                    waiting_for = (ids, clock())
                    say(f'started a journeys run on {sha[:9]}')
                else:
                    say('GitHub did not take the journeys run; trying again')
        if clock() >= deadline:
            say(f'refused {sha[:9]}: no journeys result within {DEADLINE_SECONDS // 60} minutes. Start the upload '
                'again once the run has finished.')
            return 1
        sleep(POLL_SECONDS)


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split('\n\n')[0])
    parser.add_argument('command', choices=['check'])
    parser.add_argument('--sha', required=True)
    args = parser.parse_args(argv)
    if not re.fullmatch(r'[0-9a-f]{40}', args.sha):
        parser.error('--sha must be a full commit hash')

    def say(line: str) -> None:
        print(('::error::' if line.startswith('refused') else '') + line, flush=True)
        summary = os.environ.get('GITHUB_STEP_SUMMARY')
        if summary and line.startswith(('refused', 'allowed')):
            with open(summary, 'a') as out:
                out.write(line + '\n')

    return check(default_gh, os.environ.get('GH_REPO') or DEFAULT_REPO, args.sha, say=say)


if __name__ == '__main__':
    sys.exit(main())
