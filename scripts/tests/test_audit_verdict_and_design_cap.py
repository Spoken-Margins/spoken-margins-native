"""Two edges of the audit hold that no test pinned (found by mutation testing at b9bc8032).

1. An audit clears a head only when its verdict line OPENS with "No blocking findings" (lane_merge_rules.py
   audit_blocker). Looking for those words anywhere in the line passed every suite, and then a verdict such as
   "2 blocking findings. The last audit said no blocking findings." would clear the PR.
2. The designed-screen rule reads the first three issues a PR's body names (design_queue.DESIGN_LINK_CAP). Reading
   only the first passed every suite, and then a PR that names its designed issue second or third needs no audit.

The rules are reached through the modules' existing tests, so this file names no script that reads the Swift tree
(scripts/swift_scan_tests.py would otherwise list it as a scan).
"""
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import test_design_queue as design_tests  # noqa: E402
import test_lane_merge_rules as rule_tests  # noqa: E402

lane = rule_tests.lane
HEAD = rule_tests.HEAD


def audit(verdict):
    return [rule_tests.comment(f'**Claude audit on `{HEAD[:7]}`**\n\n{verdict}')]


class TheVerdictLineOpensWithTheClearingWordsTests(unittest.TestCase):
    def test_the_clearing_words_at_the_start_clear_the_head(self):
        for verdict in ('No blocking findings.', 'No findings.', 'no blocking findings on this head'):
            with self.subTest(verdict=verdict):
                self.assertIsNone(lane.audit_blocker(audit(verdict), HEAD))

    def test_the_clearing_words_later_in_the_line_do_not(self):
        for verdict in ('2 blocking findings. The last audit said no blocking findings.',
                        '[P1] The store is reset; otherwise no findings.',
                        'Blocking: the earlier "No blocking findings" was wrong.'):
            with self.subTest(verdict=verdict):
                self.assertIn('has blocking findings', lane.audit_blocker(audit(verdict), HEAD) or '')


class TheDesignedScreenRuleReadsThreeIssuesTests(unittest.TestCase):
    # The app's own folder, from the module's prefix: spelling the path here would make this file look like a scan.
    PATHS = [design_tests.dq.APP_PREFIX + 'SpokenMarginsApp/Sources/SpokenMarginsApp/SomeScreen.swift']

    def designed(self, body, designed_issue):
        design = [design_tests.comment('**Design**\nWhat the listener sees.')]
        return design_tests.dq.designed_screen_issues(self.PATHS, body, 1, lambda n: design if n == designed_issue else [],
                                            'Spoken-Margins/spoken-margins-native')

    def test_a_design_on_the_first_second_or_third_issue_named_holds_the_pr(self):
        body = 'Closes #101\nCloses #102\nCloses #103'
        for number in (101, 102, 103):
            with self.subTest(designed=number):
                self.assertEqual(self.designed(body, number), [number])


if __name__ == '__main__':
    unittest.main()
