#!/usr/bin/env python3
"""The Test Desk's guard before any recording screen opens on a test Simulator (#5731).

A Simulator's microphone starts as "follow the Mac's default input", which is the owner's own microphone, so a Margin
recording screen on a test Simulator would record the room. This exits 0 only when the named booted Simulator's
input is BlackHole 2ch, read two ways that must agree:

1. its saved audio routing on disk (`data/var/run/com.apple.coresimulator.audio.plist`: `useHostDefaultInputDevice`
   false and `sim_input_device_uid` BlackHole2ch_UID), the file the audio window already trusts for the output;
2. CoreSimulator's live answer, through `sim-audio-pin --input <udid>`.

Anything it can't read counts as not pinned. It never reads or sets the Mac's default input or output: it runs
sim-audio-pin, with `--input` or, given `--pin`, `--pin-input`, both of which touch only that Simulator's own input,
and, when the installed pin predates those, clang once to build its own copy of the pin into the lane cache.

  sim_input_guard.py <udid>         exit 0 when pinned, 1 when not (with the reason), 2 for bad usage
  sim_input_guard.py --pin <udid>   pin that Simulator's input to BlackHole first, then check
"""
import argparse
import hashlib
import plistlib
import re
import subprocess
import sys
import time
from pathlib import Path
from xml.parsers.expat import ExpatError

DEVICE_UID = 'BlackHole2ch_UID'
SIMULATOR_ROOTS = (Path.home() / 'Library/Developer/CoreSimulator/Devices', Path.home() / 'Library/Developer/XCTestDevices')
AUDIO_SETTINGS = 'data/var/run/com.apple.coresimulator.audio.plist'
BOOTED = 3
PIN_TOOL = Path.home() / 'SpokenMarginsOps/audio-loopback/sim-audio-pin'
UDID = re.compile(r'^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$')
INSTALL_HINT = 'install or update it with ops/audio-loopback/install-sim-audio-pin.sh'
SOURCE = Path(__file__).resolve().parent / 'sim-audio-pin.m'
BUILT = Path.home() / 'Library/Caches/SpokenMarginsLane/sim-audio-pin-tool'


def knows_input(tool):
    try:
        return b'--pin-input' in Path(tool).read_bytes()
    except OSError:
        return False


def pin_tool(installed=PIN_TOOL, source=SOURCE, built=BUILT, run=subprocess.run):
    """The installed pin when it knows --input, else a copy built from this checkout's source into the lane cache.

    The always-on pin is a launchd agent, and replacing it is a step a desk session may not take (refused on
    2026-12-03). The input commands need no agent, so the guard builds its own one-shot copy rather than wait for an
    install. The copy is named by the source's hash, so a changed source builds afresh. None when neither exists."""
    if knows_input(installed):
        return Path(installed)
    try:
        digest = hashlib.sha256(Path(source).read_bytes()).hexdigest()[:12]
    except OSError:
        return None
    target = Path(built) / f'sim-audio-pin-{digest}'
    if knows_input(target):
        return target
    target.parent.mkdir(parents=True, exist_ok=True)
    partial = target.with_suffix('.new')
    try:
        made = run(['clang', '-O2', '-fobjc-arc', '-framework', 'Foundation', '-framework', 'CoreAudio', str(source),
                    '-o', str(partial)], capture_output=True, text=True, timeout=180)
    except (OSError, subprocess.SubprocessError):
        return None
    if made.returncode != 0 or not partial.exists():
        return None
    partial.replace(target)
    return target if knows_input(target) else None


def _load(path):
    with Path(path).open('rb') as file:
        return plistlib.load(file)


def saved_input(udid, roots=SIMULATOR_ROOTS):
    """(ok, reason) from the Simulator's files on disk."""
    for root in roots:
        device = Path(root) / udid
        if not (device / 'device.plist').exists():
            continue
        try:
            if _load(device / 'device.plist').get('state') != BOOTED:
                return False, f'{udid} is not booted'
            settings = _load(device / AUDIO_SETTINGS)
        except FileNotFoundError:
            return False, f'{udid} has no saved audio routing yet, so its input follows the Mac'
        except (OSError, ValueError, plistlib.InvalidFileException, ExpatError) as error:
            return False, f'could not read {udid}\'s audio routing: {error}'
        follows = settings.get('useHostDefaultInputDevice')
        uid = settings.get('sim_input_device_uid')
        if follows is not False:
            return False, f'{udid}\'s input follows the Mac\'s default input (the owner\'s microphone)'
        if uid != DEVICE_UID:
            return False, f'{udid}\'s input is {uid!r}, not {DEVICE_UID}'
        return True, f'{udid}\'s saved input is {DEVICE_UID}'
    return False, f'{udid} is not a Simulator on this Mac'


def live_input(udid, pin=False, tool=PIN_TOOL, run=subprocess.run):
    """(ok, reason) from CoreSimulator through sim-audio-pin; pin=True asks it to pin first."""
    if not Path(tool).exists():
        return False, f'{tool} is missing; {INSTALL_HINT}'
    if not knows_input(tool):
        # A pin from before #5731 takes any flag it doesn't know as "run for good", so asking it would hang.
        return False, f'{tool} is older than --input; {INSTALL_HINT}'
    try:
        answer = run([str(tool), '--pin-input' if pin else '--input', udid], capture_output=True, text=True, timeout=30)
    except (OSError, subprocess.SubprocessError) as error:
        return False, f'sim-audio-pin could not run: {error}'
    said = (answer.stdout or '').strip() or (answer.stderr or '').strip()
    if answer.returncode == 2:
        return False, f'sim-audio-pin refused the request: {said}'
    if answer.returncode != 0:
        return False, f'sim-audio-pin says: {said or "exit " + str(answer.returncode)}'
    return True, said


SAVE_WAIT = 10  # ceiling (s) for CoreSimulator to write a just-made pin to disk; the check returns as soon as it has


def guard(udid, pin=False, roots=SIMULATOR_ROOTS, tool=None, run=subprocess.run,
          wait=SAVE_WAIT, clock=time.monotonic, sleep=time.sleep):
    """(exit code, lines). The live read runs first, so --pin has taken effect before the files are read."""
    if not UDID.match(udid):
        return 2, [f'not a Simulator UDID: {udid!r}']
    if tool is None:
        tool = pin_tool() or PIN_TOOL
    live_ok, live_reason = live_input(udid, pin=pin, tool=tool, run=run)
    saved_ok, saved_reason = saved_input(udid, roots=roots)
    deadline = clock() + wait
    while live_ok and not saved_ok and clock() < deadline:
        sleep(0.5)
        saved_ok, saved_reason = saved_input(udid, roots=roots)
    lines = [f'live: {live_reason}', f'saved: {saved_reason}']
    if live_ok and saved_ok:
        return 0, lines + [f'PINNED: {udid} records from BlackHole 2ch']
    return 1, lines + [f'NOT PINNED: do not open a recording screen on {udid}']


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.split('\n\n')[0])
    parser.add_argument('--pin', action='store_true', help='pin the input to BlackHole first')
    parser.add_argument('udid')
    args = parser.parse_args(argv)
    code, lines = guard(args.udid, pin=args.pin)
    print('\n'.join(lines))
    return code


if __name__ == '__main__':
    sys.exit(main())
