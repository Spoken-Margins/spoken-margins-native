"""#6028: the Release launch check (scripts/release_launch.py) and the Release switch it gives verify-tests.py."""
from __future__ import annotations

import importlib.util
import os
from pathlib import Path
import re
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
        self.assertNotIn(R.SCREEN_WALK_TEST, R.RELEASE_LAUNCH_TESTS)

    def test_the_screen_walk_joins_once_the_commit_has_it(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            self.assertEqual(R.default_tests(root), list(R.RELEASE_LAUNCH_TESTS))
            tests = root / 'App/SpokenMarginsAppTests'
            tests.mkdir(parents=True)
            (tests / 'ScreenStackBudgetTests.swift').write_text('')
            self.assertEqual(R.default_tests(root)[0], 'ScreenStackBudgetTests')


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
            app = root / R.RELEASE_DERIVED / 'Build/Products/Release-iphonesimulator/SpokenMarginsApp.app'
            app.mkdir(parents=True)
            self.assertEqual(R.release_app(root), app)
            reports = root / 'reports'
            reports.mkdir()
            old = reports / 'SpokenMarginsApp-old.ips'
            old.write_text('')
            os.utime(old, (time.time() - 600, time.time() - 600))
            (reports / 'Other-new.ips').write_text('')
            (reports / 'SpokenMarginsApp-new.ips').write_text('')
            self.assertEqual(R.new_crash_reports(reports, time.time() - 60), ['SpokenMarginsApp-new.ips'])

    def test_the_release_build_is_the_real_release_configuration(self):
        command = R.release_build_command(Path('/r'), {'SM_SPM_DIR': '/spm'})
        self.assertEqual(command[command.index('-configuration') + 1], 'Release')
        self.assertIn('generic/platform=iOS Simulator', command)
        self.assertEqual(command[-3:], ['-clonedSourcePackagesDirPath', '/spm', 'build'])
        self.assertNotIn('-clonedSourcePackagesDirPath', R.release_build_command(Path('/r'), {}))
        self.assertFalse([c for c in command if c.startswith(('SWIFT_', 'ENABLE_', 'GCC_'))], 'no setting changed')


class VerifyTestsOptimizationTests(unittest.TestCase):
    """The screen tests run on Release's optimiser in the Debug configuration: the tests need DEBUG's seeds and probes
    (Claude audit on 117f421: PlayQueueSheetProbe and ScreenRedrawProbe exist only under #if DEBUG)."""

    def test_plain_debug_by_default_and_releases_optimiser_on_request(self):
        V = load_verify_tests()
        self.assertEqual(V.optimization_settings({}), [])
        self.assertEqual(V.optimization_settings({'SM_XCODE_OPTIMIZE': '0'}), [])
        settings = V.optimization_settings({'SM_XCODE_OPTIMIZE': '1'})
        self.assertIn('GCC_OPTIMIZATION_LEVEL=s', settings)
        self.assertEqual(self.evaluate(settings, 'SpokenMarginsApp'),
                         {'SWIFT_OPTIMIZATION_LEVEL': '-O', 'SWIFT_COMPILATION_MODE': 'wholemodule'})
        self.assertEqual(self.evaluate(settings, 'SessionKitAudio'),
                         {'SWIFT_OPTIMIZATION_LEVEL': '-O', 'SWIFT_COMPILATION_MODE': 'wholemodule'})

    @staticmethod
    def evaluate(settings, target):
        """The two Swift settings as Xcode would evaluate them in `target`: `$(A_$(TARGET_NAME):default=X)` reads the
        target's own entry, else X (swift-build's MacroEvaluationTests cover the composed name and `default`)."""
        table = dict(s.split('=', 1) for s in settings)
        out = {}
        for key in ('SWIFT_OPTIMIZATION_LEVEL', 'SWIFT_COMPILATION_MODE'):
            match = re.fullmatch(r'\$\((\w+)_\$\(TARGET_NAME\):default=([^)]+)\)', table[key])
            assert match, table[key]
            out[key] = table.get(f'{match.group(1)}_{target}', match.group(2))
        return out

    def test_test_bundles_compile_as_in_debug_so_the_build_fits_its_limit(self):
        """#6050: a whole-module -O compile of SpokenMarginsAppTests ran past the build's limit three runs in a row,
        after the optimised app itself had compiled and linked. The app and packages stay optimised; the tests don't."""
        V = load_verify_tests()
        settings = V.optimization_settings({'SM_XCODE_OPTIMIZE': '1'})
        project = (SCRIPTS.parent / 'project.yml').read_text()
        for bundle in V.OPTIMIZED_TEST_BUNDLES:
            self.assertRegex(project, rf'(?m)^  {bundle}:\n    type: bundle\.', f'{bundle} is a test bundle in project.yml')
            self.assertEqual(self.evaluate(settings, bundle),
                             {'SWIFT_OPTIMIZATION_LEVEL': '-Onone', 'SWIFT_COMPILATION_MODE': 'singlefile'})
        bundles = re.findall(r'(?m)^  (\w+):\n    type: bundle\.', project)
        self.assertEqual(sorted(bundles), sorted(V.OPTIMIZED_TEST_BUNDLES), 'every test bundle in project.yml is listed')
        self.assertGreater(V.OPTIMIZED_BUILD_TIMEOUT, 2700)

    def test_the_app_plans_still_build_debug(self):
        text = (SCRIPTS / 'verify-tests.py').read_text()
        self.assertEqual(text.count("'-configuration', 'Debug'"), 2)
        self.assertNotIn("'-configuration', 'Release'", text)

    def test_release_matches_the_optimiser_settings_project_yml_leaves_to_xcode(self):
        """If project.yml ever sets its own Release optimiser, the screen tests must follow it."""
        project = (SCRIPTS.parent / 'project.yml').read_text()
        for key in ('SWIFT_OPTIMIZATION_LEVEL', 'SWIFT_COMPILATION_MODE', 'GCC_OPTIMIZATION_LEVEL'):
            self.assertNotIn(key, project, key)


if __name__ == '__main__':
    unittest.main()
