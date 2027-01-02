"""#6028: the Release launch check (scripts/release_launch.py) and the Release switch it gives verify-tests.py."""
from __future__ import annotations

import argparse
import importlib.util
import os
from pathlib import Path
import re
import sys
import tempfile
import time
import unittest
from unittest import mock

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


class TwoPartTests(unittest.TestCase):
    """#6176: main-t3.yml runs the check as two parts on two Macs; the one status is green only when both passed."""

    def part(self, part, state='success', sha=SHA, **extra):
        return {'sha': sha, 'part': part, 'state': state, 'description': f'{part} {state}', 'passed': 28,
                'minutes': {'total': 50.2 if part == 'build' else 61.7}, **extra}

    def test_green_only_when_both_parts_passed(self):
        state, text = R.joined_status([self.part('build'), self.part('screens')], SHA)
        self.assertEqual(state, 'success')
        self.assertIn('28 optimised screen tests passed', text)
        self.assertIn('62 min', text)
        for missing in ('build', 'screens'):
            state, text = R.joined_status([self.part(p) for p in R.PARTS if p != missing], SHA)
            self.assertEqual(state, 'error', f'a {missing} part that never reported proves nothing')
            self.assertIn(R.PART_WORDS[missing], text)
        self.assertEqual(R.joined_status([], SHA)[0], 'error')

    def test_the_worst_part_sets_the_state_and_leads_the_words(self):
        for build, screens, want, lead in (('failure', 'success', 'failure', 'build'),
                                           ('success', 'failure', 'failure', 'screens'),
                                           ('error', 'failure', 'failure', 'screens'),
                                           ('success', 'error', 'error', 'screens'),
                                           ('error', 'success', 'error', 'build')):
            state, text = R.joined_status([self.part('build', build), self.part('screens', screens)], SHA)
            self.assertEqual((state, text.split(':')[0]), (want, R.PART_WORDS[lead]), (build, screens))
            self.assertLessEqual(len(text), 140)

    def test_the_part_files_are_data(self):
        for results in ([self.part('build'), self.part('build')],  # a part twice
                        [self.part('build'), self.part('screens', sha='b' * 40)],  # another commit
                        [self.part('build'), {'part': 'other', 'state': 'success', 'sha': SHA}],
                        [self.part('build'), 'not a dict'],
                        [self.part('build'), self.part('screens', state='pending')]):
            self.assertEqual(R.joined_status(results, SHA)[0], 'error', results)
        # Odd minutes in two passing parts don't stop the status from posting (a crash would leave `pending`).
        state, text = R.joined_status([self.part('build', minutes='x'), self.part('screens', minutes=None)], SHA)
        self.assertEqual(state, 'success')
        self.assertNotIn('min on two Macs', text)

    def test_a_one_job_result_posts_as_before(self):
        """An older commit (no --part) runs its whole check in the build part, which writes a part-less record."""
        whole = {'sha': SHA, 'state': 'success', 'description': 'Release compiled; ...'}
        self.assertEqual(R.joined_status([whole], SHA), ('success', 'Release compiled; ...'))
        self.assertEqual(R.joined_status([{**whole, 'sha': 'b' * 40}], SHA)[0], 'error')

    def test_status_reads_each_file_and_a_missing_one_is_an_error(self):
        import json
        from types import SimpleNamespace
        from unittest import mock
        with tempfile.TemporaryDirectory() as folder:
            build, screens = Path(folder) / 'b.json', Path(folder) / 's.json'
            build.write_text(json.dumps(self.part('build')))
            posted = []
            with mock.patch.object(R, 'post', lambda *a: posted.append(a)):
                args = SimpleNamespace(result=[str(build), str(screens)], sha=SHA, run_url='u')
                R.command_status(args)
                screens.write_text(json.dumps(self.part('screens')))
                R.command_status(args)
                R.command_status(SimpleNamespace(result=[str(Path(folder) / 'none.json')], sha=SHA, run_url='u'))
            self.assertEqual([p[1] for p in posted], ['error', 'success', 'error'])

    def test_each_part_runs_only_its_steps(self):
        self.assertEqual(R.part_state('screens', None, 'success', None), 'success')
        self.assertEqual(R.part_state('screens', None, None, None), 'error')
        self.assertEqual(R.part_state('build', 'success', None, 'success'), 'success', 'the launch needs no tests')
        self.assertEqual(R.part_state('build', 'success', None, None), 'error', 'a launch that never ran')
        self.assertEqual(R.part_state('build', 'failure', None, None), 'failure')
        self.assertEqual(R.part_state('all', 'success', 'success', 'success'), 'success')
        self.assertEqual(R.part_state('all', 'success', None, 'success'), 'error', 'one job still needs its tests')
        self.assertEqual(R.part_state('all', 'success', 'failure', None), 'failure')

    def test_main_t3_runs_both_parts_and_joins_them_always(self):
        import yaml
        jobs = yaml.safe_load((SCRIPTS.parent / '.github/workflows/main-t3.yml').read_text())['jobs']
        launch = jobs['release-launch']
        self.assertEqual(launch['strategy']['matrix']['part'], list(R.PARTS))
        self.assertIs(launch['strategy']['fail-fast'], False)
        run = next(step for step in launch['steps'] if step.get('id') == 'run')['run']
        self.assertIn('run --part "$PART"', run)
        joined = jobs['release-launch-status']
        self.assertEqual(joined['needs'], ['decide', 'release-launch', 'release-launch-again'])
        self.assertEqual(joined['if'], "${{ always() && needs.decide.outputs.launch == 'true' }}")
        self.assertEqual(joined['runs-on'], 'ubuntu-latest')
        record = joined['steps'][-1]['run']
        for part in R.PARTS:
            self.assertIn(f'--result "$RUNNER_TEMP/release-launch-{part}.json"', record)
        # No other job posts the final status: the parts only say `pending`.
        posts = [step['run'] for step in launch['steps'] if 'release_launch.py status' in str(step.get('run'))]
        self.assertEqual(posts, [])
        # The parts' optimised cache never shares a prefix the Debug jobs restore from.
        text = (SCRIPTS.parent / '.github/workflows/main-t3.yml').read_text()
        self.assertNotIn('restore-keys: xcode-cas-sparse-27.0-release', text)
        self.assertNotRegex(text, r'key: xcode-cas-sparse-27\.0-[^\n]*screens')


DROPPED = 'The job was not acquired by Runner of type hosted even after multiple attempts'


def job(part, conclusion='cancelled', runner='', steps=0, number=1, name=None):
    return {'id': number, 'name': name or f'release-launch ({part}): the Release app opened on an iPhone-sized stack',
            'conclusion': conclusion, 'runner_name': runner, 'steps': [{}] * steps}


class NoMacTests(unittest.TestCase):
    """#7089: a part GitHub never gave a Mac is asked for once more, and nothing else is."""

    def reader(self, jobs, annotations):
        def read(path):
            if path.startswith('actions/runs/9/jobs'):
                return {'jobs': jobs}
            number = int(path.split('/')[1])
            return [{'annotation_level': 'failure', 'message': m} for m in annotations[number]]
        return read

    def parts(self, jobs, annotations):
        return R.unplaced_parts(self.reader(jobs, annotations), '9')[0]

    def test_only_the_dropped_part_is_asked_again(self):
        """Run 52218931728 (12-28): `build` got no Mac, `screens` passed."""
        jobs = [job('build'), job('screens', 'success', 'GitHub Actions 1', 21, 2)]
        self.assertEqual(self.parts(jobs, {1: [DROPPED]}), ['build'])

    def test_both_dropped_parts_are_asked_again(self):
        """Run 52184031211 (12-27)."""
        jobs = [job('screens', number=2), job('build')]
        self.assertEqual(self.parts(jobs, {1: [DROPPED], 2: [DROPPED]}), ['build', 'screens'])

    def test_a_job_that_ran_or_was_cancelled_is_not_asked_again(self):
        rows = [
            ('a launch failure', job('build', 'failure', 'GitHub Actions 1', 21), ['Process completed with exit code 1.']),
            ('a time limit', job('build', 'cancelled', 'GitHub Actions 1', 9), ['The job has exceeded the maximum time.']),
            ('a cancel while it waited', job('build'), ['The run was canceled by @uncomposed.']),
            ('a newer run', job('build'), ['Canceling since a higher priority waiting request for main-t3 exists']),
            ('a drop and a cancel', job('build'), [DROPPED, 'The operation was canceled.']),
            ('a pass', job('build', 'success', 'GitHub Actions 1', 21), []),
        ]
        for label, one, messages in rows:
            with self.subTest(label):
                self.assertEqual(self.parts([one], {1: messages}), [])

    def test_the_second_ask_is_never_asked_a_third_time(self):
        workflow = self.workflow()['release-launch-again']['name'].replace('${{ matrix.part }}', 'build')
        self.assertIsNone(R.part_of(workflow))
        self.assertEqual(R.part_of(self.workflow()['release-launch']['name'].replace('${{ matrix.part }}', 'build')),
                         'build')

    def command(self, read):
        outputs, naps = [], []
        with mock.patch.object(R.T, 'write_outputs', lambda **kw: outputs.append(kw)), \
                mock.patch.object(R.T, 'write_summary', lambda text: None):
            code = R.command_unplaced(argparse.Namespace(run_id='9'), read=read, sleep=naps.append)
        return code, outputs, len(naps)

    def test_a_late_annotation_is_read_again(self):
        notes = iter([[], [{'annotation_level': 'failure', 'message': DROPPED}]])
        read = lambda path: {'jobs': [job('screens')]} if 'jobs' in path else next(notes)
        self.assertEqual(self.command(read), (0, [{'parts': '["screens"]'}], 1))

    def test_a_read_that_keeps_failing_asks_for_nothing_and_does_not_fail(self):
        def read(path):
            raise RuntimeError('HTTP 502')
        self.assertEqual(self.command(read), (0, [{'parts': '[]'}], 2))

    def workflow(self):
        import yaml
        return yaml.safe_load((SCRIPTS.parent / '.github/workflows/main-t3.yml').read_text())['jobs']

    def test_the_second_ask_runs_the_same_steps_on_the_dropped_parts_only(self):
        jobs = self.workflow()
        first, ask, again = (jobs[n] for n in ('release-launch', 'release-launch-unplaced', 'release-launch-again'))
        self.assertEqual(ask['needs'], ['decide', 'release-launch'])
        # `!cancelled()`: a cancelled run asks for nothing.
        self.assertTrue(ask['if'].startswith('!cancelled() && '), ask['if'])
        self.assertTrue(again['if'].startswith('!cancelled() && '), again['if'])
        self.assertEqual(ask['permissions'], {'contents': 'read', 'actions': 'read', 'checks': 'read'})
        self.assertIn('release_launch.py unplaced --run-id "$GITHUB_RUN_ID"', ask['steps'][-1]['run'])
        self.assertEqual(again['strategy']['matrix']['part'],
                         '${{ fromJSON(needs.release-launch-unplaced.outputs.parts) }}')
        for key in ('runs-on', 'timeout-minutes', 'permissions', 'env', 'steps'):
            self.assertEqual(again[key], first[key], key)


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
        command = R.release_build_command(Path('/r'), {'SM_SPM_DIR': '/spm'}, machine='arm64')
        self.assertEqual(command[command.index('-configuration') + 1], 'Release')
        self.assertIn('generic/platform=iOS Simulator', command)
        self.assertEqual(command[-4:], ['-clonedSourcePackagesDirPath', '/spm', 'ARCHS=arm64', 'build'])
        self.assertNotIn('-clonedSourcePackagesDirPath', R.release_build_command(Path('/r'), {}, machine='arm64'))
        self.assertFalse([c for c in command if c.startswith(('SWIFT_', 'ENABLE_', 'GCC_'))], 'no setting changed')

    def test_the_release_build_compiles_only_the_slice_the_simulator_runs(self):
        # #6176: a generic simulator destination also compiled every package and the watch targets for x86_64.
        self.assertIn('ARCHS=arm64', R.release_build_command(Path('/r'), {}, machine='arm64'))
        self.assertFalse([c for c in R.release_build_command(Path('/r'), {}, machine='x86_64')
                          if c.startswith('ARCHS=')], 'an Intel Mac keeps Xcode\'s own choice')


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
