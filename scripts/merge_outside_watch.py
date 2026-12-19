#!/usr/bin/env python3
"""Notice, from outside GitHub and the VPS, that the merge sweep has stopped, start it, and say so once (#6509).

Armed PRs are queued by the label bridge's sweep (merge-queue-label-bridge.yml), and the merge-stall watch looks for a
stall (merge-stall.yml). GitHub's crons for both ran 4 or 5 times a day when measured (2026-12-18), so the VPS dispatch
backstop (ops/dispatch-backstop/) starts them every 15 minutes. When the VPS is down, or GitHub refuses its token,
nothing starts them in time, and merge-stall's own alarm can't fire either: the stuck PR waits for the daily tick and
nobody is told (scripts/ci_harness.py's silent-stuck cases, #6453).

This runs from the project's hourly dispatch, a Claude scheduled task (.claude/skills/dispatch/SKILL.md): not on the
VPS, with no GitHub App key, and started by no PR event. Each run:

1. dispatches, on the trunk, each watched workflow with no counted run for GAP (two of the backstop's intervals, the
   same gap as scripts/sm_sweep.py rule 15), so a silent stuck PR becomes a slow one;
2. when the bridge had that gap and a PR is armed, opens one issue (MARKER) and prints a line starting TELL_PREFIX,
   which the dispatch posts once in the project chat. While that issue is open nothing new is printed for the owner;
3. closes the issue when the bridge has had HEALTHY_RUNS counted runs in the last HEALTHY_WINDOW. This watch's own
   hourly dispatch makes one run an hour, so only a working backstop or schedule closes it.

Without --apply it changes nothing and prints what it would do. It reads with GH_TOKEN, GITHUB_TOKEN or `gh auth token`
(scripts/sm_status.py); --apply also needs to dispatch workflows and write issues.
"""
from __future__ import annotations

import argparse
import datetime as dt
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent / 'ops' / 'dispatch-backstop'))
import sm_dispatch_backstop as backstop  # noqa: E402  (pick: which runs count, as the backstop counts them)

BRIDGE = 'merge-queue-label-bridge.yml'
WATCHED = (BRIDGE, 'merge-stall.yml')
GAP = dt.timedelta(minutes=2 * backstop.WORKFLOWS[BRIDGE])
HEALTHY_RUNS = 2
HEALTHY_WINDOW = dt.timedelta(minutes=45)
AUTOMERGE = 'automerge'
MARKER = '<!-- merge-outside-watch -->'
TITLE = 'Merging backstop missed its runs'
TELL_PREFIX = 'TELL COLE:'


class Plan:
    """What one run does. A plain class: scripts/ci_harness.py loads this file outside sys.modules, where a dataclass
    can't resolve its own annotations."""

    def __init__(self, fire: list[str], gaps: dict, open_alarm: bool = False, close_alarm: bool = False):
        self.fire = fire                # workflows to dispatch now
        self.gaps = gaps                # workflow -> minutes since its newest counted run, None when it has none
        self.open_alarm = open_alarm    # open the issue and tell the owner
        self.close_alarm = close_alarm


def parse_time(text: str) -> dt.datetime:
    return dt.datetime.strptime(text, '%Y-%m-%dT%H:%M:%SZ').replace(tzinfo=dt.timezone.utc)


def counted(workflow: str, runs: list[dict]) -> list[dict]:
    """The runs, newest first, that the backstop counts as this workflow's (backstop.pick, applied to every run)."""
    out, rest = [], list(runs)
    while rest:
        run = backstop.pick(workflow, rest)
        if run is None:
            break
        out.append(run)
        rest = rest[rest.index(run) + 1:]
    return out


def decide(now: dt.datetime, runs: dict[str, list[dict]], armed: int, alarm_open: bool) -> Plan:
    """What to do, from each watched workflow's runs (newest first), the number of armed PRs and whether the issue is
    open. Pure, so scripts/ci_harness.py runs this same code in its model."""
    gaps, fire = {}, []
    for workflow in WATCHED:
        runs_of = counted(workflow, runs.get(workflow) or [])
        newest = runs_of[0] if runs_of else None
        if newest is not None and newest.get('status') in backstop.UNFINISHED:
            continue  # a second run would only wait behind it in the workflow's concurrency group
        age = None if newest is None else now - parse_time(newest['created_at'])
        if age is None or age >= GAP:
            gaps[workflow] = None if age is None else int(age.total_seconds() // 60)
            fire.append(workflow)
    recent = [run for run in counted(BRIDGE, runs.get(BRIDGE) or [])
              if now - parse_time(run['created_at']) < HEALTHY_WINDOW]
    healthy = len(recent) >= HEALTHY_RUNS
    return Plan(fire=fire, gaps=gaps,
                open_alarm=not alarm_open and BRIDGE in gaps and armed > 0,
                close_alarm=alarm_open and healthy)


def ago(minutes) -> str:
    return 'no run in its last 100' if minutes is None else f'no run for {minutes} minutes'


def tell_line(plan: Plan, armed: int, issue_url: str) -> str:
    return (f'{TELL_PREFIX} The merge sweep\'s backup timer on the server has stopped starting it '
            f'({ago(plan.gaps.get(BRIDGE))}), with {armed} PR{"s" if armed != 1 else ""} armed. The hourly dispatch now '
            f'starts the sweep itself, so PRs still merge, up to an hour late. Nothing needed from you; the Mac finisher '
            f'is asked to check the server. {issue_url}')


def alarm_body(plan: Plan, armed: int) -> str:
    lines = '\n'.join(f'- `{w}`: {ago(m)}' for w, m in plan.gaps.items())
    return '\n'.join([
        f'The hourly dispatch found the merge sweep not running on time, with {armed} armed '
        f'PR{"s" if armed != 1 else ""}:',
        '',
        lines,
        '',
        'The VPS dispatch backstop (ops/dispatch-backstop/) should start these every 15 minutes, so it is down or its '
        'token is refused, and GitHub dropped their schedules as well. Until it is back, each hourly dispatch starts '
        'them itself (scripts/merge_outside_watch.py, #6509).',
        '',
        'For the Mac finisher: read `journalctl -u sm-dispatch-backstop -n 20` on the VPS. A FAILED line names the cause; '
        'no lines means the timer is off.',
        '',
        'This issue closes itself once the bridge has run twice in 45 minutes again.',
        MARKER,
    ])


# ---- GitHub ---------------------------------------------------------------------------------------------------------

def runs_of(api, workflow: str) -> list[dict]:
    """The workflow's newest runs, newest first. The bridge's are read by event: its `pull_request_target` runs, which
    don't count, can fill a page of 100 in a busy hour."""
    events = backstop.COUNTED_EVENTS.get(workflow)
    if not events:
        return (api.get(f'actions/workflows/{workflow}/runs?per_page=30') or {}).get('workflow_runs') or []
    found = [run for event in sorted(events)
             for run in (api.get(f'actions/workflows/{workflow}/runs?event={event}&per_page=10') or {})
             .get('workflow_runs') or []]
    return sorted(found, key=lambda run: run['created_at'], reverse=True)


def read(api, trunk: str) -> tuple[dict, int, dict | None]:
    runs = {workflow: runs_of(api, workflow) for workflow in WATCHED}
    armed = sum(1 for pull in api.pages(f'pulls?state=open&base={trunk}')
                if not pull.get('draft') and AUTOMERGE in {label['name'] for label in pull.get('labels') or []})
    me = (api.get('/user') or {}).get('login', '')  # the alarm is written with this same token
    alarm = next((issue for issue in api.pages(f'issues?state=open&creator={me}&sort=created&direction=desc', limit=5,
                                               partial=True)
                  if 'pull_request' not in issue and MARKER in (issue.get('body') or '')), None)
    return runs, armed, alarm


def main(argv=None, api=None, now=None, out=sys.stdout) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split('\n\n')[0])
    parser.add_argument('--apply', action='store_true', help='dispatch the missed workflows and open or close the issue')
    args = parser.parse_args(argv)
    import sm_status  # noqa: E402  (here, so the model can import this file without the network helpers)
    from trunk import trunk_branch  # noqa: E402
    api = api or sm_status.GitHub()
    now = now or dt.datetime.now(dt.timezone.utc).replace(microsecond=0)
    trunk = trunk_branch()
    try:
        runs, armed, alarm = read(api, trunk)
    except sm_status.GitHubError as error:
        print(f'merge outside watch: could not read GitHub ({error}); nothing done', file=out)
        return 1
    plan = decide(now, runs, armed, alarm is not None)
    verb = '' if args.apply else 'would '
    for workflow in plan.fire:
        print(f'{verb}dispatch {workflow} ({ago(plan.gaps[workflow])})', file=out)
        if args.apply:
            api.post(f'actions/workflows/{workflow}/dispatches', {'ref': trunk})
    if plan.open_alarm:
        url = '(issue not opened: dry run)'
        if args.apply:
            issue = api.post('issues', {'title': TITLE, 'body': alarm_body(plan, armed)})
            url = issue.get('html_url', '')
        print(tell_line(plan, armed, url), file=out)
    elif plan.close_alarm:
        print(f'{verb}close #{alarm["number"]}: the bridge is running on time again', file=out)
        if args.apply:
            api.post(f'issues/{alarm["number"]}/comments',
                     {'body': 'The bridge has run twice in the last 45 minutes: the backstop or schedule is back.'})
            api.patch(f'issues/{alarm["number"]}', {'state': 'closed'})
    elif alarm is not None:
        print(f'still behind; #{alarm["number"]} already says so', file=out)
    if not plan.fire and not plan.open_alarm and not plan.close_alarm and alarm is None:
        print(f'merge sweep on time ({armed} armed)', file=out)
    return 0


if __name__ == '__main__':
    sys.exit(main())
