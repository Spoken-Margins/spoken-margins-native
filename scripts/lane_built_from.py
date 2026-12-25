"""Which commit a build folder holds, so a test run never reports on a different one (#6997).

On 2026-12-23 and 24 the Test Desk ran 37 app-test runs from one reused worktree still named
`lane-6806-cae4c71` while it held other PRs' commits. The runs did test their own code, but nothing in their
evidence said which commit the build folder held, and a folder rebuilt in place left an older
SessionKit.framework beside a newer app: two launches at 03:24 died in dyld with
`Symbol not found: ... SessionKit.TasterLink.Resolution ==`.

- A `build-for-testing`, or a `test` whose build part finished, writes `<plan>.xctestrun.built-from.json` beside
  each test plan it rewrote (after a good build, also the platform's plans it left untouched): the worktree's HEAD
  and a digest of its uncommitted changes, counting untracked files only under BUILD_INPUTS so the desk's
  `build.log` and `test.log` don't count, as they stood when the build started. A record belongs to the test plan its build made: a plain
  `build`, a device build, or a build that failed writes none, so it can't vouch for a test plan it didn't make
  (#7005 audit). Files that change while the build runs leave a record no worktree can match, and a later
  simulator `build` (or a failed build-for-testing or test) marks the plans it didn't rewrite superseded.
- Before a `test-without-building -xctestrun <path>`, `check` names the worktree the test plan came from and the
  commit it holds, and refuses the run (a runner fault, nothing tested) when:
  - the build was made from a different HEAD, or different uncommitted changes, than the worktree holds now;
  - `SM_EXPECT_COMMIT` is set and the worktree's HEAD doesn't start with it.
  A build made before this file has no record: that run goes ahead with a note.
- After a failed test run, `stale_launches` lists app crash reports from this run's simulator (named by
  `-destination id=`) whose launch dyld stopped with `Symbol missing`: a stale build, not an app failure.
- A `lane-<pr>-<sha7>` folder holding another commit is only noted: the desk reuses its own worktree.
"""
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess

STALE_EXIT = 75  # EX_TEMPFAIL: the run was refused before any test ran
LANE_NAME = re.compile(r'^lane-\d+-(?:main-)?([0-9a-f]{7,40})(?:$|-)')


def _git(worktree, *args):
    result = subprocess.run(['git', '-C', str(worktree), *args], capture_output=True, text=True)
    return result.stdout if result.returncode == 0 else None


# Untracked files only count where they can feed the app build. Logs, captures and other output the desk writes
# into its worktree (`> build.log`, `> test.log`) must not make a build look changed (#7005, third audit).
BUILD_INPUTS = ('App', 'Packages', 'Contracts', 'Config', 'TestPlans', 'SpokenMarginsNative.xcodeproj', 'project.yml')


def state(worktree):
    """(HEAD, digest of uncommitted changes, including untracked files under BUILD_INPUTS), or None outside a
    git worktree."""
    head = _git(worktree, 'rev-parse', 'HEAD')
    if not head:
        return None
    digest = hashlib.sha256()
    diff = _git(worktree, 'diff', 'HEAD', '--binary') or ''
    digest.update(diff.encode())
    listed = _git(worktree, 'ls-files', '--others', '--exclude-standard', '-z', '--', *BUILD_INPUTS) or ''
    untracked = sorted(filter(None, listed.split('\0')))
    for name in untracked:
        digest.update(b'\0' + name.encode() + b'\0')
        try:
            digest.update((Path(worktree) / name).read_bytes())
        except OSError:
            digest.update(b'<unreadable>')
    return head.strip(), digest.hexdigest()[:16] if (diff or untracked) else ''


def products_dir(derived):
    return Path(derived) / 'Build' / 'Products'


def record_path(plan):
    return Path(plan).with_name(Path(plan).name + '.built-from.json')


def builds_for_device_only(args):
    """True when every -destination is a physical-device platform, so the build can't touch simulator products."""
    destinations = [args[i + 1] for i, a in enumerate(args) if a == '-destination' and i + 1 < len(args)]
    return bool(destinations) and all('Simulator' not in d and 'id=' not in d and 'platform=iOS' in d
                                      for d in destinations)


def supersede_plans(derived, since):
    """After a simulator `build`, or a build-for-testing or test whose build failed, mark the plans it did not
    rewrite: their app and frameworks may now come from another build than their test bundles."""
    marked = []
    try:
        records = sorted(products_dir(derived).glob('*.xctestrun.built-from.json'))
    except OSError:
        return marked
    for path in records:
        plan = path.with_name(path.name[:-len('.built-from.json')])
        try:
            if plan.exists() and plan.stat().st_mtime >= since - 1:
                continue
            built = json.loads(path.read_text())
        except (OSError, ValueError):
            continue
        built['changes'] = 'superseded-by-a-later-build'
        path.write_text(json.dumps(built) + '\n')
        marked.append(path)
    return marked


def record_plans(worktree, derived, since, before, succeeded=False, args=()):
    """After a build that rewrote test plans: tie each plan rewritten since `since` to the commit it was built
    from. `before` is `state(worktree)` taken when the build started; if the worktree changed since, the record
    says so and no run can match it. When the build succeeded, the plans for its platform count too even if
    xcodebuild left them untouched (a no-op warm rebuild): their products are this build's. Returns the records
    written."""
    if not before:
        return []
    platform = 'iphoneos' if builds_for_device_only(list(args)) else 'iphonesimulator'
    after = state(worktree)
    changes = before[1] if after == before else 'changed-while-building'
    written = []
    folder = products_dir(derived)
    try:
        plans = sorted(folder.glob('*.xctestrun'))
    except OSError:
        return written
    for plan in plans:
        try:
            rewritten = plan.stat().st_mtime >= since - 1  # one second for file-time rounding
        except OSError:
            continue
        if not rewritten and not (succeeded and f'_{platform}' in plan.name):
            continue
        path = record_path(plan)
        path.write_text(json.dumps({'head': before[0], 'changes': changes, 'worktree': str(worktree)}) + '\n')
        written.append(path)
    return written


def xctestrun_path(args):
    if '-xctestrun' in args:
        index = args.index('-xctestrun')
        if index + 1 < len(args):
            return Path(args[index + 1])
    return None


def owning_worktree(xctestrun):
    """The worktree a test plan was built in: the folder above its `.build/`, as the path names it."""
    parts = Path(xctestrun).absolute().parts  # the desk passes `.build/dd/...` relative to its worktree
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
        # A note, not a refusal: the desk reuses its own lane-* worktree for other commits (the write guard refuses
        # a new one), and the built-from record below already refuses a build made from another HEAD.
        notes.append(f'[lane] note: folder {worktree.name} is named for {named.group(1)} but holds {head[:12]}; '
                     'the build record decides whether this run may go on (#6997)')
    if expect and not head.startswith(expect):
        problems.append(f'[lane] STALE BUILD: SM_EXPECT_COMMIT is {expect} but {worktree.name} holds {head[:12]}.')
    path = record_path(xctestrun)
    try:
        built = json.loads(path.read_text())
    except (OSError, ValueError):
        notes.append(f'[lane] no {path.name} beside the test plan (built before #6997); the build\'s commit is not checked')
        return problems, notes
    try:
        if Path(xctestrun).stat().st_mtime > path.stat().st_mtime + 1:
            problems.append('[lane] STALE BUILD: the test plan was rewritten after its build record, by a build that '
                            'did not go through scripts/xcodebuild-lane. Build again through it (#6997).')
            return problems, notes
    except OSError:
        pass
    if built.get('changes') == 'changed-while-building':
        problems.append(f'[lane] STALE BUILD: {worktree.name} changed while this test plan was being built. '
                        'Build again before testing (#6997).')
        return problems, notes
    if built.get('changes') == 'superseded-by-a-later-build':
        problems.append('[lane] STALE BUILD: a later simulator build rewrote this folder\'s products after the test '
                        'plan was built. Run build-for-testing again before testing (#6997).')
        return problems, notes
    if built.get('head') != head:
        problems.append(f'[lane] STALE BUILD: the test plan was built from {str(built.get("head"))[:12]} but '
                        f'{worktree.name} now holds {head[:12]}. Build again before testing (#6997).')
    elif built.get('changes', '') != changes:
        problems.append(f'[lane] STALE BUILD: {worktree.name}\'s uncommitted changes differ from when it was built. '
                        'Build again before testing (#6997).')
    return problems, notes


def destination_udid(args):
    """The simulator a run names with `-destination id=<udid>`, or None (a name or generic destination)."""
    for index, arg in enumerate(args):
        if arg == '-destination' and index + 1 < len(args):
            match = re.search(r'(?:^|,)\s*id=([0-9A-Fa-f-]{36})', args[index + 1])
            if match:
                return match.group(1).upper()
    return None


def stale_launches(since, udid, folder=None, app='SpokenMarginsApp'):
    """This run's app crash reports since `since` whose launch dyld stopped: [(name, reason)].

    Only reports from the run's own simulator count (its UDID in the report's process path), so another run's
    stale launch on another device can't turn this run's real test failure into a runner fault. With no UDID,
    nothing is matched."""
    if not udid:
        return []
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
            details = json.loads(body)
            termination = details.get('termination') or {}
        except (OSError, ValueError, AttributeError):
            continue
        if f'/devices/{udid.lower()}/' not in str(details.get('procPath', '')).lower():
            continue
        if termination.get('namespace') == 'DYLD':
            reasons = termination.get('reasons') or [termination.get('indicator') or 'dyld stopped the launch']
            found.append((report.name, str(reasons[0])))
    return found
