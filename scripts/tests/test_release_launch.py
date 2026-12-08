"""#6028: the Release launch check (scripts/release_launch.py) and the Release switch it gives verify-tests.py."""
from __future__ import annotations

import importlib.util
import os
from pathlib import Path
import sys
import tempfile
import time
import unittest

SCRIPTS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(SCRIPTS))
import main_t3_gate as G  # noqa: E402
import release_launch as R  # noqa: E402

SHA = 'a' * 40
FAULT = ('\niPhone stack limit (#5995): the main thread used more than 1008 KB of stack. '
         'An iPhone kills the app here.')


def load_verify_tests():
    spec = importlib.util.spec_from_file_location('verify_tests_for_release', SCRIPTS / 'verify-tests.py')
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class ContractTests(unittest.TestCase):
    def test_writes_the_context_the_gate_reads(self):
        self.assertEqual(R.CONTEXT, 'release-launch')
        self.assertIn(R.CONTEXT, G.CONTEXTS)
        self.assertEqual(R.payload('success', 'ok', 'https://x')['context'], 'release-launch')

    def test_the_fault_line_matches_what_the_stack_guard_writes(self):
        source = (SCRIPTS.parent / 'Packages/SessionKit/Sources/SessionKit/IPhoneStackLimit.swift').read_text()
        self.assertIn('iPhone stack limit (#5995): the main thread used more than', source)
        self.assertIn('iPhone stack limit (#5995): not installed', source)

    def test_the_screen_tests_exist_or_are_on_their_way(self):
        tests = SCRIPTS.parent / 'App/SpokenMarginsAppTests'
        for name in ('PlaybackPaneSwitchReachTests', 'PlaybackDockLayoutTests'):
            self.assertTrue((tests / f'{name}.swift').is_file(), name)
        self.assertEqual(R.RELEASE_LAUNCH_TESTS[0], 'ScreenStackBudgetTests')


class LaunchVerdictTests(unittest.TestCase):
    def test_a_stack_fault_fails_even_if_the_process_lingers(self):
        self.assertEqual(R.launch_verdict(True, 'hello' + FAULT, [])[0], 'failure')

    def test_a_crash_report_or_a_dead_app_fails(self):
        self.assertEqual(R.launch_verdict(True, '', ['SpokenMarginsApp-2026-12-08.ips'])[0], 'failure')
        state, line = R.launch_verdict(False, '', [])
        self.assertEqual(state, 'failure')
        self.assertIn('not running', line)

    def test_a_guard_that_never_installed_proves_nothing(self):
        self.assertEqual(R.launch_verdict(True, 'iPhone stack limit (#5995): not installed, the main stack ...', [])[0],
                         'error')

    def test_running_and_quiet_passes(self):
        self.assertEqual(R.launch_verdict(True, 'iPhone stack limit (#5995): main-thread stack deeper than 1008 KB '
                                                'faults, as on an iPhone', [])[0], 'success')


class OverallTests(unittest.TestCase):
    def test_green_only_when_both_steps_pass(self):
        self.assertEqual(R.overall('success', 'success'), 'success')
        self.assertEqual(R.overall('success', None), 'error', 'a launch that never ran proves nothing')
        self.assertEqual(R.overall('failure', None), 'failure')
        self.assertEqual(R.overall('error', 'failure'), 'failure')
        self.assertEqual(R.overall('success', 'error'), 'error')


class StatusTests(unittest.TestCase):
    def test_the_result_file_is_data(self):
        self.assertEqual(R.status_from_result(None)[0], 'error')
        self.assertEqual(R.status_from_result({'state': 'pending'})[0], 'error')
        self.assertEqual(R.status_from_result({'state': 'success', 'description': 'ok'}), ('success', 'ok'))
        self.assertLessEqual(len(R.status_from_result({'state': 'failure', 'description': 'y' * 500})[1]), 140)


class FilesTests(unittest.TestCase):
    def test_finds_the_release_app_and_new_crash_reports_only(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            self.assertIsNone(R.release_app(root))
            app = root / '.build/verification/SpokenMarginsApp-Release/Build/Products/Release-iphonesimulator/SpokenMarginsApp.app'
            app.mkdir(parents=True)
            (root / '.build/verification/SpokenMarginsApp/Build/Products/Debug-iphonesimulator/SpokenMarginsApp.app').mkdir(parents=True)
            self.assertEqual(R.release_app(root), app)
            reports = root / 'reports'
            reports.mkdir()
            old = reports / 'SpokenMarginsApp-old.ips'
            old.write_text('')
            os.utime(old, (time.time() - 600, time.time() - 600))
            (reports / 'Other-new.ips').write_text('')
            (reports / 'SpokenMarginsApp-new.ips').write_text('')
            self.assertEqual(R.new_crash_reports(reports, time.time() - 60), ['SpokenMarginsApp-new.ips'])


class VerifyTestsConfigurationTests(unittest.TestCase):
    def test_debug_by_default_release_on_request_and_nothing_else(self):
        V = load_verify_tests()
        self.assertEqual(V.build_configuration({}), 'Debug')
        self.assertEqual(V.build_configuration({'SM_XCODE_CONFIGURATION': 'Release'}), 'Release')
        with self.assertRaises(RuntimeError):
            V.build_configuration({'SM_XCODE_CONFIGURATION': 'Profile'})
        self.assertEqual(V.configuration_settings('Debug'), ['-configuration', 'Debug'])
        self.assertEqual(V.configuration_settings('Release'), ['-configuration', 'Release', 'ENABLE_TESTABILITY=YES'])

    def test_no_xcodebuild_call_hardcodes_debug_any_more(self):
        text = (SCRIPTS / 'verify-tests.py').read_text()
        self.assertNotIn("'-configuration', 'Debug'", text)
        self.assertNotIn("'Build/Products/Debug-iphonesimulator", text)


if __name__ == '__main__':
    unittest.main()
