"""The first-Margin prompt stays out of what reading follow scrolls in a text scene (#5694).

Reading follow scrolls the Now page to the playing sentence. On #5602's proof the card, drawn inside that page above
the text, was carried out of view within a second of appearing, in an article, a PDF and the tour alike. The card for
text now sits in a top inset of the page's scroll view, chosen by SessionKit's `FirstMarginPromptPlacement`. SwiftUI
layout can't be read on the host, so this scan guards the source: the text cases of the page draw no prompt, and the
page carries the pinned one.
"""
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SCREEN = ROOT / "App" / "SpokenMarginsApp" / "Sources" / "SpokenMarginsApp" / "PlaybackScreen.swift"


def _source() -> str:
    return re.sub(r"//[^\n]*", "", SCREEN.read_text())


def _function(text: str, signature: str) -> str:
    start = text.index(signature)
    brace = text.index("{", start)
    depth = 0
    for index in range(brace, len(text)):
        if text[index] == "{":
            depth += 1
        elif text[index] == "}":
            depth -= 1
            if depth == 0:
                return text[brace:index + 1]
    raise AssertionError(f"unbalanced braces after {signature}")


def _cases(body: str) -> dict:
    """The page's `switch nowLayout` cases, each with its source up to the next case."""
    switch = body[body.index("switch nowLayout"):]
    parts = re.split(r"\n\s*case \.(\w+):", switch)
    return {parts[i]: parts[i + 1] for i in range(1, len(parts) - 1, 2)}


class FirstMarginPromptPinnedTests(unittest.TestCase):
    def test_text_cases_draw_no_prompt_inside_the_followed_page(self):
        cases = _cases(_function(_source(), "private func nowScrollView("))
        for layout in ("text", "noteWords"):
            self.assertIn(layout, cases)
            self.assertNotIn("firstMarginPrompt", cases[layout], f".{layout}: follow scrolls this page")
            self.assertNotIn("FirstMarginPromptCard", cases[layout], f".{layout}: follow scrolls this page")
        for layout in ("audio", "noteNoWords", "noteLoading"):
            self.assertIn("firstMarginPrompt", cases[layout], f".{layout} keeps its card in the page, as before")

    def test_the_page_carries_the_pinned_prompt_above_it(self):
        pane = _function(_source(), "private func nowPane(")
        self.assertRegex(pane, r"\.safeAreaInset\(edge: \.top, spacing: 0\) \{ pinnedFirstMarginPrompt \}")
        text = _source()
        pinned = _function(text, "private var pinnedFirstMarginPrompt")
        self.assertIn("FirstMarginPromptCard()", pinned)
        self.assertIn(".pinnedAbovePage", pinned)
        self.assertIn("FirstMarginPromptPlacement.choose(for: nowLayout)", text)


if __name__ == "__main__":
    unittest.main()
