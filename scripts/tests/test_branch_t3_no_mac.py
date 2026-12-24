"""#6612: branch-t3 says when GitHub gave the test job no Mac, and tries the request once more.

The job shapes are copied from run 50329979263 (2026-12-18), whose test job carries the annotation "The job was not
acquired by Runner of type hosted even after multiple attempts".
"""
from __future__ import annotations

import json
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import branch_t3 as B  # noqa: E402
import main_t3 as T  # noqa: E402

ROOT = Path(__file__).resolve().parents[2]
RUN_ID = '50329979263'

NO_MAC_TEST_JOB = {'id': 155254799169, 'name': 'branch-t3: app tests on the branch', 'status': 'completed',
                   'conclusion': 'cancelled', 'runner_id': 0, 'runner_name': '', 'labels': ['xcode-27'], 'steps': []}
REPORT_JOB = {'id': 155343247154, 'name': 'report: comment the result', 'status': 'in_progress', 'conclusion': None,
              'runner_id': 1000089281, 'runner_name': 'GitHub Actions 1000089281', 'steps': [{'name': 'Comment'}]}
CRASHED_TEST_JOB = {**NO_MAC_TEST_JOB, 'conclusion': 'failure', 'runner_id': 1000012345,
                    'runner_name': 'GitHub Actions 1000012345', 'steps': [{'name': 'Set up job'}, {'name': 'Run'}]}


class TestJobGotNoMacTests(unittest.TestCase):
    def test_a_job_github_never_gave_a_runner_is_no_mac(self):
        self.assertTrue(B.test_job_got_no_mac([NO_MAC_TEST_JOB, REPORT_JOB]))
        self.assertTrue(B.test_job_got_no_mac([{**NO_MAC_TEST_JOB, 'conclusion': 'failure', 'runner_id': None,
                                                'runner_name': None}]))

    def test_a_job_that_started_and_died_is_not(self):
        self.assertFalse(B.test_job_got_no_mac([CRASHED_TEST_JOB, REPORT_JOB]))
        self.assertFalse(B.test_job_got_no_mac([{**NO_MAC_TEST_JOB, 'steps': [{'name': 'Set up job'}]}]))
        self.assertFalse(B.test_job_got_no_mac([{**NO_MAC_TEST_JOB, 'runner_name': 'GitHub Actions 1'}]))

    def test_no_test_job_or_one_still_running_is_not(self):
        self.assertFalse(B.test_job_got_no_mac([REPORT_JOB]))
        self.assertFalse(B.test_job_got_no_mac([]))
        self.assertFalse(B.test_job_got_no_mac([{**NO_MAC_TEST_JOB, 'status': 'queued'}]))

    def test_the_name_matches_the_workflow_job(self):
        import yaml
        jobs = yaml.safe_load((ROOT / '.github/workflows/branch-t3.yml').read_text())['jobs']
        self.assertEqual(jobs['test']['name'], B.TEST_JOB_NAME)


class ReportTests(unittest.TestCase):
    """command_report end to end, with `gh` replaced by a recorder and a real empty result file (the test job left
    none, as the workflow writes it)."""

    def report(self, jobs, *, retry_of='', result_text='', dispatch_fails=False, jobs_fail=False, branch='ws/1-x'):
        calls = []

        def gh(*args, stdin=None):
            calls.append((args, stdin))
            path = next((a for a in args if a.startswith('repos/')), '')
            if path.endswith('/jobs?filter=latest&per_page=100'):
                if jobs_fail:
                    raise RuntimeError('gh api repos: HTTP 403')
                return json.dumps({'jobs': jobs})
            if path.endswith('/dispatches') and dispatch_fails:
                raise RuntimeError('gh api -X POST: HTTP 403 Resource not accessible by integration')
            return '{}'

        with tempfile.TemporaryDirectory() as tmp:
            result = Path(tmp) / 'branch-t3-result.json'
            result.write_text(result_text)
            argv = ['report', '--result', str(result), '--run-url', f'https://example.test/runs/{RUN_ID}',
                    '--pr', '6612', '--run-id', RUN_ID, '--ref', 'main', '--branch', branch,
                    '--tests', 'LibraryTests PlayerTests/testOne', '--retry-of', retry_of]
            with mock.patch.object(T, 'gh', side_effect=gh), \
                    mock.patch.dict(os.environ, {'GH_REPO': 'o/r', 'GITHUB_STEP_SUMMARY': os.devnull}), \
                    mock.patch('sys.stdout'):
                self.assertEqual(B.main(argv), 0)
        comments = [json.loads(stdin)['body'] for _, stdin in calls if stdin]
        dispatches = [args for args, _ in calls if any(a.endswith('/dispatches') for a in args)]
        order = ['comment' if stdin else 'dispatch' if any(a.endswith('/dispatches') for a in args) else 'read'
                 for args, stdin in calls]
        return comments, dispatches, order

    def test_no_mac_says_so_and_dispatches_the_same_request_once_after_the_comment(self):
        comments, dispatches, order = self.report([NO_MAC_TEST_JOB, REPORT_JOB])
        self.assertEqual(len(comments), 1)
        self.assertIn('GitHub gave the job no Mac', comments[0])
        self.assertIn('Tried once more', comments[0])
        # the header names the tests asked for, and no empty commit (the test job never ran)
        self.assertIn('**branch-t3 did not finish (a runner fault, nothing proven)**: `LibraryTests`, '
                      '`PlayerTests/testOne`.', comments[0])
        self.assertNotIn('stopped early', comments[0])
        self.assertEqual(order, ['read', 'comment', 'dispatch'])
        args = dispatches[0]
        self.assertIn('repos/o/r/actions/workflows/branch-t3.yml/dispatches', args)
        for field in ('ref=main', 'inputs[branch]=ws/1-x', 'inputs[tests]=LibraryTests PlayerTests/testOne',
                      'inputs[pr]=6612', f'inputs[retry_of]={RUN_ID}'):
            self.assertIn(field, args)

    def test_a_retry_that_gets_no_mac_again_is_not_tried_a_second_time(self):
        comments, dispatches, _ = self.report([NO_MAC_TEST_JOB, REPORT_JOB], retry_of='50000000001')
        self.assertEqual(dispatches, [])
        self.assertIn('GitHub gave the job no Mac', comments[0])
        self.assertIn('already the one retry (of run 50000000001)', comments[0])

    def test_any_retry_of_value_counts_as_a_retry_and_only_digits_are_shown(self):
        comments, dispatches, _ = self.report([NO_MAC_TEST_JOB], retry_of='`<b>x</b>`')
        self.assertEqual(dispatches, [])
        self.assertIn('of an earlier run', comments[0])
        self.assertNotIn('<b>', comments[0])

    def test_a_job_that_had_a_mac_and_stopped_keeps_the_old_words_and_is_not_retried(self):
        comments, dispatches, _ = self.report([CRASHED_TEST_JOB, REPORT_JOB])
        self.assertEqual(dispatches, [])
        self.assertIn('stopped early', comments[0])
        self.assertNotIn('no Mac', comments[0])

    def test_unreadable_jobs_keep_the_old_words(self):
        comments, dispatches, _ = self.report([NO_MAC_TEST_JOB], jobs_fail=True)
        self.assertEqual(dispatches, [])
        self.assertIn('stopped early', comments[0])

    def test_a_real_result_is_reported_without_reading_the_jobs(self):
        result = json.dumps({'state': 'failure', 'sha': 'c' * 40, 'description': '1 failed',
                             'results': {'passed': 3, 'failed': [['A/testB', ['boom']]]}})
        comments, dispatches, order = self.report([NO_MAC_TEST_JOB], result_text=result)
        self.assertEqual((dispatches, order), ([], ['comment']))
        self.assertIn('FAILED', comments[0])

    def test_a_failed_dispatch_is_said_in_a_second_comment(self):
        comments, dispatches, order = self.report([NO_MAC_TEST_JOB], dispatch_fails=True)
        self.assertEqual(order, ['read', 'comment', 'dispatch', 'comment'])
        self.assertIn('Could not try it again', comments[1])
        self.assertIn('Resource not accessible', comments[1])

    def test_a_branch_name_is_shown_without_markup(self):
        comments, dispatches, _ = self.report([NO_MAC_TEST_JOB], branch='ws/1-`x`<y>')
        self.assertIn('for `ws/1-xy`', comments[0])
        comments, _, _ = self.report([NO_MAC_TEST_JOB], branch='@someone/x')
        self.assertIn('for `someone/x`', comments[0])
        self.assertIn('inputs[branch]=ws/1-`x`<y>', dispatches[0])  # the request itself is passed on unchanged


class WorkflowTests(unittest.TestCase):
    def load(self):
        import yaml
        return yaml.safe_load((ROOT / '.github/workflows/branch-t3.yml').read_text())

    def test_retry_of_is_an_optional_input(self):
        data = self.load()
        inputs = data.get('on', data.get(True))['workflow_dispatch']['inputs']
        self.assertFalse(inputs['retry_of']['required'])
        self.assertEqual(inputs['retry_of']['default'], '')

    def test_the_report_step_hands_the_request_to_main_s_script_through_the_environment(self):
        step = next(s for s in self.load()['jobs']['report']['steps'] if s.get('name') == 'Comment')
        self.assertEqual(step['env']['BRANCH'], '${{ inputs.branch }}')
        self.assertEqual(step['env']['TESTS'], '${{ inputs.tests }}')
        self.assertEqual(step['env']['RETRY_OF'], '${{ inputs.retry_of }}')
        for flag in ('--run-id "$GITHUB_RUN_ID"', '--branch="$BRANCH"', '--tests="$TESTS"', '--retry-of="$RETRY_OF"'):
            self.assertIn(flag, step['run'])
        self.assertNotIn('${{', step['run'])

    def test_a_request_that_starts_with_a_dash_still_reaches_the_script(self):
        # `--branch "$BRANCH"` with BRANCH=-x makes argparse stop with "expected one argument" and post nothing
        with mock.patch.object(B, 'command_report', side_effect=lambda a: (a.branch, a.tests, a.retry_of)) as report:
            B.main(['report', '--result', 'x', '--run-url', 'u', '--branch=-x', '--tests=-y', '--retry-of=-z'])
        self.assertEqual(report.call_args.args[0].branch, '-x')
        self.assertEqual(report.call_args.args[0].tests, '-y')
        self.assertEqual(report.call_args.args[0].retry_of, '-z')


if __name__ == '__main__':
    unittest.main()
