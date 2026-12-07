"""Booting lane simulators safely. Used by scripts/lane-sim-boot (the Test Desk), the runner, and
verify-tests.py, so every lane boot follows the same rules.

Two SpringBoard crash floods reached the owner's screen (2026-09-28 17:46, 2026-09-29 09:58, #184).
Both followed a `simctl boot` that failed with "Invalid argument" and then a retry on the same device.
So each boot:
- refuses a device marked unsafe (a failed boot or a crash during boot marks it);
- holds the Mac-wide simulator-boot lock, so one simulator boots at a time;
- never boots a third simulator (the slots in lane_slots.py decide whether a second may run);
- holds both build slots, so no build runs while a simulator boots;
- never retries a failed `simctl boot`: it shuts the device down and marks it unsafe;
- at a boot stall (SpringBoard restarted or vanished while booting, or the device shut itself down mid-boot
  and stayed down for SELF_SHUTDOWN_GRACE, #5469), boot_with_retry deletes that device and
  boots one fresh device in its place, once, for callers that can make one, unless a crash report for the stalled
  device lands within LATE_REPORT_WAIT (a possible flood: no retry); each stall is logged on #1802;
- treats an isolated crash of an Apple system process during boot as a warning, named in `info['crash_warnings']`
  and the log (AGENTS.md: continue after a lone crash); our own processes, SpringBoard, an unreadable report
  and a flood (three of the same process within a minute) still stop the run;
- watches the device's SpringBoard process until it is ready, and stops at the first restart or
  disappearance (crash reports reach DiagnosticReports about 80 s late, after a flood is under way),
  with crash reports as a second signal.
The whole simulator job holds a Mac-wide simulator slot (lane_slots.py). A second job (say the
runner's T3 beside the Test Desk's T4) may start only while memory pressure is normal; the watcher
goes back to one simulator if pressure sits at warn for 10 minutes with two up, and the runner does
when a two-simulator run times out (the lead's brake, #184); that switch-off expires after a cooldown
once pressure is normal (#2157). After the boot, a background watcher
(`lane-sim-boot --watch`) keeps watching SpringBoard, shuts the device down and marks it unsafe at
the first crash, and holds the job's simulator slot until the device is gone.
`lane-sim-boot --done <udid>` tells the watcher a shutdown is coming, so it isn't counted as a
crash, then shuts the device down and deletes it; the slot frees when the watcher exits.
A fresh device's first boot migrates data for several minutes, hence the long readiness wait.
The Test Desk reuses a small pool of devices, erased between runs, instead of creating one per run
(lane_sim_pool.py, #688); the boot rules above apply to them unchanged.

The unsafe list is ~/Library/Caches/SpokenMarginsLane/unsafe-simulators.json. The lane guard blocks
any command naming a device on it, except deleting or shutting it down.
Stdlib only, Python 3.9-compatible.
"""
from __future__ import annotations

import contextlib
import datetime
import fcntl
import json
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys
import time

from simctl_preflight import bounded_output, problem as simctl_problem
from lane_slots import (annotate_holder, build_slot_file, disable_second_slot, memory_pressure_level, second_slot_back_on_at, simulator_boot_lock,
                        simulator_jobs_running, state_dir, PRESSURE_NAMES, SLOTS)

# iOS 27's Apple Intelligence services crash-flood on this Mac (#184). A GitHub-hosted Mac sets SM_LANE_IOS_MAJOR:
# main-t3 and branch-t3 install iOS 26.5 first and stop rather than use another iOS (#5221); the report names the
# runtime it used.
IOS_MAJOR = int(os.environ.get('SM_LANE_IOS_MAJOR') or 26)
DEVICE_TYPE = 'com.apple.CoreSimulator.SimDeviceType.iPhone-17'
FIRST_BOOT_TIMEOUT = 900
LOCK_WAIT = 1800
MAX_BOOTED = 2  # hard cap; lane_slots decides when a second simulator job may start (#184)
# Back to one simulator if pressure sits at warn this long while two are up (the lead's brake, #184).
TWO_SIMULATOR_WARN_LIMIT = 600
LANE_REPO = 'Spoken-Margins/spoken-margins-native'
LANE_ISSUE = 184
RELEASE_WAIT = 130
# Both boots the watcher stopped on 2026-09-29 happened under memory pressure (#184), so a boot first
# waits, holding the build slots so no new build adds to it, for pressure to be normal again.
PRESSURE_WAIT = 600
# Three first boots on 2026-09-29 stopped on a SpringBoard change in their first 8-12 s with no crash
# report. The owner accepted "one simulator failure or crash" (#184), so during the first 30 s of a
# first boot one change is tolerated; a second, or any crash report, still stops the boot, and the
# watcher rechecks crash reports for a while after the boot (they land about 80 s late).
FIRST_BOOT_TOLERANCE = 30
LATE_REPORT_WAIT = 150
SELF_SHUTDOWN_GRACE = 10  # seconds a device stays down mid-boot before that counts as a stall (#5469)
CRASH_POLL_SECONDS = 1.0


def crash_reports_dir() -> Path:
    return Path(os.environ.get('SM_LANE_CRASH_REPORTS') or Path.home() / 'Library/Logs/DiagnosticReports')


class BootError(Exception):
    """The device isn't ready and must not be retried as is.

    stall is True for a boot stall: SpringBoard restarted or vanished while booting, with no crash report.
    Those were 26 of 45 INCONCLUSIVE integration runs and 22 of 42 INCONCLUSIVE T3s from 10-09 to 10-16, on
    fresh devices too (#705, #1389), so boot_with_retry gives them one fresh device.
    """

    def __init__(self, message: str, stall: bool = False):
        super().__init__(message)
        self.stall = stall


def simctl() -> list[str]:
    return shlex.split(os.environ.get('SM_LANE_SIMCTL', 'xcrun simctl'))


# A `simctl list` normally answers in about a second; 60 s is the stuck case (#2591), not a slow one.
SIMCTL_TIMEOUT = 60


def ensure_simctl_ready() -> None:
    """Raise BootError, naming the fix, when `xcrun simctl` would wait on Xcode's first-launch install (#2591).

    Skipped for a stand-in simctl (SM_LANE_SIMCTL, the tests' fakes). Costs one plist read and one small file read."""
    if os.environ.get('SM_LANE_SIMCTL'):
        return
    found = simctl_problem()
    if found:
        raise BootError(found)


def simctl_output(args: list, timeout: float = SIMCTL_TIMEOUT) -> str:
    """`simctl <args>`'s output, after the first-launch preflight; a timeout kills its whole process group, so no
    `xcodebuild -runFirstLaunch` child is orphaned (17 were on 2026-10-24, #2591)."""
    ensure_simctl_ready()
    return bounded_output(simctl() + list(args), timeout=timeout)


def unsafe_path() -> Path:
    return state_dir() / 'unsafe-simulators.json'


# A simulator udid is a UUID; the tests' fixture ids look like `BAD-0001`. Anything else, such as the one-letter `U`
# that blocked every integration run from 2026-11-18 through the guard's old substring match, names no device.
UDID_SHAPE = re.compile(r'[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}|[A-Z]+-[0-9]+')


def is_udid(key) -> bool:
    return isinstance(key, str) and UDID_SHAPE.fullmatch(key) is not None


def unsafe_devices() -> dict:
    """The marked devices; keys that aren't udid-shaped are left out, so a malformed entry can't hold anything."""
    try:
        marked = json.loads(unsafe_path().read_text())
    except (OSError, ValueError):
        return {}
    return {key: info for key, info in marked.items() if is_udid(key)} if isinstance(marked, dict) else {}


def mark_unsafe(udid: str, reason: str) -> None:
    if not is_udid(udid):
        raise ValueError(f'not a simulator udid: {udid!r}')
    devices = unsafe_devices()
    devices[udid] = {'reason': reason, 'marked': datetime.datetime.now().isoformat(timespec='seconds')}
    unsafe_path().parent.mkdir(parents=True, exist_ok=True)
    unsafe_path().write_text(json.dumps(devices, indent=2, sort_keys=True) + '\n')


def booted_udids() -> set:
    listing = json.loads(simctl_output(['list', 'devices', 'booted', '--json']))
    return {d['udid'] for group in listing.get('devices', {}).values() for d in group}


def is_available(udid: str) -> bool:
    """Whether simctl still lists the device as available; True when simctl can't say."""
    try:
        listing = json.loads(simctl_output(['list', 'devices', 'available', '--json']))
    except (OSError, ValueError, subprocess.SubprocessError):
        return True
    return any(d.get('udid') == udid for group in listing.get('devices', {}).values() for d in group)


def pick_device_type(listing: dict, preferred: str = DEVICE_TYPE, supported: set | None = None, survey: str = '') -> str:
    """The device type to create: `preferred` when this Xcode has it, else its newest plain iPhone.

    `listing` is `simctl list devicetypes --json`. A hosted Mac's image can ship a different set of phones than the
    build Macs (#2557's audit); a type the image lacks used to fail `simctl create` with "Invalid device type".
    `supported` limits the choice to the types the runtime accepts: the hosted xcode-27 image lists iPhone-17, but
    its iOS 27 runtime refuses it ("Incompatible device", simctl code 403). With no usable iPhone it fails loudly,
    naming what the image has, and `survey` (`runtime_survey`) adds every runtime's phones so one report shows the gap.
    """
    found = [t.get('identifier', '') for t in listing.get('devicetypes', [])]
    if supported is not None:
        found = [identifier for identifier in found if identifier in supported]
    if preferred in found:
        return preferred
    plain = []
    for identifier in found:
        match = PLAIN_IPHONE.fullmatch(identifier)
        if match:
            plain.append((int(match.group(1)), identifier))
    if plain:
        return max(plain)[1]
    raise BootError(f'No iPhone simulator device type is installed for this runtime (wanted {preferred}). '
                    f'This Xcode and runtime have: {", ".join(found) or "none"}.' + (f' Runtimes: {survey}.' if survey else ''))


PLAIN_IPHONE = re.compile(r'com\.apple\.CoreSimulator\.SimDeviceType\.iPhone-(\d+)')


def runtimes_listing() -> dict | None:
    """`simctl list runtimes --json`, or None when simctl does not give one."""
    try:
        listing = json.loads(simctl_output(['list', 'runtimes', '--json'], timeout=60))
    except (OSError, ValueError, subprocess.SubprocessError):
        return None
    return listing if isinstance(listing, dict) else None


def runtime_device_types(runtime: str, listing: dict | None = None) -> set | None:
    """The device types `runtime` accepts, or None when simctl does not say (then nothing is limited)."""
    listing = runtimes_listing() if listing is None else listing
    try:
        for entry in (listing or {}).get('runtimes', []):
            if entry.get('identifier') == runtime and entry.get('supportedDeviceTypes'):
                return {t.get('identifier') for t in entry['supportedDeviceTypes']}
    except (AttributeError, TypeError):
        pass
    return None


def runtime_survey(listing: dict | None) -> str:
    """Each iOS runtime and the phones it accepts, e.g. "iOS-27-0: iPhone-17, iPhone-Duo; iOS-27-1: iPhone-Duo"."""
    parts = []
    for entry in (listing or {}).get('runtimes', []):
        if entry.get('platform') != 'iOS':
            continue
        types = [t.get('identifier', '').rsplit('.', 1)[-1] for t in entry.get('supportedDeviceTypes') or []]
        phones = [t for t in types if t.startswith('iPhone')]
        parts.append(f'{entry.get("identifier", "?").rsplit(".", 1)[-1]}: ' + (', '.join(phones) or 'no iPhone types listed'))
    return '; '.join(parts)


def device_type(runtime: str | None = None) -> str:
    """`pick_device_type` for this Mac and `runtime`; the usual iPhone when simctl can't list device types."""
    try:
        listing = json.loads(simctl_output(['list', 'devicetypes', '--json'], timeout=60))
    except (OSError, ValueError, subprocess.SubprocessError):
        return DEVICE_TYPE
    if not isinstance(listing, dict) or not listing.get('devicetypes'):
        return DEVICE_TYPE
    runtimes = runtimes_listing() if runtime else None
    return pick_device_type(listing, supported=runtime_device_types(runtime, runtimes) if runtime else None,
                            survey=runtime_survey(runtimes))


def pick_runtime(listing: dict, major: int | None = None, preferred: str = DEVICE_TYPE) -> str | None:
    """The runtime to test on, chosen together with its phone (the hosted xcode-27 image has iOS 27.0 and 27.1, and
    27.1 accepted only iPhone-Duo, which the first hosted T3 after #2571 died on).

    Of the available iOS runtimes of `major`: the newest that accepts `preferred`; else the newest that accepts any
    plain iPhone (`iPhone-N`, so not Duo, Fold, Air or Pro, whose screens the tests don't assume); else the newest, so
    the clone step fails with `runtime_survey` naming every runtime. A runtime that lists no types is not limited.
    None when no runtime of that major is available. `major` is IOS_MAJOR unless given, read when called, not when
    this module loads, so a test can pin it.
    """
    major = IOS_MAJOR if major is None else major
    usable = [r for r in listing.get('runtimes', [])
              if r.get('isAvailable') and r.get('platform') == 'iOS' and r.get('version', '').split('.')[0] == str(major)]
    usable.sort(key=lambda r: [int(x) for x in r['version'].split('.')], reverse=True)

    def types(entry):
        return {t.get('identifier') for t in entry['supportedDeviceTypes']} if entry.get('supportedDeviceTypes') else None

    for accepts in (lambda t: t is None or preferred in t,
                    lambda t: t is None or any(PLAIN_IPHONE.fullmatch(i or '') for i in t)):
        for entry in usable:
            if accepts(types(entry)):
                return entry['identifier']
    return usable[0]['identifier'] if usable else None


def newest_runtime(major: int | None = None) -> str | None:
    return pick_runtime(json.loads(simctl_output(['list', 'runtimes', '--json'])), major)


def restart_coresimulator() -> None:
    """Kill CoreSimulatorService; launchd starts a fresh one on the next simctl call, which rescans the runtimes."""
    subprocess.run(['killall', '-9', 'com.apple.CoreSimulator.CoreSimulatorService'], capture_output=True, timeout=30)
    simctl_output(['list', 'runtimes'], timeout=120)


def create_device(name: str, phone: str, runtime: str, out=sys.stderr) -> str:
    """`simctl create`, tried once more on a GitHub-hosted runner after a fresh CoreSimulatorService.

    A hosted Mac that downloaded iOS 26.5 minutes earlier, and still lists it as available, sometimes refuses it with
    "Invalid runtime" (#5570: runs 47765304711 and 47816221805, builds 23F73 and 23F77 alike, while other runs of both
    builds passed). A restart kills every running simulator, so it happens only on a hosted runner with none booted;
    on a shared lane Mac it would stop other jobs' simulators, so there the error stands."""
    try:
        return simctl_output(['create', name, phone, runtime], timeout=120).strip()
    except subprocess.CalledProcessError as error:
        if os.environ.get('SM_LANE_GITHUB_HOSTED') != '1' or booted_udids():
            raise
        print(f'[lane] simctl create {runtime.rsplit(".", 1)[-1]} failed (exit {error.returncode}) on a hosted runner; '
              'restarting CoreSimulatorService and trying once more (#5570)', file=out, flush=True)
    restart_coresimulator()
    return simctl_output(['create', name, phone, runtime], timeout=120).strip()


def create_temporary(name: str) -> str:
    """Create a fresh iPhone on the newest iOS 26 runtime. The caller deletes it when done."""
    runtime = newest_runtime()
    if not runtime:
        raise BootError(f'No iOS {IOS_MAJOR} simulator runtime is installed.')
    return create_device(name, device_type(runtime), runtime)


def template_fault(unsafe: dict | None, report: Path | None, state: str | None) -> str:
    """Why a first-booted template can't be cloned: its unsafe mark, a late crash report, or its state after release."""
    reasons = []
    if unsafe:
        reasons.append(f'marked unsafe: {unsafe.get("reason", "no reason given")}')
    if report:
        reasons.append(f'late crash report {report.name}')
    if state is None:
        reasons.append('gone from simctl\'s device list after release')
    elif state != 'Shutdown':
        reasons.append(f'state {state} after release')
    return '; '.join(reasons) or 'no reason recorded'


def clone_temporary(name: str, runtime: str, out=sys.stderr) -> str:
    """Clone the lane's clean, first-booted template. The caller holds a simulator slot.

    Only this function creates/boots the template; tests never install anything into it. The
    state file is a completion marker, written after shutdown and the late-report check. A lock
    prevents two jobs warming or cloning a half-prepared template. Runtime and Xcode changes
    invalidate it. An unsafe or missing template is replaced, never booted again.
    """
    directory = state_dir()
    directory.mkdir(parents=True, exist_ok=True)
    marker = directory / 't3-template.json'
    template_name = 'SM Lane T3 template'
    toolchain = subprocess.check_output(['xcodebuild', '-version'], text=True, timeout=30).strip()
    phone = device_type(runtime)
    print(f'[lane] simulator pair: {runtime.rsplit(".", 1)[-1]} with {phone.rsplit(".", 1)[-1]}', file=out, flush=True)
    key = [runtime, phone, toolchain]
    with (directory / 't3-template.lock').open('a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        try:
            saved = json.loads(marker.read_text())
        except (OSError, ValueError):
            saved = {}
        if not isinstance(saved, dict):
            saved = {}

        def owned_devices():
            listed = json.loads(simctl_output(['list', 'devices', 'available', '--json'], timeout=120))['devices']
            return {d['udid']: (r, d) for r, group in listed.items() for d in group
                    if d.get('name') == template_name and d.get('deviceTypeIdentifier') == phone}

        owned = owned_devices()
        udid = saved.get('udid')
        ready = (bool(saved.get('boot_window')) and saved.get('key') == key and udid in owned and owned[udid][0] == runtime
                 and owned[udid][1].get('state') == 'Shutdown' and udid not in unsafe_devices())
        if ready:
            report = late_report(crash_reports_dir(), udid, saved['boot_window'], [])
            if report:
                mark_unsafe(udid, f'late crash report for template boot: {report.name}')
                ready = False
        if not ready:
            marker.unlink(missing_ok=True)
            # Only retire devices this function owns, never an arbitrary UDID from a state file.
            for old in owned:
                release(old)
            def create():
                return create_device(template_name, phone, runtime, out=out)

            def replace(stalled):
                release(stalled)
                return create()

            udid = create()
            info = {}
            completed = False
            try:
                try:
                    udid, _ = boot_with_retry(udid, f'T3 template first boot (for {name})', replace, out=out, info=info,
                                              first_boot=True)
                finally:
                    udid = info.get('udid', udid)  # after a stall, the fresh template is the one to keep or delete
                start_watcher(udid, Path(__file__).resolve().with_name('lane-sim-boot'),
                              crash_window=info.get('boot_window'))
                # Once per template: give delayed boot crash reports time to reach the watcher.
                # A failed template is deleted; no clone inherits its state and no boot is retried.
                time.sleep(LATE_REPORT_WAIT)
                completed = udid not in unsafe_devices()
            finally:
                release(udid, keep=completed)
            report = late_report(crash_reports_dir(), udid, info['boot_window'], [])
            stopped = owned_devices().get(udid)
            if udid in unsafe_devices() or report or not stopped or stopped[1].get('state') != 'Shutdown':
                # Say which, so the next fault is explained from its own log, not guessed (#5469: run 46203035950
                # said only "unsafe or did not shut down").
                why = template_fault(unsafe_devices().get(udid), report, stopped[1].get('state') if stopped else None)
                if report:
                    mark_unsafe(udid, f'late crash report for template boot: {report.name}')
                if completed:
                    release(udid)
                raise BootError(f'The T3 template was unsafe or did not shut down ({why}); it was deleted and no '
                                'clone was made.')
            marker.write_text(json.dumps({'udid': udid, 'key': key, 'boot_window': info['boot_window']}) + '\n')
        print(f'[lane] cloning first-booted template {udid} for {name}', file=out, flush=True)
        return simctl_output(['clone', udid, name], timeout=120).strip()


def crash_reports(reports: Path):
    """The finished .ips reports. macOS writes each as a hidden `.Name-date.ips` and then renames it,
    so a hidden one is skipped, and any report can vanish between the glob and the read (#822)."""
    return (path for path in reports.glob('*.ips') if not path.name.startswith('.'))


def crash_snapshot(reports: Path) -> dict:
    snapshot = {}
    if not reports.is_dir():
        return snapshot
    for path in crash_reports(reports):
        try:
            stat = path.stat()
        except OSError:
            continue
        snapshot[path] = (stat.st_mtime_ns, stat.st_size)
    return snapshot


FLOOD_COUNT, FLOOD_SECONDS = 3, 60  # AGENTS.md: three or more crashes of the same process within a minute


def crash_process(text: str) -> tuple | None:
    """(process name, bundle id, process path) from a .ips report, or None when it can't be read.

    Line 1 is a JSON header (app_name, bundleID); the body has procName and procPath.
    """
    try:
        head = json.loads(text.split('\n', 1)[0])
    except ValueError:
        return None
    if not isinstance(head, dict):
        return None
    body = re.search(r'"procName"\s*:\s*"([^"]+)"', text)
    path = re.search(r'"procPath"\s*:\s*"([^"]+)"', text)
    name = (body.group(1) if body else None) or head.get('app_name') or head.get('name')
    if not name:
        return None
    return name, head.get('bundleID') or '', path.group(1).replace('\\/', '/') if path else ''


def crash_is_warning(process: tuple | None) -> bool:
    """An Apple system process of the simulator crashing is a warning; anything else stays a failure.

    Ours (the app and its extensions) always fails. SpringBoard stays a failure: a restart is where the #184
    flood began, and SpringBoardMonitor treats it the same way. A report that can't be read, or a process that
    isn't recognisably the simulator's own system, fails as it always did.
    """
    if process is None:
        return False
    name, bundle, path = process
    if name.startswith('SpokenMargins') or bundle.startswith('com.spokenmargins') or name == 'SpringBoard' \
            or bundle == 'com.apple.springboard':
        return False
    return bundle.startswith('com.apple.') or '/RuntimeRoot/' in path


def judge_crashes(found: list, warnings: list | None = None) -> Path | None:
    """The report that should stop the boot among found = [(path, text)], or None; the rest are warnings.

    Each warning is added to `warnings` once, as "<process> crashed (<report name>)". A flood of one process
    (FLOOD_COUNT within FLOOD_SECONDS; an unreadable time counts as inside) stops the run on its latest report.
    """
    warned, times = [], {}
    for path, text in found:
        process = crash_process(text)
        if not crash_is_warning(process):
            return path
        when = report_time(text)
        times.setdefault(process[0], []).append((when, path))
        warned.append((process[0], path))
    for entries in times.values():
        dated = sorted(entries, key=lambda e: (e[0] is None, e[0] or 0))
        for index in range(len(dated) - FLOOD_COUNT + 1):
            span = dated[index:index + FLOOD_COUNT]
            if any(w is None for w, _ in span) or span[-1][0] - span[0][0] <= FLOOD_SECONDS:
                return span[-1][1]
    if warnings is not None:
        for process, path in warned:
            line = f'{process} crashed ({path.name})'
            if line not in warnings:
                warnings.append(line)
    return None


def new_crash(reports: Path, baseline: dict, udid: str, warnings: list | None = None) -> Path | None:
    """The new crash report naming the device that should stop its boot, or None.

    A caller that passes `warnings` (the lane boot) gets the boot policy: an isolated crash of an Apple system
    process is recorded there and the boot goes on (crash_is_warning, judge_crashes). Without `warnings` the
    first report is returned as before: verify-tests.py and check_posterboard_repair.py count crashes themselves.
    """
    if not reports.is_dir():
        return None
    found = []
    for path in crash_reports(reports):
        try:
            stat = path.stat()
            if baseline.get(path) == (stat.st_mtime_ns, stat.st_size):
                continue
            text = path.read_text(errors='replace')
        except OSError:
            continue
        if f'com.apple.CoreSimulator.SimDevice.{udid}' in text:
            found.append((path, text))
    if warnings is None:
        return found[0][0] if found else None
    return judge_crashes(found, warnings)


def device_processes(udid: str, ps_output: str | None = None) -> tuple:
    """(launchd_sim pid, SpringBoard pid) for a booted device, read from `ps`; None where absent."""
    text = ps_output if ps_output is not None else subprocess.check_output(['ps', '-axo', 'pid=,ppid=,command='], text=True)
    rows = []
    for line in text.splitlines():
        parts = line.strip().split(None, 2)
        if len(parts) == 3 and parts[0].isdigit() and parts[1].isdigit():
            rows.append((int(parts[0]), int(parts[1]), parts[2]))
    launchd = next((pid for pid, _, command in rows
                    if command.split(' ', 1)[0].endswith('launchd_sim') and f'/{udid}/' in command), None)
    springboard = next((pid for pid, parent, command in rows
                        if launchd is not None and parent == launchd and command.endswith('SpringBoard.app/SpringBoard')),
                       None)
    return launchd, springboard


class SpringBoardMonitor:
    """Notices SpringBoard crashing on one device from its process ID, at once.

    check() returns a description of a crash, 'shut down' when the device is gone, or None.
    A vanished SpringBoard counts only if the device is still running after a short grace, because
    an intentional shutdown also ends SpringBoard a moment before launchd_sim.
    """

    def __init__(self, udid: str, processes=None, grace: float = 3.0, clock=time.monotonic, on_event=None):
        self.udid, self.grace, self.clock = udid, grace, clock
        self.processes = processes if processes is not None else device_processes
        self.seen, self.vanished_at, self.latest, self.shutdown_noted = None, None, None, False
        self.was_up = False  # a SpringBoard was seen once; accept() can clear `seen` but a shutdown still counts (#5469)
        self.on_event = on_event  # records each SpringBoard change, to find out why some first boots see one

    def accept(self) -> None:
        """Take the current SpringBoard (or its absence) as the new normal after a tolerated change."""
        self.seen, self.vanished_at = self.latest, None

    def note(self, text: str) -> None:
        if self.on_event:
            self.on_event(text)

    def check(self) -> str | None:
        launchd, springboard = self.processes(self.udid)
        self.latest = springboard
        if launchd is None:
            up = self.seen is not None or self.was_up
            if up and not self.shutdown_noted:
                self.note('device shut down')
                self.shutdown_noted = True
            return 'shut down' if up else None
        if springboard is not None:
            self.was_up = True
            if self.seen is not None and springboard != self.seen:
                self.note(f'SpringBoard pid {springboard} replaced pid {self.seen}')
                return f'SpringBoard restarted (pid {self.seen} -> {springboard})'
            if self.seen is None:
                self.note(f'SpringBoard pid {springboard} up (launchd_sim {launchd})')
            self.seen, self.vanished_at = springboard, None
            return None
        if self.seen is None:
            return None  # still booting
        if self.vanished_at is None:
            self.note(f'SpringBoard pid {self.seen} gone, launchd_sim {launchd} still running')
            self.vanished_at = self.clock()
            return None
        if self.clock() - self.vanished_at >= self.grace:
            return f'SpringBoard (pid {self.seen}) vanished while the device kept running'
        return None


def watch_files(udid: str) -> tuple:
    folder = state_dir()
    return folder / f'watch-{udid}.stop', folder / f'watch-{udid}.log', folder / f'watch-{udid}.pid'


def report_time(text: str) -> float | None:
    """When the crash in a .ips report happened.

    The body's captureTime is the crash; the header's timestamp is when the report was written, about
    80 s later (SpringBoard at 09:58:01 was written at 09:59:24), so it's only a fallback.
    """
    match = re.search(r'"captureTime"\s*:\s*"([^"]+)"', text)
    try:
        stamp = match.group(1) if match else json.loads(text.split('\n', 1)[0])['timestamp']
        return datetime.datetime.strptime(stamp, '%Y-%m-%d %H:%M:%S.%f %z').timestamp()
    except (ValueError, KeyError, TypeError, AttributeError):
        return None


def late_report(reports: Path, udid: str, window: tuple, warnings: list | None = None) -> Path | None:
    """A crash report naming the device for a crash inside the boot window (a later app crash doesn't count).

    With `warnings`, only a report that should stop the run counts and isolated system-process crashes go there;
    without it, the first report counts, as in new_crash.
    """
    start, end = window
    if not reports.is_dir():
        return None
    found = []
    for path in crash_reports(reports):
        try:
            if path.stat().st_mtime < start:
                continue
            text = path.read_text(errors='replace')
        except OSError:
            continue
        when = report_time(text)
        if f'com.apple.CoreSimulator.SimDevice.{udid}' in text and when is not None and start - 1 <= when <= end + 1:
            found.append((path, text))
    if warnings is None:
        return found[0][0] if found else None
    return judge_crashes(found, warnings)


def watch(udid: str, poll: float = 1.0, monitor: SpringBoardMonitor | None = None, crash_window: tuple | None = None,
          now=time.time) -> str:
    """Watch a booted device until it shuts down or is released; stop it at the first SpringBoard crash.

    With crash_window (the boot's start and end, epoch seconds), it also looks for crash reports of a crash
    during the boot until LATE_REPORT_WAIT after it, and marks the device unsafe after the fact if one
    appears (the device keeps running; the guard then refuses further commands on it).
    """
    stop_flag, _, _ = watch_files(udid)
    monitor = monitor or SpringBoardMonitor(udid)
    recheck = crash_window
    warn_since = None
    seen_warnings, logged = [], 0
    while True:
        # The brake: with two simulators up, pressure at warn for too long means back to one.
        if simulator_jobs_running() >= 2 and memory_pressure_level() not in (1, None):
            warn_since = warn_since or now()
            if now() - warn_since > TWO_SIMULATOR_WARN_LIMIT and back_to_one_simulator(
                    f'memory pressure stayed above normal for over {TWO_SIMULATOR_WARN_LIMIT // 60} min with two '
                    f'simulators up (seen by the watcher for {udid}).'):
                print('[lane] second simulator slot switched off: pressure stayed above normal', flush=True)
        else:
            warn_since = None
        if recheck and now() > recheck[1] + LATE_REPORT_WAIT:
            print(f'[lane] no crash report for the boot of {udid}', flush=True)
            recheck = None
        if recheck:
            found = late_report(crash_reports_dir(), udid, recheck, seen_warnings)
            for line in seen_warnings[logged:]:
                print(f'[lane] warning: {line} during the boot of {udid}; not a stop', flush=True)
                record_event(udid, f'late crash warning: {line}')
            logged = len(seen_warnings)
            if found:
                mark_unsafe(udid, f'late crash report for a crash during boot: {found.name}')
                print(f'[lane] {found.name} reports a crash during the boot of {udid}; marked unsafe', flush=True)
                record_event(udid, f'late crash report: {found.name}; marked unsafe')
                recheck = None
        if stop_flag.exists():
            # Released: keep any simulator slot this process holds until the device is really gone.
            deadline = time.monotonic() + RELEASE_WAIT
            while monitor.processes(udid)[0] is not None and time.monotonic() < deadline:
                time.sleep(poll)
            return 'released'
        seen = monitor.check()
        if seen == 'shut down':
            return 'shut down'
        if seen:
            stop(udid, f'{seen} after boot')
            return f'crash: {seen}; shut down and marked unsafe'
        time.sleep(poll)


def start_watcher(udid: str, helper: Path, slot=None, crash_window: tuple | None = None) -> None:
    """Run `lane-sim-boot --watch <udid>` in the background, logging next to the lane's other state.

    With slot (an open simulator-slot handle), the watcher inherits it and holds the slot until it exits.
    """
    stop_flag, log, pid_file = watch_files(udid)
    stop_flag.unlink(missing_ok=True)
    log.parent.mkdir(parents=True, exist_ok=True)
    with log.open('a') as handle:
        window = ['--crash-window', f'{crash_window[0]:.3f}', f'{crash_window[1]:.3f}'] if crash_window else []
        watcher = subprocess.Popen([sys.executable, str(helper), '--watch', udid, *window], stdout=handle,
                                   stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL, start_new_session=True,
                                   pass_fds=(slot.fileno(),) if slot else ())
    pid_file.write_text(f'{watcher.pid}\n')
    if slot:
        annotate_holder(slot, udid=udid, watcher_pid=watcher.pid)


def release(udid: str, wait: float = RELEASE_WAIT, keep: bool = False) -> None:
    """Tell the watcher a shutdown is coming, shut the device down, delete it, and wait for the watcher.

    keep leaves the device in place (a Test Desk pool device, lane_sim_pool.py), for the caller to erase.
    """
    stop_flag, _, pid_file = watch_files(udid)
    stop_flag.parent.mkdir(parents=True, exist_ok=True)
    stop_flag.write_text('released\n')
    try:
        subprocess.run(simctl() + ['shutdown', udid], capture_output=True, timeout=120)
        if not keep:
            subprocess.run(simctl() + ['delete', udid], capture_output=True, timeout=120)
    except subprocess.TimeoutExpired:
        # A release in a `finally` after a crash stop would otherwise replace the crash with a bare timeout, which
        # main_t3.py's template retry takes as a plain runner fault (#4438 audit on 7d4bb58). Keep the reason.
        unsafe = unsafe_devices().get(udid)
        if unsafe:
            raise BootError(f'the release timed out after 120 seconds. The device is marked unsafe: '
                            f'{unsafe.get("reason", "no reason recorded")}') from None
        raise
    try:
        pid = int(pid_file.read_text())
    except (OSError, ValueError):
        pid = None
    deadline = time.monotonic() + wait
    while pid and time.monotonic() < deadline:
        try:
            os.kill(pid, 0)
        except ProcessLookupError:
            break
        time.sleep(0.1)
    stop_flag.unlink(missing_ok=True)
    pid_file.unlink(missing_ok=True)


def record_event(udid: str, text: str) -> None:
    """Append to the Mac-wide boot log, which keeps good boots' events too (#184)."""
    try:
        with (state_dir() / 'boot-events.log').open('a') as log:
            log.write(f'{datetime.datetime.now().isoformat(timespec="seconds")} {udid} {text}\n')
    except OSError:
        pass


def wait_until_ready(udid: str, is_ready, monitor, find_crash, timeout: float, clock=time.monotonic,
                     sleep=time.sleep, poll: float | None = None, out=None, tolerate_until: float | None = None,
                     record=None) -> str | None:
    """Poll until is_ready(); at a SpringBoard change or crash report, stop the device and raise.

    With tolerate_until (seconds), one SpringBoard change within that time from the start is logged
    and tolerated; returns its description, or None. The clock, sleep, monitor and crash source are
    injectable so the rules can be tested without real timing or the real DiagnosticReports folder.
    """
    started = clock()

    def note(text):
        if out is not None:
            print(f'[lane] +{clock() - started:.1f}s {text}', file=out, flush=True)
        if record is not None:
            record(f'+{clock() - started:.1f}s {text}')

    monitor.on_event = note
    tolerated = None
    shut_since = None
    while not is_ready():
        seen = monitor.check()
        # #5469: a device that shuts itself down mid-boot never becomes ready, and bootstatus keeps waiting. Main-t3's
        # template first boot on a fresh hosted Mac did this at +31 s (run 46202525033) and the run sat out the whole
        # timeout, 869 s, then ended on a timeout, which gets no fresh device. It is a stall: stop now, so
        # boot_with_retry's crash-report check and one fresh device apply.
        if seen == 'shut down':
            shut_since = clock() if shut_since is None else shut_since
            if clock() - shut_since >= SELF_SHUTDOWN_GRACE:
                stop(udid, 'shut itself down during boot')
                raise BootError(f'the device shut itself down {shut_since - started:.0f}s into its boot and stayed '
                                'down. It is marked unsafe. Delete it and use a fresh device.', stall=True)
        else:
            shut_since = None
        if seen and seen != 'shut down' and tolerate_until is not None and tolerated is None \
                and clock() - started <= tolerate_until:
            tolerated = seen
            monitor.accept()
            note(f'tolerated: {seen}, in the first {tolerate_until:.0f}s of a first boot (owner, #184); '
                 'a second change or any crash report still stops the boot')
            seen = None
        if seen and seen != 'shut down':
            stop(udid, f'{seen} during boot')
            raise BootError(f'{seen} while booting. The device is shut down and marked unsafe. '
                            'Delete it and use a fresh device.', stall=True)
        crash = find_crash()
        if crash:
            stop(udid, f'crashed during boot: {crash.name}')
            raise BootError(f'{crash.name} while booting. The device is shut down and marked '
                            'unsafe. Delete it and use a fresh device.')
        if clock() - started > timeout:
            subprocess.run(simctl() + ['shutdown', udid], capture_output=True, timeout=120)
            raise BootError(f'not ready after {timeout:.0f}s; shut down (not marked unsafe).')
        sleep(CRASH_POLL_SECONDS if poll is None else poll)
    return tolerated


@contextlib.contextmanager
def all_build_slots(label: str, out, max_wait: float):
    with contextlib.ExitStack() as stack:
        for index in range(SLOTS):  # by name: the one-slot rule during a simulator job mustn't apply here
            stack.enter_context(build_slot_file(index, label, out=out, max_wait=max_wait))
        yield


def wait_for_normal_pressure(max_wait: float, poll: float = 10, level=None, clock=time.monotonic,
                             sleep=time.sleep) -> tuple:
    """Wait up to max_wait for normal memory pressure; returns (level name, seconds waited). Never fails."""
    level = level or memory_pressure_level
    started = clock()
    while True:
        current = level()
        if current in (1, None) or clock() - started >= max_wait:
            return PRESSURE_NAMES.get(current, 'unknown'), clock() - started
        sleep(poll)


def wait_for_room(udid: str, max_wait: float, poll: float = 15, booted=booted_udids) -> None:
    started = time.monotonic()
    while True:
        running = booted() - {udid}
        if len(running) < MAX_BOOTED:
            return
        if time.monotonic() - started >= max_wait:
            raise BootError(f'another simulator stayed booted for {max_wait:.0f}s, so this one was not booted.')
        time.sleep(poll)


def announce(text: str, issue: int = LANE_ISSUE) -> None:
    """Best effort: say it on the lane's tracking issue (needs gh with a token; silent otherwise)."""
    try:
        subprocess.run([os.environ.get('SM_LANE_GH', 'gh'), 'issue', 'comment', str(issue),  # SM_LANE_GH: tests
                        '--repo', os.environ.get('GH_REPO', LANE_REPO), '--body', text], capture_output=True, timeout=60)
    except (OSError, subprocess.SubprocessError):
        pass


def back_to_one_simulator(reason: str, by_hand: bool = False) -> bool:
    """Switch the second simulator slot off, and say so on the tracking issue the first time.

    An automatic switch-off comes back on by itself after its cooldown, once memory pressure is
    normal (#2157); one made by hand stays off until `--second-slot on`.
    """
    if not disable_second_slot(reason, by_hand=by_hand):
        return False
    record_event('lane', f'second simulator slot switched off: {reason}')
    back_on = second_slot_back_on_at()
    if back_on is None:
        after = 'The second slot stays off until someone runs `scripts/lane-sim-boot --second-slot on`.'
    else:
        after = (f'The second slot comes back on by itself after '
                 f'{datetime.datetime.fromtimestamp(back_on).strftime("%Y-%m-%d %H:%M")}, once memory pressure '
                 'is normal; each repeat trip within a week doubles the wait (at most 24 h). '
                 '`scripts/lane-sim-boot --second-slot on` switches it on sooner.')
    announce(f'**Lane: back to one simulator.** {reason}\n\n{after}')
    return True


def stop(udid: str, reason: str) -> None:
    """Shut a device down for a stop-worthy reason and mark it unsafe.

    The mark comes first, and a shutdown that never answers becomes a BootError that names the reason: a bare
    TimeoutExpired named no crash, so main_t3.py's template retry (#4438) would have given a crash stop a fresh
    template."""
    mark_unsafe(udid, reason)
    try:
        subprocess.run(simctl() + ['shutdown', udid], capture_output=True, timeout=120)
    except subprocess.TimeoutExpired:
        raise BootError(f'the shutdown after a stop timed out after 120 seconds. The device is marked unsafe: '
                        f'{reason}') from None


def quiet_marker(udid: str) -> Path:
    return state_dir() / 'simulator-quiet' / udid


def mark_quiet(udid: str) -> None:
    """Record that this simulator was busy until now: its boot just finished, or an app-hosted test run just ended.

    The host app stalled at startup when launched within about 16 s of either (#705); verify-tests.py waits for
    seconds_quiet() to reach its settle time. Best effort, never raises.
    """
    try:
        marker = quiet_marker(udid)
        marker.parent.mkdir(parents=True, exist_ok=True)
        marker.touch()
        os.utime(marker)
        cutoff = time.time() - 24 * 3600
        for old in marker.parent.iterdir():  # devices are deleted after each run; their markers need not stay
            if old.stat().st_mtime < cutoff:
                old.unlink(missing_ok=True)
    except OSError:
        pass


def seconds_quiet(udid: str) -> float | None:
    """Seconds since mark_quiet for this simulator, or None when it was never marked or the marker can't be read."""
    try:
        return time.time() - quiet_marker(udid).stat().st_mtime
    except OSError:
        return None


def boot(udid: str, label: str, out=sys.stderr, timeout: float | None = None, lock_wait: float | None = None,
         info: dict | None = None, first_boot: bool = False) -> float:
    """Boot one simulator under the lane's rules and wait until it is ready. Returns seconds taken.

    Raises BootError with the reason; a failed boot or a crash during boot also marks the device unsafe.
    If info is given, it receives the memory pressure at boot, how long the boot waited for it, the boot's
    window (epoch start and end, for the watcher's late crash-report check) and any tolerated change.
    first_boot marks a device that has never booted: its first 30 s may tolerate one SpringBoard change.
    """
    info = {} if info is None else info
    timeout = FIRST_BOOT_TIMEOUT if timeout is None else timeout
    lock_wait = LOCK_WAIT if lock_wait is None else lock_wait
    reports = crash_reports_dir()
    listed = unsafe_devices().get(udid)
    if listed:
        raise BootError(f'{udid} is marked unsafe ({listed["reason"]}). Delete it and use a fresh device.')
    try:
        with simulator_boot_lock(label, out=out, max_wait=lock_wait):
            wait_for_room(udid, lock_wait)
            with all_build_slots(f'{label} (no builds while booting)', out, lock_wait):
                pressure, waited = wait_for_normal_pressure(PRESSURE_WAIT)
                period = 'two-simulator' if simulator_jobs_running() >= 2 else 'one-simulator'
                info.update(pressure=pressure, pressure_waited=round(waited), period=period)
                print(f'[lane] memory pressure at boot: {pressure} (waited {waited:.0f}s for normal); {period} period',
                      file=out, flush=True)
                started = time.monotonic()
                wall_start = time.time()
                record_event(udid, f'boot started ({"first boot" if first_boot else "existing device"}, '
                                   f'memory pressure {pressure}, {period} period)')
                baseline = crash_snapshot(reports)
                crash_warnings = info.setdefault('crash_warnings', [])
                try:
                    booted = subprocess.run(simctl() + ['boot', udid], capture_output=True, text=True, timeout=120)
                except subprocess.TimeoutExpired:
                    stop(udid, 'simctl boot hung for 120s')
                    raise BootError('simctl boot hung for 120s. The device is shut down and marked unsafe; '
                                    'do not retry it. Delete it and use a fresh device.') from None
                if booted.returncode and 'current state: Booted' not in booted.stderr:
                    detail = (booted.stderr.strip().splitlines() or [f'exit {booted.returncode}'])[-1]
                    stop(udid, f'simctl boot failed: {detail}')
                    raise BootError(f'simctl boot failed: {detail}. The device is shut down and marked unsafe; '
                                    'do not retry it. Delete it and use a fresh device.')
                ready = subprocess.Popen(simctl() + ['bootstatus', udid], stdout=subprocess.DEVNULL,
                                         stderr=subprocess.DEVNULL)
                try:
                    tolerated = wait_until_ready(udid, lambda: ready.poll() is not None, SpringBoardMonitor(udid),
                                                 lambda: new_crash(reports, baseline, udid, crash_warnings), timeout, out=out,
                                                 tolerate_until=FIRST_BOOT_TOLERANCE if first_boot else None,
                                                 record=lambda text: record_event(udid, text))
                except BootError as error:
                    record_event(udid, f'stopped: {error}')
                    raise
                finally:
                    if ready.poll() is None:
                        ready.kill()
                        ready.wait()
                if ready.returncode:
                    stop(udid, f'bootstatus exited {ready.returncode}')
                    raise BootError(f'bootstatus exited {ready.returncode}. The device is shut down and marked unsafe.')
                seconds = time.monotonic() - started
                info.update(boot_window=(wall_start, time.time()), tolerated=tolerated)
                record_event(udid, f'ready after {seconds:.0f}s' + (f', one change tolerated: {tolerated}' if tolerated
                                                                    else ', no SpringBoard change'))
                for line in crash_warnings:
                    record_event(udid, f'warning, boot goes on: {line}')
                    print(f'[lane] warning: {line} while booting {udid}; an isolated system-process crash does not stop the run',
                          file=out, flush=True)
                mark_quiet(udid)
                return seconds
    except TimeoutError as error:
        raise BootError(f'the lane stayed busy: {error}') from None
    except BootError as error:
        if 'pressure' in info:
            raise BootError(f'{error} Memory pressure at boot: {info["pressure"]}.', stall=error.stall) from None
        raise


STALL_ISSUE = 1802  # where every boot stall is logged as evidence (#705 is closed)


def stall_note(label: str, stalls: list, outcome: str) -> str:
    """The evidence-log comment for one boot with a stall: what stalled, and how the retry went."""
    lines = [f'Boot stall {outcome}: {label}, {datetime.datetime.now().isoformat(timespec="seconds")} local.']
    for number, stall in enumerate(stalls, 1):
        lines.append(f'- Boot {number}, device `{stall["udid"]}` (memory pressure {stall.get("pressure", "unknown")}): '
                     f'{stall["error"]}')
    lines.append('_Posted by the lane\'s boot rules (scripts/lane_sim.py)._')
    return '\n'.join(lines)


def post_stall(label: str, stalls: list, outcome: str) -> None:
    """The default stall log: a comment on the evidence log (STALL_ISSUE). Best effort; a boot never fails on it."""
    announce(stall_note(label, stalls, outcome), issue=STALL_ISSUE)


def boot_with_retry(udid: str, label: str, replace=None, out=sys.stderr, timeout: float | None = None,
                    lock_wait: float | None = None, info: dict | None = None, first_boot: bool = False,
                    log_stall=None) -> tuple:
    """boot(), plus one fresh device after a boot stall (#705). Returns (the ready device's UDID, seconds).

    replace(old_udid) disposes of the stalled device (shut down, deleted or retired) and returns a fresh one; it
    is the caller's, because a clone, a pool device and the Test Runner are each made differently. Without
    replace, or for any failure that isn't a stall (simctl boot failing, a crash report, a timeout), this is
    boot() unchanged: those keep the old rules, and a crash report is a flood's first sign. A stall on the
    fresh device too raises BootError, so the run stays INCONCLUSIVE as before. A stalled device is never booted
    again: boot() has marked it unsafe.

    A SpringBoard restart can be a crash flood's first sign, and crash reports land about 80 s late. So before any
    retry this waits LATE_REPORT_WAIT and looks for a crash report naming the stalled device during its boot; if
    one is there, nothing is retried (the rule: don't switch devices to get around a flood). The retry happens
    before any app is installed or test runs, so it can't hide an app failure; the caller's report names it.

    info['udid'] always names the device the caller holds now (the one to release, even after a failure), and
    info['boot_stalls'] lists each stall. log_stall(label, stalls, outcome) logs them, by default on the evidence log (#1802).
    """
    info = {} if info is None else info
    stalls = info.setdefault('boot_stalls', [])
    log_stall = post_stall if log_stall is None else log_stall
    info['udid'] = udid
    started = time.time()
    try:
        return udid, boot(udid, label, out=out, timeout=timeout, lock_wait=lock_wait, info=info, first_boot=first_boot)
    except BootError as error:
        if not error.stall or replace is None:
            raise
        stalls.append({'udid': udid, 'error': str(error), 'pressure': info.get('pressure', 'unknown')})
        first = error
    window = (started, time.time())
    print(f'[lane] boot stall on {udid}: {first}; waiting {LATE_REPORT_WAIT}s for any late crash report before a retry',
          file=out, flush=True)
    time.sleep(LATE_REPORT_WAIT)
    report = late_report(crash_reports_dir(), udid, window, info.setdefault('crash_warnings', []))
    if report:
        mark_unsafe(udid, f'late crash report for a crash during boot: {report.name}')
        record_event(udid, f'boot stall with a crash report ({report.name}): no retry, a possible crash flood')
        log_stall(label, stalls, f'not retried: crash report {report.name} names the stalled device (a possible crash flood)')
        raise BootError(f'{first} Crash report {report.name} names this device, so no fresh device was booted: a '
                        'possible crash flood. Look before booting again.') from None
    print(f'[lane] no crash report for {udid}; deleting it and booting one fresh device in its place (#1802)',
          file=out, flush=True)
    record_event(udid, 'boot stall: replaced by a fresh device for one retry (#1802)')
    try:
        fresh = replace(udid)
    except Exception as made:  # noqa: BLE001 - however making it failed, the stall is logged and reported
        log_stall(label, stalls, f'not retried (no fresh device: {made})')
        raise BootError(f'{first} A fresh device for the one retry could not be made: {made}', stall=True) from None
    info['udid'] = fresh
    print(f'[lane] retrying the boot once on fresh device {fresh}', file=out, flush=True)
    try:
        seconds = boot(fresh, f'{label} (retry after a boot stall)', out=out, timeout=timeout, lock_wait=lock_wait,
                       info=info, first_boot=True)
    except BootError as again:
        if again.stall:
            stalls.append({'udid': fresh, 'error': str(again), 'pressure': info.get('pressure', 'unknown')})
            log_stall(label, stalls, 'not recovered (two in a row), so the run stays INCONCLUSIVE')
        else:
            log_stall(label, stalls, f'retried on a fresh device, which failed another way: {again}')
        raise BootError(f'Boot stall, then the one retry on a fresh device ({fresh}) failed too: {again} '
                        f'First boot ({udid}): {first}', stall=again.stall) from None
    info['boot_retry'] = {'stalled': udid, 'fresh': fresh, 'seconds': round(seconds)}
    log_stall(label, stalls, f'recovered on a fresh device (`{fresh}`, ready after {seconds:.0f}s)')
    return fresh, seconds
