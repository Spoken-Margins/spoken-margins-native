"""Now gets a fresh scroll view for each item (#6288).

On 2026-12-14 the owner's Now tab (Build 38.4) showed only dark green after the play queue moved on from a long article
to a podcast episode: "Where is the title?". Now had followed the article's lit sentence far down its text, and when the
podcast took over, the same scroll view kept that offset, below the podcast's short page. The fix keys the Now pane on
the item, so each item's Now starts at its top (a text item then scrolls to its lit sentence, as on first open). The
offset only goes wrong on a real phone after a long listen, which no unit test reaches, so this scan holds the key in
place: it fails if the Now pane in `paneStack` stops carrying `.id(model.selectedItem.id)`.
"""
import os
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SCREEN = Path(os.environ.get(
    "PLAYBACK_NOW_PER_ITEM_SCREEN", ROOT / "App/SpokenMarginsApp/Sources/SpokenMarginsApp/PlaybackScreen.swift"))

NOW_PANE = "AnyView(nowPane(proxy: proxy))"
ITEM_KEY = ".id(model.selectedItem.id)"


def now_pane_modifiers(source: str) -> list[str]:
    """The code lines chained onto the Now pane in `paneStack`, comments left out, up to the next `case`."""
    start = source.index("private func paneStack(")
    body = source[start:]
    at = body.index(NOW_PANE) + len(NOW_PANE)
    lines = []
    for line in body[at:].splitlines()[1:]:
        code = line.split("//", 1)[0].strip()
        if not code:
            continue
        if re.match(r"case\s|default\s*:|\}", code):
            break
        lines.append(code)
    return lines


class NowPanePerItemTests(unittest.TestCase):
    def test_now_pane_is_keyed_on_the_item(self):
        source = SCREEN.read_text(encoding="utf-8")
        self.assertIn(NOW_PANE, source, "paneStack no longer draws nowPane: update this guard with the new shape")
        self.assertIn(ITEM_KEY, now_pane_modifiers(source),
                      "Now must be keyed on the item (#6288): without it, an item that takes over while the player "
                      "is open keeps the last item's scroll offset and Now shows an empty page")

    def test_scan_sees_a_missing_key(self):
        source = SCREEN.read_text(encoding="utf-8")
        stripped = source.replace(ITEM_KEY, "")
        self.assertNotIn(ITEM_KEY, now_pane_modifiers(stripped))


if __name__ == "__main__":
    unittest.main()
