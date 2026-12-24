"""Every way to start a Margin is taught somewhere a listener reaches (#6809).

A Swift file that starts one is listed here with the way the "Ways to add a Margin" page names for it. A new file
that starts a Margin fails until it is listed, which means naming its way on the page first.
"""
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
APP = ROOT / "App"
PAGE = APP / "SpokenMarginsApp" / "Sources" / "SpokenMarginsApp" / "MarginsAwayHelp.swift"

# What counts as starting a Margin: the app's two begin calls, the compact command, the Watch's record gesture, and
# an intent whose name says Margin or Mark. The live session's Photo and Paste buttons are one kind, "picture".
START = re.compile(
    r"\bbeginInterjection\(|\bbeginWrittenMargin\(|\.beginInterjection\b|command: \"beginInterjection\"|"
    r"struct \w*(?:Margin|Mark)\w*Intent\b|handGestureShortcut\(\.primaryAction\)|"
    r"[Cc]apture\.start\(sessionId:"
)

# File name -> the way or kind the page names (a `Way` or `Kind` case), or None for a file that only routes a start
# another listed file makes.
WAYS = {
    "PlaybackScreen.swift": "say",
    "MiniPlayer.swift": "say",
    "SpokenNoteRecordingView.swift": "say",
    "Gate1AppModel+Onboarding.swift": "say",        # the first-Margin prompt card
    "Gate1AppModel+MarginReply.swift": "say",       # a reply is a spoken or written Margin
    "Gate1AppModel+VoiceMarginImport.swift": "ownShortcut",
    "AddVoiceMarginShortcutIntent.swift": "ownShortcut",
    "AddMarginShortcutIntent.swift": "siri",
    "MarginNoteIntent.swift": "siri",               # "make a note in Spoken Margins"; no tip until a phone check (#4814)
    "RecordMarginShortcutIntent.swift": "actionButton",
    "Gate2LiveActivityWidget.swift": "lockScreen",
    "Gate2RecordMarginIntent.swift": "lockScreen",
    "Gate2LiveActivityIntents.swift": None,         # plays or skips a friend's Margin; starts none
    "LiveSessionActivity.swift": "mark",
    "MarkThisPlaceIntent.swift": "mark",            # a silent mark from a shortcut (#6854)
    "SpokenMarginsWatchApp.swift": "watch",
    "LiveSessionController.swift": "say",
    "TodaysMarginsShortcutIntent.swift": None,      # reads Margins; starts none
    # Routing between the ways above.
    "Gate1AppModel.swift": None,
    "Gate1AppModel+CatchUp.swift": None,
    "Gate1AppModel+CompactCommands.swift": None,
    "Gate1AppModel+LockedMarginIntent.swift": None,
    "Gate1AppModel+MarginCapture.swift": None,
    "Gate1AppModel+PlaybackTransport.swift": None,
    "Gate2CompactControlController.swift": None,
}


def _starting_files():
    return {p.name for p in APP.rglob("*.swift")
            # The SpokenMarginsWatch folder is in no target (project.yml).
            if "Tests" not in str(p) and "SpokenMarginsWatch/" not in p.as_posix() and START.search(re.sub(r"//[^\n]*|SpokenMargins", "", p.read_text()))}


class MarginWaysTaughtTests(unittest.TestCase):
    def test_every_file_that_starts_a_margin_is_listed(self):
        self.assertEqual(_starting_files(), set(WAYS))

    def test_every_listed_way_is_on_the_page(self):
        page = PAGE.read_text()
        cases = set()
        for name in ("Way", "Kind"):
            body = re.search(rf"enum {name}: String, CaseIterable(?:, Equatable)? \{{\s*case ([\w, ]+)", page)
            self.assertIsNotNone(body, name)
            cases |= {c.strip() for c in body.group(1).split(",")}
        self.assertEqual({w for w in WAYS.values() if w} - cases, set())

    def test_the_tip_floats_over_the_pane_so_it_moves_no_control(self):
        """A button moves only when the listener moved it (#6478): the tip arrives on its own, so it is an overlay."""
        mounts = [(p.name, p.read_text()) for p in APP.rglob("*.swift")
                  if "Tests" not in str(p) and re.search(r"\bMarginWayTipSlot\(", p.read_text())]
        self.assertEqual([name for name, _ in mounts], ["PlaybackScreen.swift"])
        self.assertRegex(mounts[0][1], r"\.overlay\(alignment: \.bottom\) \{\s*AnyView\(MarginWayTipSlot\(")


if __name__ == "__main__":
    unittest.main()
