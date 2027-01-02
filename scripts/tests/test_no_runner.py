"""A job GitHub never gave a hosted runner has no result; a job that ran and failed is a failure (#6822)."""
from __future__ import annotations

import contextlib
import io
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import no_runner  # noqa: E402
import owner_tap_alert as alert  # noqa: E402
import rerun_cancelled_check as rc  # noqa: E402
import sm_status  # noqa: E402
from required_checks import REQUIRED_CHECKS  # noqa: E402

# Read from GitHub on 2026-12-22: check run 157657779584 (#6676 `compat`), and 158106050565 (#6817's web gate).
LOST = [{'annotation_level': 'failure',
         'message': 'The job was not acquired by Runner of type hosted even after multiple attempts'}]
RED = [{'annotation_level': 'failure', 'message': 'Process completed with exit code 1.'}]
CANCELLED = [{'annotation_level': 'failure', 'message': 'The operation was canceled.'}]
GATE = 'hosted web: build and Playwright'
HALF = 'hosted web: Playwright 1 of 2'


def check(cid, name, conclusion, run=7):
    return {'id': cid, 'name': name, 'status': 'completed', 'conclusion': conclusion,
            'details_url': f'https://github.com/o/r/actions/runs/{run}/job/{cid}'}


def read(table):
    return lambda cid: table[cid]


class DidAMacCome(unittest.TestCase):
    """`--run --job`, which hosted-portable.yml asks before a merge group asks for a Mac again (#7074)."""

    JOB = 'hosted Mac: merge group (app build, then guards)'

    def ask(self, job=None, notes=LOST, error=None):
        jobs = [{'id': 1, 'name': 'hosted fast: portable', 'conclusion': 'success', 'runner_name': 'x'}]
        if job is not None:
            jobs.append({'id': 2, 'name': self.JOB, 'conclusion': 'cancelled', 'runner_name': '', **job})

        def answer(path):
            if error:
                raise error
            return notes if path.startswith('check-runs/2/') else {'jobs': jobs}
        out = io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(no_runner.main(['--run', '9', '--job', self.JOB], read=answer, sleep=lambda _: None), 0)
        return out.getvalue()

    def test_only_a_job_no_runner_took_is_asked_for_again(self):
        self.assertEqual(self.ask({}), 'again=true\n')
        for name, args in {'hit its time limit on a Mac': dict(job={'runner_name': 'GitHub Actions 7'}, notes=CANCELLED),
                           'cancelled before a Mac came': dict(job={}, notes=CANCELLED),
                           'no annotation': dict(job={}, notes=[]), 'failed': dict(job={'conclusion': 'failure'}, notes=RED),
                           'no such job': dict(), 'unreadable': dict(job={}, error=OSError('HTTP 500'))}.items():
            with self.subTest(name):
                self.assertEqual(self.ask(**args), 'again=false\n')

    def test_a_merge_groups_two_mac_checks_are_gates_only_when_asked_as_a_group(self):
        checks = [check(1, self.JOB, 'cancelled'), check(2, 'hosted fast: Mac rest', 'failure')]
        table = read({1: LOST, 2: RED})
        self.assertEqual(no_runner.never_started(checks, table, no_runner.GROUP_GATES), {1, 2})
        self.assertEqual(no_runner.never_started(checks, table), {1})


class NeverStarted(unittest.TestCase):
    def state(self, checks, table):
        return alert.checks_state(checks, [], no_runner.never_started(checks, read(table)))

    def test_a_job_with_no_runner_is_waiting_not_failed(self):
        checks = [check(1, 'hosted fast: portable', 'success'), check(2, 'compat', 'cancelled')]
        self.assertEqual(self.state(checks, {2: LOST}), ('waiting', ['compat']))

    def test_a_job_that_ran_and_failed_or_was_cancelled_still_fails(self):
        for conclusion, notes in (('failure', RED), ('cancelled', CANCELLED), ('cancelled', []),
                                  ('cancelled', LOST + RED), ('timed_out', LOST)):
            with self.subTest(conclusion=conclusion, notes=notes):
                self.assertEqual(self.state([check(2, 'compat', conclusion)], {2: notes}), ('failed', ['compat']))

    def test_unreadable_annotations_read_as_a_failure(self):
        def broken(cid):
            raise OSError('HTTP 500')
        self.assertEqual(no_runner.never_started([check(2, 'compat', 'cancelled')], broken), set())

    def test_the_web_gate_follows_its_halves(self):
        checks = [check(1, HALF, 'cancelled'), check(2, HALF.replace('1 of', '2 of'), 'success'),
                  check(3, GATE, 'failure')]
        self.assertEqual(self.state(checks, {1: LOST}), ('waiting', [HALF, GATE]))
        checks[1] = check(2, 'hosted web: Playwright 2 of 2', 'failure')
        self.assertEqual(self.state(checks, {1: LOST, 2: RED})[0], 'failed')
        self.assertEqual(self.state([check(3, GATE, 'failure')], {}), ('failed', [GATE]))
        other_run = [check(1, HALF, 'cancelled', run=8), check(3, GATE, 'failure')]
        self.assertEqual(self.state(other_run, {1: LOST}), ('failed', [GATE]))

    def test_two_attempts_gates_do_not_hide_each_other(self):
        """rerun-cancelled reads every attempt's check runs, all under one run id."""
        checks = [check(1, HALF, 'cancelled'), check(3, GATE, 'failure'),
                  check(4, HALF, 'cancelled'), check(6, GATE, 'failure')]
        self.assertEqual(no_runner.never_started(checks, read({1: LOST, 3: RED, 4: LOST, 6: RED})), {1, 3, 4, 6})

    def test_another_red_or_running_check_outranks_waiting(self):
        running = {'id': 4, 'name': 't1', 'status': 'in_progress', 'conclusion': None}
        self.assertEqual(self.state([check(2, 'compat', 'cancelled'), running], {2: LOST}), ('pending', ['t1']))
        self.assertEqual(self.state([check(2, 'compat', 'cancelled'), check(5, 't2', 'failure')], {2: LOST, 5: RED}),
                         ('failed', ['t2']))

    def test_a_gate_that_got_no_runner_itself(self):
        self.assertEqual(self.state([check(3, GATE, 'cancelled')], {3: LOST}), ('waiting', [GATE]))

    def test_the_audit_reads_past_only_what_github_still_requires(self):
        """`compat` is outside the ruleset: a clean audit would let a packet change merge with it never run."""
        self.assertTrue(no_runner.merge_still_waits([HALF, GATE, 'hosted fast: Mac rest'], REQUIRED_CHECKS))
        self.assertFalse(no_runner.merge_still_waits([GATE, 'compat'], REQUIRED_CHECKS))

    def test_status_says_waiting_not_failing(self):
        checks = [check(1, HALF, 'cancelled'), check(3, GATE, 'failure')]
        summary = sm_status.check_summary(checks, no_runner.never_started(checks, read({1: LOST})))
        self.assertEqual((summary['failing'], summary['waiting']), ([], [HALF, GATE]))


class GitHub:
    """The run of #6731's shape: one half with no runner under a red gate, on an unarmed PR."""

    def __init__(self, attempt=1, half=LOST, busy_reads=0, dead=False, refs=None):
        self.attempt, self.half, self.busy_reads = attempt, half, busy_reads
        self.dead, self.refs = dead, [{'object': {'sha': 'live'}}] if refs is None else refs
        self.reruns, self.waits = [], 0

    def get(self, path):
        if path == 'actions/runs/7':
            return {'id': 7, 'name': 'hosted-web', 'event': 'pull_request', 'conclusion': 'failure', 'head_sha': 'h',
                    'run_attempt': self.attempt, 'pull_requests': [{'number': 9}]}
        if path == 'pulls/9':
            return {'number': 9, 'state': 'open', 'draft': False, 'head': {'sha': 'h'}, 'labels': []}
        if path.startswith('commits/h/check-runs'):
            return {'check_runs': [check(1, HALF, 'cancelled'), check(3, GATE, 'failure')]}
        if path.startswith('commits/h/statuses'):
            return []
        if path.startswith('check-runs/1/annotations'):
            return self.half
        if path.startswith('actions/runs?event=merge_group&status=in_progress'):
            busy = self.waits < self.busy_reads
            run = {'path': '.github/workflows/hosted-portable.yml', 'head_sha': 'live'}
            return {'workflow_runs': [run] if busy else []}
        if path.startswith('actions/runs?event=merge_group&status=queued'):
            # A destroyed group's run that GitHub still lists as queued (#7179).
            run = {'path': '.github/workflows/hosted-web.yml', 'head_sha': 'gone', 'created_at': '2026-12-07T19:13:10Z'}
            return {'workflow_runs': [run] if self.dead else []}
        if path == 'git/matching-refs/heads/gh-readonly-queue/main':
            return self.refs
        raise AssertionError(path)

    def rerun(self, run_id, failed_only=False):
        self.reruns.append((run_id, failed_only))

    def wait(self, minutes):
        self.waits += 1


class Rerun(unittest.TestCase):
    def run_it(self, github):
        rc.main(['--repo', 'o/r', '--run-id', '7'], github=github, out=io.StringIO())
        return github.reruns

    def test_the_failed_jobs_are_asked_for_again_once_the_queue_is_quiet(self):
        github = GitHub(busy_reads=2)
        self.assertEqual(self.run_it(github), [(7, True)])
        self.assertEqual(github.waits, 2)

    def test_it_never_loops(self):
        self.assertEqual(self.run_it(GitHub(attempt=2)), [(7, True)])
        self.assertEqual(self.run_it(GitHub(attempt=rc.RUNNER_ATTEMPTS)), [])

    def test_a_queue_that_stays_busy_gets_no_extra_mac_job(self):
        github = GitHub(busy_reads=10 ** 6)
        self.assertEqual(self.run_it(github), [])
        self.assertEqual(github.waits, rc.RUNNER_POLLS)

    def test_a_dead_run_of_a_destroyed_group_is_not_a_busy_queue(self):
        github = GitHub(dead=True)
        self.assertEqual(self.run_it(github), [(7, True)])
        self.assertEqual(github.waits, 0)
        # The live group beside it still holds the retry back.
        github = GitHub(dead=True, busy_reads=2)
        self.assertEqual(self.run_it(github), [(7, True)])
        self.assertEqual(github.waits, 2)

    def test_queue_branches_that_cannot_be_read_say_busy(self):
        self.assertEqual(self.run_it(GitHub(dead=True, refs={'message': 'no'})), [])

    def test_a_real_cancel_keeps_the_old_rules(self):
        self.assertEqual(self.run_it(GitHub(half=CANCELLED)), [])   # unarmed: nothing is re-run


if __name__ == '__main__':
    unittest.main()
