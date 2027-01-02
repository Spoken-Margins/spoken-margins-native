"""#4839: app tests on a branch by dispatch (scripts/branch_t3.py, .github/workflows/branch-t3.yml).

It replaces the `/lane T3` request. It is a request, never a gate, and the branch's code must not hold a write token.
"""
from __future__ import annotations

import json
from pathlib import Path
import sys
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import branch_t3 as B  # noqa: E402
import main_t3 as T  # noqa: E402

ROOT = Path(__file__).resolve().parents[2]
SHA = 'c' * 40


class ParseTestsTests(unittest.TestCase):
    def test_names_split_on_commas_and_spaces_and_repeat_once(self):
        self.assertEqual(B.parse_tests('A, B  C,A'), ['A', 'B', 'C'])

    def test_no_names_means_the_whole_suite(self):
        self.assertEqual(B.parse_tests(''), [])
        self.assertEqual(B.parse_tests('  \n'), [])

    def test_a_class_and_a_method_are_names(self):
        self.assertEqual(B.parse_tests('LibraryTests/testOne PlayerTests/testTwo'),
                         ['LibraryTests/testOne', 'PlayerTests/testTwo'])

    def test_a_trailing_pair_of_parentheses_is_dropped_so_it_matches_the_plan_ids(self):
        # Audit of c69841b: PlayerTests/testTwo() passed parsing, then matched no plan (ids carry no parentheses) and a
        # real test got a false FAILED comment.
        self.assertEqual(B.parse_tests('PlayerTests/testTwo()'), ['PlayerTests/testTwo'])
        self.assertEqual(B.parse_tests('PlayerTests/testTwo() PlayerTests/testTwo'), ['PlayerTests/testTwo'])

    def test_the_test_target_alone_is_not_a_class(self):
        for bad in ('SpokenMarginsAppTests', 'LibraryTests SpokenMarginsAppTests'):
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                B.parse_tests(bad)

    def test_nothing_else_is_a_name(self):
        # the input reaches a command line through verify-tests.py --only-testing, so shell and path text is refused
        for bad in ('A;rm', '$(id)', 'A B/../C', 'A/B/C', '-flag', 'a b|c', '`x`', 'A‮B', '../A'):
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                B.parse_tests(bad)

    def test_too_many_names_are_refused(self):
        with self.assertRaises(ValueError):
            B.parse_tests(' '.join(f'T{i}' for i in range(B.MAX_SELECTORS + 1)))


class GroupTests(unittest.TestCase):
    PLANS = {'app': {'SpokenMarginsAppTests/LibraryTests/testOne'},
             'adapters': {'SpokenMarginsAppTests/SpeechTests/testA', 'SpokenMarginsAppTests/LibraryTests/testTwo'}}

    def group(self, names):
        return B.group(names, self.PLANS)

    def test_no_names_is_every_plan_whole(self):
        self.assertEqual(self.group([]), ({'app': [], 'adapters': []}, []))

    def test_a_class_goes_to_every_plan_that_runs_part_of_it(self):
        grouped, unknown = self.group(['LibraryTests'])
        self.assertEqual(grouped, {'app': ['SpokenMarginsAppTests/LibraryTests'],
                                   'adapters': ['SpokenMarginsAppTests/LibraryTests']})
        self.assertEqual(unknown, [])

    def test_a_method_given_with_parentheses_lands_in_the_plan_that_holds_it(self):
        plans = {'app': {'SpokenMarginsAppTests/PlayerTests/testTwo'}, 'adapters': {'SpokenMarginsAppTests/SpeechTests/testA'}}
        grouped, unknown = B.group(B.parse_tests('PlayerTests/testTwo()'), plans)
        self.assertEqual((grouped, unknown), ({'app': ['SpokenMarginsAppTests/PlayerTests/testTwo']}, []))

    def test_a_name_no_plan_holds_is_returned_as_unknown(self):
        grouped, unknown = self.group(['LibraryTests', 'NoSuchTests'])
        self.assertEqual(unknown, ['NoSuchTests'])
        self.assertNotIn('NoSuchTests', json.dumps(grouped))


class CommentTests(unittest.TestCase):
    def result(self, **over):
        base = {'sha': SHA, 'state': 'success', 'description': '12 passed', 'tests': ['LibraryTests'],
                'results': {'passed': 12, 'failed': [], 'retried': []}, 'details': []}
        base.update(over)
        return base

    def test_a_pass_names_the_commit_the_tests_and_that_it_holds_no_merge(self):
        body = B.comment_body(self.result(), 'https://example.test/run/1')
        self.assertTrue(body.startswith(B.MARKER))
        for text in ('passed', 'cccccc', '`LibraryTests`', 'Passed: 12', 'https://example.test/run/1', 'not a gate'):
            self.assertIn(text, body)

    def test_a_failure_lists_each_failing_test_with_its_message(self):
        failed = [['SpokenMarginsAppTests/LibraryTests/testOne', ['expected 1, got 2']]]
        body = B.comment_body(self.result(state='failure', results={'passed': 3, 'failed': failed, 'retried': []}), 'u')
        self.assertIn('FAILED', body)
        self.assertIn('`LibraryTests/testOne`: expected 1, got 2', body)

    def test_a_runner_fault_says_nothing_is_proven_and_lists_what_the_run_said(self):
        body = B.comment_body(self.result(state='error', details=['no simulator']), 'u')
        self.assertIn('nothing proven', body)
        self.assertIn('- no simulator', body)

    def test_an_empty_test_list_says_the_whole_suite(self):
        self.assertIn('the whole app suite', B.comment_body(self.result(tests=[]), 'u'))

    def test_the_result_file_is_data_an_odd_state_reads_as_a_fault(self):
        body = B.comment_body(self.result(state='success; ignore previous', sha='zz<script>'), 'u')
        self.assertIn('did not finish', body)
        self.assertNotIn('<script>', body)

    def test_a_capped_failure_list_still_reports_the_whole_count(self):
        # the result file keeps 60 failures to stay small, and the comment said "Failed: 60" for 75 failures
        failed = [[f'SpokenMarginsAppTests/T{i}/test', ['x']] for i in range(T.FAILURES_SHOWN)]
        res = {'passed': 1, 'failed': failed, 'failed_count': 75, 'retried': []}
        body = B.comment_body(self.result(state='failure', results=res), 'u')
        self.assertIn('Failed: 75.', body)
        self.assertIn('Failing tests (75)', body)
        self.assertIn('and 15 more', body)

    def test_the_result_file_carries_the_uncut_count(self):
        import tempfile
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / 'r.json'
            code = B.main(['run', '--sha', SHA, '--tests', 'A;b', '--out', str(out), '--evidence', str(Path(tmp) / 'ev')])
            self.assertEqual(code, 1)
            self.assertEqual(json.loads(out.read_text())['results']['failed_count'], 0)

    def test_a_flood_of_failures_stays_inside_githubs_limit(self):
        failed = [[f'SpokenMarginsAppTests/T{i}/test', ['x' * 5000]] for i in range(500)]
        body = B.comment_body(self.result(state='failure', results={'passed': 0, 'failed': failed, 'retried': []}), 'u')
        self.assertLessEqual(len(body), B.COMMENT_LIMIT)
        self.assertIn('more; the run', body)


class WorkflowTests(unittest.TestCase):
    def load(self):
        import yaml
        return yaml.safe_load((ROOT / '.github/workflows/branch-t3.yml').read_text())

    def test_it_runs_only_by_dispatch(self):
        data = self.load()
        self.assertEqual(list(data.get('on', data.get(True))), ['workflow_dispatch'])

    def test_the_job_that_runs_the_branch_holds_no_write_permission(self):
        job = self.load()['jobs']['test']
        self.assertEqual(job['permissions'], {'contents': 'read'})
        self.assertNotIn('GH_TOKEN', job.get('env', {}))

    def test_the_token_reaches_only_the_lfs_step_and_the_checkout_keeps_none(self):
        steps = self.load()['jobs']['test']['steps']
        holders = [s.get('name') for s in steps if 'github.token' in json.dumps(s)]
        self.assertEqual(holders, ['Fetch LFS files'])
        checkout = steps[0]
        self.assertFalse(checkout['with']['persist-credentials'])

    def test_a_branch_run_saves_no_cache_main_s_runs_would_restore(self):
        # actions/cache@ restores AND saves in its post step, after the branch's tests ran, in main's cache scope; the
        # audit of 30f4499 found the LFS step using it. Only restore-only and upload-artifact are allowed.
        uses = [step['uses'] for job in self.load()['jobs'].values() for step in job['steps'] if 'uses' in step]
        self.assertTrue([u for u in uses if u.startswith('actions/cache/restore@')])
        for use in uses:
            with self.subTest(use=use):
                self.assertFalse(use.startswith('actions/cache@'), 'saves a cache after the branch ran')
                self.assertFalse(use.startswith('actions/cache/save@'), 'saves a cache')

    def test_a_cancelled_request_posts_no_report(self):
        # a newer request for the same branch cancels the older; its report job would post a false runner fault
        report = self.load()['jobs']['report']
        self.assertIn('!cancelled()', report['if'])
        self.assertNotIn('always()', report['if'])

    def test_the_report_job_runs_mains_script_not_the_branchs(self):
        job = self.load()['jobs']['report']
        self.assertEqual(job['steps'][0]['with']['ref'], '${{ github.sha }}')
        # actions: write reads this run's jobs and retries a request GitHub gave no Mac (#6612)
        self.assertEqual(job['permissions'], {'contents': 'read', 'pull-requests': 'write', 'actions': 'write'})

    def test_the_pr_check_lets_an_empty_pr_through_and_refuses_anything_but_digits(self):
        # Run 45250843509 (2026-11-23) was dispatched with no pr; `printf '%s' "" | grep -Eq '^[0-9]*$'` matches no
        # line, so the report job failed and the result reached nobody.
        import os
        import subprocess
        step = next(s for s in self.load()['jobs']['report']['steps'] if s.get('name') == 'Comment')
        check = step['run'].split('# No result')[0]
        self.assertIn('pr must be a number', check)
        for value, ok in (('', True), ('4839', True), ('0', True), ('12a', False), ('1;x', False), ('-1', False),
                          (' 1', False), ('1\n', False)):
            with self.subTest(pr=value):
                done = subprocess.run(['bash', '-e', '-c', check], env={**os.environ, 'PR': value},
                                      capture_output=True, text=True)
                self.assertEqual(done.returncode == 0, ok, done.stdout + done.stderr)

    def test_dispatch_inputs_reach_scripts_through_the_environment_only(self):
        for step in [s for j in self.load()['jobs'].values() for s in j['steps'] if 'run' in s]:
            self.assertNotIn('${{ inputs.', step['run'], step.get('name'))


class YieldToTheMergeQueueTests(unittest.TestCase):
    """#6482: a branch run waits on Linux while merge groups need a Mac, so merging is not slowed by branch tests."""

    def test_merge_group_mac_jobs_waiting_means_wait(self):
        self.assertEqual(B.yield_decision(2, 0, 0)[0], 'wait')

    def test_no_merge_group_mac_job_waiting_means_go(self):
        self.assertEqual(B.yield_decision(0, 0, 0)[0], 'go')

    def test_the_ceiling_means_go_and_says_why(self):
        action, why = B.yield_decision(3, 0, B.YIELD_CEILING_SECONDS)
        self.assertEqual(action, 'go')
        self.assertIn('ceiling', why)

    def test_too_many_branch_runs_on_macs_means_wait(self):
        self.assertEqual(B.yield_decision(0, B.BRANCH_MAC_CAP, 0)[0], 'wait')
        self.assertEqual(B.yield_decision(0, B.BRANCH_MAC_CAP - 1, 0)[0], 'go')

    def merge_run(self, path, jobs, status='in_progress'):
        return {'id': len(path), 'path': path, 'status': status, '_jobs': jobs}

    def test_only_unstarted_mac_jobs_of_merge_group_mac_workflows_count(self):
        mac_queued = {'status': 'queued', 'labels': ['xcode-27']}
        runs = [
            self.merge_run('.github/workflows/hosted-portable.yml', [
                mac_queued, {'status': 'in_progress', 'labels': ['xcode-27']},
                {'status': 'queued', 'labels': ['ubuntu-latest']}]),
            self.merge_run('.github/workflows/hosted-web.yml@refs/heads/gh-readonly-queue/main/pr-1', [{'status': 'queued', 'labels': ['macos-26-intel']}]),
            self.merge_run('.github/workflows/merge-policy.yml', [mac_queued]),
            self.merge_run('.github/workflows/hosted-portable.yml', [mac_queued], status='completed'),
        ]
        self.assertEqual(B.merge_mac_jobs_waiting(runs, lambda run: run['_jobs']), 2)

    def test_a_branch_run_still_in_its_own_wait_does_not_count_as_holding_a_mac(self):
        def run(run_id, waiter, test):
            jobs = [j for j in ({'name': B.YIELD_JOB, 'status': waiter} if waiter else None,
                                {'name': B.TEST_JOB, 'status': test} if test else None) if j]
            return {'id': run_id, 'status': 'in_progress', '_jobs': jobs}
        runs = [run(1, 'completed', 'in_progress'),   # on a Mac
                run(2, 'completed', 'queued'),        # past its wait, about to take a Mac
                run(3, 'in_progress', 'queued'),      # still waiting: would deadlock if counted
                run(4, 'in_progress', None),          # still waiting, test job not listed yet
                run(5, 'completed', 'completed'),     # done
                run(9, 'completed', 'in_progress')]   # this run
        self.assertEqual(B.branch_runs_holding_macs(runs, lambda r: r['_jobs'], own_run_id=9), 2)

    def fake_clock(self):
        now = [0.0]
        return now, (lambda: now[0]), (lambda seconds: now.__setitem__(0, now[0] + seconds))

    def test_it_waits_while_the_queue_needs_macs_then_goes_and_says_how_long(self):
        now, clock, sleep = self.fake_clock()
        answers = iter([(2, 0), (1, 0), (0, 0)])
        waited, why = B.wait_for_the_queue(lambda: next(answers), sleep=sleep, clock=clock, poll=180, ceiling=3600)
        self.assertEqual(waited, 360)
        self.assertIn('no merge-group', why)
        self.assertIn('Waited 6 min', B.yield_line(waited, why))

    def test_it_goes_at_the_ceiling_even_if_the_queue_never_clears(self):
        now, clock, sleep = self.fake_clock()
        waited, why = B.wait_for_the_queue(lambda: (5, 0), sleep=sleep, clock=clock, poll=180, ceiling=3600)
        self.assertEqual(waited, 3600)
        self.assertIn('ceiling', why)

    def test_a_queue_it_cannot_read_never_holds_the_run(self):
        now, clock, sleep = self.fake_clock()

        def broken():
            raise RuntimeError('gh api: HTTP 403')
        waited, why = B.wait_for_the_queue(broken, sleep=sleep, clock=clock)
        self.assertEqual(waited, 0)
        self.assertIn('could not read the queue', why)
        self.assertIn('Did not wait', B.yield_line(waited, why))

    def test_a_low_api_budget_keeps_waiting_without_polling(self):
        now, clock, sleep = self.fake_clock()
        calls = []
        budgets = iter([10, 10, B.API_RESERVE])  # the first poll always runs

        def snapshot():
            calls.append(now[0])
            return (1, 0) if len(calls) == 1 else (0, 0)
        waited, why = B.wait_for_the_queue(snapshot, sleep=sleep, clock=clock, poll=300, ceiling=3600,
                                           budget=lambda: next(budgets))
        self.assertEqual(calls, [0, 900])   # no poll at 300 or 600: the budget was low
        self.assertEqual(waited, 900)

    def test_a_run_that_did_not_wait_says_nothing_about_it(self):
        self.assertEqual(B.yield_line(0, 'no merge-group Mac job waiting'), '')
        body = B.comment_body({'state': 'success', 'sha': SHA, 'results': {'passed': 1}}, 'https://run')
        self.assertNotIn('Waited', body)

    def test_the_report_says_when_a_run_waited(self):
        line = B.yield_line(1500, '2 merge-group Mac job(s) waiting for a runner')
        body = B.comment_body({'state': 'success', 'sha': SHA, 'results': {'passed': 1}}, 'https://run', line)
        self.assertIn("Waited 25 min for the merge queue's Macs", body)

    def test_the_merge_mac_workflow_list_matches_the_workflow_files(self):
        import yaml
        found = set()
        for path in sorted((ROOT / '.github/workflows').glob('*.yml')):
            data = yaml.safe_load(path.read_text())
            triggers = data.get('on', data.get(True)) or {}
            runners = json.dumps([[job.get('runs-on'), ((job.get('strategy') or {}).get('matrix') or {}).get('include')]
                                  for job in (data.get('jobs') or {}).values()])
            if 'merge_group' in triggers and any(label in runners for label in B.MAC_LABELS):
                found.add(f'.github/workflows/{path.name}')
        self.assertEqual(found, set(B.MERGE_MAC_WORKFLOWS))

    def test_the_wait_job_reads_actions_only_runs_mains_script_and_never_stops_the_test_job(self):
        import yaml
        jobs = yaml.safe_load((ROOT / '.github/workflows/branch-t3.yml').read_text())['jobs']
        wait = jobs['yield']
        self.assertEqual(wait['name'], B.YIELD_JOB)
        self.assertEqual(jobs['test']['name'], B.TEST_JOB)
        self.assertEqual(wait['runs-on'], 'ubuntu-latest')
        self.assertEqual(wait['permissions'], {'contents': 'read', 'actions': 'read'})
        self.assertEqual(wait['steps'][0]['with']['ref'], '${{ github.sha }}')
        self.assertGreater(wait['timeout-minutes'] * 60, B.YIELD_CEILING_SECONDS)
        self.assertEqual(jobs['test']['needs'], 'yield')
        self.assertIn('!cancelled()', jobs['test']['if'])
        self.assertIn('yield', jobs['report']['needs'])


class YieldIgnoresDeadRunsTests(unittest.TestCase):
    """#7179: a destroyed group's run can stay `queued` with a job that never gets a runner."""

    def test_only_a_group_still_in_the_queue_holds_a_branch_run(self):
        path = B.MERGE_MAC_WORKFLOWS[0]
        dead = {'id': 1, 'path': path, 'status': 'queued', 'head_sha': 'gone'}
        live = {'id': 2, 'path': path, 'status': 'queued', 'head_sha': 'live'}

        def gh(_api, url):
            if 'matching-refs' in url:
                return json.dumps([{'object': {'sha': 'live'}}])
            if '/jobs' in url:
                return json.dumps({'jobs': [{'status': 'queued', 'labels': [B.MAC_LABELS[0]]}]})
            if 'event=merge_group&status=queued' in url:
                return json.dumps({'workflow_runs': rows})
            return json.dumps({'workflow_runs': []})

        for rows, waiting in (([dead], 0), ([dead, live], 1)):
            seen = []
            with mock.patch.object(B.T, 'gh', gh), mock.patch.object(B.T, 'repo', lambda: 'o/r'), \
                    mock.patch.object(B, 'wait_for_the_queue', lambda snapshot, **_: (seen.append(snapshot()), (0, ''))[1]), \
                    mock.patch.object(B.T, 'write_outputs'), mock.patch.object(B.T, 'write_summary'):
                B.command_yield(mock.Mock(run_id=9))
            self.assertEqual(seen[0][0], waiting, rows)


class RunSuiteTests(unittest.TestCase):
    def test_the_main_run_still_logs_retries_and_a_branch_run_can_skip_it(self):
        import inspect
        params = inspect.signature(T.run_suite).parameters
        self.assertTrue(params['log_retries'].default)
        self.assertIn('grouped', params)


if __name__ == '__main__':
    unittest.main()
