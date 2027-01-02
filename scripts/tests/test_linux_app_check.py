"""The result rules of LinuxApp/check.py and its trial's count (#7291). No Swift is needed."""
import datetime
import importlib.util
from pathlib import Path
import sys
import unittest

ROOT = Path(__file__).resolve().parents[2]
sys.path[:0] = [str(ROOT / 'LinuxApp'), str(ROOT / 'scripts')]


def load(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


check = load('linux_app_check', ROOT / 'LinuxApp/check.py')
import run  # noqa: E402
import trial  # noqa: E402
import sm_sweep  # noqa: E402


def results(**tests):
    return {name.replace('_', '.', 1): {'result': value.replace('_', '-'), 'why': ''} for name, value in tests.items()}


class Judge(unittest.TestCase):
    def judge(self, first, reruns=None, known=None, not_judged=None):
        return check.judge(first, reruns or {}, known or {}, not_judged or {})

    def test_needs_apple_is_never_a_pass(self):
        judged = self.judge(results(A_one='passed', A_two='needs_apple'))
        self.assertEqual(judged['passed'], ['A.one'])
        self.assertEqual(judged['needs_apple'], ['A.two'])
        line, _ = check.summary('abc', judged, 0)
        self.assertIn('1 passed', line)
        self.assertIn('1 needs-apple', line)
        self.assertIn('does not replace a Mac run', line)

    def test_a_known_failure_is_not_a_break(self):
        judged = self.judge(results(A_one='failed', A_two='hung', A_three='passed'), known={'A.one': 'x', 'A.two': 'y', 'A.three': 'z'})
        self.assertEqual((judged['failed'], judged['known'], judged['mended']), ([], ['A.one', 'A.two'], ['A.three']))
        self.assertTrue(check.summary('abc', judged, 0)[1])

    def test_a_failure_a_crash_and_a_hang_are_breaks_unless_the_rerun_passes(self):
        first = results(A_one='failed', A_two='crashed', A_three='hung', A_four='something_new')
        judged = self.judge(first)
        self.assertEqual(sorted(judged['failed']), ['A.four', 'A.one', 'A.three', 'A.two'])
        self.assertFalse(check.summary('abc', judged, 0)[1])
        judged = self.judge(first, reruns=results(A_one='passed', A_two='crashed', A_three='needs_apple'))
        self.assertEqual(judged['retried'], ['A.one'])
        self.assertEqual(sorted(judged['failed']), ['A.four', 'A.three', 'A.two'])

    def test_a_class_nothing_here_can_judge_counts_as_needs_apple(self):
        judged = self.judge(results(A_one='passed', A_two='failed'), not_judged={'A': 'why'})
        self.assertEqual((judged['passed'], judged['needs_apple']), ([], ['A.one', 'A.two']))

    def test_no_tests_at_all_is_not_clean(self):
        self.assertFalse(check.summary('abc', self.judge({}), 0)[1])

    def test_a_compile_failure_says_so_and_that_linux_is_not_a_mac(self):
        line = check.compile_failed('abc', 'app')
        self.assertIn('compile FAILED', line)
        self.assertIn('does not replace a Mac run', line)


class CrashAtExit(unittest.TestCase):
    def test_only_a_crash_inside_openssl_is_linux_and_not_the_app(self):
        tls = 'x\nThread 2 crashed:\n\n 0 0x1 <unknown> in libcrypto.so.3\n\nThread 3:\n 0 main\n'
        app = 'x\nThread 2 crashed:\n\n 0 0x1 Model.save() in SpokenMarginsApp\n\nThread 3:\n 0 0x1 <unknown> in libcrypto.so.3\n'
        self.assertTrue(run.in_linux_tls(tls))
        self.assertFalse(run.in_linux_tls(app))
        self.assertFalse(run.in_linux_tls('died with no backtrace'))


class Trial(unittest.TestCase):
    TRIAL = {'issue': 7291, 'ends': '2027-01-16', 'extended': False}

    def test_the_notice_changes_on_the_end_date(self):
        self.assertIn('On trial until', trial.notice(self.TRIAL, datetime.date(2027, 1, 15)))
        self.assertIn('THE TRIAL ENDED', trial.notice(self.TRIAL, datetime.date(2027, 1, 16)))

    def test_a_deleted_trial_file_is_no_trial_not_a_crash(self):
        self.assertIsNone(trial.read(ROOT / 'LinuxApp/no-such.json'))

    def test_the_log_is_read_from_first_lines_only(self):
        found = trial.entries(['**Linux app trial** · real catch · abc · branch claude/a · 4 min\nmore',
                               '**Linux app trial** · wrong pass · abc · branch claude/b · 1 min',
                               'Quoting: **Linux app trial** · false alarm · abc', 'Claimed by project thread', ''])
        self.assertEqual(found, [('real catch', 'claude/a'), ('wrong pass', 'claude/b')])

    def test_the_verdict_follows_the_issue(self):
        catch, alarm = ('real catch', 'claude/a'), ('false alarm', 'claude/b')
        ten = [f'claude/{n}' for n in range(10)]
        self.assertEqual(trial.verdict([catch, catch, alarm], [], False)[2], 'keep')
        self.assertEqual(trial.verdict([catch, catch, alarm, alarm], ten, False)[2], 'delete')
        self.assertEqual(trial.verdict([catch], [], False)[2], 'extend')
        self.assertEqual(trial.verdict([catch], [], True)[2], 'delete')
        self.assertEqual(trial.verdict([catch], ['claude/a', 'claude/z'], False)[1], 2, 'one branch is one use')

    def test_the_sweep_reports_the_trial_from_its_last_day_and_not_before(self):
        def over(day):
            now = datetime.datetime.fromisoformat(f'{day}T12:00:00+00:00')
            return sm_sweep.linux_trial_action(self.TRIAL, now)
        self.assertIsNone(over('2027-01-15'))
        self.assertIn('--tally', over('2027-01-16'))
        self.assertIsNone(sm_sweep.linux_trial_action(None, datetime.datetime(2027, 3, 1)))
        self.assertIsNone(sm_sweep.read_linux_trial(ROOT / 'LinuxApp/no-such.json'))


if __name__ == '__main__':
    unittest.main()
