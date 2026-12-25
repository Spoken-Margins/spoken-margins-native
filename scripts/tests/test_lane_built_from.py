"""#6997: a test run says which commit its build folder holds, and refuses one that holds another.

Real temporary git repositories stand in for desk worktrees; the shapes come from 2026-12-23/24, when 37 runs
used a folder still named `lane-6806-cae4c71` and two launches died in dyld on a stale SessionKit.framework.
"""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import unittest

SCRIPTS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(SCRIPTS))
import lane_built_from  # noqa: E402


def git(path, *args):
    return subprocess.run(['git', '-C', str(path), *args], check=True, capture_output=True, text=True).stdout.strip()


class Worktree:
    def __init__(self, parent, name):
        self.path = Path(parent) / name
        self.path.mkdir(parents=True)
        git(self.path, 'init', '-q')
        git(self.path, 'config', 'user.email', 'lane@example.invalid')
        git(self.path, 'config', 'user.name', 'lane')
        (self.path / '.gitignore').write_text('.build/\n')  # as in the repo: build folders are ignored
        git(self.path, 'add', '.gitignore')
        self.commit('one')
        self.derived = self.path / '.build' / 'dd'
        self.plan = self.derived / 'Build' / 'Products' / 'SpokenMarginsApp_iphonesimulator.xctestrun'

    def commit(self, text):
        (self.path / 'file.txt').write_text(text)
        git(self.path, 'add', 'file.txt')
        git(self.path, 'commit', '-q', '-m', text)
        return git(self.path, 'rev-parse', 'HEAD')

    def build(self, kind='build-for-testing', args=()):
        """What xcodebuild-lane does around a build: state at the start, the build, then the records."""
        started = time.time()
        before = lane_built_from.state(self.path)
        self.plan.parent.mkdir(parents=True, exist_ok=True)
        if kind in {'build-for-testing', 'test'}:
            self.plan.write_text('{}')  # xcodebuild rewrites the test plan only on these
            lane_built_from.record_plans(self.path, self.derived, started, before, succeeded=True, args=list(args))
        if kind == 'build' and not lane_built_from.builds_for_device_only(list(args)):
            lane_built_from.supersede_plans(self.derived, started)
        old = time.time() - 60  # the next build starts later than this one, as on the Mac
        for path in (self.plan, lane_built_from.record_path(self.plan)):
            if path.exists():
                os.utime(path, (old, old))


class CheckTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)

    def test_a_build_of_the_commit_the_worktree_holds_runs_and_names_it(self):
        tree = Worktree(self.temporary.name, 'heuristic-williams-1fa706')
        tree.build()
        problems, notes = lane_built_from.check(tree.plan)
        self.assertEqual(problems, [])
        self.assertTrue(any(git(tree.path, 'rev-parse', 'HEAD')[:12] in line for line in notes), notes)

    def test_a_reused_lane_folder_built_from_its_head_runs_with_a_note(self):
        # The 12-23 shape: lane-6806-cae4c71 rebuilt at e7f0d30. The desk may not make a new lane- worktree.
        probe = Worktree(self.temporary.name, 'probe')
        named = probe.commit('the commit the folder was named for')
        tree = Worktree(self.temporary.name, f'lane-6806-{named[:7]}')
        tree.build()
        problems, notes = lane_built_from.check(tree.plan)
        self.assertEqual(problems, [])
        self.assertTrue(any(f'named for {named[:7]}' in line for line in notes), notes)

    def test_a_relative_test_plan_path_names_its_worktree(self):
        tree = Worktree(self.temporary.name, 'lane-6915-desk')
        tree.build()
        here = os.getcwd()
        os.chdir(tree.path)
        try:
            problems, notes = lane_built_from.check(Path('.build/dd/Build/Products') / tree.plan.name)
        finally:
            os.chdir(here)
        self.assertEqual(problems, [])
        self.assertTrue(any('from lane-6915-desk at' in line for line in notes), notes)

    def test_a_lane_folder_holding_its_named_commit_runs(self):
        tree = Worktree(self.temporary.name, 'placeholder')
        head = git(tree.path, 'rev-parse', 'HEAD')
        renamed = tree.path.with_name(f'lane-6915-{head[:7]}')
        tree.path.rename(renamed)
        plan = renamed / '.build' / 'dd' / 'Build' / 'Products' / 'x.xctestrun'
        plan.parent.mkdir(parents=True)
        started, before = time.time(), lane_built_from.state(renamed)
        plan.write_text('{}')
        lane_built_from.record_plans(renamed, renamed / '.build' / 'dd', started, before)
        self.assertEqual(lane_built_from.check(plan)[0], [])

    def test_a_build_made_before_the_worktree_moved_to_another_commit_is_refused(self):
        tree = Worktree(self.temporary.name, 'desk-reused')
        tree.build()
        tree.commit('two')
        problems, _ = lane_built_from.check(tree.plan)
        self.assertEqual(len(problems), 1, problems)
        self.assertIn('Build again', problems[0])

    def test_uncommitted_changes_made_after_the_build_are_refused(self):
        tree = Worktree(self.temporary.name, 'desk-reused')
        tree.build()
        (tree.path / 'file.txt').write_text('edited after the build')
        problems, _ = lane_built_from.check(tree.plan)
        self.assertEqual(len(problems), 1, problems)
        self.assertIn('uncommitted', problems[0])

    def test_the_expected_commit_must_be_the_one_the_worktree_holds(self):
        tree = Worktree(self.temporary.name, 'desk-reused')
        tree.build()
        head = git(tree.path, 'rev-parse', 'HEAD')
        self.assertEqual(lane_built_from.check(tree.plan, expect=head[:9])[0], [])
        self.assertEqual(len(lane_built_from.check(tree.plan, expect='0000000')[0]), 1)

    def test_a_build_from_before_the_record_existed_runs_with_a_note(self):
        tree = Worktree(self.temporary.name, 'old-build')
        tree.plan.parent.mkdir(parents=True)
        tree.plan.write_text('{}')
        problems, notes = lane_built_from.check(tree.plan)
        self.assertEqual(problems, [])
        self.assertTrue(any('built before #6997' in line for line in notes), notes)


POOL_2 = 'B453D594-08F7-48FB-B4C9-797370558353'
OTHER = 'E74FC795-29FA-4338-8F57-99403FD32AAA'


def proc_path(udid):
    return f'/Users/USER/Library/Developer/CoreSimulator/Devices/{udid}/data/Containers/Bundle/Application/X/SpokenMarginsApp.app/SpokenMarginsApp'


class RecordBelongsToItsTestPlanTests(unittest.TestCase):
    """#7005's re-audit: a record must vouch only for the test plan its own build made."""

    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.tree = Worktree(self.temporary.name, 'desk')

    def refused(self):
        return lane_built_from.check(self.tree.plan)[0]

    def test_a_device_build_at_a_new_commit_does_not_vouch_for_the_old_test_plan(self):
        self.tree.build('build-for-testing')
        self.tree.commit('a fix')
        self.tree.build('build', ['-destination', 'generic/platform=iOS'])
        self.assertEqual(len(self.refused()), 1)

    def test_a_simulator_build_after_the_test_plan_supersedes_it(self):
        self.tree.build('build-for-testing')
        self.tree.build('build', ['-destination', 'generic/platform=iOS Simulator'])
        problems = self.refused()
        self.assertEqual(len(problems), 1, problems)
        self.assertIn('later simulator build', problems[0])

    def test_a_test_run_with_failing_tests_still_records_the_plan_it_rebuilt(self):
        self.tree.build('build-for-testing')
        self.tree.commit('another commit')
        self.tree.build('test', ['-destination', 'id=B453D594-08F7-48FB-B4C9-797370558353'])
        self.assertEqual(self.refused(), [])

    def test_a_worktree_that_changed_while_building_is_refused(self):
        started, before = time.time(), lane_built_from.state(self.tree.path)
        self.tree.plan.parent.mkdir(parents=True)
        self.tree.plan.write_text('{}')
        (self.tree.path / 'file.txt').write_text('edited during the build')
        lane_built_from.record_plans(self.tree.path, self.tree.derived, started, before)
        (self.tree.path / 'file.txt').write_text('one')  # put back: the record must still refuse
        problems = self.refused()
        self.assertEqual(len(problems), 1, problems)
        self.assertIn('changed while', problems[0])

    def test_a_new_untracked_source_after_the_build_is_refused_and_a_log_is_not(self):
        self.tree.build('build-for-testing')
        (self.tree.path / 'build.log').write_text('** TEST BUILD SUCCEEDED **')
        self.assertEqual(self.refused(), [])
        (self.tree.path / 'App').mkdir()
        (self.tree.path / 'App' / 'New.swift').write_text('struct New {}')
        self.assertEqual(len(self.refused()), 1)

    def test_a_test_plan_rebuilt_outside_the_lane_is_refused(self):
        self.tree.build('build-for-testing')
        self.tree.commit('a fix')
        self.tree.plan.write_text('{}')  # plain xcodebuild build-for-testing: new plan, no new record
        problems = self.refused()
        self.assertEqual(len(problems), 1, problems)
        self.assertIn('did not go through', problems[0])

    def test_only_physical_device_destinations_count_as_device_only(self):
        self.assertTrue(lane_built_from.builds_for_device_only(['-destination', 'generic/platform=iOS']))
        self.assertFalse(lane_built_from.builds_for_device_only(['-destination', 'generic/platform=iOS Simulator']))
        self.assertFalse(lane_built_from.builds_for_device_only(['-destination', 'platform=iOS Simulator,id=X']))
        self.assertFalse(lane_built_from.builds_for_device_only([]))


# A stand-in xcodebuild for the desk flow: build-for-testing prints a long log and writes the simulator test plan
# (FAKE_KEEP_PLAN leaves an existing one untouched, as a no-op warm rebuild might); test-without-building passes.
DESK_XCODEBUILD = r'''#!/usr/bin/env python3
import os, sys
args = sys.argv[1:]
derived = args[args.index("-derivedDataPath") + 1]
products = os.path.join(derived, "Build", "Products")
if "build-for-testing" in args:
    os.makedirs(products, exist_ok=True)
    plan = os.path.join(products, "SpokenMarginsApp_iphonesimulator27.2-arm64.xctestrun")
    for line in range(3000):
        print("CompileSwift normal arm64 /App/Sources/File%d.swift" % line)
    if not (os.environ.get("FAKE_KEEP_PLAN") and os.path.exists(plan)):
        open(plan, "w").write("{}")
    print("** TEST BUILD SUCCEEDED **")
else:
    print("Test Case '-[SpokenMarginsAppTests.ClubLookTests testLook]' passed (1.0 seconds).")
    print("Test Suite 'ClubLookTests' passed at 2026-12-25 05:00:00.000.")
    print("\t Executed 1 test, with 0 failures (0 unexpected) in 1.0 (1.0) seconds")
    print("Test Suite 'SpokenMarginsAppTests.xctest' passed at 2026-12-25 05:00:00.000.")
    print("\t Executed 1 test, with 0 failures (0 unexpected) in 1.0 (1.0) seconds")
    print("** TEST EXECUTE SUCCEEDED **")
'''


class DeskFlowTests(unittest.TestCase):
    """desk-notes.md steps 2 to 4, run through the real wrapper from the worktree root with its logs written
    there (#7005, third audit: an untracked build.log refused every desk run)."""

    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        base = Path(self.temporary.name)
        self.tree = Worktree(base, 'lane-6806-cae4c71')
        fake = base / 'xcodebuild'
        fake.write_text(DESK_XCODEBUILD)
        fake.chmod(0o755)
        self.env = {**os.environ, 'SM_LANE_XCODEBUILD': str(fake), 'SM_LANE_STATE_DIR': str(base / 'state'),
                    'SM_LANE_PACKAGE_SEED': 'off', 'SM_TEST_FINISH_GRACE_SECONDS': '1'}
        self.env.pop('SM_EXPECT_COMMIT', None)
        self.lane = f'{sys.executable} {SCRIPTS / "xcodebuild-lane"}'
        self.derived = self.tree.path / '.build' / 'dd'

    def shell(self, command, **extra):
        # POSIX sh, not zsh: the desk's redirections are the same, and Linux CI has no zsh.
        return subprocess.run(['/bin/sh', '-c', command], cwd=self.tree.path, env={**self.env, **extra},
                              capture_output=True, text=True, timeout=120).returncode

    def build(self, **extra):
        return self.shell(f"{self.lane} -project P.xcodeproj -scheme SpokenMarginsApp -derivedDataPath {self.derived} "
                          f"-destination 'generic/platform=iOS Simulator' build-for-testing > build.log 2>&1", **extra)

    def run_tests(self):
        plan = '.build/dd/Build/Products/SpokenMarginsApp_iphonesimulator27.2-arm64.xctestrun'
        return self.shell(f'{self.lane} test-without-building -xctestrun {plan} -derivedDataPath {self.derived} '
                          '-destination "id=B453D594-08F7-48FB-B4C9-797370558353" '
                          '-only-testing:SpokenMarginsAppTests/ClubLookTests/testLook > test.log 2>&1')

    def log(self, name):
        return (self.tree.path / name).read_text()

    def test_the_documented_desk_flow_runs_with_its_logs_in_the_worktree(self):
        tests = self.tree.path / 'App' / 'SpokenMarginsAppTests'
        tests.mkdir(parents=True)
        (tests / 'ClubLookTests.swift').write_text('// the one test the desk wrote (step 2)')
        self.assertEqual(self.build(), 0, self.log('build.log')[-2000:])
        self.assertIn('TEST BUILD SUCCEEDED', self.log('build.log'))
        self.assertEqual(self.run_tests(), 0, self.log('test.log'))
        self.assertIn('[lane] test plan from lane-6806-cae4c71 at', self.log('test.log'))
        self.assertEqual(self.run_tests(), 0, self.log('test.log'))  # a rerun rewrites test.log; still runs

    def test_the_desk_flow_after_a_commit_without_a_rebuild_is_refused(self):
        self.assertEqual(self.build(), 0, self.log('build.log')[-2000:])
        self.tree.commit('the next PR')
        self.assertEqual(self.run_tests(), lane_built_from.STALE_EXIT, self.log('test.log'))
        self.assertIn('Build again', self.log('test.log'))

    def test_a_warm_rebuild_that_leaves_the_plan_untouched_still_vouches_for_it(self):
        self.assertEqual(self.build(), 0, self.log('build.log')[-2000:])
        self.tree.commit('the next PR')
        old = time.time() - 120
        plan = next((self.derived / 'Build' / 'Products').glob('*.xctestrun'))
        os.utime(plan, (old, old))
        self.assertEqual(self.build(FAKE_KEEP_PLAN='1'), 0, self.log('build.log')[-2000:])
        self.assertEqual(self.run_tests(), 0, self.log('test.log'))

    def test_an_edited_source_after_the_build_is_refused(self):
        self.assertEqual(self.build(), 0, self.log('build.log')[-2000:])
        (self.tree.path / 'App').mkdir()
        (self.tree.path / 'App' / 'New.swift').write_text('struct New {}')
        self.assertEqual(self.run_tests(), lane_built_from.STALE_EXIT, self.log('test.log'))


class StaleLaunchTests(unittest.TestCase):
    def write(self, folder, name, termination, udid=POOL_2):
        path = Path(folder) / name
        body = {'procPath': proc_path(udid), 'termination': termination}
        path.write_text(json.dumps({'app_name': 'SpokenMarginsApp'}) + '\n' + json.dumps(body))
        return path

    def test_the_destination_names_the_simulator(self):
        self.assertEqual(lane_built_from.destination_udid(['-destination', f'platform=iOS Simulator,id={POOL_2.lower()}']), POOL_2)
        self.assertIsNone(lane_built_from.destination_udid(['-destination', 'platform=iOS Simulator,name=iPhone 17']))
        self.assertIsNone(lane_built_from.destination_udid(['-scheme', 'S']))

    def test_another_simulators_stale_launch_leaves_a_real_failure_a_failure(self):
        with tempfile.TemporaryDirectory() as folder:
            self.write(folder, 'SpokenMarginsApp-other.ips', {'namespace': 'DYLD', 'indicator': 'Symbol missing'}, OTHER)
            self.assertEqual(lane_built_from.stale_launches(0, POOL_2, folder), [])
            self.assertEqual(lane_built_from.stale_launches(0, None, folder), [])

    def test_a_launch_dyld_stopped_on_a_missing_symbol_is_named_as_a_stale_build(self):
        with tempfile.TemporaryDirectory() as folder:
            self.write(folder, 'SpokenMarginsApp-2026-12-24-032413.ips', {
                'namespace': 'DYLD', 'indicator': 'Symbol missing',
                'reasons': ['Symbol not found: _$s10SessionKit10TasterLinkV10ResolutionO21__derived_enum_equals']})
            self.write(folder, 'SpokenMarginsApp-2026-12-24-015421.ips', {
                'namespace': 'SIGNAL', 'indicator': 'Trace/BPT trap: 5'})
            found = lane_built_from.stale_launches(0, POOL_2, folder)
        self.assertEqual([name for name, _ in found], ['SpokenMarginsApp-2026-12-24-032413.ips'])
        self.assertIn('TasterLink', found[0][1])

    def test_reports_from_before_the_run_are_ignored(self):
        with tempfile.TemporaryDirectory() as folder:
            old = self.write(folder, 'SpokenMarginsApp-old.ips', {'namespace': 'DYLD', 'indicator': 'Symbol missing'})
            os.utime(old, (1000, 1000))
            self.assertEqual(lane_built_from.stale_launches(2000, POOL_2, folder), [])


if __name__ == '__main__':
    unittest.main()
