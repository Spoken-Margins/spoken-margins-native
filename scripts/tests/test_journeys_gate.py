"""The upload's journeys gate (#7267): a red gating journey holds an upload, and no result is never a pass."""
import io
import json
from pathlib import Path
import re
import sys
import unittest

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'scripts'))
sys.path.insert(0, str(ROOT / 'ops' / 'testdesk'))
import journeys_gate as gate
import sm_integration_run as integration

SHA = 'a' * 40
J1 = 'SpokenMarginsAppUITests/J1ListenToAnArticleJourneyUITests'
J8 = 'SpokenMarginsAppUITests/J8ProbationJourneyUITests'


def report(verdict, *, gating_failed=(), probation_failed=(), login=gate.REPORTER, sha=SHA):
    """A report comment written by the journeys run's own writer."""
    result = {'verdict': verdict, 'gating_failed': list(gating_failed), 'probation_failed': list(probation_failed),
              'flaky': [], 'journeys': {J1: 'failed' if gating_failed else 'passed'}, 'errors': ['no simulator'],
              'listing': {}, 'minutes': {}}
    body = integration.journeys_report_text(sha, result, started=0, finished=60, previous=None, suspects=[],
                                            evidence='run', why='test', hosted=True)
    return {'body': body, 'html_url': 'https://example.invalid/184#' + verdict, 'login': login}


class GitHub:
    """#184 and the workflow's runs. Each dispatch plays the next outcome: a verdict's comment, or None for a run
    that ends with no report."""

    def __init__(self, comments=(), runs=(), outcomes=()):
        self.comments, self.runs, self.outcomes = list(comments), list(runs), list(outcomes)
        self.dispatched = []

    def __call__(self, *args):
        joined = ' '.join(args)
        if '/dispatches' in joined:
            self.dispatched.append(args)
            outcome = self.outcomes.pop(0)
            if outcome:
                self.comments.append(outcome)
            self.runs.insert(0, run(len(self.runs) + 1))
            return ''
        if '/comments' in joined:
            return '\n'.join(json.dumps(c) for c in self.comments)
        if '/runs' in joined:
            return '\n'.join(json.dumps(r) for r in self.runs)
        raise AssertionError(joined)


def run(number, status='completed', conclusion='success', event='workflow_dispatch', branch='main', sha=SHA):
    return {'id': number, 'status': status, 'conclusion': conclusion, 'event': event, 'head_branch': branch,
            'display_title': f'hosted-journeys {sha}', 'html_url': f'https://example.invalid/run/{number}'}


def check(github, **kwargs):
    said, now = [], [1_800_000_000.0]

    def sleep(seconds):
        now[0] += seconds
        for step in kwargs.get('on_sleep', []):
            step(github)

    code = gate.check(github, 'o/r', SHA, sleep=sleep, clock=lambda: now[0], say=said.append)
    return code, '\n'.join(said)


class Verdicts(unittest.TestCase):
    def test_a_red_gating_journey_refuses_naming_the_script_and_the_report(self):
        github = GitHub([report('FAIL', gating_failed=[J1])])
        code, said = check(github)
        self.assertEqual(code, 1, said)
        self.assertIn('J1ListenToAnArticleJourneyUITests', said)
        self.assertIn('https://example.invalid/184#FAIL', said)
        self.assertEqual(github.dispatched, [])

    def test_a_pass_and_a_probation_only_failure_let_the_upload_go_on(self):
        for comment in (report('PASS'), report('PASS', probation_failed=[J8])):
            github = GitHub([comment])
            self.assertEqual(check(github)[0], 0)
            self.assertEqual(github.dispatched, [])

    def test_the_newest_result_decides_and_an_inconclusive_never_erases_a_fail(self):
        fail, passed, unsure = report('FAIL', gating_failed=[J1]), report('PASS'), report('INCONCLUSIVE')
        self.assertEqual(check(GitHub([fail, passed]))[0], 0)
        self.assertEqual(check(GitHub([passed, fail]))[0], 1)
        self.assertEqual(check(GitHub([fail, unsure]))[0], 1)

    def test_only_the_bots_report_of_this_commit_counts(self):
        for comment in (report('PASS', login='uncomposed'), report('PASS', sha='b' * 40)):
            github = GitHub([comment], outcomes=[report('FAIL', gating_failed=[J1])])
            self.assertEqual(check(github)[0], 1)
            self.assertEqual(len(github.dispatched), 1)


class NoResult(unittest.TestCase):
    def test_with_no_report_it_starts_a_run_and_waits_for_it(self):
        github = GitHub(outcomes=[report('PASS')])
        code, said = check(github)
        self.assertEqual(code, 0, said)
        self.assertEqual(len(github.dispatched), 1)
        self.assertIn(f'inputs[sha]={SHA}', github.dispatched[0])

    def test_an_inconclusive_or_faulted_run_gets_one_re_run(self):
        for first in (report('INCONCLUSIVE'), None):
            github = GitHub(outcomes=[first, report('PASS')])
            self.assertEqual(check(github)[0], 0)
            self.assertEqual(len(github.dispatched), 2)

    def test_two_runs_with_nothing_verified_refuse(self):
        github = GitHub(outcomes=[report('INCONCLUSIVE'), None])
        code, said = check(github)
        self.assertEqual(code, 1)
        self.assertEqual(len(github.dispatched), 2)
        self.assertIn('not a FAIL', said)

    def test_a_run_that_already_ended_with_nothing_is_the_first_try(self):
        github = GitHub([report('INCONCLUSIVE')], [run(1)], outcomes=[None])
        self.assertEqual(check(github)[0], 1)
        self.assertEqual(len(github.dispatched), 1)

    def test_a_run_still_going_is_waited_for_not_doubled(self):
        github = GitHub(runs=[run(1, status='in_progress', conclusion=None, event='push',
                                  branch='owner-testflight/0.1-build-1')])

        def finish(g):
            g.comments.append(report('PASS'))
            g.runs[0]['status'] = 'completed'

        self.assertEqual(check(github, on_sleep=[finish])[0], 0)
        self.assertEqual(github.dispatched, [])

    def test_a_run_going_at_first_look_counts_as_the_first_try(self):
        github = GitHub(runs=[run(1, status='in_progress', conclusion=None)], outcomes=[None])

        def finish(g):
            g.runs[-1]['status'] = 'completed'

        self.assertEqual(check(github, on_sleep=[finish])[0], 1)
        self.assertEqual(len(github.dispatched), 1)

    def test_a_re_run_still_going_is_waited_for_before_an_older_pass(self):
        github = GitHub([report('PASS')], [run(1, status='in_progress', conclusion=None)])

        def finish(g):
            g.comments.append(report('FAIL', gating_failed=[J1]))
            g.runs[0]['status'] = 'completed'

        self.assertEqual(check(github, on_sleep=[finish])[0], 1)

    def test_a_branch_proof_run_and_a_cancelled_run_are_not_tries(self):
        runs = [run(1, branch='claude/x'), run(2, conclusion='cancelled')]
        github = GitHub(runs=runs, outcomes=[None, report('PASS')])
        self.assertEqual(check(github)[0], 0)
        self.assertEqual(len(github.dispatched), 2)

    def test_github_unreadable_never_passes(self):
        code, said = check(lambda *args: None)
        self.assertEqual(code, 1)
        self.assertIn('refused', said)


class Wiring(unittest.TestCase):
    """testflight-upload.yml asks no one to approve until the gate has passed."""

    def jobs(self):
        text = (ROOT / '.github/workflows/testflight-upload.yml').read_text().split('\njobs:\n', 1)[1]
        parts = re.split(r'^  ([a-z]+):\n', text, flags=re.M)
        return dict(zip(parts[1::2], parts[2::2]))

    def test_the_approval_needs_the_gate_to_have_passed(self):
        jobs = self.jobs()
        self.assertIn('scripts/journeys_gate.py check --sha "$SHA"', jobs['journeys'])
        self.assertIn('SHA: ${{ needs.check.outputs.sha }}', jobs['journeys'])
        self.assertNotIn('continue-on-error', jobs['journeys'])
        self.assertRegex(jobs['approve'], r'needs: \[[^\]]*\bjourneys\b')
        self.assertIn("needs.journeys.result == 'success'", jobs['approve'])
        self.assertIn('needs: [check, approve]', jobs['upload'])

    def test_the_owners_own_builds_are_never_held(self):
        self.assertNotIn('journeys_gate', (ROOT / '.github/workflows/testflight-owner.yml').read_text())


if __name__ == '__main__':
    unittest.main()
