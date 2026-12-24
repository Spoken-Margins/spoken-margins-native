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
  2. Builds only trusted PRs. A build runs the PR's project.yml, build phases and package plugins on this Mac, so a
     PR from a fork (cross-repository) is refused and marked NOT INCLUDED unless you pass --allow-untrusted. A branch
     in this repository can only be pushed by someone with write access, so same-repository PRs pass, including the
     project App's (whose author association reads CONTRIBUTOR). Closed PRs are not included either.
  3. Fetches origin/main and makes a throwaway worktree on a detached HEAD at it, under the main checkout's
     git-ignored .claude/worktrees/. In your checkout it updates only the origin/main remote-tracking ref; your
     branch, index, working files, FETCH_HEAD and stash are untouched.
  4. Merges each PR head in turn. A PR that conflicts is recorded, its merge aborted, and the run carries on.
  5. If project.yml changed, runs `xcodegen generate` and says whether the committed project differed.
  6. Runs ONE `build-for-testing` for the generic iOS Simulator through scripts/xcodebuild-lane. The full log goes
     to artifacts/batch-compile/; only `error:` lines and the final BUILD line are read back.
  7. On a failure, a PR whose diff touches an error's file is LIKELY BREAKS (a match on the file name alone is
     marked weaker). BREAKS THE BUILD is said only when a build proved it: the PR alone failed, or the set built
     once that one PR was left out. With --bisect (at most 3 builds in all) it drops the suspects and builds the rest.
  8. Removes the throwaway worktree, also on a failure, Ctrl-C, SIGTERM or SIGHUP (the build is stopped first).
     Before any reset, merge abort or delete it checks that git really is in the throwaway worktree, and skips
     with a loud line if not.

What it shows: whether these PRs compile together, on this Mac's Xcode. Not behaviour, not tests, and not that the
hosted runner's Xcode agrees. It never boots a simulator and never runs a test.

It changes nothing on GitHub: no labels, no comments, no pushes. It only reads PRs, their heads and the automerge list.

Exit 0 only when every requested PR was built and compiles; 1 when any did not compile or was not checked
(conflict, refused, closed, could not fetch); 2 when it could not start (disk floor, no origin/main, no worktree).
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
STOP_GRACE = 30  # seconds the build gets to stop after SIGTERM before it is killed
GB = 1000 ** 3
GIT_ID = ['-c', 'user.name=batch-compile-check', '-c', 'user.email=batch-compile-check@localhost']
BUILD_ARGS = ['-project', 'SpokenMarginsNative.xcodeproj', '-scheme', 'SpokenMarginsApp',
              '-destination', 'generic/platform=iOS Simulator']

COMPILES = 'COMPILES IN THE SET'
BREAKS = 'BREAKS THE BUILD'
LIKELY = 'LIKELY BREAKS'
CONFLICTS = 'CONFLICTS'
NOT_INCLUDED = 'NOT INCLUDED'
UNKNOWN = 'NOT SHOWN (the set did not build)'
NOT_CHECKED = (CONFLICTS, NOT_INCLUDED)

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


@dataclass(frozen=True)
class Match:
    prs: Tuple[int, ...]
    by: str   # 'path': the PR changed that exact file; 'name': only a file with the same name; '': no PR

    def __iter__(self):   # so `list(match)` and `n in match` read the PRs
        return iter(self.prs)


def attribute(errors: Sequence[BuildError], pr_files: Dict[int, Sequence[str]]) -> Dict[BuildError, Match]:
    """Each error to every PR whose diff touches its file: the exact path first, else (weaker) the same file name."""
    result = {}
    for error in errors:
        if not error.file:
            result[error] = Match((), '')
            continue
        exact = tuple(sorted(n for n, files in pr_files.items() if error.file in files))
        if exact:
            result[error] = Match(exact, 'path')
            continue
        name = os.path.basename(error.file)
        named = tuple(sorted(n for n, files in pr_files.items() if any(os.path.basename(f) == name for f in files)))
        result[error] = Match(named, 'name' if named else '')
    return result


def culprits(attribution: Dict[BuildError, Match]) -> List[int]:
    return sorted({n for match in attribution.values() for n in match.prs})


def bisect_set(included: Sequence[int], suspects: Sequence[int]) -> List[int]:
    """The PRs to build next: the included ones without the suspects, in their order. Empty means nothing to try."""
    drop = set(suspects)
    if not drop:
        return []
    return [n for n in included if n not in drop]


def disk_ok(free_bytes: int, floor_gb: float) -> bool:
    return free_bytes >= floor_gb * GB


TRUSTED_ASSOCIATIONS = ('OWNER', 'MEMBER', 'COLLABORATOR')


def untrusted_reason(info: dict, repo: str = REPO_SLUG) -> Optional[str]:
    """Why a PR must not be built on this Mac, or None. `info` holds the REST fields state, author_association,
    head_repo and base_repo. A same-repository head is trusted because only a writer can push a branch here; that is
    how the project App's PRs (author association CONTRIBUTOR) pass. A fork's head is refused whoever wrote it."""
    if info.get('state') != 'open':
        return f'not open ({info.get("state") or "unknown"})'
    head, base = info.get('head_repo'), info.get('base_repo') or repo
    if not head or head.lower() != base.lower():
        return f'untrusted: its head is in {head or "a deleted fork"}, not {base} (pass --allow-untrusted to build it)'
    return None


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
    could_not_start: bool = False

    def not_checked(self) -> List[int]:
        return [n for n, r in self.results.items() if r.verdict in NOT_CHECKED]

    def ok(self) -> bool:
        """Every requested PR was built and compiles."""
        return bool(self.results) and not self.stopped and all(r.verdict == COMPILES for r in self.results.values())

    def exit_code(self) -> int:
        if self.could_not_start:
            return 2
        return 0 if self.ok() else 1

    def as_json(self) -> dict:
        return {
            'base': self.base,
            'ok': self.ok(),
            'stopped': self.stopped,
            'not_checked': self.not_checked(),
            'xcodegen': self.xcodegen,
            'prs': [vars(r) for r in self.results.values()],
            'builds': [{'prs': b.prs, 'succeeded': b.succeeded, 'seconds': round(b.seconds, 1),
                        'final_line': b.final_line, 'log': b.log,
                        'errors': [e.where() + ': ' + e.message for e in b.errors]} for b in self.builds],
            'unattributed_errors': self.unattributed,
        }


def _blame(result: PRResult, verdict: str, text: str) -> None:
    if result.verdict != BREAKS:   # a proof is never downgraded by a later, weaker match
        result.verdict = verdict
    if text not in result.errors:
        result.errors.append(text)
    result.detail = result.errors[0]


def apply_build(report: Report, run: BuildRun, pr_files: Dict[int, Sequence[str]]) -> List[int]:
    """Set verdicts from one build of `run.prs`; returns the suspects (empty when it built or none matched).

    A failed build of one PR alone proves that PR breaks it. In a bigger set a PR that touches an error's file is only
    LIKELY BREAKS, with the file it touches (or, weaker, a file with the same name) in the verdict."""
    if run.succeeded:
        for n in run.prs:
            report.results[n].verdict, report.results[n].detail = COMPILES, ''
        return []
    files = {n: pr_files.get(n, ()) for n in run.prs}
    attribution = attribute(run.errors, files)
    alone = run.prs[0] if len(run.prs) == 1 else None
    for error, match in attribution.items():
        text = f'{error.where()} {error.message}'
        if alone is not None:
            _blame(report.results[alone], BREAKS, text)
            continue
        if not match.prs:
            if text not in report.unattributed:
                report.unattributed.append(text)
        for n in match.prs:
            how = f'(touches {error.file})' if match.by == 'path' else \
                f'(weaker: only a file named {os.path.basename(error.file)})'
            _blame(report.results[n], f'{LIKELY} {how}', text)
    if alone is not None and not run.errors:
        _blame(report.results[alone], BREAKS, run.final_line or 'no error line; read the log')
    for n in run.prs:
        if not report.results[n].verdict.startswith((BREAKS, LIKELY)):
            report.results[n].verdict, report.results[n].detail = UNKNOWN, ''
    return [alone] if alone is not None else culprits(attribution)


def prove_lone_suspect(report: Report, suspects: Sequence[int], rest_built: bool) -> None:
    """The set failed, and built once its only suspect was left out: that suspect is proved to break it."""
    if rest_built and len(suspects) == 1:
        result = report.results[suspects[0]]
        result.verdict = BREAKS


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
    skipped = report.not_checked()
    if skipped:
        lines.append(f'{len(skipped)} PRs not checked: ' + ', '.join(f'#{n}' for n in skipped))
    if report.stopped:
        lines.append(f'Stopped: {report.stopped}')
    total = sum(b.seconds for b in report.builds)
    lines.append(f'Builds: {len(report.builds)}, {total:.0f} s'
                 + ''.join(f'\n  {b.final_line or "no BUILD line"} ({len(b.prs)} PRs, {b.seconds:.0f} s) log: {b.log}'
                           for b in report.builds))
    return '\n'.join(lines)


# ---------------------------------------------------------------- the run (git is real; gh, xcodegen and the build injectable)

Runner = Callable[..., subprocess.CompletedProcess]


def default_runner(cmd, cwd=None):
    return subprocess.run(cmd, cwd=cwd, capture_output=True, text=True)


@dataclass
class Tools:
    run: Runner = default_runner
    popen: Callable[..., subprocess.Popen] = subprocess.Popen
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


def pr_info(tools: Tools, n: int) -> Optional[dict]:
    """The PR's state, author association and head and base repositories (REST), or None when the read failed."""
    done = tools.run(['gh', 'api', f'repos/{REPO_SLUG}/pulls/{n}', '--jq',
                      '{state: .state, author_association: .author_association, '
                      'head_repo: .head.repo.full_name, base_repo: .base.repo.full_name}'])
    if done.returncode != 0:
        return None
    try:
        return json.loads(done.stdout)
    except ValueError:
        return None


def main_checkout(tools: Tools, cwd) -> Path:
    common = git(tools, cwd, 'rev-parse', '--path-format=absolute', '--git-common-dir')
    if common.returncode != 0:
        raise RuntimeError('not inside a git checkout')
    return Path(common.stdout.strip()).parent


def in_own_worktree(tools: Tools, worktree: Path) -> bool:
    """True only when git run in `worktree` finds that worktree, not a checkout above it. The worktree sits inside the
    main checkout, so with its .git file gone git would search upward and a reset would land on the owner's files."""
    done = git(tools, worktree, 'rev-parse', '--show-toplevel')
    if done.returncode != 0 or not done.stdout.strip():
        return False
    return Path(done.stdout.strip()).resolve() == Path(worktree).resolve()


def guarded(tools: Tools, worktree: Path, what: str) -> bool:
    if in_own_worktree(tools, worktree):
        return True
    tools.log(f'!!! NOT RUNNING {what}: git in {worktree} does not find that worktree (its .git file is missing or '
              f'wrong), so the command could reach the checkout above it. Look at {worktree} by hand.')
    return False


def trusted_prs(tools: Tools, prs: Sequence[int], report: Report, allow_untrusted: bool) -> List[int]:
    kept = []
    for n in prs:
        info = pr_info(tools, n)
        if info is None:
            report.results[n].verdict, report.results[n].detail = NOT_INCLUDED, 'could not read the PR from GitHub'
            continue
        reason = untrusted_reason(info)
        if reason and not (allow_untrusted and reason.startswith('untrusted')):
            report.results[n].verdict, report.results[n].detail = NOT_INCLUDED, reason
            tools.log(f'#{n} not included: {reason}')
            continue
        kept.append(n)
    return kept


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
            if guarded(tools, worktree, 'git merge --abort'):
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


def wait_build(tools: Tools, proc) -> int:
    """Wait for the build; on an interrupt stop it (SIGTERM, then kill after STOP_GRACE) before re-raising, so its
    DerivedData is not deleted under a running compiler."""
    try:
        return proc.wait()
    except KeyboardInterrupt:
        tools.log('Interrupted: stopping the build first.')
        proc.send_signal(signal.SIGTERM)
        try:
            proc.wait(timeout=STOP_GRACE)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait()
        raise


def build(tools: Tools, worktree: Path, prs: List[int], log_path: Path) -> BuildRun:
    log_path.parent.mkdir(parents=True, exist_ok=True)
    cmd = [*tools.build_command, *BUILD_ARGS, '-derivedDataPath', str(worktree / '.build' / 'dd'), 'build-for-testing']
    tools.log(f'Building {len(prs)} PRs; log: {log_path}')
    start = tools.clock()
    with open(log_path, 'w') as handle:
        proc = tools.popen(cmd, cwd=str(worktree), stdout=handle, stderr=subprocess.STDOUT)
        returncode = wait_build(tools, proc)
    seconds = tools.clock() - start
    text = log_path.read_text(errors='replace') if log_path.exists() else ''
    return BuildRun(list(prs), build_succeeded(returncode, text), seconds, final_build_line(text), str(log_path),
                    parse_errors(text, str(worktree)))


def remove_worktree(tools: Tools, checkout: Path, worktree: Path) -> None:
    if not worktree.exists():
        return
    if not guarded(tools, worktree, 'the clean-up (merge --abort, reset --hard, deleting .build)'):
        return
    shutil.rmtree(worktree / '.build', ignore_errors=True)
    git(tools, worktree, 'merge', '--abort')          # a no-op unless interrupted mid-merge
    git(tools, worktree, 'reset', '-q', '--hard')     # the tool's own detached worktree: drops xcodegen's output
    done = git(tools, checkout, 'worktree', 'remove', str(worktree))
    if done.returncode != 0:
        tools.log(f'Could not remove the throwaway worktree {worktree}: {done.stderr.strip()[:200]}')


def stop(report: Report, reason: str, could_not_start: bool = False) -> Report:
    report.stopped, report.could_not_start = reason, could_not_start
    return report


def check(prs: Sequence[int], *, cwd, tools: Tools, floor_gb: float = DEFAULT_FLOOR_GB, bisect: bool = False,
          max_builds: int = MAX_BUILDS, stamp: Optional[str] = None, allow_untrusted: bool = False,
          pr_files: Optional[Dict[int, List[str]]] = None) -> Report:
    report = Report(results={n: PRResult(n) for n in dict.fromkeys(prs)})
    checkout = main_checkout(tools, cwd)
    free = tools.free_bytes(checkout)
    if not disk_ok(free, floor_gb):
        return stop(report, f'{free / GB:.1f} GB free, under the {floor_gb:g} GB floor; nothing was built', True)
    if not report.results:
        return stop(report, 'no PRs to check', True)
    wanted = trusted_prs(tools, list(report.results), report, allow_untrusted)
    if not wanted:
        return stop(report, 'no PR could be built (see NOT INCLUDED); nothing was built')
    # --no-write-fetch-head: the caller's checkout keeps its FETCH_HEAD; only refs/remotes/origin/main moves.
    if git(tools, checkout, 'fetch', '-q', '--no-write-fetch-head', 'origin', 'main').returncode != 0:
        return stop(report, 'could not fetch origin/main', True)
    report.base = git(tools, checkout, 'rev-parse', 'origin/main').stdout.strip()
    run_id = f'{stamp or time.strftime("%Y%m%d-%H%M%S")}-{os.getpid()}'
    worktree = checkout / '.claude' / 'worktrees' / f'batch-compile-{run_id}'
    logs = Path(git(tools, cwd, 'rev-parse', '--show-toplevel').stdout.strip() or checkout) / 'artifacts' / 'batch-compile'
    pr_files = dict(pr_files or {})
    added = git(tools, checkout, 'worktree', 'add', '-q', '--detach', str(worktree), report.base)
    if added.returncode != 0:
        return stop(report, f'could not make the throwaway worktree: {added.stderr.strip()[:200]}', True)
    try:
        included = merge_prs(tools, worktree, report.base, wanted, report, pr_files)
        if not included:
            return stop(report, 'no PR merged cleanly; nothing was built')
        report.xcodegen = regenerate_project(tools, worktree, report.base)
        run = build(tools, worktree, included, logs / f'{run_id}-build1.log')
        report.builds.append(run)
        suspects = apply_build(report, run, pr_files)
        while bisect and not run.succeeded and len(report.builds) < max_builds:
            rest = bisect_set(run.prs, suspects)
            if not rest or not guarded(tools, worktree, 'git reset --hard for the bisect build'):
                break
            git(tools, worktree, 'reset', '-q', '--hard', report.base)
            rest = merge_prs(tools, worktree, report.base, rest, report, pr_files)
            if not rest:
                break
            report.xcodegen = regenerate_project(tools, worktree, report.base) or report.xcodegen
            run = build(tools, worktree, rest, logs / f'{run_id}-build{len(report.builds) + 1}.log')
            report.builds.append(run)
            prove_lone_suspect(report, suspects, run.succeeded)
            suspects = apply_build(report, run, pr_files)
        return report
    finally:
        remove_worktree(tools, checkout, worktree)


def main(argv=None, tools: Optional[Tools] = None) -> int:
    parser = argparse.ArgumentParser(
        description='Compile a batch of open PRs together on origin/main with one local build (optional tool, #6469). '
                    'Changes nothing on GitHub: no labels, no comments, no pushes. Never boots a simulator or runs tests. '
                    'Builds only same-repository PRs: a fork PR\'s project and build scripts would run on this Mac.',
        formatter_class=argparse.RawDescriptionHelpFormatter, epilog=__doc__.split('\n\n', 2)[2])
    parser.add_argument('prs', nargs='*', type=int, help='PR numbers, merged in this order')
    parser.add_argument('--armed', action='store_true', help='add every open PR labelled automerge')
    parser.add_argument('--bisect', action='store_true',
                        help=f'on a failure, build again without the likely culprits ({MAX_BUILDS} builds at most)')
    parser.add_argument('--allow-untrusted', action='store_true',
                        help='also build PRs from forks; their project.yml, build phases and plugins run on this Mac')
    parser.add_argument('--min-free-gb', type=float, default=DEFAULT_FLOOR_GB,
                        help=f'refuse to start below this much free disk (default {DEFAULT_FLOOR_GB:g})')
    parser.add_argument('--json', action='store_true', help='print the report as JSON')
    args = parser.parse_args(argv)

    tools = tools or Tools()
    prs = list(args.prs)
    if args.armed:
        try:
            prs += [n for n in armed_prs(tools) if n not in prs]
        except RuntimeError as error:
            print(error, file=sys.stderr)
            return 2
    if not prs:
        parser.error('name PR numbers or pass --armed')

    def interrupted(signum, _frame):
        raise KeyboardInterrupt
    previous = {signum: signal.signal(signum, interrupted) for signum in (signal.SIGTERM, signal.SIGHUP)}
    try:
        report = check(prs, cwd=Path.cwd(), tools=tools, floor_gb=args.min_free_gb, bisect=args.bisect,
                       allow_untrusted=args.allow_untrusted)
    except KeyboardInterrupt:
        print('Interrupted; the build was stopped and the throwaway worktree removed.', file=sys.stderr)
        return 2
    except RuntimeError as error:
        print(error, file=sys.stderr)
        return 2
    finally:
        for signum, handler in previous.items():
            signal.signal(signum, handler)
    print(json.dumps(report.as_json(), indent=2) if args.json else render_table(report))
    if report.stopped:
        print(f'Stopped: {report.stopped}', file=sys.stderr)
    return report.exit_code()


if __name__ == '__main__':
    sys.exit(main())
