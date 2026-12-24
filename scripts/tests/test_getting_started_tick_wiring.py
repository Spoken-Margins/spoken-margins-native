"""First-session rough edges the Test Desk found on PR #5962 (#5966), guarded in the source.

1. A Getting started row that ticked while a sheet covered the Library (a follow made in the catalog drawer) showed ticked
   for one extra Library visit: the shown-ticked set was stored only at the Library's `onAppear`, which a sheet's
   dismissal doesn't fire. The Library now stores a tick made while it is on screen, and keeps the visit's rows as they
   are (re-running the appearance dropped a row ticked earlier in the visit, audit on PR #6236).
2. "Guided start done" and the Speech Recognition ask came up together after hear it land. The ask's slot now counts the
   guide's end, from the first Margin's save through the done line, as holding it (SessionKit
   `NowPinnedSlot.guidedStartEnding`, tested there).

SwiftUI's appearance callbacks can't run on the host, so this reads the source: take either wiring out and it fails.
"""
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
APP = ROOT / "App" / "SpokenMarginsApp" / "Sources" / "SpokenMarginsApp"


def _code(name: str) -> str:
    return re.sub(r"//[^\n]*", "", (APP / name).read_text())


class GettingStartedTickWiringTests(unittest.TestCase):
    def test_library_stores_a_tick_made_while_it_is_on_screen(self):
        text = _code("ExperienceLibraryScreen.swift")
        match = re.search(r"\.onChange\(of: model\.gettingStartedTicks\)[^{]*\{(?P<body>.*?)\n\s*\}", text, re.S)
        self.assertIsNotNone(match, "the Library must work its Getting started rows out again when a row ticks")
        body = match.group("body")
        self.assertIn("isLibraryAppeared", body, "only while the Library is on screen (another tab waits for onAppear)")
        self.assertIn("recordGettingStartedTicksShown(drawnRows: gettingStartedRows)", body)
        self.assertNotIn("gettingStartedRows =", body,
                         "a tick must not work the visit's rows out again: that dropped a row ticked earlier (#6236 audit)")
        self.assertRegex(text, r"\.onDisappear\s*\{\s*isLibraryAppeared = false\s*\}")
        self.assertRegex(text, r"\.onAppear\s*\{\s*isLibraryAppeared = true")

    def test_speech_ask_slot_waits_for_the_guides_done_line(self):
        text = _code("SpeechAskCardView.swift")
        self.assertRegex(text, r"let ending = guide\.showsDoneLine\s*\|\|\s*\(guide\.guide\.showsOnNowPlaying",
                         "the slot must wait from the first Margin's save through the guide's done line")
        self.assertRegex(text, r"NowPinnedSlot\([^)]*guidedStartEnding: guidedStartEnding", )


if __name__ == "__main__":
    unittest.main()
