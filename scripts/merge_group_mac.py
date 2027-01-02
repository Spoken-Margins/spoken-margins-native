#!/usr/bin/env python3
"""Read one part of the merge group's one Mac job for the required check that names it (#6486).

In a merge group, hosted-portable.yml's `mac-group` job is the only job on a hosted Mac: it builds the app
(`build-for-testing`, the part `hosted app: build (no tests)` reports) and then runs `--plan mac-build` (the
shipped-build guards, the part `hosted fast: Mac rest` reports), each only when `scope` says it is needed. The two
required check names stay jobs of their own, so the ruleset is unchanged: in a merge group each is a Linux job that
needs `mac-group` and runs this script on the step outcome `mac-group` hands it. Its one step,
`Read the merge-group Mac job`, is a gate for merge_queue_dequeued.py (GATE_STEPS): a red there is judged by the Mac
job's own failed step, and a red only because the Mac job was cancelled (no Mac came, a time limit) counts as a cancel.

A required check's job runs only when its part is in scope (its `if:` is the one it had before #6486), so this is
asked only about a part that should have run. It passes only when that part's step ended `success`. Anything else,
including a step that never ran, is red, with one line that says why: a part that did not run is not a pass.

    PART=app|guards MAC_JOB=<needs.mac-group.result> OUTCOME=<that part's step outcome> \
        APP_OUTCOME=<the app build's step outcome> python3 scripts/merge_group_mac.py
"""
from __future__ import annotations

import os
import sys

MAC_JOB_NAME = 'hosted Mac: merge group (app build, then guards)'
PARTS = {
    'app': 'The app build (build-for-testing, no tests)',
    'guards': "The Mac guard steps (--plan mac-build: SessionKit's Mac build and the shipped-build guards)",
}


def verdict(part: str, mac_job: str, outcome: str, app_outcome: str = '') -> tuple[bool, str]:
    """(passed, one line) for <part> of the merge-group Mac job.

    mac_job: the job's result as `needs.mac-group.result` gives it (success, failure, cancelled, skipped,
    abandoned when GitHub gave it no Mac, #7074, or empty).
    outcome: that part's step outcome from the job's outputs (success, failure, cancelled, skipped, or empty when the
    job never reached it). app_outcome: the app build's outcome, read only to say why the guards did not run."""
    if part not in PARTS:
        return False, f'Unknown part {part!r}: expected one of {", ".join(sorted(PARTS))}.'
    what = PARTS[part]
    mac_job = (mac_job or '').strip()
    outcome = (outcome or '').strip()
    app_outcome = (app_outcome or '').strip()
    where = f'See the job "{MAC_JOB_NAME}" in this run.'
    if outcome == 'success':
        return True, f'{what} passed on the merge group\'s Mac.'
    if outcome == 'failure':
        return False, f'{what} failed on the merge group\'s Mac. {where}'
    if mac_job in ('cancelled', 'abandoned') or outcome == 'cancelled':
        return False, (f'{what} did not finish: the merge group\'s Mac job was cancelled (no Mac came, it hit its '
                       f'time limit, or the run was cancelled). {where}')
    if mac_job in ('skipped', ''):
        return False, (f'{what} did not run: the merge group\'s Mac job never started (the run was cancelled or a job '
                       'it waits for did not finish), so this check cannot pass.')
    if mac_job == 'success':
        return False, (f'{what} did not run, though this check runs only when scope says it is needed: the Mac job\'s '
                       f'reading of scope and this check\'s disagree (hosted-portable.yml). {where}')
    if part == 'guards' and app_outcome == 'failure':
        # The guard steps run after a failed app build (their `if:` is `!cancelled()`), so this is not expected.
        return False, (f'{what} did not run because the app build failed first; the group fails on the app build '
                       f'either way. {where}')
    return False, (f'{what} did not run: an earlier step of the merge group\'s Mac job failed (checkout, Git LFS or '
                   f'tool setup). {where}')


def main(environ=None, out=sys.stdout) -> int:
    env = os.environ if environ is None else environ
    passed, line = verdict(env.get('PART', ''), env.get('MAC_JOB', ''), env.get('OUTCOME', ''),
                           env.get('APP_OUTCOME', ''))
    print(line if passed else f'::error::{line}', file=out)
    summary = env.get('GITHUB_STEP_SUMMARY')
    if summary:
        with open(summary, 'a', encoding='utf-8') as handle:
            handle.write(line + '\n')
    return 0 if passed else 1


if __name__ == '__main__':
    sys.exit(main())
