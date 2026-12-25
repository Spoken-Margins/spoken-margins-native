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
        self.commit('one')
        self.derived = self.path / '.build' / 'dd'
        self.plan = self.derived / 'Build' / 'Products' / 'SpokenMarginsApp_iphonesimulator.xctestrun'

    def commit(self, text):
        (self.path / 'file.txt').write_text(text)
        git(self.path, 'add', 'file.txt')
        git(self.path, 'commit', '-q', '-m', text)
        return git(self.path, 'rev-parse', 'HEAD')

    def build(self):
        self.plan.parent.mkdir(parents=True, exist_ok=True)
        self.plan.write_text('{}')
        lane_built_from.record(self.path, self.derived)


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
        plan.write_text('{}')
        lane_built_from.record(renamed, renamed / '.build' / 'dd')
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
