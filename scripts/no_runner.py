"""Tell a job GitHub never gave a hosted runner from one that ran and failed (#6822).

When the hosted Macs are all busy, GitHub drops a job it could not place: the check run ends `cancelled`, having run
nothing, with one failure annotation that says it was "not acquired". A gate job that then fails only because that job
has no result (`hosted web: build and Playwright` over its two halves) has no verdict either. Read as a failure, this
kept the audit off #6676, #6778, #6785 and #6731 on 2026-12-22.

No result is not a pass: nothing here changes what a merge needs. The audit may read such a head when the checks
with no result are ones GitHub requires before a merge anyway (ops/codex/sm_codex_audit.py), a session sees "waiting for a runner" (sm_status.py), and rerun-cancelled.yml asks for
the job again (rerun_cancelled_check.py). Any doubt (another failure annotation, an unreadable one) is a real failure.

In a merge group, hosted-portable.yml asks this file (`--run ID --job NAME`) whether its Mac job was dropped, and then
asks for a Mac once more (#7074); merge_queue_dequeued.py asks whether a group failed for want of a Mac alone.

Stdlib only: workflows copy this file out on its own.
"""
from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys
import time

# The start of GitHub's annotation, as read on #6676's `compat` (check run 157657779584).
NOT_ACQUIRED = 'The job was not acquired by Runner of type hosted'
# Required checks that only report on other jobs of their own run.
GATES = frozenset({'hosted web: build and Playwright'})
# In a merge group these two only read its one Mac job (#6486). On a dispatch each is a Mac job of its own, so they are
# gates only when the caller knows it is reading a merge group.
GROUP_GATES = GATES | {'hosted app: build (no tests)', 'hosted fast: Mac rest'}
ENDED_BADLY = frozenset({'failure', 'timed_out', 'cancelled', 'startup_failure', 'action_required', 'stale'})
# The hosted web suite's halves: not required themselves, but the required gate above passes only when both do.
GATED_PREFIX = 'hosted web: Playwright '
RUN_IN_URL = re.compile(r'/actions/runs/(\d+)(?:/|$)')


def not_acquired(annotations: list[dict]) -> bool:
    """Whether a check run's annotations say it never got a runner, and say no other thing went wrong."""
    failures = [str(a.get('message') or '') for a in annotations if a.get('annotation_level') == 'failure']
    return bool(failures) and all(message.startswith(NOT_ACQUIRED) for message in failures)


def run_of(check: dict) -> str | None:
    match = RUN_IN_URL.search(str(check.get('details_url') or check.get('html_url') or ''))
    return match.group(1) if match else None


def merge_still_waits(names: list[str], required) -> bool:
    """Whether GitHub itself holds the merge until each of these checks with no result has one. Only then may the audit
    read the head: a check outside the ruleset (`compat`, the packet and database check) holds a merge only by keeping
    the audit off, so it still does until it gets a runner."""
    return all(name in required or name.startswith(GATED_PREFIX) for name in names)


def never_started(check_runs: list[dict], annotations, gate_names=GATES) -> set[int]:
    """The ids of the check runs with no result for want of a runner. `annotations(check_run_id)` reads one check run's
    annotations; it is asked only about a job that ended badly. A read that fails leaves that job a failure."""
    found, gates = set(), []
    for check in check_runs:
        if check.get('status') != 'completed' or check.get('conclusion') not in ENDED_BADLY:
            continue
        if check.get('conclusion') in ('cancelled', 'failure') and (check.get('output') or {}).get(
                'annotations_count') != 0:
            try:
                if not_acquired(annotations(check['id'])):
                    found.add(check['id'])
                    continue
            except Exception:  # noqa: BLE001 - unreadable is never "no result"
                pass
        if check.get('name') in gate_names:
            gates.append(check)
    for gate in gates:
        run = run_of(gate)
        behind = [c for c in check_runs  # not another gate: an earlier attempt's would hide this one's halves
                  if run and run_of(c) == run and c.get('name') not in gate_names and c.get('conclusion') in ENDED_BADLY]
        if behind and all(c.get('id') in found for c in behind):
            found.add(gate['id'])
    return found


def job_dropped(read, run: str, job_name: str) -> bool:
    """Whether the newest job named `job_name` in the run ended because no hosted runner ever took it. `read(path)`
    is a GitHub REST read under the repository."""
    jobs = [job for job in read(f'actions/runs/{run}/jobs?per_page=100').get('jobs') or []
            if job.get('name') == job_name]
    if not jobs:
        return False
    job = max(jobs, key=lambda one: one.get('id') or 0)
    return job.get('conclusion') == 'cancelled' and not job.get('runner_name') \
        and not_acquired(read(f'check-runs/{job["id"]}/annotations?per_page=100'))


def main(argv=None, read=None, sleep=time.sleep) -> int:
    """Print `again=true` when the job was dropped, else `again=false`. Never fails: a read that keeps failing is
    `false`, the outcome there was before anyone asked."""
    parser = argparse.ArgumentParser(description='Did GitHub drop this job without giving it a hosted runner?')
    parser.add_argument('--run', required=True)
    parser.add_argument('--job', required=True)
    args = parser.parse_args(argv)

    def gh(path):
        done = subprocess.run(['gh', 'api', f'repos/{os.environ["GH_REPO"]}/{path}'], text=True, timeout=60,
                              capture_output=True, check=True)
        return json.loads(done.stdout)

    dropped = False
    for attempt in range(3):  # the annotation can land a moment after the job ends
        try:
            dropped = job_dropped(read or gh, args.run, args.job)
        except Exception as error:  # noqa: BLE001
            print(f'::warning::could not read the job: {error!r}', file=sys.stderr)
        if dropped:
            break
        if attempt < 2:
            sleep(5)
    print(f'again={"true" if dropped else "false"}')
    return 0


if __name__ == '__main__':
    sys.exit(main())
