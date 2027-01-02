#!/usr/bin/env python3
"""Re-run a PR's required check once when its newest run on the PR head was cancelled, or failed outside the PR (#4937, #5057).

GitHub reads a required check from the newest check run of that name on the commit (G4 in scripts/ci_harness.py). A
cancelled newest run blocks the PR, shows grey rather than red, and nothing in the pipeline starts it again:

- #4929: a re-arm's two label events started two `merge policy` runs in one second and the concurrency group
  cancelled the newer one; #4898, #4871 and #4830 sat armed with green checks for 2 to 5 hours.
- #4747: passing `hosted fast: portable` runs hit their time limit (which ends `cancelled`, not `timed_out`).
- A hosted Mac job that hangs to its `timeout-minutes` on a PR (a half of hosted web's Playwright suite). Its gate,
  `hosted web: build and Playwright`, then ends `failure`; when every failed job is such a gate over a cancelled half
  (merge_queue_dequeued.only_cancelled_gates, #6080) the run counts as cancelled and is re-run at once.

A run that failed only in a setup step, or in a plan step whose log ends in a network error from an outside host
(merge_queue_dequeued.failed_outside_pr, the same reading the dequeue notifier makes of a merge group, #4940), failed
for the runner's or the network's reasons, not the PR's: the onnxruntime certificate outage of 2026-11-21 (#4795), a
runner that fails in `Set up job`, the Playwright CDN down for the web job (not Hugging Face: the speech model downloads
inside `Playwright suite`, a test step). A log tail that shows a failed test is always the PR's. On a PR no merge group
exists, so the notifier never sees it, and the check stayed red until a person re-ran it (#5057).

rerun-cancelled.yml runs this from main's copy when a `pull_request` run of a workflow that reports a required check
ends `cancelled` or `failure`. It re-runs that run when all of these hold, and otherwise says why not and exits 0:

1. it was the run's first attempt (a re-run that ends the same way is left alone: one retry, never a loop);
2. a PR it ran for is open, not a draft, carries `automerge`, and its head is still the run's commit (a run
   replaced by a newer push is not re-run);
3. if any job of the run failed, every failed job failed outside the PR (above); a failed test step, a step
   merge_queue_dequeued does not know, or a log it cannot read is the PR's verdict and is left red. hosted-portable's
   `stop-macs-on-red` cancels its own run when `portable` fails, so a cancelled run is read the same way;
4. the newest check run of at least one of the run's required checks on the head is this run's, cancelled or failed.

A run that failed outside the PR is re-run only after RETRY_DELAY_MINUTES, so an outage has time to end, and the
four conditions are read again after the wait (a person may have re-run it or pushed meanwhile). A cancelled run is
re-run at once, as before.

A job GitHub never gave a hosted runner (no_runner.py, #6822) has its own rule, ahead of these: nothing ran, so the run's
failed jobs are asked for again (`rerun-failed-jobs`), armed or not (the audit and the owner's alert read unarmed PRs
too), when every job of the run that ended badly is such a job or a gate over one, its PR is open, not a draft and
still on this head, and no newer run of those checks is on the head. It waits until no merge group run of a Mac
workflow is queued or running (a run whose queue branch is gone does not count, #7179), so it never takes a Mac from the queue: it looks every RUNNER_POLL_MINUTES, up to
RUNNER_POLLS times, then gives up. A run is tried at most RUNNER_ATTEMPTS times in all, so it never loops.

It runs no PR code. The token needs `actions: write` for the re-run; a re-run asked for with GITHUB_TOKEN runs
(G6, observed 2026-11-22). Stdlib plus `gh`.

Run: `python3 scripts/rerun_cancelled_check.py --repo owner/name --run-id <id>`.
"""
from __future__ import annotations

import argparse
import re
import subprocess
import sys
import time

sys.path.insert(0, __file__.rsplit('/', 1)[0])
import merge_queue_dequeued as dequeued  # noqa: E402
import no_runner  # noqa: E402
from required_checks import REQUIRED_CHECKS  # noqa: E402

ARM_LABEL = 'automerge'
RUN_IN_URL = re.compile(r'/actions/runs/(\d+)(?:/|$)')
FAILED = dequeued.FAILED
# A Default taken (#5057): long enough that the harness's 90-minute outage (`outage-90m` in scripts/ci_harness.py)
# has ended when the re-run starts, for the 12-minute web job and the 25-minute portable job alike. A PR's own check
# blocks only that PR, so a long wait costs one PR's time, not the queue's; the merge-queue retry stays at 30 minutes
# (merge_queue_dequeued.SETUP_RETRY_DELAY). rerun-cancelled.yml's `timeout-minutes` must exceed it.
RETRY_DELAY_MINUTES = 90
# A job with no runner (#6822): the run's attempts in all, and how often and how long to wait for a quiet merge queue.
RUNNER_ATTEMPTS = 3
RUNNER_POLL_MINUTES = 10
RUNNER_POLLS = 18  # 3 hours; rerun-cancelled.yml's `timeout-minutes` must exceed it
MAC_QUEUE_WORKFLOWS = ('.github/workflows/hosted-portable.yml', '.github/workflows/hosted-web.yml')


class GitHub:
    """The `gh api` calls this script makes. The tests and scripts/ci_harness.py replace it at this boundary."""

    def __init__(self, repo):
        self.repo = repo

    def get(self, path):
        # merge_queue_dequeued's reads try three times, so one `gh api` hiccup before or after the wait does not end
        # the retry (review of #5057).
        return dequeued.GitHub(self.repo).get(path)

    def rerun(self, run_id, failed_only=False):
        verb = 'rerun-failed-jobs' if failed_only else 'rerun'
        subprocess.run(['gh', 'api', '-X', 'POST', f'repos/{self.repo}/actions/runs/{run_id}/{verb}'], text=True,
                       capture_output=True, timeout=60, check=True)

    def log_tail(self, job_id):
        """The failing step's last log lines, read as the dequeue notifier reads them (raises dequeued.ReadFailed)."""
        return dequeued.GitHub(self.repo).log_tail(job_id)

    def wait(self, minutes):
        time.sleep(minutes * 60)


def run_of(check: dict) -> int | None:
    for key in ('details_url', 'html_url', 'target_url'):
        match = RUN_IN_URL.search(str(check.get(key) or ''))
        if match:
            return int(match.group(1))
    return None


def abandoned(check: dict) -> bool:
    """A check still `in_progress`, `queued` or `pending` in a run that has ended cancelled: it can never finish, so it
    blocks the merge like a cancelled one. `merge policy` writes its own commit status, and a runner that is cancelled,
    times out or is lost kills the script before it can post the verdict (#4986, the audit of #5011, #5162); GitHub only
    marks job checks itself."""
    return check.get('conclusion') is None and check.get('status') in ('in_progress', 'queued', 'waiting', 'pending')


# A commit status's state -> the check-run conclusion it stands for here. `error` is what merge_policy.py posts for a
# cancel, so it reads as one; `pending` has no conclusion yet.
STATUS_CONCLUSION = {'success': 'success', 'failure': 'failure', 'error': 'cancelled', 'pending': None}


def status_rows(statuses: list[dict]) -> list[dict]:
    """Commit statuses as check-like rows (`merge policy` is a status, #5162): name, id, run link, status, conclusion.
    They decide whether a run's required check is blocked; they are never a failed job to read the logs of."""
    return [{'id': s.get('id'), 'name': s.get('context'), 'target_url': s.get('target_url'),
             'status': 'pending' if s.get('state') == 'pending' else 'completed',
             'conclusion': STATUS_CONCLUSION.get(s.get('state'), 'failure'), 'is_status': True}
            for s in statuses]


def open_on_head(pulls: list[dict], head: str) -> list[dict]:
    return [p for p in pulls if p.get('state') == 'open' and not p.get('draft')
            and (p.get('head') or {}).get('sha') == head]


def unplaced_rerun(run: dict, pulls: list[dict], checks: list[dict], unplaced: set) -> tuple[str, str] | None:
    """('runner' | 'leave', why) when the run's only trouble is a job with no runner (#6822), else None, so the rules
    of `decide` judge it. 'runner' means ask for the failed jobs again once the merge queue is quiet."""
    ours = [c for c in checks if run_of(c) == int(run['id'])]
    ended_badly = [c for c in ours if c.get('conclusion') in no_runner.ENDED_BADLY]
    if run.get('event') != 'pull_request' or not ended_badly or any(c.get('id') not in unplaced for c in ended_badly):
        return None
    names = ', '.join(sorted({c['name'] for c in ended_badly}))
    attempt = int(run.get('run_attempt') or 1)
    if attempt >= RUNNER_ATTEMPTS:
        return 'leave', f'"{names}" got no runner on attempt {attempt}; {RUNNER_ATTEMPTS} attempts only'
    open_prs = open_on_head(pulls, run.get('head_sha'))
    if not open_prs:
        return 'leave', 'no open PR has this run\'s commit as its head'
    newest = [max((c for c in checks if c.get('name') == name), key=lambda c: int(c.get('id') or 0))
              for name in {c['name'] for c in ended_badly}]
    if all(run_of(c) != int(run['id']) for c in newest):
        return 'leave', 'a newer run of each check that got no runner is on the head'
    return 'runner', f'"{names}" on #{open_prs[0]["number"]}\'s head got no hosted runner'


def merge_queue_busy(github) -> bool:
    """Whether a merge group run of a workflow that needs a Mac is queued or running, its group still in the queue
    (dequeued.of_live_groups). A read that fails says busy."""
    for status in ('queued', 'in_progress'):
        found = github.get(f'actions/runs?event=merge_group&status={status}&per_page=100')
        if not isinstance(found, dict) or 'workflow_runs' not in found:
            return True
        ours = [r for r in found['workflow_runs'] if r.get('path') in MAC_QUEUE_WORKFLOWS]
        live = dequeued.of_live_groups(ours, github.get)
        if live is None or live:
            return True
    return False


def decide(run: dict, pulls: list[dict], checks: list[dict], outside=None, waited=True,
           statuses: list[dict] = (), cancel_only=None) -> tuple[str, str]:
    """('rerun' | 'wait' | 'leave', why) for one cancelled or failed workflow run, the PRs it ran for and every check
    run on its head commit. `outside(failed check runs)` is merge_queue_dequeued.failed_outside_pr's answer; without it
    a failed job is always the PR's. 'wait' means re-run after RETRY_DELAY_MINUTES once the run has been read again
    (`waited` says that wait is over). `cancel_only(failed check runs)` is merge_queue_dequeued.only_cancelled_gates:
    True when every failed job is a gate red only because a job it waits on was cancelled (#6080), which counts as a
    cancel and is re-run at once."""
    if run.get('event') != 'pull_request':
        return 'leave', f'a {run.get("event")} run, not a PR\'s'
    if run.get('conclusion') not in ('cancelled', 'failure'):
        return 'leave', f'it ended {run.get("conclusion")}, not cancelled or failed'
    if int(run.get('run_attempt') or 1) > 1:
        return 'leave', f'attempt {run.get("run_attempt")} ended {run.get("conclusion")} too; one re-run only'
    head = run.get('head_sha')
    armed = [p for p in pulls if p.get('state') == 'open' and not p.get('draft')
             and (p.get('head') or {}).get('sha') == head
             and ARM_LABEL in {label.get('name') for label in p.get('labels') or []}]
    if not armed:
        return 'leave', 'no open, armed PR has this run\'s commit as its head'
    run_id = int(run['id'])
    names = set(REQUIRED_CHECKS)
    ours = [c for c in checks if run_of(c) == run_id]
    # A required check reported as a commit status (`merge policy`, #5162) counts by its newest status, never by a
    # check run of the same name a build before #5162 left; status and check-run ids are not comparable.
    posted = status_rows(statuses)
    by_status = {row['name'] for row in posted}
    rows = [c for c in checks if c.get('name') not in by_status] + posted
    mine = [c for c in rows if run_of(c) == run_id and c.get('name') in names]
    failed = [c for c in ours if c.get('conclusion') in FAILED]  # failed jobs only: their logs are read below
    if failed and cancel_only is not None and cancel_only(failed):
        failed = []   # a gate red only on a cancelled half: a cancel, as the one web job was before the split
    elif run.get('conclusion') == 'failure' and not failed:
        # The failed job is not in the check-run listing (one page of 100): never read that as a cancel (review).
        return 'leave', 'it failed, but no failed job of it is in the check-run listing'
    if failed:
        if outside is None:
            return 'leave', 'one of its jobs failed: a verdict, not a cancel'
        is_outside, seen = outside(failed)
        where = '; '.join(f'"{name}" in "{step}"' for name, step in seen) or 'no failed step could be read'
        if not is_outside:
            return 'leave', f'a job failed in the PR\'s own code or a step not known to be setup ({where}): a verdict'
    blocked = []
    for name in sorted({c['name'] for c in mine}):
        newest = max((c for c in rows if c.get('name') == name), key=lambda c: int(c.get('id') or 0))
        if run_of(newest) == run_id and (newest.get('conclusion') in ('cancelled', *FAILED) or abandoned(newest)):
            blocked.append(name)
    if not blocked:
        return 'leave', 'a newer run of each of its required checks is on the head'
    on = f'"{", ".join(blocked)}" on #{armed[0]["number"]}\'s head'
    if not failed:
        return 'rerun', f'its cancelled run is the newest {on}'
    if not waited:
        return 'wait', f'every failed job failed outside the PR ({where}); it is the newest {on}'
    return 'rerun', f'every failed job failed outside the PR ({where}), and after the wait it is still the newest {on}'


def main(argv=None, github=None, out=sys.stdout) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split('\n\n')[0])
    parser.add_argument('--repo', required=True)
    parser.add_argument('--run-id', required=True, type=int)
    parser.add_argument('--waited', action='store_true',
                        help='the retry delay has already passed (scripts/ci_harness.py runs the second read this way)')
    args = parser.parse_args(argv)
    github = github or GitHub(args.repo)

    def read():
        run = github.get(f'actions/runs/{args.run_id}')
        pulls = [github.get(f'pulls/{p["number"]}') for p in run.get('pull_requests') or []]
        checks = github.get(f'commits/{run["head_sha"]}/check-runs?filter=all&per_page=100').get('check_runs', [])
        statuses = github.get(f'commits/{run["head_sha"]}/statuses?per_page=100')
        return run, pulls, checks, statuses if isinstance(statuses, list) else []

    def unplaced_answer(run, pulls, checks):
        ours = [c for c in checks if run_of(c) == int(run['id'])]
        unplaced = no_runner.never_started(
            ours, lambda i: github.get(f'check-runs/{i}/annotations?per_page=100'))
        return unplaced_rerun(run, pulls, checks, unplaced)

    def outside(failed):
        return dequeued.failed_outside_pr(github, failed)

    def cancel_only(failed):
        return dequeued.only_cancelled_gates(github, failed)

    try:
        run, pulls, checks, statuses = read()
        answer = unplaced_answer(run, pulls, checks)
        polls = 0
        if answer and answer[0] == 'runner':
            while merge_queue_busy(github):   # only this while waiting: the token's hourly budget is shared
                if polls == RUNNER_POLLS:
                    answer = 'leave', f'{answer[1]}, and the merge queue stayed busy; left for a person'
                    break
                print(f'run {args.run_id}: {answer[1]}; the merge queue is busy, looking again in '
                      f'{RUNNER_POLL_MINUTES} minutes', file=out, flush=True)
                github.wait(RUNNER_POLL_MINUTES)
                polls += 1
            if polls and answer[0] == 'runner':   # the head may have moved while it waited
                run, pulls, checks, statuses = read()
                answer = unplaced_answer(run, pulls, checks)
        if answer:
            action, why = answer
            if action == 'runner':
                github.rerun(args.run_id, failed_only=True)
            print(f'run {args.run_id} ({run.get("name")}): {"re-run" if action == "runner" else "left alone"}: {why}',
                  file=out)
            return 0
        action, why = decide(run, pulls, checks, outside=outside, waited=args.waited, statuses=statuses,
                              cancel_only=cancel_only)
        if action == 'wait':
            print(f'run {args.run_id} ({run.get("name")}): waiting {RETRY_DELAY_MINUTES} minutes: {why}', file=out,
                  flush=True)
            github.wait(RETRY_DELAY_MINUTES)
            run, pulls, checks, statuses = read()
            action, why = decide(run, pulls, checks, outside=outside, waited=True, statuses=statuses,
                                  cancel_only=cancel_only)
        if action == 'rerun':
            github.rerun(args.run_id)
        print(f'run {args.run_id} ({run.get("name")}): {"re-run" if action == "rerun" else "left alone"}: {why}',
              file=out)
    except (subprocess.SubprocessError, OSError, ValueError, KeyError, dequeued.ReadFailed) as error:
        # A failed read or re-run is only logged: the merge-stall watch still sees a stuck PR.
        print(f'::warning::run {args.run_id}: could not finish ({error!r})', file=out)
    return 0


if __name__ == '__main__':
    sys.exit(main())
