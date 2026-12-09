#!/usr/bin/env python3
"""The Release launch check (#6028): open the Release app on a simulator held to an iPhone's stack before any build of
that commit goes on the owner's phone or to App Store Connect.

Why: on 2026-12-08 two builds crashed on the owner's iPhone the moment a screen opened (#5993: the player on 89e4337,
the item page on 35abf02). main-t3 had passed 89e4337 ("2259 passed"): its app tests build Debug, and a simulator gives
the main thread about 8 MB where an iPhone gives 1 MB. The same day Release builds crashed the Swift compiler while
Debug compiled (#5996). The owner: "we should just compile before it hits my device or is sent to appstoreconnect."

main-t3.yml runs this beside main-t3 on every commit main-t3 tests, on its own hosted Mac, and it writes a commit status
with context `release-launch`. scripts/main_t3_gate.py passes a commit for a phone build, the 6 AM/6 PM auto-install,
the Desktop "build now" button and a TestFlight upload only when `main-t3` and `release-launch` are both green on it.

What `run` does, in order (each step's failure is the check's failure):
1. Compiles the app in the Release configuration for the simulator, exactly as configured for the phone apart from the
   architecture and signing (#5996 was a compiler crash only Release hit).
2. Runs the screen-opening app tests (RELEASE_LAUNCH_TESTS) on optimised code: verify-tests.py with SM_XCODE_OPTIMIZE=1
   adds Release's optimiser and whole-module settings to the Debug test build for every target but the test bundles,
   which compile as in Debug (#6050: their whole-module -O compile alone ran past the build limit; their code is not
   on the phone). The tests can't build in Release itself:
   they use DEBUG-only seeds and probes, and Release has no DEBUG (Claude audit on 117f421). They run through
   main_t3.py's T3 machinery on a fresh simulator clone, and every simulator run of the app holds its main thread to
   1,008 KB (IPhoneStackLimit, #5995), so a screen that would overflow an iPhone's stack crashes the test here.
3. Installs the step 1 Release app on a fresh simulator, launches it as a listener would (no XCTest, so none of the
   test-only shortcuts), and checks it is still running after LAUNCH_SECONDS with no stack-limit line on its stderr.

The device binary itself can't run on a simulator (another architecture); this is the same commit, configuration and
optimiser, which is what the 12-08 crashes depended on.

Subcommands:
- run --sha SHA --out FILE [--tests "A B"]: the check on the checked-out commit. No GitHub call and no token: it runs
  the commit's own code. Writes FILE and exits 0 only on a pass.
- status --result FILE --sha SHA --run-url URL: the trusted step, which posts FILE's verdict as the `release-launch`
  commit status (FILE is data here). A missing or broken FILE posts `error`.
- pending --sha SHA --run-url URL: posts `pending` before the run starts.

Stdlib only.
"""
from __future__ import annotations

import argparse
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import time

sys.path.insert(0, str(Path(__file__).resolve().parent))
import branch_t3 as B  # noqa: E402
import main_t3 as T  # noqa: E402
import main_t3_gate as G  # noqa: E402

ROOT = T.ROOT
CONTEXT = G.LAUNCH_CONTEXT
BUNDLE_ID = 'com.spokenmargins.native'
# The app tests that open real screens in the full app: ScreenStackBudgetTests (#6021) walks every screen transition of
# the real Gate1RootView; PlaybackPaneSwitchReachTests and PlaybackDockLayoutTests mount the whole player and switch its
# panes and items.
RELEASE_LAUNCH_TESTS = ('PlaybackPaneSwitchReachTests', 'PlaybackDockLayoutTests')
# Joins the run on any commit that has it. It arrives with #6021; required from the start, a merge of this check before
# #6021 would have failed every commit and paused every phone build (Claude audit on a1695ca, Default taken on #6028).
SCREEN_WALK_TEST = 'ScreenStackBudgetTests'


def default_tests(root: Path) -> list:
    """RELEASE_LAUNCH_TESTS, plus the every-screen walk when the commit has it."""
    walk = root / 'App/SpokenMarginsAppTests' / f'{SCREEN_WALK_TEST}.swift'
    return ([SCREEN_WALK_TEST] if walk.is_file() else []) + list(RELEASE_LAUNCH_TESTS)
LAUNCH_SECONDS = 30
# IPhoneStackLimit's fault line (Packages/SessionKit/Sources/SessionKit/IPhoneStackLimit.swift).
STACK_LINE = re.compile(r'iPhone stack limit \(#5995\): the main thread used more than')
NOT_INSTALLED_LINE = re.compile(r'iPhone stack limit \(#5995\): not installed')
STATES = ('success', 'failure', 'error')


# ---- Pure logic (scripts/tests/test_release_launch.py) -----------------------------------------------

def launch_verdict(alive: bool, stderr_text: str, crash_reports: list) -> tuple[str, str]:
    """(state, line) for the plain launch: still running, no stack fault, no crash report, and the guard installed."""
    if STACK_LINE.search(stderr_text or ''):
        return 'failure', 'the Release app overflowed the iPhone main-thread stack at launch (#5995 line on stderr)'
    if crash_reports:
        return 'failure', f'the Release app crashed at launch: {", ".join(sorted(crash_reports)[:3])}'
    if not alive:
        return 'failure', f'the Release app was not running {LAUNCH_SECONDS} s after launch'
    if NOT_INSTALLED_LINE.search(stderr_text or ''):
        return 'error', 'the Release app ran, but the iPhone stack guard did not install, so it proves nothing'
    return 'success', f'the Release app launched and was still running after {LAUNCH_SECONDS} s'


def overall(tests_state: str, launch_state: str | None) -> str:
    """The check's state: a real failure of either step first, then a fault; green only when both passed."""
    states = (tests_state, launch_state or 'error')
    for state in ('failure', 'error'):
        if state in states:
            return state
    return 'success'


def status_from_result(result) -> tuple[str, str]:
    """(state, description) to post from the run's result file, which is data: anything odd posts `error`."""
    if not isinstance(result, dict) or result.get('state') not in STATES:
        return 'error', 'the release-launch run left no result (it stopped early)'
    return result['state'], T.truncate(str(result.get('description') or result['state']), T.DESCRIPTION_LIMIT)


RELEASE_DERIVED = '.build/release-launch'


def release_app(root: Path) -> Path | None:
    """The Release simulator app step 1 built, or None."""
    app = root / RELEASE_DERIVED / 'Build/Products/Release-iphonesimulator/SpokenMarginsApp.app'
    return app if app.is_dir() else None


def release_build_command(root: Path, environ=None) -> list:
    """Step 1's xcodebuild: the app's Release configuration for the simulator, with the restored package folder."""
    spm = (os.environ if environ is None else environ).get('SM_SPM_DIR', '').strip()
    return (['xcodebuild', '-configuration', 'Release', '-project', 'SpokenMarginsNative.xcodeproj', '-scheme',
             'SpokenMarginsApp', '-destination', 'generic/platform=iOS Simulator', '-derivedDataPath',
             str(root / RELEASE_DERIVED)] + (['-clonedSourcePackagesDirPath', spm] if spm else []) + ['build'])


def new_crash_reports(folder: Path, since: float) -> list:
    """Crash reports of the app written since `since` (the simulator's app crashes land in the host's folder)."""
    if not folder.is_dir():
        return []
    return [p.name for p in folder.iterdir()
            if p.name.startswith('SpokenMarginsApp') and p.suffix in ('.ips', '.crash') and p.stat().st_mtime >= since]


class _Skip(Exception):
    """Step 1 failed: the screen tests and the launch don't run."""


# ---- The Mac steps -------------------------------------------------------------------------------

def simctl(*args: str, timeout: int = 300) -> subprocess.CompletedProcess:
    return subprocess.run(['xcrun', 'simctl', *args], capture_output=True, text=True, timeout=timeout)


def ios_runtime(major: str) -> tuple[str, str]:
    """(runtime identifier, an iPhone device type identifier) of the newest available iOS `major` runtime."""
    runtimes = json.loads(simctl('list', 'runtimes', '--json').stdout)['runtimes']
    ours = [r for r in runtimes if r.get('isAvailable') and r.get('platform') == 'iOS'
            and str(r.get('version', '')).split('.')[0] == major]
    if not ours:
        raise RuntimeError(f'no available iOS {major} simulator runtime')
    runtime = max(ours, key=lambda r: [int(x) for x in str(r['version']).split('.') if x.isdigit()])
    phones = [d['identifier'] for d in runtime.get('supportedDeviceTypes', []) if d.get('productFamily') == 'iPhone']
    if not phones:
        raise RuntimeError(f'iOS {runtime["version"]} lists no iPhone device type')
    return runtime['identifier'], phones[-1]


def release_build(evidence: Path) -> tuple[str, str, float]:
    """Step 1: (state, line, seconds). A failed compile is the commit's (`failure`) unless packages could not be fetched."""
    started = time.time()
    log = evidence / 'release-build.log'
    try:
        with log.open('w') as out:
            # As verify-tests.py does before its build: the project from project.yml, so both builds see the same one.
            subprocess.run(['xcodegen', 'generate'], cwd=ROOT, stdout=out, stderr=subprocess.STDOUT, timeout=600)
            code = subprocess.run(release_build_command(ROOT), cwd=ROOT, stdout=out, stderr=subprocess.STDOUT,
                                  env=T.load_lane_t3().pr_code_env(), timeout=90 * 60).returncode
    except (OSError, subprocess.TimeoutExpired) as error:
        return 'error', f'the Release build stopped: {error!r}', time.time() - started
    if code == 0:
        return 'success', 'the app compiled in Release', time.time() - started
    text = log.read_text(errors='replace')
    if T.package_fetch_fault(text):
        return 'error', 'the Release build could not fetch its Swift packages', time.time() - started
    errors = [line.strip() for line in text.splitlines() if ' error: ' in line or line.startswith('error:')]
    return 'failure', 'the app does not compile in Release: ' + (errors[0][-200:] if errors else f'xcodebuild exit {code}'), \
        time.time() - started


def plain_launch(app: Path, evidence: Path) -> tuple[str, str, float]:
    """Install and launch the Release app on a fresh simulator; (state, line, seconds)."""
    started = time.time()
    major = os.environ.get('SM_LANE_IOS_MAJOR', '26')
    udid = ''
    try:
        runtime, device_type = ios_runtime(major)
        made = simctl('create', 'release-launch', device_type, runtime)
        if made.returncode != 0:
            return 'error', f'could not create a simulator: {made.stderr.strip()[-200:]}', time.time() - started
        udid = made.stdout.strip()
        if simctl('bootstatus', udid, '-b', timeout=600).returncode != 0:
            return 'error', 'the launch simulator did not boot', time.time() - started
        installed = simctl('install', udid, str(app), timeout=600)
        if installed.returncode != 0:
            return 'error', f'could not install the Release app: {installed.stderr.strip()[-200:]}', time.time() - started
        out, err = evidence / 'release-launch.stdout.log', evidence / 'release-launch.stderr.log'
        reports = Path.home() / 'Library/Logs/DiagnosticReports'
        since = time.time()
        launched = simctl('launch', f'--stdout={out}', f'--stderr={err}', udid, BUNDLE_ID)
        if launched.returncode != 0:
            return 'failure', f'the Release app did not launch: {launched.stderr.strip()[-200:]}', time.time() - started
        pid = int((re.search(r':\s*(\d+)\s*$', launched.stdout.strip()) or re.search(r'(\d+)', launched.stdout)).group(1))
        alive = True
        deadline = time.time() + LAUNCH_SECONDS
        while time.time() < deadline:
            time.sleep(2)
            try:
                os.kill(pid, 0)  # a simulator app is a process on the host
            except ProcessLookupError:
                alive = False
                break
            except PermissionError:
                pass
        time.sleep(3)  # let a crash report land
        text = err.read_text(errors='replace') if err.exists() else ''
        state, line = launch_verdict(alive, text, new_crash_reports(reports, since))
        return state, line, time.time() - started
    except (OSError, ValueError, KeyError, AttributeError, RuntimeError, subprocess.TimeoutExpired) as error:
        return 'error', f'the plain launch stopped: {error!r}', time.time() - started
    finally:
        if udid:
            simctl('shutdown', udid)
            simctl('delete', udid)


def command_run(args) -> int:
    os.chdir(ROOT)
    os.environ['SM_XCODE_OPTIMIZE'] = '1'
    evidence = Path(args.evidence)
    evidence.mkdir(parents=True, exist_ok=True)
    started = time.time()
    names = B.parse_tests(args.tests) if args.tests else default_tests(ROOT)
    details, results, verdict = [], {'passed': 0, 'failed': [], 'retried': []}, 'INCONCLUSIVE'
    build_state, build_line, build_seconds = release_build(evidence)
    if build_state != 'success':
        verdict = {'failure': 'FAIL'}.get(build_state, 'INCONCLUSIVE')
        details = [build_line]
    try:
        if build_state != 'success':
            raise _Skip()
        lane = T.load_lane_t3()
        from test_inventory import plan_tests
        plans = {plan: plan_tests(ROOT, name) for plan, name in lane.PLANS.items()}
        grouped, unknown = B.group(names, plans)
        if unknown:
            verdict, details = 'FAIL', [f'No app test plan holds: {", ".join(unknown)}. A named test that does not '
                                        'exist is a failure.']
        else:
            verdict, _, details, _, results = T.run_suite(args.sha, args.run_id, evidence, grouped=grouped,
                                                          label='release-launch', log_retries=False)
    except _Skip:
        pass
    except Exception as error:  # noqa: BLE001 - a stop in the machinery is a runner fault, not the commit's
        details = [f'release_launch.py stopped: {error!r}']
    tests_state = T.state_after_build_fault(T.VERDICT_STATE.get(verdict, 'error'), results,
                                            T.fetch_fault_in_builds(evidence))
    tests_seconds = time.time() - started - build_seconds
    launch_state, launch_line, launch_seconds = None, 'not run: the Release tests did not pass', 0.0
    app = release_app(ROOT)
    if tests_state == 'success' and app:
        launch_state, launch_line, launch_seconds = plain_launch(app, evidence)
    elif tests_state == 'success':
        launch_state, launch_line = 'error', 'the Release build left no SpokenMarginsApp.app to launch'
    state = overall(tests_state, launch_state)
    if state == 'success':
        text = (f'Release compiled; {results.get("passed", 0)} optimised screen tests passed; app launched; '
                f'{round((time.time() - started) / 60)} min')
    elif build_state != 'success':
        text = build_line
    elif tests_state != 'success':
        text = 'Optimised screen tests: ' + T.description(tests_state, results, details)
    else:
        text = f'Release launch: {launch_line}'
    record = {'sha': args.sha, 'state': state, 'description': T.truncate(text, T.DESCRIPTION_LIMIT), 'tests': names,
              'tests_state': tests_state, 'launch_state': launch_state, 'launch': launch_line,
              'build_state': build_state,
              'minutes': {'release_build': round(build_seconds / 60, 1), 'screen_tests': round(tests_seconds / 60, 1), 'launch': round(launch_seconds / 60, 1),
                          'total': round((time.time() - started) / 60, 1)},
              'passed': results.get('passed', 0), 'failed': [t for t, _ in results.get('failed', [])][:T.FAILURES_SHOWN],
              'details': [T.truncate(d, 500) for d in details[:15]]}
    Path(args.out).write_text(json.dumps(record, indent=2) + '\n')
    T.write_outputs(state=state)
    T.write_summary('\n'.join([f'## release-launch on `{args.sha[:7]}`: {state}', '', record['description'], '',
                               f'- Release build: {build_line}',
                               f'- Optimised screen tests: {tests_state} ({record["passed"]} passed)',
                               f'- Plain launch: {launch_line}',
                               f'- Minutes: {record["minutes"]}', *[f'- {d}' for d in record['details']]]))
    print(f'release-launch on {args.sha[:7]}: {state} ({record["description"]}); minutes {record["minutes"]}', flush=True)
    return 0 if state == 'success' else 1


def payload(state: str, text: str, run_url: str) -> dict:
    """main_t3.py's status payload under this check's own context."""
    return {**T.status_payload(state, run_url, text), 'context': CONTEXT}


def post(sha: str, state: str, text: str, run_url: str) -> None:
    T.gh('api', '-X', 'POST', f'repos/{T.repo()}/statuses/{sha}', '--input', '-',
         stdin=json.dumps(payload(state, text, run_url)))


def command_status(args) -> int:
    try:
        result = json.loads(Path(args.result).read_text())
    except (OSError, ValueError):
        result = None
    state, text = status_from_result(result)
    if isinstance(result, dict) and result.get('sha') not in (None, args.sha):
        state, text = 'error', 'the result file names another commit'
    post(args.sha, state, text, args.run_url)
    print(f'{CONTEXT} {state} on {args.sha[:7]}: {text}')
    return 0


def command_pending(args) -> int:
    post(args.sha, 'pending', 'compiling Release and opening its screens on an iPhone-sized stack', args.run_url)
    return 0


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split('\n\n')[0])
    sub = parser.add_subparsers(dest='command', required=True)
    run = sub.add_parser('run')
    run.add_argument('--sha', required=True, type=G.full_sha)
    run.add_argument('--out', required=True)
    run.add_argument('--tests', default='', help='test classes instead of RELEASE_LAUNCH_TESTS')
    run.add_argument('--run-id', default=os.environ.get('GITHUB_RUN_ID', 'local'))
    run.add_argument('--evidence', default=os.environ.get('SM_LANE_EVIDENCE_DIR', str(ROOT / 'artifacts/release-launch')))
    status = sub.add_parser('status')
    status.add_argument('--result', required=True)
    status.add_argument('--sha', required=True, type=G.full_sha)
    status.add_argument('--run-url', required=True)
    pending = sub.add_parser('pending')
    pending.add_argument('--sha', required=True, type=G.full_sha)
    pending.add_argument('--run-url', required=True)
    args = parser.parse_args(argv)
    return {'run': command_run, 'status': command_status, 'pending': command_pending}[args.command](args)


if __name__ == '__main__':
    sys.exit(main())
