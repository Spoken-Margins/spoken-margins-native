"""The player has one Share and one Export, both in the row under play (#5601).

The owner asked at least three times for "not 2 share buttons on the Now tab" and for an Export near the end of an
item. By 2026-12-06 the player had three Share buttons that each opened the same Share Margins sheet, added by three
separate changes: the dock's Share beside More (r17, #1507, PR #3294), the finished-state Share under the Margin
buttons (#142) and the Share beside Mark complete (#2393, owner 2026-10-31). Each was right on its own and none
checked for the others, and Export was only inside More. This scan fails the PR check if a second Share or Export door
comes back on the player, so the next change that wants one has to remove the row's first and say why.

Only the player's own views are read: `Playback*.swift`, the pinned card on Now, and the Listening options sheet.
The item screen, the Margins tab and the Export screen have their own Share and Export, as they should.
"""
import os
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SOURCES = Path(os.environ.get("PLAYBACK_ONE_SHARE_SOURCES", ROOT / "App/SpokenMarginsApp/Sources/SpokenMarginsApp"))

SHARE_ARROW = '"square.and.arrow.up"'
DOCUMENT = '"doc.text"'
SHARE_HELPER = "private func playbackShareButton("
EXPORT_HELPER = "private func playbackExportButton("
# A share arrow inside a sentence, not a control: the saved-answer card's "tap ⬆ Share below" (#3905).
SENTENCE_GLYPH = re.compile(r'Text\("\\\(parts\.before\)\\\(Image\(systemName: "square\.and\.arrow\.up"\)\)')
# The guided tour's one-time "Open Session Export" card teaches Export; it is not a standing control.
TOUR_EXPORT = 'Button("Open Session Export", action: model.openExport)'


def player_files():
    names = sorted(p for p in SOURCES.glob("Playback*.swift"))
    names += [SOURCES / "PinnedMarginCardView.swift", SOURCES / "ListeningOptionsLayout.swift"]
    return [p for p in names if p.exists()]


def function_span(lines, header):
    """First and last line index of the function whose declaration contains `header` (brace matching)."""
    for start, line in enumerate(lines):
        if header in line:
            depth, opened = 0, False
            for end in range(start, len(lines)):
                depth += lines[end].count("{") - lines[end].count("}")
                opened = opened or "{" in lines[end]
                if opened and depth <= 0:
                    return start, end
    return None


def lines_outside(path, header, pattern):
    lines = path.read_text().splitlines()
    span = function_span(lines, header) if header else None
    hits = []
    for index, line in enumerate(lines):
        if line.strip().startswith("//") or not pattern(line):
            continue
        if span and span[0] <= index <= span[1]:
            continue
        hits.append(f"{path.name}:{index + 1}: {line.strip()}")
    return hits


class PlaybackOneShareTests(unittest.TestCase):
    def test_the_player_has_one_share_door(self):
        """Every control on the player that opens Share Margins, or wears the share arrow, or says "Share", is the
        row's `playbackShareButton`."""
        def is_share_control(line):
            if SENTENCE_GLYPH.search(line):
                return False
            return ("openPlaybackShare" in line and "func openPlaybackShare" not in line) \
                or (SHARE_ARROW in line and ("systemImage:" in line or "Image(systemName:" in line)) \
                or re.search(r'(Label|Text|Button)\("Share"', line) is not None
        offenders = []
        for path in player_files():
            offenders += lines_outside(path, SHARE_HELPER if path.name == "PlaybackScreen.swift" else None,
                                       is_share_control)
        self.assertEqual([], offenders, "The player's only Share is the row's playbackShareButton (#5601). Remove the "
                                        "second Share, or move the row's, and say why in the PR.")

    def test_the_player_has_one_export_door(self):
        """Every control on the player that opens Export is the row's `playbackExportButton`, apart from the guided
        tour's teaching card. Export is not back inside More."""
        def is_export_control(line):
            if TOUR_EXPORT in line:
                return False
            return re.search(r"\bopenExport\b", line) is not None \
                or (DOCUMENT in line and re.search(r'Export', line) is not None) \
                or re.search(r'(Label|Text|Button)\("Export"', line) is not None \
                or '"playback.export.button"' in line
        offenders = []
        for path in player_files():
            offenders += lines_outside(path, EXPORT_HELPER if path.name == "PlaybackScreen.swift" else None,
                                       is_export_control)
        self.assertEqual([], offenders, "The player's only Export is the row's playbackExportButton (#5601).")

    def test_the_row_draws_export_beside_share_in_every_layout(self):
        """The words row, the icons row and the accessibility ways-out line each draw Export then Share, so Export is
        on screen near the end of an item at any text size."""
        text = (SOURCES / "PlaybackScreen.swift").read_text()
        row = text[text.index("private var playbackDockBottomRow"):text.index("private func libraryButton(")]
        pairs = re.findall(r"playbackExportButton\(words: (?:true|false)[^)]*\)\s*\n\s*playbackShareButton\(", row)
        self.assertGreaterEqual(len(pairs), 4, "Export then Share in the words row, the icons row and both arrangements "
                                               "of the ways-out line")

    def test_the_scan_sees_the_rows_doors(self):
        """A scan that reads nothing would pass on a renamed file; it must find both helpers."""
        lines = (SOURCES / "PlaybackScreen.swift").read_text().splitlines()
        self.assertIsNotNone(function_span(lines, SHARE_HELPER))
        self.assertIsNotNone(function_span(lines, EXPORT_HELPER))
        self.assertGreaterEqual(len(player_files()), 10)


if __name__ == "__main__":
    unittest.main()
