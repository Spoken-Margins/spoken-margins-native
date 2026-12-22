"""Every pinned card's scroll shows that it scrolls (#5707).

The cards pinned over the player's Now pane (a friend's card, the speech ask, the first-Margin prompt, and the slot that
holds them) are held to a cap, and past it their words scroll (`ViewThatFits(in: .vertical)` falls back to a
`ScrollView`). On an iPhone SE at xxxLarge the friend's run-up card scrolled with only the tops of its detail line's
letters showing above "Skip to Ada now", and nothing said there was more (Test Desk on 2d259c93c, 2026-12-18). Each such
scroll now carries `.scrollOverflowCue(...)`: the edge with more words fades and the scroll bar flashes. SwiftUI layout
can't be read on the host, so this scan guards the source: in any file that draws under `PinnedCardHeightCap` or
`PinnedSlotHeightCap`, a `ViewThatFits(in: .vertical)` whose fallback is a bare scroll fails here. A card drawn inside the
slot from another file is covered by the slot's own scroll.

Full-screen sheets that scroll their words above a bottom inset (the Supertonic notice, the Watch tip, the terms) are not
pinned cards and are not held to this.
"""
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SOURCES = ROOT / "App" / "SpokenMarginsApp" / "Sources" / "SpokenMarginsApp"
CAPS = ("PinnedCardHeightCap(", "PinnedSlotHeightCap(")
CUE = ".scrollOverflowCue("


def _code(text: str) -> str:
    return re.sub(r"//[^\n]*", "", text)


def _fallback_scrolls(text: str):
    """Each `ViewThatFits(in: .vertical) { ... }` block that holds a `ScrollView`, with its line number."""
    for match in re.finditer(r"ViewThatFits\(in: \.vertical\)\s*\{", text):
        depth, index = 1, match.end()
        while depth:
            depth += {"{": 1, "}": -1}.get(text[index], 0)
            index += 1
        block = text[match.start():index]
        if "ScrollView" in block:
            yield text[:match.start()].count("\n") + 1, block


def capped_files():
    """The app's sources that draw a pinned card under one of the caps (the caps' own file defines them)."""
    for path in sorted(SOURCES.rglob("*.swift")):
        code = _code(path.read_text())
        if path.name != "PinnedSlotLayout.swift" and any(cap in code for cap in CAPS):
            yield path, code


def missing_cues():
    return [
        f"{path.relative_to(ROOT)}:{line}"
        for path, code in capped_files()
        for line, block in _fallback_scrolls(code)
        if CUE not in block
    ]


class PinnedScrollCueTests(unittest.TestCase):
    def test_every_capped_cards_scroll_carries_the_cue(self):
        self.assertEqual(missing_cues(), [], "a pinned card's words scroll with no sign they do (#5707): add " + CUE)

    def test_the_scan_finds_the_four_pinned_scrolls(self):
        # The friend's card, the speech ask, the first-Margin prompt and the slot. If a refactor moves them out of
        # sight of the scan, it must not pass by finding nothing.
        found = [(path.name, line) for path, code in capped_files() for line, _ in _fallback_scrolls(code)]
        names = sorted(name for name, _ in found)
        self.assertEqual(
            names,
            ["PinnedMarginCardView.swift", "PlaybackScreen.swift", "PlaybackScreen.swift", "SpeechAskCardView.swift"])

    def test_a_bare_scroll_is_caught(self):
        sample = "ViewThatFits(in: .vertical) {\n words\n ScrollView { words }\n .scrollBounceBehavior(.basedOnSize)\n}"
        blocks = list(_fallback_scrolls(sample))
        self.assertEqual(len(blocks), 1)
        self.assertNotIn(CUE, blocks[0][1])

    def test_a_cue_in_a_comment_does_not_count(self):
        sample = "ViewThatFits(in: .vertical) {\n ScrollView { words } // .scrollOverflowCue()\n}"
        self.assertNotIn(CUE, next(_fallback_scrolls(_code(sample)))[1])


if __name__ == "__main__":
    unittest.main()
