"""Mixing with other apps' audio starts only from the listener's Mix tap for an item, never by itself (#6018, #6326).

PR #5762 (#4677) added `MusicTakeoverWatch`: 15 s after another app's audio paused an item, if that audio still
played, the app switched itself to `.mixWithOthers` and resumed. iOS can't tell music from speech, so on the owner's
phone (build 39, `35abf02`, 2026-12-08) the item came back over the Claude app reading aloud, twice, and mixing took
the Lock Screen and Control Center controls away. Its call was `self.setMixesWithOtherAudio(true)` inside a closure in
`watchForMusicTakeover`; this guard fails on that tree.

The rule the scan holds: nothing inside the model turns mixing on (`setMixesWithOtherAudio(true)` with no receiver, or on
`self`: ALLOWED_MODEL_CALLERS is empty), an audio client is told to mix (`<client>.setMixesWithOtherAudio(true)`) only
inside the model's `setMixesWithOtherAudio` itself, which applies that choice or rolls a failed change back, and a view
passes a choice to the model (`model.setMixesWithOtherAudio(<anything but false>)`) only from the player's Mix toggle in
`PlaybackScreen.swift`. A new caller needs a listener's tap behind it; add it here with the reason.
"""
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SOURCE_DIRS = ('App', 'Packages')

# Function -> why a listener's action is behind it. None inside the model: the listener's tap is the player's Mix toggle,
# which calls the model from a view (UI_FILE). A play start (`applyMusicMixDecision`) is not a listener's action: the
# owner's rule is a positive control per item, and #5762 mixed every play start while music played once the switch was on.
ALLOWED_MODEL_CALLERS = {}
UI_FILE = 'PlaybackScreen.swift'
UI_CALL = re.compile(r'\bmodel\.setMixesWithOtherAudio\(\s*(?!false\b)')
ALLOWED_CLIENT_CALLERS = {
    'setMixesWithOtherAudio': 'the model applying a mixing change it was asked for, or undoing a failed one',
}

CALL = re.compile(r'(?P<receiver>[\w?!.]*?)\bsetMixesWithOtherAudio\(\s*true\s*\)')
FUNC = re.compile(r'\bfunc\s+(\w+)')
# Setting the flag directly would skip the setter and its client call; nothing outside the setter may do it.
DIRECT = re.compile(r'\bmixesWithOtherAudio\s*=\s*true\b')


def enclosing_function(source, offset):
    """The name of the nearest `func` declared before `offset`, or None."""
    names = [m.group(1) for m in FUNC.finditer(source, 0, offset)]
    return names[-1] if names else None


def violations(path, source):
    """Each (path, line, function, kind) where mixing is turned on outside the allowed callers."""
    found = []
    for match in CALL.finditer(source):
        line_start = source.rfind('\n', 0, match.start()) + 1
        if source[line_start:match.start()].lstrip().startswith('//'):
            continue
        receiver = match.group('receiver')
        function = enclosing_function(source, match.start())
        model_call = receiver in ('', 'self.')
        allowed = ALLOWED_MODEL_CALLERS if model_call else ALLOWED_CLIENT_CALLERS
        if function not in allowed:
            line = source.count('\n', 0, match.start()) + 1
            found.append((path, line, function, 'model' if model_call else 'client'))
    for match in DIRECT.finditer(source):
        line_start = source.rfind('\n', 0, match.start()) + 1
        if source[line_start:match.start()].lstrip().startswith('//'):
            continue
        line = source.count('\n', 0, match.start()) + 1
        found.append((path, line, enclosing_function(source, match.start()), 'flag'))
    return found


def ui_violations(path, source):
    """Each (path, line) where a view other than the player's Mix toggle hands the model a choice that may turn mixing on."""
    if Path(str(path)).name == UI_FILE:
        return []
    found = []
    for match in UI_CALL.finditer(source):
        line_start = source.rfind('\n', 0, match.start()) + 1
        if source[line_start:match.start()].lstrip().startswith('//'):
            continue
        found.append((path, source.count('\n', 0, match.start()) + 1))
    return found


def swift_sources():
    for top in SOURCE_DIRS:
        for path in sorted((ROOT / top).rglob('*.swift')):
            parts = path.parts
            if any(part.endswith('Tests') for part in parts):
                continue
            yield path


class WhatTheScanCounts(unittest.TestCase):
    def test_the_players_mix_toggle_may_hand_the_model_a_choice(self):
        source = 'Toggle(isOn: Binding(get: { model.mixesWithOtherAudio }, set: { model.setMixesWithOtherAudio($0) }))\n'
        self.assertEqual(ui_violations('App/PlaybackScreen.swift', source), [])
        self.assertEqual(violations('App/PlaybackScreen.swift', source), [])

    def test_any_other_view_handing_the_model_a_choice_is_caught(self):
        source = 'Button("Play") { model.setMixesWithOtherAudio(true) }\n'
        self.assertEqual(ui_violations('App/Other.swift', source), [('App/Other.swift', 1)])
        self.assertEqual(ui_violations('App/Other.swift', 'model.setMixesWithOtherAudio(false)\n'), [])

    def test_the_model_turning_mixing_on_by_itself_is_caught(self):
        source = 'func resumePlayback() {\n    setMixesWithOtherAudio(true)\n}\n'
        self.assertEqual(violations('X.swift', source), [('X.swift', 2, 'resumePlayback', 'model')])

    def test_a_play_start_may_not(self):
        # #5762's remember-and-apply: every play start mixed while music played once the switch was on.
        source = 'func applyMusicMixDecision() {\n    case .overMusic:\n        setMixesWithOtherAudio(true)\n}\n'
        self.assertEqual(violations('X.swift', source), [('X.swift', 3, 'applyMusicMixDecision', 'model')])

    def test_the_takeover_shape_from_5762_is_caught(self):
        source = (
            'func watchForMusicTakeover(resume: Resume) {\n'
            '    watch.interruptionBegan(takeOver: { [weak self] in\n'
            '        self.setMixesWithOtherAudio(true)\n'
            '    })\n'
            '}\n'
        )
        self.assertEqual(violations('X.swift', source), [('X.swift', 3, 'watchForMusicTakeover', 'model')])

    def test_a_bare_call_in_an_interruption_handler_is_caught(self):
        source = 'func handleSpeechInterruption() {\n    setMixesWithOtherAudio( true )\n}\n'
        self.assertEqual(len(violations('X.swift', source)), 1)

    def test_telling_a_client_to_mix_belongs_to_the_model_setter_only(self):
        inside = 'func setMixesWithOtherAudio(_ on: Bool) {\n    try audio?.setMixesWithOtherAudio(true)\n}\n'
        self.assertEqual(violations('X.swift', inside), [])
        outside = 'func resumeAfterCall() {\n    try audio?.setMixesWithOtherAudio(true)\n}\n'
        self.assertEqual(violations('X.swift', outside), [('X.swift', 2, 'resumeAfterCall', 'client')])

    def test_setting_the_flag_directly_is_caught(self):
        source = 'func resumeAfterInterruption() {\n    mixesWithOtherAudio = true\n}\n'
        self.assertEqual(violations('X.swift', source), [('X.swift', 2, 'resumeAfterInterruption', 'flag')])

    def test_turning_mixing_off_and_comments_are_not_counted(self):
        source = (
            'func handleInterruption() {\n'
            '    setMixesWithOtherAudio(false)\n'
            '    // setMixesWithOtherAudio(true) was the old takeover\n'
            '}\n'
        )
        self.assertEqual(violations('X.swift', source), [])


class TheAppNeverMixesByItself(unittest.TestCase):
    def test_only_the_listeners_tap_turns_mixing_on(self):
        found = []
        for path in swift_sources():
            text = path.read_text(encoding='utf-8')
            found += violations(str(path.relative_to(ROOT)), text)
            found += ui_violations(str(path.relative_to(ROOT)), text)
        self.assertEqual(found, [], 'mixing turned on outside the listener\'s tap (#6018): ' + repr(found))

    def test_the_players_mix_toggle_is_the_one_view_caller(self):
        text = (ROOT / 'App/SpokenMarginsApp/Sources/SpokenMarginsApp' / UI_FILE).read_text(encoding='utf-8')
        self.assertEqual(len(UI_CALL.findall(text)), 1, 'the Mix toggle is the only place the player hands the model a choice')

    def test_the_allowed_callers_still_exist(self):
        model = (ROOT / 'App/SpokenMarginsApp/Sources/SpokenMarginsApp/Gate1AppModel+MixWithOtherAudio.swift')
        text = model.read_text(encoding='utf-8')
        for name in list(ALLOWED_MODEL_CALLERS) + list(ALLOWED_CLIENT_CALLERS):
            with self.subTest(name):
                self.assertRegex(text, r'\bfunc\s+' + name + r'\b', 'rename here too, or the guard reads a stale list')


class APausedItemLeavesOtherAudioAlone(unittest.TestCase):
    """#6326: coming back to the app with an item paused must not stop another app. The compact controls' background
    activation asks `PausedItemRoutePolicy` before it sets a category or activates the session; deleting that line makes
    this fail, which the policy's own host test cannot do."""

    def test_the_activation_asks_the_policy_before_taking_the_route(self):
        text = (ROOT / 'App/SpokenMarginsApp/Sources/SpokenMarginsApp/Gate2CompactControlController.swift').read_text(encoding='utf-8')
        start = text.index('private func activatePlaybackAudioSessionIfNeeded')
        body = text[start:text.index('func cancelAudioSessionActivation', start)]
        ask = body.find('PausedItemRoutePolicy.mayTakeRoute(')
        self.assertGreaterEqual(ask, 0, 'the policy call was removed')
        for taking in ('ensurePlaybackCategory(', 'setActive(true)'):
            self.assertLess(ask, body.index(taking), 'the policy must be asked before ' + taking)

    def test_the_policy_is_called_with_the_live_other_audio_reading(self):
        text = (ROOT / 'App/SpokenMarginsApp/Sources/SpokenMarginsApp/Gate2CompactControlController.swift').read_text(encoding='utf-8')
        self.assertIn('otherAudioIsPlaying: session.isOtherAudioPlaying', text)

    def test_the_player_offers_mix_only_on_the_loaded_item(self):
        text = (ROOT / 'App/SpokenMarginsApp/Sources/SpokenMarginsApp/PlaybackScreen.swift').read_text(encoding='utf-8')
        self.assertIn('MixControlAvailability.isOnTheShownItem(', text)
        self.assertIn('model.snapshot.isRecording || !mixIsOnTheShownItem', text)
        self.assertIn('model.mixesWithOtherAudio && mixIsOnTheShownItem', text)


if __name__ == '__main__':
    unittest.main()
