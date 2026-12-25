"""Which commit a build folder holds, so a test run never reports on a different one (#6997).

On 2026-12-23 and 24 the Test Desk ran 37 app-test runs from one reused worktree still named
`lane-6806-cae4c71` while it held other PRs' commits. The runs did test their own code, but nothing in their
evidence said which commit the build folder held, and a folder rebuilt in place left an older
SessionKit.framework beside a newer app: two launches at 03:24 died in dyld with
`Symbol not found: ... SessionKit.TasterLink.Resolution ==`.

- After a build that succeeds, `record` writes `built-from.json` next to the build's products: the worktree's
  HEAD and a digest of its uncommitted tracked changes.
- Before a `test-without-building -xctestrun <path>`, `check` names the worktree the test plan came from and the
  commit it holds, and refuses the run (a runner fault, nothing tested) when:
  - the folder's name is `lane-<pr>-<sha7>` and its HEAD is not that commit;
  - the build was made from a different HEAD, or different uncommitted changes, than the worktree holds now;
  - `SM_EXPECT_COMMIT` is set and the worktree's HEAD doesn't start with it.
  A build made before this file has no record: that run goes ahead with a note.
- After a failed test run, `stale_launches` lists app crash reports from the run whose launch dyld stopped with
  `Symbol missing`: a stale build, not an app failure.
"""
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess

RECORD = 'built-from.json'
STALE_EXIT = 75  # EX_TEMPFAIL: the run was refused before any test ran
LANE_NAME = re.compile(r'^lane-\d+-(?:main-)?([0-9a-f]{7,40})(?:$|-)')


def _git(worktree, *args):
    result = subprocess.run(['git', '-C', str(worktree), *args], capture_output=True, text=True)
    return result.stdout if result.returncode == 0 else None


def state(worktree):
    """(HEAD, digest of uncommitted tracked changes), or None outside a git worktree."""
    head = _git(worktree, 'rev-parse', 'HEAD')
    if not head:
        return None
    diff = _git(worktree, 'diff', 'HEAD', '--binary') or ''
    return head.strip(), hashlib.sha256(diff.encode()).hexdigest()[:16] if diff else ''


def products_dir(derived):
    return Path(derived) / 'Build' / 'Products'


def record(worktree, derived):
    """After a good build: say which commit this build folder now holds."""
    current = state(worktree)
    if not current:
        return None
    folder = products_dir(derived)
    if not folder.is_dir():  # nothing was built here (an information-only call, or a stand-in xcodebuild)
        return None
    path = folder / RECORD
    path.write_text(json.dumps({'head': current[0], 'changes': current[1], 'worktree': str(worktree)}) + '\n')
    return path


def xctestrun_path(args):
    if '-xctestrun' in args:
        index = args.index('-xctestrun')
        if index + 1 < len(args):
            return Path(args[index + 1])
    return None


def owning_worktree(xctestrun):
    """The worktree a test plan was built in: the folder above its `.build/`, as the path names it."""
    parts = Path(xctestrun).parts
    if '.build' not in parts:
        return None
    return Path(*parts[:parts.index('.build')])


def check(xctestrun, expect=None):
    """(problems, notes) for running this test plan. Any problem means: don't run it."""
    problems, notes = [], []
    worktree = owning_worktree(xctestrun)
    if worktree is None:
        return problems, [f'[lane] test plan {xctestrun} is not in a worktree build folder; its commit is not checked']
    current = state(worktree)
    if not current:
        return [f'[lane] STALE BUILD: {worktree} is not a git worktree, so the commit under test is unknown'], notes
    head, changes = current
    notes.append(f'[lane] test plan from {worktree.name} at {head[:12]}{" with uncommitted changes" if changes else ""}')
    named = LANE_NAME.match(worktree.name)
    if named and not head.startswith(named.group(1)):
        problems.append(f'[lane] STALE BUILD: folder {worktree.name} is named for {named.group(1)} but holds '
                        f'{head[:12]}. Use a folder named for the commit, or a new one (#6997).')
    if expect and not head.startswith(expect):
        problems.append(f'[lane] STALE BUILD: SM_EXPECT_COMMIT is {expect} but {worktree.name} holds {head[:12]}.')
    path = Path(xctestrun).parent / RECORD
    try:
        built = json.loads(path.read_text())
    except (OSError, ValueError):
        notes.append(f'[lane] no {RECORD} beside the test plan (built before #6997); the build\'s commit is not checked')
        return problems, notes
    if built.get('head') != head:
        problems.append(f'[lane] STALE BUILD: the test plan was built from {str(built.get("head"))[:12]} but '
                        f'{worktree.name} now holds {head[:12]}. Build again before testing (#6997).')
    elif built.get('changes', '') != changes:
        problems.append(f'[lane] STALE BUILD: {worktree.name}\'s uncommitted changes differ from when it was built. '
                        'Build again before testing (#6997).')
    return problems, notes


def stale_launches(since, folder=None, app='SpokenMarginsApp'):
    """App crash reports written since `since` (epoch seconds) whose launch dyld stopped: [(name, reason)]."""
    folder = Path(folder or os.path.expanduser('~/Library/Logs/DiagnosticReports'))
    found = []
    try:
        candidates = sorted(folder.glob(f'{app}-*.ips'))
    except OSError:
        return found
    for report in candidates:
        try:
            if report.stat().st_mtime < since:
                continue
            _header, _, body = report.read_text(errors='replace').partition('\n')
            termination = json.loads(body).get('termination') or {}
        except (OSError, ValueError, AttributeError):
            continue
        if termination.get('namespace') == 'DYLD':
            reasons = termination.get('reasons') or [termination.get('indicator') or 'dyld stopped the launch']
            found.append((report.name, str(reasons[0])))
    return found
