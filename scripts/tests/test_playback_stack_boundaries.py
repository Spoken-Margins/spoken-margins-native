"""The player's view tree stays inside an iPhone's 1 MB main-thread stack (#5993).

Build 39 crashed on the owner's iPhone (SIGSEGV, EXC_BAD_ACCESS code 2) the moment the player opened after a cold launch.
The Test Desk measured at least 1,200 KB of main-thread stack to build PlaybackScreen's view, for any item: SwiftUI builds a
view's graph by recursing through its whole static type, and one body type held the pane, the dock and, since the landscape
split (#5868, in Build 39), the dock's rows a second time in the controls column. A simulator's main thread has 8 MB, so no
simulator or CI run could see it.

`AnyView` ends that recursion: its content's graph is built later, from a shallow stack. This scan fails the PR check if one of
the boundaries below is taken out, or if `dockRows` (the dock's rows, the deepest subtree) is used anywhere un-erased, so the
next change can't quietly put the whole player back into one type. It reads source, not stack: the Test Desk's guard-page
measurement on a simulator is what proves the depth.
"""
import os
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SOURCE = Path(os.environ.get(
    "PLAYBACK_STACK_SOURCE", ROOT / "App/SpokenMarginsApp/Sources/SpokenMarginsApp/PlaybackScreen.swift"))

# Each subtree the body or a pane draws must be built behind its own AnyView.
REQUIRED = (
    "AnyView(ZStack {",
    "AnyView(paneStack(proxy: proxy))",
    "AnyView(nowPane(proxy: proxy))",
    "AnyView(splitColumn(split))",
    "AnyView(splitSwitchRow(split))",
    "AnyView(playbackControls)",
    "AnyView(NavigationStack {",
    # #6730: the Now page, the pills over the pane and the pinned stack, each built apart from the pane's modifier chain.
    "AnyView(VStack(alignment: .leading, spacing: Self.nowStackSpacing) {",
    "AnyView(ZStack(alignment: .bottomTrailing) {",
    # #7112: the top slot, and the cards and tag floating above Next Margin's place.
    "AnyView(topCardSlot)",
    "AnyView(floatingSpot)",
)
CALLS = re.compile(r"\b(paneStack\(proxy:|nowPane\(proxy:|splitColumn\(split\)|splitSwitchRow\(split\)|playbackControls\b|dockRows\b)")
DECLARATION = re.compile(r"private (var|func) (paneStack|nowPane|splitColumn|splitSwitchRow|playbackControls|dockRows)\b")


def code_lines(text):
    for number, line in enumerate(text.splitlines(), 1):
        code = line.split("//", 1)[0]
        if code.strip():
            yield number, code


class PlaybackStackBoundaryTests(unittest.TestCase):
    def setUp(self):
        self.text = SOURCE.read_text(encoding="utf-8")

    def test_each_boundary_is_in_place(self):
        missing = [b for b in REQUIRED if b not in self.text]
        self.assertEqual(missing, [], "PlaybackScreen lost an AnyView boundary that keeps the player under an iPhone's "
                         "1 MB main-thread stack (#5993). Put it back, or erase the subtree some other way and update this scan.")

    def test_no_deep_subtree_is_drawn_unerased(self):
        bare = []
        for number, code in code_lines(self.text):
            if DECLARATION.search(code):
                continue
            for match in CALLS.finditer(code):
                if not code[:match.start()].endswith("AnyView("):
                    bare.append(f"PlaybackScreen.swift:{number}: {code.strip()}")
        self.assertEqual(bare, [], "A deep player subtree is drawn without AnyView, which adds its whole type to its "
                         "parent's and the main-thread stack it takes to build (#5993).")


if __name__ == "__main__":
    unittest.main()
