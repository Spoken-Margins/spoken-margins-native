#!/usr/bin/env python3
"""Compile a batch of open pull requests together on top of origin/main, once, on this Mac (#6469).

An optional tool for a session about to arm several PRs that nobody compiled. It is not a CI step, not a per-PR
check and not a required status (owner, 2026-12-18). Since the per-PR app build went (#4572, #4573) the merge
queue's `hosted app: build (no tests)` is the first place an app PR compiles; on 2026-12-18 two armed PRs that did
not compile cost 22 failed merge-group runs. One local build of the whole batch takes about three minutes.

  scripts/batch_compile_check.py 6465 6452 6460      these PRs
  scripts/batch_compile_check.py --armed              every open PR labelled `automerge`
  scripts/batch_compile_check.py --bisect 6465 6452   on a failure, build once more without the likely culprits
  scripts/batch_compile_check.py --json ...           machine-readable report

What it does:
  1. Refuses to start when the disk has less than --min-free-gb free (default 15).
  2. Fetches origin/main and makes a throwaway worktree on a detached HEAD at it, under the main checkout's
     git-ignored .claude/worktrees/. Your checkout, branch, index and stash are never touched.
  3. Merges each PR head in turn. A PR that conflicts is recorded, its merge aborted, and the run carries on.
  4. If project.yml changed, runs `xcodegen generate` and says whether the committed project differed.
  5. Runs ONE `build-for-testing` for the generic iOS Simulator through scripts/xcodebuild-lane. The full log goes
     to artifacts/batch-compile/; only `error:` lines and the final BUILD line are read back.
  6. On a failure, names the PR(s) whose diff touches each error's file as the likely culprit. With --bisect
     (at most 3 builds in all) it drops the culprits and builds the rest to say whether they compile.
  7. Removes the throwaway worktree, also on a failure or Ctrl-C.

What it shows: whether these PRs compile together, on this Mac's Xcode. Not behaviour, not tests, and not that the
hosted runner's Xcode agrees. It never boots a simulator and never runs a test.

It changes nothing on GitHub: no labels, no comments, no pushes. It only reads PR heads and the automerge list.

Exit 0 when every included PR compiles; 1 when the build failed (or nothing was included); 2 when it could not start.
Stdlib only.
"""
from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import time
from dataclasses import dataclass, field
from pathlib import Path
from typing import Callable, Dict, List, Optional, Sequence, Tuple

SCRIPTS = Path(__file__).resolve().parent
REPO_SLUG = 'Spoken-Margins/spoken-margins-native'
DEFAULT_FLOOR_GB = 15.0
MAX_BUILDS = 3   # hard cap: the first build plus at most two bisect builds
GB = 1000 ** 3
GIT_ID = ['-c', 'user.name=batch-compile-check', '-c', 'user.email=batch-compile-check@localhost']
BUILD_ARGS = ['-project', 'SpokenMarginsNative.xcodeproj', '-scheme', 'SpokenMarginsApp',
              '-destination', 'generic/platform=iOS Simulator']

COMPILES = 'COMPILES IN THE SET'
BREAKS = 'BREAKS THE BUILD'
CONFLICTS = 'CONFLICTS'
NOT_INCLUDED = 'NOT INCLUDED'
UNKNOWN = 'NOT SHOWN (the set did not build)'

# /abs/path/File.swift:43:21: error: message   (clang and swiftc; the column is optional)
LOCATED_ERROR = re.compile(r'^(?P<file>/[^:\n]+?):(?P<line>\d+)(?::(?P<col>\d+))?:\s*(?:fatal )?error:\s*(?P<msg>.*\S)\s*$')
BARE_ERROR = re.compile(r'^(?:[^:\n]*:\s*)?error:\s*(?P<msg>.*\S)\s*$')
FINAL_LINE = re.compile(r'^\*\* [A-Z -]*(?:SUCCEEDED|FAILED|INTERRUPTED) \*\*\s*$')


# ---------------------------------------------------------------- pure logic (scripts/tests/test_batch_compile_check.py)

@dataclass(frozen=True)
class BuildError:
    file: Optional[str]   # relative to the worktree when it is inside it, else as printed; None for a bare error
    line: Optional[int]
    col: Optional[int]
    message: str

    def where(self) -> str:
        if not self.file:
            return '(no file)'
        return f'{self.file}:{self.line}' + (f':{self.col}' if self.col else '')


def parse_errors(log_text: str, root: Optional[str] = None) -> List[BuildError]:
    """Distinct `error:` lines of an xcodebuild log, in first-seen order. Paths under `root` become relative."""
    prefix = (str(root).rstrip('/') + '/') if root else None
    seen, errors = set(), []
    for raw in log_text.splitlines():
        line = raw.strip()
        match = LOCATED_ERROR.match(line)
        if match:
            path = match['file']
            if prefix and path.startswith(prefix):
                path = path[len(prefix):]
            error = BuildError(path, int(match['line']), int(match['col']) if match['col'] else None, match['msg'])
        else:
            bare = BARE_ERROR.match(line)
            if not bare or line.startswith('**'):
                continue
            error = BuildError(None, None, None, bare['msg'])
        if error not in seen:
            seen.add(error)
            errors.append(error)
    return errors


def final_build_line(log_text: str) -> Optional[str]:
    """The last `** ... SUCCEEDED/FAILED **` line, or None when the build never printed one."""
    found = None
    for raw in log_text.splitlines():
        if FINAL_LINE.match(raw.strip()):
            found = raw.strip()
    return found


def build_succeeded(returncode: int, log_text: str) -> bool:
    last = final_build_line(log_text)
    return returncode == 0 and bool(last) and 'SUCCEEDED' in last


def attribute(errors: Sequence[BuildError], pr_files: Dict[int, Sequence[str]]) -> Dict[BuildError, List[int]]:
    """Each error to every PR whose diff touches its file: the exact path first, else the same file name."""
    result = {}
    for error in errors:
        if not error.file:
            result[error] = []
            continue
        exact = sorted(n for n, files in pr_files.items() if error.file in files)
        if not exact:
            name = os.path.basename(error.file)
            exact = sorted(n for n, files in pr_files.items() if any(os.path.basename(f) == name for f in files))
        result[error] = exact
    return result


def culprits(attribution: Dict[BuildError, List[int]]) -> List[int]:
    return sorted({n for prs in attribution.values() for n in prs})


def bisect_set(included: Sequence[int], suspects: Sequence[int]) -> List[int]:
    """The PRs to build next: the included ones without the suspects, in their order. Empty means nothing to try."""
    drop = set(suspects)
    if not drop:
        return []
    return [n for n in included if n not in drop]


def disk_ok(free_bytes: int, floor_gb: float) -> bool:
    return free_bytes >= floor_gb * GB


@dataclass
class PRResult:
    number: int
    verdict: str = NOT_INCLUDED
    detail: str = ''
    sha: str = ''
    errors: List[str] = field(default_factory=list)


@dataclass
class BuildRun:
    prs: List[int]
    succeeded: bool
    seconds: float
    final_line: Optional[str]
    log: str
    errors: List[BuildError] = field(default_factory=list)


@dataclass
class Report:
    base: str = ''
    results: Dict[int, PRResult] = field(default_factory=dict)
    builds: List[BuildRun] = field(default_factory=list)
    xcodegen: Optional[str] = None
    unattributed: List[str] = field(default_factory=list)
    stopped: Optional[str] = None

    def ok(self) -> bool:
        included = [r for r in self.results.values() if r.verdict not in (CONFLICTS, NOT_INCLUDED)]
        return bool(included) and all(r.verdict == COMPILES for r in included) and not self.stopped

    def as_json(self) -> dict:
        return {
            'base': self.base,
            'ok': self.ok(),
            'stopped': self.stopped,
            'xcodegen': self.xcodegen,
            'prs': [vars(r) for r in self.results.values()],
            'builds': [{'prs': b.prs, 'succeeded': b.succeeded, 'seconds': round(b.seconds, 1),
                        'final_line': b.final_line, 'log': b.log,
                        'errors': [e.where() + ': ' + e.message for e in b.errors]} for b in self.builds],
            'unattributed_errors': self.unattributed,
        }


def apply_build(report: Report, run: BuildRun, pr_files: Dict[int, Sequence[str]]) -> List[int]:
    """Set verdicts from one build of `run.prs`; returns the likely culprits (empty when it built or none matched)."""
    if run.succeeded:
        for n in run.prs:
            report.results[n].verdict, report.results[n].detail = COMPILES, ''
        return []
    files = {n: pr_files.get(n, ()) for n in run.prs}
    attribution = attribute(run.errors, files)
    for error, prs in attribution.items():
        text = f'{error.where()} {error.message}'
        if not prs:
            if text not in report.unattributed:
                report.unattributed.append(text)
        for n in prs:
            result = report.results[n]
            result.verdict = BREAKS
            if text not in result.errors:
                result.errors.append(text)
            result.detail = result.errors[0]
    for n in run.prs:
        if report.results[n].verdict != BREAKS:
            report.results[n].verdict, report.results[n].detail = UNKNOWN, ''
    return culprits(attribution)


def render_table(report: Report) -> str:
    lines = [f'Base: origin/main {report.base[:9]}' if report.base else 'Base: origin/main']
    width = max([len(str(n)) for n in report.results] + [1])
    for result in report.results.values():
        detail = f'  {result.detail}' if result.detail else ''
        lines.append(f'#{result.number:<{width}}  {result.verdict}{detail}')
        for extra in result.errors[1:]:
            lines.append(f' {"":<{width}}   also {extra}')
    if report.unattributed:
        lines.append('Errors in files no PR in the set touches (main, or one PR changing what another uses):')
        lines.extend(f'  {text}' for text in report.unattributed)
    if report.xcodegen:
        lines.append(f'xcodegen: {report.xcodegen}')
    if report.stopped:
        lines.append(f'Stopped: {report.stopped}')
    total = sum(b.seconds for b in report.builds)
    lines.append(f'Builds: {len(report.builds)}, {total:.0f} s'
                 + ''.join(f'\n  {b.final_line or "no BUILD line"} ({len(b.prs)} PRs, {b.seconds:.0f} s) log: {b.log}'
                           for b in report.builds))
    return '\n'.join(lines)


# ---------------------------------------------------------------- the run (git is real; gh, xcodegen and the build injectable)

Runner = Callable[..., subprocess.CompletedProcess]


def default_runner(cmd, cwd=None, stdout_path=None):
    if stdout_path:
        with open(stdout_path, 'w') as handle:
            return subprocess.run(cmd, cwd=cwd, stdout=handle, stderr=subprocess.STDOUT, text=True)
    return subprocess.run(cmd, cwd=cwd, capture_output=True, text=True)


@dataclass
class Tools:
    run: Runner = default_runner
    build_command: Sequence[str] = (str(SCRIPTS / 'xcodebuild-lane'),)
    xcodegen_command: Sequence[str] = ('xcodegen', 'generate')
    free_bytes: Callable[[Path], int] = lambda path: shutil.disk_usage(path).free
    clock: Callable[[], float] = time.monotonic
    log: Callable[[str], None] = lambda text: print(text, file=sys.stderr, flush=True)


def git(tools: Tools, cwd, *args) -> subprocess.CompletedProcess:
    return tools.run(['git', *GIT_ID, *args], cwd=str(cwd))


def armed_prs(tools: Tools) -> List[int]:
    done = tools.run(['gh', 'pr', 'list', '--repo', REPO_SLUG, '--state', 'open', '--label', 'automerge',
                      '--limit', '200', '--json', 'number', '--jq', '.[].number'])
    if done.returncode != 0:
        raise RuntimeError(f'gh pr list failed: {done.stderr.strip()[:200]}')
    return sorted(int(n) for n in done.stdout.split())


def main_checkout(tools: Tools, cwd) -> Path:
    common = git(tools, cwd, 'rev-parse', '--path-format=absolute', '--git-common-dir')
    if common.returncode != 0:
        raise RuntimeError('not inside a git checkout')
    return Path(common.stdout.strip()).parent


def merge_prs(tools: Tools, worktree: Path, base: str, prs: Sequence[int], report: Report,
              pr_files: Dict[int, List[str]]) -> List[int]:
    """Merge each PR head onto HEAD in turn; a conflict is recorded and aborted, never fatal. Returns those merged."""
    merged = []
    for n in prs:
        result = report.results[n]
        fetched = git(tools, worktree, 'fetch', '-q', 'origin', f'pull/{n}/head')
        if fetched.returncode != 0:
            result.verdict, result.detail = NOT_INCLUDED, f'could not fetch its head: {fetched.stderr.strip()[:120]}'
            continue
        sha = git(tools, worktree, 'rev-parse', 'FETCH_HEAD').stdout.strip()
        result.sha = sha
        if n not in pr_files:
            diff = git(tools, worktree, 'diff', '--name-only', f'{base}...{sha}')
            pr_files[n] = [p for p in diff.stdout.splitlines() if p.strip()]
        done = git(tools, worktree, 'merge', '--no-edit', '--no-ff', '-q', sha)
        if done.returncode != 0:
            unmerged = git(tools, worktree, 'diff', '--name-only', '--diff-filter=U').stdout.split()
            git(tools, worktree, 'merge', '--abort')
            result.verdict = CONFLICTS
            result.detail = ', '.join(unmerged[:3]) + (' ...' if len(unmerged) > 3 else '') if unmerged else \
                done.stderr.strip().splitlines()[-1][:120] if done.stderr.strip() else 'merge failed'
            continue
        result.verdict = UNKNOWN
        merged.append(n)
    return merged


def regenerate_project(tools: Tools, worktree: Path, base: str) -> Optional[str]:
    if git(tools, worktree, 'diff', '--quiet', base, 'HEAD', '--', 'project.yml').returncode == 0:
        return None
    done = tools.run(list(tools.xcodegen_command), cwd=str(worktree))
    if done.returncode != 0:
        return f'xcodegen generate failed: {(done.stderr or done.stdout).strip()[-200:]}'
    differs = git(tools, worktree, 'status', '--porcelain', '--', 'SpokenMarginsNative.xcodeproj').stdout.strip()
    return ('ran; the committed project differed from the generated one (a PR left project.yml and the '
            '.xcodeproj out of step, or two PRs merged into a project that needs regenerating)' if differs
            else 'ran; the committed project matched')


def build(tools: Tools, worktree: Path, prs: List[int], log_path: Path) -> BuildRun:
    log_path.parent.mkdir(parents=True, exist_ok=True)
    cmd = [*tools.build_command, *BUILD_ARGS, '-derivedDataPath', str(worktree / '.build' / 'dd'), 'build-for-testing']
    tools.log(f'Building {len(prs)} PRs; log: {log_path}')
    start = tools.clock()
    done = tools.run(cmd, cwd=str(worktree), stdout_path=str(log_path))
    seconds = tools.clock() - start
    text = log_path.read_text(errors='replace') if log_path.exists() else ''
    return BuildRun(list(prs), build_succeeded(done.returncode, text), seconds, final_build_line(text), str(log_path),
                    parse_errors(text, str(worktree)))


def remove_worktree(tools: Tools, checkout: Path, worktree: Path) -> None:
    if not worktree.exists():
        return
    shutil.rmtree(worktree / '.build', ignore_errors=True)
    git(tools, worktree, 'merge', '--abort')          # a no-op unless interrupted mid-merge
    git(tools, worktree, 'reset', '-q', '--hard')     # the tool's own detached worktree: drops xcodegen's output
    done = git(tools, checkout, 'worktree', 'remove', str(worktree))
    if done.returncode != 0:
        tools.log(f'Could not remove the throwaway worktree {worktree}: {done.stderr.strip()[:200]}')


def check(prs: Sequence[int], *, cwd, tools: Tools, floor_gb: float = DEFAULT_FLOOR_GB, bisect: bool = False,
          max_builds: int = MAX_BUILDS, stamp: Optional[str] = None,
          pr_files: Optional[Dict[int, List[str]]] = None) -> Report:
    report = Report(results={n: PRResult(n) for n in dict.fromkeys(prs)})
    checkout = main_checkout(tools, cwd)
    free = tools.free_bytes(checkout)
    if not disk_ok(free, floor_gb):
        report.stopped = f'{free / GB:.1f} GB free, under the {floor_gb:g} GB floor; nothing was built'
        return report
    if not report.results:
        report.stopped = 'no PRs to check'
        return report
    if git(tools, checkout, 'fetch', '-q', 'origin', 'main').returncode != 0:
        report.stopped = 'could not fetch origin/main'
        return report
    report.base = git(tools, checkout, 'rev-parse', 'origin/main').stdout.strip()
    stamp = stamp or time.strftime('%Y%m%d-%H%M%S')
    worktree = checkout / '.claude' / 'worktrees' / f'batch-compile-{stamp}-{os.getpid()}'
    logs = Path(git(tools, cwd, 'rev-parse', '--show-toplevel').stdout.strip() or checkout) / 'artifacts' / 'batch-compile'
    pr_files = dict(pr_files or {})
    added = git(tools, checkout, 'worktree', 'add', '-q', '--detach', str(worktree), report.base)
    if added.returncode != 0:
        report.stopped = f'could not make the throwaway worktree: {added.stderr.strip()[:200]}'
        return report
    try:
        included = merge_prs(tools, worktree, report.base, list(report.results), report, pr_files)
        if not included:
            report.stopped = 'no PR merged cleanly; nothing was built'
            return report
        report.xcodegen = regenerate_project(tools, worktree, report.base)
        run = build(tools, worktree, included, logs / f'{stamp}-build1.log')
        report.builds.append(run)
        suspects = apply_build(report, run, pr_files)
        while bisect and not run.succeeded and len(report.builds) < max_builds:
            rest = bisect_set(run.prs, suspects)
            if not rest:
                break
            git(tools, worktree, 'reset', '-q', '--hard', report.base)
            rest = merge_prs(tools, worktree, report.base, rest, report, pr_files)
            if not rest:
                break
            report.xcodegen = regenerate_project(tools, worktree, report.base) or report.xcodegen
            run = build(tools, worktree, rest, logs / f'{stamp}-build{len(report.builds) + 1}.log')
            report.builds.append(run)
            suspects = apply_build(report, run, pr_files)
        return report
    finally:
        remove_worktree(tools, checkout, worktree)


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(
        description='Compile a batch of open PRs together on origin/main with one local build (optional tool, #6469). '
                    'Changes nothing on GitHub: no labels, no comments, no pushes. Never boots a simulator or runs tests.',
        formatter_class=argparse.RawDescriptionHelpFormatter, epilog=__doc__.split('\n\n', 2)[2])
    parser.add_argument('prs', nargs='*', type=int, help='PR numbers, merged in this order')
    parser.add_argument('--armed', action='store_true', help='add every open PR labelled automerge')
    parser.add_argument('--bisect', action='store_true',
                        help=f'on a failure, build again without the likely culprits ({MAX_BUILDS} builds at most)')
    parser.add_argument('--min-free-gb', type=float, default=DEFAULT_FLOOR_GB,
                        help=f'refuse to start below this much free disk (default {DEFAULT_FLOOR_GB:g})')
    parser.add_argument('--json', action='store_true', help='print the report as JSON')
    args = parser.parse_args(argv)

    tools = Tools()
    prs = list(args.prs)
    if args.armed:
        try:
            prs += [n for n in armed_prs(tools) if n not in prs]
        except RuntimeError as error:
            print(error, file=sys.stderr)
            return 2
    if not prs:
        parser.error('name PR numbers or pass --armed')

    def stop(signum, _frame):
        raise KeyboardInterrupt
    signal.signal(signal.SIGTERM, stop)
    try:
        report = check(prs, cwd=Path.cwd(), tools=tools, floor_gb=args.min_free_gb, bisect=args.bisect)
    except KeyboardInterrupt:
        print('Interrupted; the throwaway worktree was removed.', file=sys.stderr)
        return 2
    except RuntimeError as error:
        print(error, file=sys.stderr)
        return 2
    print(json.dumps(report.as_json(), indent=2) if args.json else render_table(report))
    if report.stopped and not report.builds:
        return 2
    return 0 if report.ok() else 1


if __name__ == '__main__':
    sys.exit(main())
