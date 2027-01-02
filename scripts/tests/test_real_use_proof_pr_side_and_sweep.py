"""scripts/real_use_proof.py: two answers the suite did not pin down (test-honesty audit, 2027-01-02).

1. An `Owner PASS on phone pass` line typed into a PR body or a PR comment proves nothing to the sweep or to
   `--issue N --pr M`. The merge check drops such a line a second way (allow_owner_pass), which hid the first rule;
   the sweep has no second way. The owner's pass is his alone and lives on the issue.
2. `--sweep` exits 2 when an issue could not be read, so the hourly dispatch can tell a sweep that looked at less
   than it says from a clean one.

Each test fails on a one-line change to real_use_proof.py that test_real_use_proof.py did not notice, and passes on main.
"""
from __future__ import annotations

import contextlib
import datetime as dt
import io
import sys
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
import test_real_use_proof as base  # noqa: E402  (importing the script here by name would make this file look like
#                                     a scan of the Swift tree to scripts/swift_scan_tests.py)

proof = base.proof


def owner_comment(body, when='2026-11-24T10:00:00Z'):
    return {'body': body, 'created_at': when, 'author_association': 'OWNER', 'user': {'login': 'owner'}}


def merged_pull(body):
    return {'body': body, 'created_at': '2026-11-24T09:00:00Z', 'merged_at': '2026-11-24T11:00:00Z',
            'author_association': 'OWNER', 'user': {'login': 'owner'}}


class OwnerPassOnThePrSideTests(unittest.TestCase):
    """The owner's pass is his alone and lives on the issue (scripts/daily-phone-plan's close comment). Agents write PR
    bodies and PR comments with the owner's login, so the same words there must never close the question."""
    PASS = 'Owner PASS on phone pass 2026-11-24, build abc1234.\nPlayed fine.'

    def test_the_line_in_a_pr_body_proves_nothing_to_the_sweep(self):
        sources = [(merged_pull('Closes #4783\n\n' + self.PASS), [], True)]
        verdict = proof.verdict_for(4783, [], sources, [])
        self.assertEqual(verdict.status, 'none')
        self.assertFalse(verdict.ok)

    def test_the_line_in_a_pr_comment_proves_nothing_to_the_sweep(self):
        sources = [(merged_pull('Closes #4783'), [owner_comment(self.PASS)], True)]
        self.assertEqual(proof.verdict_for(4783, [], sources, []).status, 'none')

    def test_the_same_line_on_the_issue_still_proves_it(self):
        # The control: it is the place that is refused, not the words.
        self.assertEqual(proof.verdict_for(4783, [owner_comment(self.PASS)], [], []).status, 'proved')


class SweepExitCodeTests(unittest.TestCase):
    def run_main(self, gh, *argv):
        out = io.StringIO()
        with mock.patch.object(proof, 'Gh', lambda repo: gh), contextlib.redirect_stdout(out):
            return proof.main(list(argv)), out.getvalue()

    def closed_issue(self, number):
        closed = (dt.datetime.now(dt.timezone.utc) - dt.timedelta(hours=6)).strftime('%Y-%m-%dT%H:%M:%SZ')
        return {'number': number, 'title': f'issue {number}', 'state_reason': 'completed', 'closed_at': closed,
                'labels': [{'name': 'area: pass it on'}]}

    def test_a_sweep_that_could_not_read_an_issue_exits_2(self):
        class Gh:
            repo = 'o/r'

            def api(inner, path, paginate=False, method='GET', fields=None):
                if path.startswith('issues?state=closed'):
                    return [self.closed_issue(21)]
                raise RuntimeError(f'gh api {path}: HTTP 502')

            def issue_comments(inner, number):
                raise RuntimeError('gh api issues/21/comments: HTTP 502')

        code, text = self.run_main(Gh(), '--sweep')
        self.assertIn('"unknown"', text)
        self.assertIn('HTTP 502', text)
        self.assertEqual(code, 2, 'a sweep that could not read an issue must not exit 0')

    def test_a_sweep_that_read_everything_exits_0(self):
        class Gh:
            repo = 'o/r'

            def api(inner, path, paginate=False, method='GET', fields=None):
                return []

            def issue_comments(inner, number):
                return []

        code, _ = self.run_main(Gh(), '--sweep')
        self.assertEqual(code, 0)


if __name__ == '__main__':
    unittest.main()
