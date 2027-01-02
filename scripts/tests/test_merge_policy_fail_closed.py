"""scripts/merge_policy.py answers "held" when something goes wrong, at four points the suite did not cover.

Found by a test-honesty audit (2027-01-02): each test here fails on a one-line change to merge_policy.py that
test_merge_policy.py did not notice, and passes on main.

1. A crash inside the own-issue (tracker) rule holds the PR. The neighbouring proof-rule test reads only the first
   reason, so dropping this hold went unseen.
2. An answer from `gh api` that is not JSON (a proxy's error page with exit 0) is a failed read, never an empty
   pull request or an empty comment list: an empty pull has no labels and no `Closes #N`, so every rule that reads
   it would pass.
3. A search with more results than GitHub pages through holds the merge; it never answers with the part it read.
4. The command line exits 1 when it cannot find the PRs to check (no --report-sha: the dispatch path).
"""
from __future__ import annotations

import contextlib
import io
import subprocess
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import test_merge_policy as merge_tests  # noqa: E402  (its Repo and FakeGitHub: a real git repository, a faked GitHub)

policy = merge_tests.policy


class OwnIssueRuleFailsClosedTests(unittest.TestCase):
    def test_a_crash_inside_the_own_issue_rule_holds_the_pr(self):
        repo = merge_tests.Repo({'web/share.js': 'x\n'})
        self.addCleanup(repo.close)
        # `Part of #4783` closes nothing, so the proof rule has no say; the fake has no such issue and raises KeyError
        # inside the own-issue rule. A bug in a rule must hold the PR, never pass it.
        github = merge_tests.FakeGitHub(body='Part of #4783')
        reasons = policy.blockers(github, repo.tree, 'main', 7, repo.head, classify=merge_tests.scope_of,
                                  inherited=lambda comments: [])
        self.assertEqual(len(reasons), 1, reasons)
        self.assertIn('own-issue check failed', reasons[0])
        out = io.StringIO()
        code = policy.judge(github, repo.tree, 'main', [(7, repo.head)], out=out, classify=merge_tests.scope_of,
                            inherited=lambda comments: [])
        self.assertEqual(code, 1, out.getvalue())
        self.assertIn('may not merge', out.getvalue())


class AnAnswerThatIsNotJsonTests(unittest.TestCase):
    PAGE = '<html><body>502 Bad Gateway</body></html>'

    def github(self):
        return policy.GitHub('o/r', run=lambda cmd, **k: subprocess.CompletedProcess(cmd, 0, self.PAGE, ''),
                             sleep=lambda seconds: None)

    def test_one_object_that_is_not_json_is_a_failed_read(self):
        with self.assertRaisesRegex(policy.ReadFailed, 'not JSON'):
            self.github().pull(7)

    def test_a_page_of_lines_that_is_not_json_is_a_failed_read(self):
        with self.assertRaisesRegex(policy.ReadFailed, 'not JSON'):
            self.github().comments(7)
        with self.assertRaisesRegex(policy.ReadFailed, 'not JSON'):
            self.github().reviews(7)

    def test_the_pr_is_held_and_marked_unread(self):
        repo = merge_tests.Repo({'web/share.js': 'x\n'})
        self.addCleanup(repo.close)
        found = policy.evaluate(self.github(), repo.tree, 'main', [(7, repo.head)], classify=merge_tests.scope_of,
                                inherited=lambda comments: [])
        self.assertEqual(len(found), 1)
        number, head, reasons, unread = found[0]
        self.assertTrue(unread)
        self.assertTrue(reasons and 'could not read' in reasons[0], reasons)
        self.assertEqual(policy.verdict(found, queue=False), 'failure')
        self.assertEqual(policy.verdict(found, queue=True), 'failure')


class SearchPastTheLastPageTests(unittest.TestCase):
    def test_more_results_than_github_pages_through_holds_the_merge(self):
        class Github:
            calls = 0

            def api(inner, path, paginate=False):
                inner.calls += 1
                return {'total_count': 5000, 'incomplete_results': False,
                        'items': [{'number': inner.calls * 1000 + n, 'updated_at': '2026-12-01T00:00:00Z'}
                                  for n in range(100)]}

        github = Github()
        reads = policy.SharedReads(github)
        with self.assertRaises(policy.ReadFailed) as caught:
            reads('search/issues?q=repo:o/r+is:pr+updated:>=2026-11-30&sort=updated&order=desc')
        self.assertIn('results to look through', str(caught.exception))
        self.assertEqual(github.calls, policy.SEARCH_PAGES)


class CommandLineExitCodeTests(unittest.TestCase):
    class Unreadable:
        repo = 'o/r'

        def pull(self, number):
            raise policy.ReadFailed('gh api repos/o/r/pulls/7 failed 3 times: HTTP 502')

        def queue_entries(self, branch):
            raise policy.ReadFailed('gh api graphql failed 3 times: HTTP 502')

    def run_main(self, *argv):
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            return policy.main(['--repo', 'o/r', *argv], github=self.Unreadable()), out.getvalue()

    def test_a_pr_whose_head_cannot_be_read_exits_1(self):
        code, text = self.run_main('--pr', '7')
        self.assertIn('could not find the PRs to check', text)
        self.assertEqual(code, 1)

    def test_a_merge_group_that_cannot_be_read_exits_1(self):
        code, text = self.run_main('--group-head', 'a' * 40)
        self.assertIn('could not find the PRs to check', text)
        self.assertEqual(code, 1)


if __name__ == '__main__':
    unittest.main()
