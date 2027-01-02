"""Mixing with other apps' audio starts only from the listener's Mix tap for an item, never by itself (#6018, #6326).

PR #5762 (#4677) added `MusicTakeoverWatch`: 15 s after another app's audio paused an item, if that audio still
played, the app switched itself to `.mixWithOthers` and resumed. iOS can't tell music from speech, so on the owner's
phone (build 39, `35abf02`, 2026-12-08) the item came back over the Claude app reading aloud, twice, and mixing took
the Lock Screen and Control Center controls away. Its call was `self.setMixesWithOtherAudio(true)` inside a closure in
`watchForMusicTakeover`; this guard fails on that tree.

The rule the scan holds (#6326: the Mix choice is the listener's, per item and tied to one play session, recorded once and applied in one place): the model
turns mixing on (`setMixesWithOtherAudio(true)` with no receiver, or on `self`) only in `chooseMix`, the listener's Mix tap
for the live item, and in `applyMusicMixDecision`, which applies a tap recorded for the session that starts or resumes
(`mixChoice` changes only in the functions CHOICE_CALLS names, and `decide` gets `listenerChoseMixForThisItem` from
`mixChoice.choosesMix`). An audio
client is told to mix (`<client>.setMixesWithOtherAudio(true)`) only inside the model's `setMixesWithOtherAudio` itself,
and a view reaches mixing only through `model.chooseMix` from the player's Mix toggle in `PlaybackScreen.swift`, never
through `model.setMixesWithOtherAudio`. A new caller needs a listener's tap behind it; add it here with the reason.
"""
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SOURCE_DIRS = ('App', 'Packages')

# Function -> why a listener's action is behind it. None inside the model: the listener's tap is the player's Mix toggle,
# which calls the model from a view (UI_FILE). A play start (`applyMusicMixDecision`) is not a listener's action: the
# owner's rule is a positive control per item, and #5762 mixed every play start while music played once the switch was on.
ALLOWED_MODEL_CALLERS = {
    'chooseMix': 'the listener tapping Mix for the item that is playing now',
    'applyMusicMixDecision': 'applies a Mix tap already recorded for the session that starts or resumes (decide returns .mixed only then)',
}
UI_FILE = 'PlaybackScreen.swift'
UI_CALL = re.compile(r'\bmodel\.chooseMix\(\s*(?!false\b)')
UI_DIRECT = re.compile(r'\bmodel\.setMixesWithOtherAudio\(\s*(?!false\b)')
CHOOSE = re.compile(r'\bmixChoice\.choose\(')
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
    """Each (path, line) where a view reaches mixing other than through the player's Mix toggle and `model.chooseMix`."""
    found = []
    for match in UI_DIRECT.finditer(source):
        line_start = source.rfind('\n', 0, match.start()) + 1
        if not source[line_start:match.start()].lstrip().startswith('//'):
            found.append((path, source.count('\n', 0, match.start()) + 1))
    if Path(str(path)).name != UI_FILE:
        for match in UI_CALL.finditer(source):
            line_start = source.rfind('\n', 0, match.start()) + 1
            if not source[line_start:match.start()].lstrip().startswith('//'):
                found.append((path, source.count('\n', 0, match.start()) + 1))
    return found


# Where each change to `mixChoice` may happen (#6326). The choice is tied to one play session of one item: the listener's tap
# makes it (`chooseMix`), the one place a start decides applies it (`applyMusicMixDecision`), the session ending or
# another starting ends it (`mixSessionChanged`), and Settings turning the switch off clears it. No route that starts or
# resumes an item may change another item's waiting tap, so nothing else touches it.
CHOICE_CALLS = (
    (re.compile(r'\bmixChoice\.arm\('), {'chooseMix'}),
    (re.compile(r'\bmixChoice\.bindToLive\('), {'chooseMix'}),
    (re.compile(r'\bmixChoice\.withdraw\('), {'chooseMix'}),
    (re.compile(r'\bmixChoice\.began\('), {'applyMusicMixDecision'}),
    (re.compile(r'\bmixChoice\.resumed\('), {'applyMusicMixDecision'}),
    (re.compile(r'\bmixChoice\.clear\('), {'mixWithOtherAudioAvailabilityChanged'}),
    (re.compile(r'(?<!var )\bmixChoice\s*=(?!=)'), {'mixSessionChanged'}),
)


def choice_violations(path, source):
    """Each (path, line) where the Mix choice changes outside the functions that own that change."""
    found = []
    for pattern, allowed in CHOICE_CALLS:
        for match in pattern.finditer(source):
            line_start = source.rfind('\n', 0, match.start()) + 1
            if source[line_start:match.start()].lstrip().startswith('//'):
                continue
            if enclosing_function(source, match.start()) not in allowed:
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
        source = 'Toggle(isOn: Binding(get: { x }, set: { model.chooseMix($0, forItem: id) }))\n'
        self.assertEqual(ui_violations('App/PlaybackScreen.swift', source), [])

    def test_any_other_view_handing_the_model_a_choice_is_caught(self):
        source = 'Button("Play") { model.chooseMix(true, forItem: id) }\n'
        self.assertEqual(ui_violations('App/Other.swift', source), [('App/Other.swift', 1)])
        self.assertEqual(ui_violations('App/Other.swift', 'model.chooseMix(false, forItem: id)\n'), [])

    def test_a_view_calling_the_model_setter_is_caught_even_in_the_player(self):
        source = 'Button("Mix") { model.setMixesWithOtherAudio(true) }\n'
        self.assertEqual(ui_violations('App/PlaybackScreen.swift', source), [('App/PlaybackScreen.swift', 1)])
        self.assertEqual(ui_violations('App/Other.swift', 'model.setMixesWithOtherAudio(false)\n'), [])

    def test_recording_the_choice_outside_choose_mix_is_caught(self):
        self.assertEqual(choice_violations('X.swift', 'func chooseMix() {\n    mixChoice.arm(itemId: id)\n}\n'), [])
        bad = 'func resumePlayback() {\n    mixChoice.arm(itemId: id)\n}\n'
        self.assertEqual(choice_violations('X.swift', bad), [('X.swift', 2)])

    def test_a_route_that_starts_or_resumes_an_item_may_not_touch_the_choice(self):
        # #6326 audits: Play after a pause pruned another item's waiting tap (2c3b2fa), and a choice that outlived its
        # session mixed a replay by itself (9d734a3).
        for call in ('mixChoice.clear()', 'mixChoice.withdraw(itemId: id)', 'mixChoice.began(itemId: id, mixing: false, openSessionId: nil)',
                     'mixChoice = PerItemMixChoice()'):
            bad = 'func resumePlayback() {\n    ' + call + '\n}\n'
            self.assertEqual(choice_violations('X.swift', bad), [('X.swift', 2)], call)
        ok = 'func applyMusicMixDecision() {\n    mixChoice.began(itemId: id, mixing: true, openSessionId: nil)\n}\n'
        self.assertEqual(choice_violations('X.swift', ok), [])
        ok = 'func mixSessionChanged() {\n    mixChoice = next\n}\n'
        self.assertEqual(choice_violations('X.swift', ok), [])
        ok = 'func mixWithOtherAudioAvailabilityChanged() {\n    mixChoice.clear()\n}\n'
        self.assertEqual(choice_violations('X.swift', ok), [])

    def test_the_model_turning_mixing_on_by_itself_is_caught(self):
        source = 'func resumePlayback() {\n    setMixesWithOtherAudio(true)\n}\n'
        self.assertEqual(violations('X.swift', source), [('X.swift', 2, 'resumePlayback', 'model')])
        self.assertEqual(violations('X.swift', 'func chooseMix() {\n    setMixesWithOtherAudio(true)\n}\n'), [])

    def test_a_play_start_may_not(self):
        # #5762's remember-and-apply: every play start mixed while music played once the switch was on.
        source = 'func startNewSession() {\n    case .overMusic:\n        setMixesWithOtherAudio(true)\n}\n'
        self.assertEqual(violations('X.swift', source), [('X.swift', 3, 'startNewSession', 'model')])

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
            found += choice_violations(str(path.relative_to(ROOT)), text)
        self.assertEqual(found, [], 'mixing turned on outside the listener\'s tap (#6018): ' + repr(found))

    def test_the_players_mix_toggle_is_the_one_view_caller(self):
        text = (ROOT / 'App/SpokenMarginsApp/Sources/SpokenMarginsApp' / UI_FILE).read_text(encoding='utf-8')
        self.assertEqual(len(UI_CALL.findall(text)), 1, 'the Mix toggle is the only place the player hands the model a choice')

    def test_a_start_mixes_only_an_item_the_listener_chose(self):
        text = (ROOT / 'App/SpokenMarginsApp/Sources/SpokenMarginsApp/Gate1AppModel+MixWithOtherAudio.swift').read_text(encoding='utf-8')
        self.assertIn('listenerChoseMixForThisItem: mixChoice.choosesMix(for: itemId, isNewSession: newItem)', text)

    def test_every_start_names_the_item_it_decides_for(self):
        for path in swift_sources():
            for line in path.read_text(encoding='utf-8').splitlines():
                if 'applyMusicMixDecision(at:' in line and 'func ' not in line:
                    self.assertIn('itemId:', line, f'{path.name}: a start must say which item it decides for: {line.strip()}')

    def test_play_on_the_open_session_is_not_a_new_start(self):
        # The audit on bbf2999: Play from a Library row or the item screen on a paused, mixing item called resumeSession,
        # which decided as a new item and ended the Mix. The two routes that can land on the open session say so.
        text = (ROOT / 'App/SpokenMarginsApp/Sources/SpokenMarginsApp/Gate1AppModel.swift').read_text(encoding='utf-8')
        for moment in ('resume_session', 'open_session'):
            self.assertIn(f'applyMusicMixDecision(at: "{moment}", newItem: !isTheOpenSession(session)', text, moment)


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

    def test_the_policy_is_told_what_the_item_did_and_where_the_app_is(self):
        text = (ROOT / 'App/SpokenMarginsApp/Sources/SpokenMarginsApp/Gate2CompactControlController.swift').read_text(encoding='utf-8')
        noted = text.index('playedItems.hasPlayed(')
        self.assertLess(noted, text.index('if nowPlayingEnabled {', noted),
                        'playing is noted for a mixing item too, whose Now Playing is off')
        self.assertIn('liveSpeechNowPlaying.publish(snapshot, itemHasPlayed: itemHasPlayed, appIsInBackground: isAppInBackground())', text)
        start = text.index('private func activatePlaybackAudioSessionIfNeeded')
        body = text[start:text.index('func cancelAudioSessionActivation', start)]
        for fact in ('itemHasPlayed: itemHasPlayed', 'appIsInBackground: appIsInBackground'):
            self.assertIn(fact, body)

    def test_the_player_keeps_mix_per_item_and_lowers_only_the_live_one(self):
        text = (ROOT / 'App/SpokenMarginsApp/Sources/SpokenMarginsApp/PlaybackScreen.swift').read_text(encoding='utf-8')
        self.assertIn('MixControlAvailability.isOnTheShownItem(', text)
        self.assertIn('!(mixIsOnTheShownItem && model.mixesWithOtherAudio)', text)
        self.assertIn('model.showsMixWithOtherAudioOption && mixIsOnTheShownItem && model.mixesWithOtherAudio', text)
        self.assertIn('model.mixChoice.applies(to: model.selectedItem.id)', text)


if __name__ == '__main__':
    unittest.main()
