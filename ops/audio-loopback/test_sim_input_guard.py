"""The desk's guard before a recording screen (#5731): it passes only when a booted test Simulator's microphone is
BlackHole both on disk and live, and nothing here reads or sets the Mac's own default input or output."""
import plistlib
import re
import subprocess
import tempfile
import unittest
from pathlib import Path

import sim_input_guard as guard_module

HERE = Path(__file__).resolve().parent
UDID = '6C04AB5D-1111-2222-3333-444455556666'
SHUTDOWN, BOOTED = 1, 3
# The key set read from four real Simulators on the owner's Mac (Xcode 27.2, 2026-12-03).
PINNED = {'useHostDefaultInputDevice': False, 'sim_input_device_uid': 'BlackHole2ch_UID',
          'useHostDefaultOutputDevice': False, 'sim_output_device_uid': 'BlackHole2ch_UID'}
AS_FOUND = {'useHostDefaultInputDevice': True, 'sim_input_device_uid': 'BuiltInMicrophoneDevice',
            'useHostDefaultOutputDevice': False, 'sim_output_device_uid': 'BlackHole2ch_UID'}
NEW_PIN = b'\x00usage: sim-audio-pin --input|--pin-input <udid>\x00'
FOLLOWS_MAC_NAMING_BLACKHOLE = dict(PINNED, useHostDefaultInputDevice=True)
OTHER_MIC = dict(PINNED, sim_input_device_uid='BuiltInMicrophoneDevice')
OUTPUT_ONLY = dict(AS_FOUND)


class Answer:
    def __init__(self, code, out=''):
        self.returncode, self.stdout, self.stderr = code, out, ''


class Runner:
    def __init__(self, code=0, out='SM Lane Desk pool 1: input BlackHole2ch_UID', on_call=None):
        self.code, self.out, self.on_call, self.calls = code, out, on_call, []

    def __call__(self, command, **_):
        self.calls.append(command)
        if self.on_call:
            self.on_call()
        return Answer(self.code, self.out)


class GuardTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.tool = self.root / 'sim-audio-pin'
        self.tool.write_bytes(NEW_PIN)

    def device(self, state=BOOTED, audio=None, udid=UDID):
        path = self.root / udid
        (path / 'data/var/run').mkdir(parents=True, exist_ok=True)
        (path / 'device.plist').write_bytes(plistlib.dumps({'state': state}))
        if audio is not None:
            (path / guard_module.AUDIO_SETTINGS).write_bytes(plistlib.dumps(audio))

    def run_guard(self, runner=None, pin=False, udid=UDID, wait=0):
        self.runner = runner or Runner()
        clock = iter(range(1000))
        return guard_module.guard(udid, pin=pin, roots=(self.root, self.root / 'none'), tool=self.tool,
                                  run=self.runner, wait=wait, clock=lambda: next(clock), sleep=lambda _: None)

    def test_pinned_on_disk_and_live_passes(self):
        self.device(audio=PINNED)
        code, lines = self.run_guard()
        self.assertEqual(code, 0, lines)
        self.assertEqual(self.runner.calls, [[str(self.tool), '--input', UDID]])

    def test_a_simulator_as_found_on_the_owners_mac_fails(self):
        # Output pinned to BlackHole, microphone following the Mac: the state that kept #5730 from being checked.
        self.device(audio=AS_FOUND)
        code, lines = self.run_guard()
        self.assertEqual(code, 1)
        self.assertIn('follows the Mac', '\n'.join(lines))

    def test_following_the_mac_fails_even_when_the_saved_uid_names_blackhole(self):
        self.device(audio=FOLLOWS_MAC_NAMING_BLACKHOLE)
        self.assertEqual(self.run_guard()[0], 1)

    def test_another_microphone_fails(self):
        self.device(audio=OTHER_MIC)
        self.assertEqual(self.run_guard()[0], 1)

    def test_a_live_answer_that_is_not_blackhole_fails_even_when_the_file_says_pinned(self):
        self.device(audio=PINNED)
        code, lines = self.run_guard(Runner(1, 'pool 1: input BuiltInMicrophoneDevice'))
        self.assertEqual(code, 1)
        self.assertIn('BuiltInMicrophoneDevice', '\n'.join(lines))

    def test_no_pin_tool_fails(self):
        self.device(audio=PINNED)
        self.tool.unlink()
        code, lines = self.run_guard()
        self.assertEqual(code, 1)
        self.assertIn('install-sim-audio-pin.sh', '\n'.join(lines))

    def test_a_pin_from_before_input_fails_without_running_it(self):
        # An old pin takes --input as "run for good" and hangs until killed (seen on the owner's Mac, 2026-12-03).
        self.device(audio=PINNED)
        self.tool.write_bytes(b'\x00--status\x00--blackhole\x00')
        code, lines = self.run_guard()
        self.assertEqual(code, 1)
        self.assertEqual(self.runner.calls, [])
        self.assertIn('older than --input', '\n'.join(lines))

    def test_a_pin_tool_that_cannot_run_fails(self):
        self.device(audio=PINNED)

        def timeout(*_args, **_kwargs):
            raise subprocess.TimeoutExpired('sim-audio-pin', 30)
        code, lines = guard_module.guard(UDID, roots=(self.root,), tool=self.tool, run=timeout, wait=0)
        self.assertEqual(code, 1)

    def test_a_shutdown_simulator_fails(self):
        self.device(state=SHUTDOWN, audio=PINNED)
        self.assertEqual(self.run_guard()[0], 1)

    def test_no_saved_routing_fails(self):
        self.device(audio=None)
        self.assertEqual(self.run_guard()[0], 1)

    def test_an_unreadable_routing_file_fails(self):
        self.device()
        (self.root / UDID / guard_module.AUDIO_SETTINGS).write_text('not a plist')
        self.assertEqual(self.run_guard()[0], 1)

    def test_an_unknown_simulator_fails(self):
        self.assertEqual(self.run_guard()[0], 1)

    def test_a_malformed_udid_is_refused_before_anything_runs(self):
        code, _ = self.run_guard(udid='; say hello')
        self.assertEqual(code, 2)
        self.assertEqual(self.runner.calls, [])

    def test_pin_asks_for_pin_input_and_waits_for_the_file_to_follow(self):
        self.device(audio=AS_FOUND)
        runner = Runner()
        # The file catches up a moment after the live pin, as CoreSimulator writes it.
        reads = {'n': 0}
        real = guard_module.saved_input

        def saved(udid, roots):
            reads['n'] += 1
            if reads['n'] == 2:
                self.device(audio=PINNED)
            return real(udid, roots=roots)
        guard_module.saved_input = saved
        self.addCleanup(setattr, guard_module, 'saved_input', real)
        code, lines = self.run_guard(runner, pin=True, wait=5)
        self.assertEqual(code, 0, lines)
        self.assertEqual(runner.calls, [[str(self.tool), '--pin-input', UDID]])

    def test_pin_fails_when_the_file_never_follows(self):
        self.device(audio=AS_FOUND)
        self.assertEqual(self.run_guard(pin=True, wait=3)[0], 1)


class PinToolTests(unittest.TestCase):
    """A desk may not replace the launchd pin (refused 2026-12-03), so the guard builds its own copy when it must."""

    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.installed = self.root / 'installed'
        self.source = self.root / 'sim-audio-pin.m'
        self.source.write_text('// source')
        self.built = self.root / 'cache'
        self.calls = []

    def clang(self, writes=NEW_PIN, code=0):
        def run(command, **_):
            self.calls.append(command)
            if code == 0:
                Path(command[-1]).write_bytes(writes)
            return Answer(code)
        return run

    def tool(self, run):
        return guard_module.pin_tool(installed=self.installed, source=self.source, built=self.built, run=run)

    def test_a_current_installed_pin_is_used_and_nothing_is_built(self):
        self.installed.write_bytes(NEW_PIN)
        self.assertEqual(self.tool(self.clang()), self.installed)
        self.assertEqual(self.calls, [])

    def test_an_old_installed_pin_gets_a_built_copy(self):
        self.installed.write_bytes(b'--status --blackhole')
        tool = self.tool(self.clang())
        self.assertTrue(str(tool).startswith(str(self.built)))
        self.assertEqual(self.calls[0][0], 'clang')
        self.assertIn(str(self.source), self.calls[0])

    def test_the_built_copy_is_reused_until_the_source_changes(self):
        first = self.tool(self.clang())
        self.assertEqual(self.tool(self.clang()), first)
        self.assertEqual(len(self.calls), 1)
        self.source.write_text('// changed source')
        self.assertNotEqual(self.tool(self.clang()), first)
        self.assertEqual(len(self.calls), 2)

    def test_a_failed_build_gives_no_tool(self):
        self.assertIsNone(self.tool(self.clang(code=1)))

    def test_a_build_without_the_input_commands_gives_no_tool(self):
        self.assertIsNone(self.tool(self.clang(writes=b'old')))


# Anything that reads or sets the Mac's own default devices. CoreSimulator's effectiveDefaultInputDeviceUID is the
# Mac's default input as a Simulator sees it, so it is on the list too.
MAC_DEFAULTS = re.compile(
    r'kAudioHardwarePropertyDefault\w*|\b_?defaultInputDevice\b|effectiveDefaultInputDeviceUID|SwitchAudioSource|AudioHardwareSetProperty|\bloopback\b.*\broute\b|'
    r'previous-default-output')


class MacDefaultsUntouchedTests(unittest.TestCase):
    def test_the_pin_and_the_guard_never_name_the_macs_default_devices(self):
        for name in ('sim-audio-pin.m', 'sim_input_guard.py'):
            text = (HERE / name).read_text()
            code = '\n'.join(line for line in text.splitlines() if not line.lstrip().startswith(('//', '#')))
            self.assertIsNone(MAC_DEFAULTS.search(code), f'{name} names a Mac default device')

    def test_the_guard_runs_only_sim_audio_pin_on_the_simulators_own_input(self):
        with tempfile.TemporaryDirectory() as folder:
            tool = Path(folder) / 'sim-audio-pin'
            tool.write_bytes(NEW_PIN)
            for pin in (False, True):
                runner = Runner(1, 'no')
                guard_module.guard(UDID, pin=pin, roots=(Path(folder),), tool=tool, run=runner, wait=0)
                self.assertEqual(len(runner.calls), 1)
                self.assertEqual(runner.calls[0][0], str(tool))
                self.assertIn(runner.calls[0][1], ('--input', '--pin-input'))

    def test_the_pin_routes_the_microphone_only_on_request(self):
        # The always-on loop pins the output; the input scope appears only in the one-Simulator --pin-input path.
        text = (HERE / 'sim-audio-pin.m').read_text()
        self.assertEqual(text.count('routeToBlackHole(router, kScopeInput)'), 1)
        self.assertIn('routeToBlackHole(router, kScopeOutput)', text.split('static void pinDevice', 1)[1].split('}\n\n', 1)[0])


if __name__ == '__main__':
    unittest.main()
