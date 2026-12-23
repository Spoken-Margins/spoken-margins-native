"""Tell a job GitHub never gave a hosted runner from one that ran and failed (#6822).

When the hosted Macs are all busy, GitHub drops a job it could not place: the check run ends `cancelled`, having run
nothing, with one failure annotation that says it was "not acquired". A gate job that then fails only because that job
has no result (`hosted web: build and Playwright` over its two halves) has no verdict either. Read as a failure, this
kept the audit off #6676, #6778, #6785 and #6731 on 2026-12-22.

No result is not a pass: nothing here changes what a merge needs. The audit may read such a head when the checks
with no result are ones GitHub requires before a merge anyway (ops/codex/sm_codex_audit.py), a session sees "waiting for a runner" (sm_status.py), and rerun-cancelled.yml asks for
the job again (rerun_cancelled_check.py). Any doubt (another failure annotation, an unreadable one) is a real failure.

Stdlib only: workflows copy this file out on its own.
"""
from __future__ import annotations

import re

# The start of GitHub's annotation, as read on #6676's `compat` (check run 157657779584).
NOT_ACQUIRED = 'The job was not acquired by Runner of type hosted'
# Required checks that only report on other jobs of their own run.
GATES = frozenset({'hosted web: build and Playwright'})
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


def never_started(check_runs: list[dict], annotations) -> set[int]:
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
        if check.get('name') in GATES:
            gates.append(check)
    for gate in gates:
        run = run_of(gate)
        behind = [c for c in check_runs  # not another gate: an earlier attempt's would hide this one's halves
                  if run and run_of(c) == run and c.get('name') not in GATES and c.get('conclusion') in ENDED_BADLY]
        if behind and all(c.get('id') in found for c in behind):
            found.add(gate['id'])
    return found
