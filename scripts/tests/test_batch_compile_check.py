"""scripts/batch_compile_check.py: compile a batch of PRs together on origin/main (#6469).

The parsing tables hold neighbouring xcodebuild lines (with and without a column, fatal, repeated per architecture,
bare, a warning, the BUILD banner) and neighbouring PR trust records. The run tests use a real bare origin with
GitHub-style refs/pull/N/head refs and real git merges; only the build, xcodegen, the GitHub read and the disk
reading are fakes.
"""
from __future__ import annotations

import io
import json
import os
import signal
import subprocess
import sys
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import batch_compile_check as bcc  # noqa: E402

ROOT = '/w/batch-compile-1'
SAME = {'state': 'open', 'author_association': 'CONTRIBUTOR', 'head_repo': bcc.REPO_SLUG, 'base_repo': bcc.REPO_SLUG}


def run_git(cwd, *args):
    return subprocess.run(['git', '-c', 'user.name=t', '-c', 'user.email=t@t', *args], cwd=cwd, text=True,
                          capture_output=True, check=True).stdout.strip()


class ParseTests(unittest.TestCase):
    def test_error_lines_table(self):
        log = '\n'.join([
            f'{ROOT}/App/A/Tabs.swift:43:21: error: cannot find \'x\' in scope',
            f'{ROOT}/App/A/Tabs.swift:43:21: error: cannot find \'x\' in scope',   # the same error for a second arch
            f'{ROOT}/App/A/Row.swift:173: error: expected \'}}\'',
            f'{ROOT}/App/A/Bridge.h:2:10: fatal error: \'Foo.h\' file not found',
            '/elsewhere/Gen.swift:1:1: error: outside the worktree',
            'error: Build input file cannot be found: \'/x/y.swift\'',
            f'{ROOT}/App/A/Tabs.swift:50:1: warning: unused',
            '** TEST BUILD FAILED **',
        ])
        errors = bcc.parse_errors(log, ROOT)
        self.assertEqual([(e.file, e.line, e.col) for e in errors], [
            ('App/A/Tabs.swift', 43, 21), ('App/A/Row.swift', 173, None), ('App/A/Bridge.h', 2, 10),
            ('/elsewhere/Gen.swift', 1, 1), (None, None, None)])
        self.assertEqual(errors[0].where(), 'App/A/Tabs.swift:43:21')
        self.assertEqual(errors[4].message, "Build input file cannot be found: '/x/y.swift'")

    def test_empty_log_has_no_errors_and_no_final_line(self):
        self.assertEqual(bcc.parse_errors('', ROOT), [])
        self.assertIsNone(bcc.final_build_line(''))
        self.assertFalse(bcc.build_succeeded(0, ''))

    def test_final_line_is_the_last_banner(self):
        log = '** BUILD FAILED **\nmore\n** TEST BUILD SUCCEEDED **\n'
        self.assertEqual(bcc.final_build_line(log), '** TEST BUILD SUCCEEDED **')
        self.assertTrue(bcc.build_succeeded(0, log))
        self.assertFalse(bcc.build_succeeded(65, log))
        self.assertFalse(bcc.build_succeeded(0, '** TEST BUILD FAILED **'))


class AttributionTests(unittest.TestCase):
    def test_error_in_a_file_two_prs_touch_names_both(self):
        error = bcc.BuildError('App/A/Shared.swift', 3, 1, 'boom')
        files = {10: ['App/A/Shared.swift'], 11: ['README.md'], 12: ['App/A/Shared.swift', 'App/B.swift']}
        self.assertEqual(bcc.attribute([error], files), {error: bcc.Match((10, 12), 'path')})

    def test_same_file_name_when_no_exact_path_is_marked_weaker(self):
        error = bcc.BuildError('/elsewhere/Gen.swift', 1, 1, 'x')
        self.assertEqual(bcc.attribute([error], {7: ['App/Gen.swift'], 8: ['App/Other.swift']}),
                         {error: bcc.Match((7,), 'name')})

    def test_no_file_or_no_match_is_unattributed(self):
        bare = bcc.BuildError(None, None, None, 'linker')
        lone = bcc.BuildError('App/Main.swift', 1, 1, 'x')
        self.assertEqual(bcc.attribute([bare, lone], {1: ['App/B.swift']}),
                         {bare: bcc.Match((), ''), lone: bcc.Match((), '')})

    def test_bisect_set(self):
        self.assertEqual(bcc.bisect_set([5, 6, 7, 8], [6, 8]), [5, 7])
        self.assertEqual(bcc.bisect_set([5, 6], []), [])         # no suspect: nothing new to learn
        self.assertEqual(bcc.bisect_set([5, 6], [5, 6]), [])

    def test_disk_floor(self):
        self.assertTrue(bcc.disk_ok(15 * bcc.GB, 15))
        self.assertFalse(bcc.disk_ok(15 * bcc.GB - 1, 15))
        self.assertTrue(bcc.disk_ok(2 * bcc.GB, 1.5))

    def test_table_has_one_line_per_pr_and_counts_the_unchecked(self):
        report = bcc.Report(base='abcdef0123456', results={
            1: bcc.PRResult(1, bcc.COMPILES),
            22: bcc.PRResult(22, bcc.LIKELY + ' (touches A.swift)', 'A.swift:3:1 boom', errors=['A.swift:3:1 boom', 'B.swift:1 x']),
            333: bcc.PRResult(333, bcc.CONFLICTS, 'project.yml')})
        report.builds.append(bcc.BuildRun([1, 22], False, 164.2, '** TEST BUILD FAILED **', 'artifacts/x.log'))
        text = bcc.render_table(report)
        self.assertIn('#1    COMPILES IN THE SET', text)
        self.assertIn('#22   LIKELY BREAKS (touches A.swift)  A.swift:3:1 boom', text)
        self.assertIn('also B.swift:1 x', text)
        self.assertIn('#333  CONFLICTS  project.yml', text)
        self.assertIn('1 PRs not checked: #333', text)
        self.assertIn('Builds: 1, 164 s', text)


class TrustTests(unittest.TestCase):
    def test_trust_table(self):
        fork = dict(SAME, head_repo='someone/spoken-margins-native')
        cases = [
            (SAME, None),                                                          # the App's PRs: CONTRIBUTOR, same repo
            (dict(SAME, author_association='OWNER'), None),
            (dict(SAME, head_repo=bcc.REPO_SLUG.lower()), None),                   # GitHub names are case-insensitive
            (fork, 'untrusted'),
            (dict(fork, author_association='COLLABORATOR'), 'untrusted'),          # a fork is refused whoever wrote it
            (dict(SAME, head_repo=None), 'untrusted'),                             # a deleted fork
            (dict(SAME, state='closed'), 'not open'),
            ({}, 'not open'),
        ]
        for info, want in cases:
            with self.subTest(info=info):
                reason = bcc.untrusted_reason(info)
                if want is None:
                    self.assertIsNone(reason)
                else:
                    self.assertTrue(reason and reason.startswith(want), reason)


class FakeProc:
    def __init__(self, returncode, interrupt=False, on_signal=None):
        self.returncode, self.interrupt, self.on_signal = returncode, interrupt, on_signal
        self.signals, self.waits = [], 0

    def wait(self, timeout=None):
        self.waits += 1
        if self.interrupt and self.waits == 1:
            raise KeyboardInterrupt
        return self.returncode

    def send_signal(self, signum):
        self.signals.append(signum)
        if self.on_signal:
            self.on_signal()

    def kill(self):
        self.signals.append('kill')


class FakeRun:
    """Real git; a fake build whose log comes from `logs` in turn, a fake xcodegen, a fake GitHub PR read."""

    def __init__(self, logs, infos=None):
        self.logs = list(logs)
        self.infos = infos or {}
        self.builds, self.xcodegen, self.procs, self.log_paths = [], 0, [], []

    def popen(self, cmd, cwd=None, stdout=None, stderr=None):
        assert cmd[0] == 'fake-build', cmd
        self.log_paths.append(stdout.name)
        text = self.logs.pop(0)
        self.builds.append(sorted(p.name for p in Path(cwd).iterdir() if p.name.startswith('pr') and p.suffix == '.swift'))
        if text == 'INTERRUPT':
            dd = Path(cwd, '.build', 'dd')
            dd.mkdir(parents=True)
            proc = FakeProc(0, interrupt=True, on_signal=lambda: self.__dict__.setdefault('dd_at_signal', dd.exists()))
        else:
            stdout.write(text.replace('ROOT', cwd))
            stdout.flush()
            proc = FakeProc(0 if 'SUCCEEDED' in text else 65)
        self.procs.append(proc)
        return proc

    def __call__(self, cmd, cwd=None):
        if cmd[0] == 'fake-xcodegen':
            self.xcodegen += 1
            Path(cwd, 'SpokenMarginsNative.xcodeproj', 'project.pbxproj').write_text('regenerated\n')
            return subprocess.CompletedProcess(cmd, 0, '', '')
        if cmd[:2] == ['gh', 'api']:
            number = int(cmd[2].rsplit('/', 1)[1])
            return subprocess.CompletedProcess(cmd, 0, json.dumps(self.infos.get(number, SAME)), '')
        return bcc.default_runner(cmd, cwd=cwd)


class RunTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        root = Path(self.tmp.name)
        self.bare, self.clone = root / 'origin.git', root / 'clone'
        run_git(root, 'init', '-q', '--bare', '-b', 'main', str(self.bare))
        run_git(root, 'clone', '-q', str(self.bare), str(self.clone))
        run_git(self.clone, 'checkout', '-q', '-b', 'main')
        self.write('shared.txt', 'one\ntwo\nthree\n')
        self.write('project.yml', 'name: x\n')
        self.write('SpokenMarginsNative.xcodeproj/project.pbxproj', 'committed\n')
        run_git(self.clone, 'add', '-A')
        run_git(self.clone, 'commit', '-qm', 'base')
        run_git(self.clone, 'push', '-q', 'origin', 'main')
        self.base = run_git(self.clone, 'rev-parse', 'HEAD')
        self.lines = []

    def write(self, name, text):
        path = self.clone / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)

    def pr(self, number, files):
        run_git(self.clone, 'checkout', '-q', '-B', f'b{number}', self.base)
        for name, text in files.items():
            self.write(name, text)
        run_git(self.clone, 'add', '-A')
        run_git(self.clone, 'commit', '-qm', f'pr {number}')
        run_git(self.clone, 'push', '-q', 'origin', f'HEAD:refs/pull/{number}/head')
        run_git(self.clone, 'checkout', '-q', 'main')

    def tools(self, fake, free=100 * bcc.GB):
        return bcc.Tools(run=fake, popen=getattr(fake, 'popen', None), build_command=('fake-build',),
                         xcodegen_command=('fake-xcodegen',), free_bytes=lambda _path: free, log=self.lines.append)

    def worktrees(self):
        return run_git(self.clone, 'worktree', 'list', '--porcelain').count('worktree ')

    def test_a_conflict_is_skipped_and_the_run_carries_on_but_does_not_pass(self):
        self.pr(1, {'shared.txt': 'one\nTWO by 1\nthree\n', 'pr1.swift': 'a'})
        self.pr(2, {'shared.txt': 'one\nTWO by 2\nthree\n', 'pr2.swift': 'b'})
        self.pr(3, {'pr3.swift': 'c'})
        fake = FakeRun(['** TEST BUILD SUCCEEDED **\n'])
        report = bcc.check([1, 2, 3], cwd=self.clone, tools=self.tools(fake), stamp='t')
        verdicts = {n: r.verdict for n, r in report.results.items()}
        self.assertEqual(verdicts, {1: bcc.COMPILES, 2: bcc.CONFLICTS, 3: bcc.COMPILES})
        self.assertEqual(report.results[2].detail, 'shared.txt')
        self.assertEqual(fake.builds, [['pr1.swift', 'pr3.swift']])
        self.assertEqual(report.exit_code(), 1, 'a requested PR was not checked')
        self.assertIn('1 PRs not checked: #2', bcc.render_table(report))
        self.assertEqual(report.base, self.base)
        self.assertEqual(self.worktrees(), 1, 'the throwaway worktree is removed')
        self.assertEqual(run_git(self.clone, 'branch', '--show-current'), 'main')
        self.assertEqual(run_git(self.clone, 'status', '--porcelain', '--untracked-files=no'), '')

    def test_all_compiling_exits_zero_and_logs_carry_the_pid(self):
        self.pr(1, {'pr1.swift': 'a'})
        fake = FakeRun(['** TEST BUILD SUCCEEDED **\n'])
        report = bcc.check([1], cwd=self.clone, tools=self.tools(fake), stamp='t')
        self.assertEqual(report.exit_code(), 0)
        self.assertIn(f't-{os.getpid()}-build1.log', fake.log_paths[0])

    def test_callers_fetch_head_is_untouched(self):
        self.pr(1, {'pr1.swift': 'a'})
        fetch_head = Path(run_git(self.clone, 'rev-parse', '--git-path', 'FETCH_HEAD'))
        fetch_head = fetch_head if fetch_head.is_absolute() else self.clone / fetch_head
        fetch_head.write_text('sentinel\n')
        bcc.check([1], cwd=self.clone, tools=self.tools(FakeRun(['** TEST BUILD SUCCEEDED **\n'])), stamp='t')
        self.assertEqual(fetch_head.read_text(), 'sentinel\n')

    def test_two_prs_touching_the_error_file_are_likely_and_bisect_clears_the_rest(self):
        self.pr(1, {'App/Shared.swift': 'by 1', 'pr1.swift': 'a'})
        self.pr(2, {'pr2.swift': 'b'})
        self.pr(3, {'App/Shared.swift': 'by 1', 'pr3.swift': 'c'})   # the same change, so no conflict
        fake = FakeRun(['ROOT/App/Shared.swift:4:2: error: no member\n** TEST BUILD FAILED **\n',
                        '** TEST BUILD SUCCEEDED **\n'])
        report = bcc.check([1, 2, 3], cwd=self.clone, tools=self.tools(fake), bisect=True, stamp='t')
        for n in (1, 3):
            self.assertEqual(report.results[n].verdict, 'LIKELY BREAKS (touches App/Shared.swift)')
        self.assertEqual(report.results[1].detail, 'App/Shared.swift:4:2 no member')
        self.assertEqual(report.results[2].verdict, bcc.COMPILES)
        self.assertEqual(fake.builds, [['pr1.swift', 'pr2.swift', 'pr3.swift'], ['pr2.swift']])
        self.assertEqual(report.exit_code(), 1)
        self.assertEqual(self.worktrees(), 1)

    def test_a_lone_suspect_is_proved_when_the_rest_builds(self):
        self.pr(1, {'pr1.swift': 'a'})
        self.pr(2, {'pr2.swift': 'b'})
        fake = FakeRun(['ROOT/pr1.swift:1:1: error: x\n** TEST BUILD FAILED **\n', '** TEST BUILD SUCCEEDED **\n'])
        report = bcc.check([1, 2], cwd=self.clone, tools=self.tools(fake), bisect=True, stamp='t')
        self.assertEqual(report.results[1].verdict, bcc.BREAKS)
        self.assertEqual(report.results[2].verdict, bcc.COMPILES)

    def test_a_single_pr_that_fails_is_proved(self):
        self.pr(1, {'pr1.swift': 'a'})
        fake = FakeRun(['ROOT/Other.swift:1:1: error: x\n** TEST BUILD FAILED **\n'])
        report = bcc.check([1], cwd=self.clone, tools=self.tools(fake), stamp='t')
        self.assertEqual(report.results[1].verdict, bcc.BREAKS)
        self.assertEqual(report.results[1].detail, 'Other.swift:1:1 x')

    def test_without_bisect_the_others_are_not_shown(self):
        self.pr(1, {'pr1.swift': 'a'})
        self.pr(2, {'pr2.swift': 'b'})
        fake = FakeRun(['ROOT/pr1.swift:1:1: error: x\n** TEST BUILD FAILED **\n'])
        report = bcc.check([1, 2], cwd=self.clone, tools=self.tools(fake), stamp='t')
        self.assertTrue(report.results[1].verdict.startswith(bcc.LIKELY))
        self.assertEqual(report.results[2].verdict, bcc.UNKNOWN)
        self.assertEqual(len(fake.builds), 1)

    def test_bisect_stops_at_the_build_cap(self):
        for n in (1, 2, 3, 4):
            self.pr(n, {f'pr{n}.swift': str(n)})
        fake = FakeRun([f'ROOT/pr{n}.swift:1:1: error: x\n** TEST BUILD FAILED **\n' for n in (1, 2, 3, 4)])
        report = bcc.check([1, 2, 3, 4], cwd=self.clone, tools=self.tools(fake), bisect=True, stamp='t')
        self.assertEqual(len(report.builds), bcc.MAX_BUILDS)
        self.assertEqual([report.results[n].verdict.startswith(bcc.LIKELY) for n in (1, 2, 3, 4)], [True] * 3 + [False])
        self.assertEqual(report.results[4].verdict, bcc.UNKNOWN)

    def test_project_yml_change_runs_xcodegen_and_says_it_differed(self):
        self.pr(1, {'project.yml': 'name: y\n'})
        fake = FakeRun(['** TEST BUILD SUCCEEDED **\n'])
        report = bcc.check([1], cwd=self.clone, tools=self.tools(fake), stamp='t')
        self.assertEqual(fake.xcodegen, 1)
        self.assertIn('differed', report.xcodegen)
        self.assertEqual(self.worktrees(), 1)

    def test_no_project_change_no_xcodegen(self):
        self.pr(1, {'pr1.swift': 'a'})
        fake = FakeRun(['** TEST BUILD SUCCEEDED **\n'])
        report = bcc.check([1], cwd=self.clone, tools=self.tools(fake), stamp='t')
        self.assertEqual(fake.xcodegen, 0)
        self.assertIsNone(report.xcodegen)

    def test_disk_floor_stops_before_any_worktree_and_exits_two(self):
        self.pr(1, {'pr1.swift': 'a'})
        fake = FakeRun([])
        report = bcc.check([1], cwd=self.clone, tools=self.tools(fake, free=10 * bcc.GB), stamp='t')
        self.assertIn('under the 15 GB floor', report.stopped)
        self.assertEqual(fake.builds, [])
        self.assertEqual(report.exit_code(), 2)
        self.assertEqual(self.worktrees(), 1)

    def test_nothing_merged_exits_one_not_two(self):
        fake = FakeRun([])
        report = bcc.check([98, 99], cwd=self.clone, tools=self.tools(fake), stamp='t')
        self.assertIn('no PR merged cleanly', report.stopped)
        self.assertEqual(report.exit_code(), 1)
        self.assertEqual(self.worktrees(), 1)

    def test_a_missing_pr_head_is_not_included_and_fails_the_run(self):
        self.pr(1, {'pr1.swift': 'a'})
        fake = FakeRun(['** TEST BUILD SUCCEEDED **\n'])
        report = bcc.check([1, 99], cwd=self.clone, tools=self.tools(fake), stamp='t')
        self.assertEqual(report.results[99].verdict, bcc.NOT_INCLUDED)
        self.assertEqual(report.results[1].verdict, bcc.COMPILES)
        self.assertEqual(report.exit_code(), 1)

    def test_a_fork_pr_is_never_fetched_or_built_unless_allowed(self):
        self.pr(1, {'pr1.swift': 'a'})
        self.pr(2, {'pr2.swift': 'b'})
        fork = dict(SAME, head_repo='stranger/spoken-margins-native', author_association='NONE')
        fake = FakeRun(['** TEST BUILD SUCCEEDED **\n'], infos={2: fork})
        report = bcc.check([1, 2], cwd=self.clone, tools=self.tools(fake), stamp='t')
        self.assertEqual(report.results[2].verdict, bcc.NOT_INCLUDED)
        self.assertIn('untrusted', report.results[2].detail)
        self.assertEqual(report.results[2].sha, '', 'its head was never fetched')
        self.assertEqual(fake.builds, [['pr1.swift']])
        self.assertEqual(report.exit_code(), 1)
        self.assertTrue(any('#2 not included' in line for line in self.lines))
        fake = FakeRun(['** TEST BUILD SUCCEEDED **\n'], infos={2: fork})
        report = bcc.check([1, 2], cwd=self.clone, tools=self.tools(fake), stamp='u', allow_untrusted=True)
        self.assertEqual(fake.builds, [['pr1.swift', 'pr2.swift']])
        self.assertEqual(report.exit_code(), 0)

    def test_a_closed_pr_is_not_built_even_with_allow_untrusted(self):
        self.pr(1, {'pr1.swift': 'a'})
        fake = FakeRun([], infos={1: dict(SAME, state='closed')})
        report = bcc.check([1], cwd=self.clone, tools=self.tools(fake), stamp='t', allow_untrusted=True)
        self.assertEqual(report.results[1].verdict, bcc.NOT_INCLUDED)
        self.assertEqual(fake.builds, [])

    def test_clean_up_never_reaches_the_checkout_above_a_broken_worktree(self):
        worktree = self.clone / '.claude' / 'worktrees' / 'batch-compile-x'
        run_git(self.clone, 'worktree', 'add', '-q', '--detach', str(worktree), self.base)
        (worktree / '.git').unlink()                      # git in it now finds the clone above
        (worktree / '.build').mkdir()
        self.write('shared.txt', 'owner edit, not committed\n')
        bcc.remove_worktree(self.tools(FakeRun([])), self.clone, worktree)
        self.assertEqual((self.clone / 'shared.txt').read_text(), 'owner edit, not committed\n')
        self.assertTrue((worktree / '.build').exists(), 'nothing deleted when git is not in the worktree')
        self.assertTrue(any(line.startswith('!!! NOT RUNNING') for line in self.lines))

    def test_interrupt_stops_the_build_before_deleting_its_derived_data(self):
        self.pr(1, {'pr1.swift': 'a'})
        fake = FakeRun(['INTERRUPT'])
        with self.assertRaises(KeyboardInterrupt):
            bcc.check([1], cwd=self.clone, tools=self.tools(fake), stamp='t')
        self.assertEqual(fake.procs[0].signals, [signal.SIGTERM])
        self.assertEqual(fake.procs[0].waits, 2, 'waited for the build to stop')
        self.assertTrue(fake.dd_at_signal, 'DerivedData still there when the build was told to stop')
        self.assertEqual(self.worktrees(), 1)

    def test_a_build_that_ignores_sigterm_is_killed(self):
        class Stubborn(FakeProc):
            def wait(self, timeout=None):
                self.waits += 1
                if self.waits == 1:
                    raise KeyboardInterrupt
                if timeout is not None:
                    raise subprocess.TimeoutExpired('build', timeout)
                return -9
        proc = Stubborn(0)
        with self.assertRaises(KeyboardInterrupt):
            bcc.wait_build(self.tools(FakeRun([])), proc)
        self.assertEqual(proc.signals, [signal.SIGTERM, 'kill'])


class MainTests(unittest.TestCase):
    def test_a_stop_reason_goes_to_stderr_too(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        run_git(tmp.name, 'init', '-q')
        tools = bcc.Tools(run=FakeRun([]), free_bytes=lambda _path: 0, log=lambda _t: None)
        out, err = io.StringIO(), io.StringIO()
        cwd = os.getcwd()
        os.chdir(tmp.name)
        try:
            with redirect_stdout(out), redirect_stderr(err):
                code = bcc.main(['1'], tools=tools)
        finally:
            os.chdir(cwd)
        self.assertEqual(code, 2)
        self.assertIn('under the 15 GB floor', out.getvalue())
        self.assertIn('Stopped: ', err.getvalue())


if __name__ == '__main__':
    unittest.main()
