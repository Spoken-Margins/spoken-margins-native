"""Playback comes back by itself after another app took the audio only through the two sanctioned paths (#4412, #6018).

The owner has lost the same thing three times: another app takes the audio (dictation in the Claude app, the Claude app
reading aloud), and Spoken Margins comes back over it by itself.

1. #4412, build 39: the interruption hold's fallback (`InterruptionBackgroundHold`, built for message announcements
   that never report an end, #1434) took dictation's start tone and the silence after it for an announcement ending.
2. #6018, 2026-12-08: a second watcher, `MusicTakeoverWatch` (#5762), read `isOtherAudioPlaying` on its own and resumed
   15 s later by switching to mixing.
3. #4412 again, TestFlight `d4f4b35` (2026-12-15): #5937's fix for (1) saw the other app's microphone only through a
   Bluetooth headset, so dictation into the phone's own microphone still looked like an announcement ending.

Each time a new or loosened guess about "the other app is done" resumed playback. This scan keeps the guesses in one
place, so the behaviour tests of that place (`InterruptionBackgroundHoldTests`, the dictation table in
`OtherAppDictationNeverResumesTests`) cover every automatic resume:

- An audio client asks the app to resume (`(.endedResumeRequested)`) only from `finishSystemInterruption` (iOS's own
  end, through `SystemInterruptionResume.ended`) or `resumeBecauseOtherAudioStopped` (the hold's fallback, through
  `SystemInterruptionResume.otherAudioStopped`).
- `resumeBecauseOtherAudioStopped()` runs only as the hold's `resumeWhenOtherAudioStops:` closure.
- `resumePlaybackAfterInterruption()` is called only by the app's handler for that request and its retrier.
- Other apps' audio state (`isOtherAudioPlaying`, `secondaryAudioShouldBeSilencedHint`) is read only in the files
  listed in OTHER_AUDIO_READERS, each with what it does with it. A new watcher that reads it to resume or mix fails here.

A new path needs a listener's tap behind it, or a line here saying why it can't take another app's audio.
"""
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SOURCE_DIRS = ('App', 'Packages')

# Function -> the decision it must go through before asking for the resume.
RESUME_REQUESTERS = {
    'finishSystemInterruption': 'interruptionResume.ended(',
    'resumeBecauseOtherAudioStopped': 'interruptionResume.otherAudioStopped(',
}
AFTER_INTERRUPTION_CALLERS = {
    'handleMediaPlaybackInterruption': 'the app handling a client\'s resume request',
    'retryMediaResumeAfterInterruption': 'retrying that request while the item is still paused where it was (#2183)',
}
# Path -> what it does with the other apps' audio state. None of these may resume or mix.
OTHER_AUDIO_READERS = {
    'Packages/SessionKit/Sources/SessionKitAudio/InterruptionOtherAudioWatch.swift':
        "the hold's probe; InterruptionBackgroundHold decides, and its tests cover it",
    'Packages/SessionKit/Sources/SessionKitAudio/AudioSessionDiagnostics.swift': 'diagnostics fields only',
    'App/SpokenMarginsApp/Sources/SpokenMarginsApp/Gate2CompactControlController.swift':
        'the compact controls show state; they start nothing',
    'App/SpokenMarginsApp/Sources/SpokenMarginsApp/MarginOutcomeCuePlayer.swift': 'skips a cue while another app plays',
    'Packages/SessionKit/Sources/SessionKit/LiveActivityLifecycle.swift':
        'ends the Live Activity when another app took over',
}

# Any use of the request value; reading it (`case .x`, `== .x`) is taken out by READS below.
REQUEST = re.compile(r'\.endedResumeRequested\b')
READS = re.compile(r'(\bcase\s+|[=!]=\s*)(AudioPlaybackInterruptionEvent)?$')
FALLBACK_CALL = re.compile(r'\bresumeBecauseOtherAudioStopped\(\)')
AFTER_INTERRUPTION = re.compile(r'\.resumePlaybackAfterInterruption\(\)')
OTHER_AUDIO = re.compile(
    r'\b(isOtherAudioPlaying|secondaryAudioShouldBeSilencedHint|silenceSecondaryAudioHintNotification)\b'
)
FUNC = re.compile(r'\bfunc\s+(\w+)')


def _line(source, offset):
    return source.count('\n', 0, offset) + 1


def _line_text(source, offset):
    start = source.rfind('\n', 0, offset) + 1
    end = source.find('\n', offset)
    return source[start:end if end != -1 else len(source)]


def _commented(source, offset):
    start = source.rfind('\n', 0, offset) + 1
    return source[start:offset].lstrip().startswith('//')


def enclosing_function(source, offset):
    names = [m for m in FUNC.finditer(source, 0, offset)]
    return names[-1] if names else None


def function_body(source, func_match):
    """The text from `func name` to its closing brace, by brace count."""
    open_at = source.find('{', func_match.end())
    if open_at == -1:
        return ''
    depth = 0
    for index in range(open_at, len(source)):
        if source[index] == '{':
            depth += 1
        elif source[index] == '}':
            depth -= 1
            if depth == 0:
                return source[func_match.start():index + 1]
    return source[func_match.start():]


def violations(path, source):
    """Each (path, line, what) that adds an automatic resume outside the sanctioned paths."""
    found = []
    for match in REQUEST.finditer(source):
        if _commented(source, match.start()):
            continue
        line_start = source.rfind('\n', 0, match.start()) + 1
        if READS.search(source[line_start:match.start()]):
            continue
        func = enclosing_function(source, match.start())
        func_name = func.group(1) if func else None
        if func_name not in RESUME_REQUESTERS:
            found.append((path, _line(source, match.start()), f'resume requested from {func_name}'))
        elif RESUME_REQUESTERS[func_name] not in function_body(source, func):
            found.append((path, _line(source, match.start()), f'{func_name} skips {RESUME_REQUESTERS[func_name]}'))
    for match in FALLBACK_CALL.finditer(source):
        if _commented(source, match.start()):
            continue
        text = _line_text(source, match.start())
        if re.search(r'\bfunc\s+resumeBecauseOtherAudioStopped', text) or 'resumeWhenOtherAudioStops:' in text:
            continue
        found.append((path, _line(source, match.start()), 'fallback resume run outside the hold'))
    for match in AFTER_INTERRUPTION.finditer(source):
        if _commented(source, match.start()):
            continue
        func = enclosing_function(source, match.start())
        func_name = func.group(1) if func else None
        if func_name not in AFTER_INTERRUPTION_CALLERS:
            found.append((path, _line(source, match.start()), f'resumePlaybackAfterInterruption from {func_name}'))
    if str(path) not in OTHER_AUDIO_READERS:
        for match in OTHER_AUDIO.finditer(source):
            if _commented(source, match.start()):
                continue
            found.append((path, _line(source, match.start()), f'reads {match.group(1)}'))
    return found


def swift_sources():
    for top in SOURCE_DIRS:
        for path in sorted((ROOT / top).rglob('*.swift')):
            if any(part.endswith('Tests') for part in path.parts):
                continue
            yield path


class WhatTheScanCounts(unittest.TestCase):
    def test_ios_end_through_the_decision_passes(self):
        source = (
            'func finishSystemInterruption(_ end: InterruptionEnd) {\n'
            '    guard interruptionResume.ended(end) else { return }\n'
            '    interruptionHandler?(.endedResumeRequested)\n}\n'
        )
        self.assertEqual(violations('A.swift', source), [])

    def test_a_new_watcher_that_asks_to_resume_fails(self):
        # The shape of #6018's MusicTakeoverWatch: its own check, its own resume.
        source = (
            'func watchForMusicTakeover() {\n'
            '    if session.isOtherAudioPlaying { interruptionHandler?(.endedResumeRequested) }\n}\n'
        )
        found = violations('Watch.swift', source)
        self.assertIn(('Watch.swift', 2, 'resume requested from watchForMusicTakeover'), found)
        self.assertIn(('Watch.swift', 2, 'reads isOtherAudioPlaying'), found)

    def test_skipping_the_decision_fails(self):
        source = 'func finishSystemInterruption(_ end: InterruptionEnd) {\n    interruptionHandler?(.endedResumeRequested)\n}\n'
        self.assertEqual(
            violations('A.swift', source),
            [('A.swift', 2, 'finishSystemInterruption skips interruptionResume.ended(')],
        )

    def test_running_the_fallback_resume_from_a_timer_fails(self):
        source = 'func tick() {\n    resumeBecauseOtherAudioStopped()\n}\n'
        self.assertEqual(violations('A.swift', source), [('A.swift', 2, 'fallback resume run outside the hold')])

    def test_the_holds_closure_and_a_switch_case_pass(self):
        source = (
            'func began() {\n'
            '    hold.interruptionBegan(resumeWhenOtherAudioStops: { self?.resumeBecauseOtherAudioStopped() })\n}\n'
            'func handle(_ e: Event) {\n    switch e {\n    case .endedResumeRequested: break\n    }\n}\n'
        )
        self.assertEqual(violations('A.swift', source), [])

    def test_other_ways_of_sending_the_request_fail_too(self):
        source = (
            'func tick() {\n'
            '    if a == b { handler(event: .endedResumeRequested) }\n'
            '    let e: AudioPlaybackInterruptionEvent = .endedResumeRequested\n}\n'
        )
        self.assertEqual(
            violations('A.swift', source),
            [('A.swift', 2, 'resume requested from tick'), ('A.swift', 3, 'resume requested from tick')],
        )

    def test_reading_the_request_in_a_comparison_passes(self):
        source = 'func log(_ event: E) {\n    let k = event == .endedResumeRequested ? "a" : "b"\n}\n'
        self.assertEqual(violations('A.swift', source), [])

    def test_resuming_after_interruption_from_elsewhere_fails(self):
        source = 'func appBecameActive() {\n    snapshot = try engine.resumePlaybackAfterInterruption()\n}\n'
        self.assertEqual(
            violations('A.swift', source),
            [('A.swift', 2, 'resumePlaybackAfterInterruption from appBecameActive')],
        )


class TheAppHasNoOtherAutomaticResume(unittest.TestCase):
    def test_every_automatic_resume_goes_through_the_two_paths(self):
        found = []
        for path in swift_sources():
            source = path.read_text(encoding='utf-8')
            found.extend(violations(str(path.relative_to(ROOT)), source))
        self.assertEqual(found, [], 'see this file\'s docstring: a new automatic resume needs a listener\'s tap')

    def test_the_sanctioned_paths_are_still_there(self):
        # If they move or are renamed, the scan above passes vacuously: make it say so.
        clients = '\n'.join(p.read_text(encoding='utf-8') for p in swift_sources() if p.name in (
            'AudioAdapters.swift', 'SupertonicSpeechPlaybackClient.swift'))
        self.assertEqual(clients.count('interruptionHandler?(.endedResumeRequested)'), 4, 'two clients, two requesters each')
        everything = '\n'.join(p.read_text(encoding='utf-8') for p in swift_sources())
        self.assertEqual(
            everything.count('interruptionBegan(resumeWhenOtherAudioStops:'), 2,
            'only the two audio clients arm the fallback resume',
        )
        for path in OTHER_AUDIO_READERS:
            self.assertTrue((ROOT / path).exists(), f'{path} moved: update OTHER_AUDIO_READERS')


if __name__ == '__main__':
    unittest.main()
