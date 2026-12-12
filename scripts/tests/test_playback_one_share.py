"""The player's Share and Export doors (#5601, #5803, #6166).

The owner asked at least three times for "not 2 share buttons on the Now tab" and for an Export near the end of an
item. By 2026-12-06 the player had three Share buttons that each opened the same Share Margins sheet, added by three
separate changes: the dock's Share beside More (r17, #1507, PR #3294), the finished-state Share under the Margin
buttons (#142) and the Share beside Mark complete (#2393, owner 2026-10-31). Each was right on its own and none
checked for the others, and Export was only inside More. This scan fails the PR check if a Share or Export door comes
back anywhere but the places below, so the next change that wants one has to move these and say why.

On 2026-12-11 (#6166) the owner found the row under play crowded and Now's top right empty, and set the places:
1. Share and ⋯ at the top right of every pane: `paneTopRightButtons` (Timeline, Margins, the landscape column) and
   `nowTopRightButtons` (Now upright). That Share is always there.
2. One more Share on Now, at the end of an item: on the end line with Mark complete and Export (`nowEndLineView`), from
   the completion offer on ("only offer the additional share button when you get to the end"), decided by
   `PlayerNowControls.endLine` in SessionKit.
3. Export, one door per pane at a time: the ⋯'s item (`playbackExportMenuItem`), Now's end line, or Now's own row in
   the landscape split. Now's ⋯ lists Export only while the end line doesn't (`PlayerNowControls.menuIncludesExport`).
4. Nothing under the transport upright: no Library (Back is Library), no More (it is the ⋯), no row.

One callout is allowed beside them (#6157, the owner 2026-12-11, "good plan"): at the item's end the floating Margins pill
becomes "Share replies with <friend>" or "Share your Margins" when there is something new to share, and opens the same
sheet as Share. While it shows, the end line leaves its Share out, so the end has one share prompt. It is `sharePill` in `NextMarginPill.swift`, which this scan reads too, so any other Share
there still fails.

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
EXPORT_MENU_HELPER = "private func playbackExportMenuItem("
END_SHARE_CALLOUT = "private func sharePill("
# A share arrow inside a sentence, not a control: the saved-answer card's "tap ⬆ Share below" (#3905).
SENTENCE_GLYPH = re.compile(r'Text\("\\\(parts\.before\)\\\(Image\(systemName: "square\.and\.arrow\.up"\)\)')
# The guided tour's one-time "Open Session Export" card teaches Export; it is not a standing control.
TOUR_EXPORT = 'Button("Open Session Export", action: model.openExport)'


def player_files():
    names = sorted(p for p in SOURCES.glob("Playback*.swift"))
    names += [SOURCES / "PinnedMarginCardView.swift", SOURCES / "ListeningOptionsLayout.swift",
              SOURCES / "NextMarginPill.swift"]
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


def lines_outside(path, headers, pattern):
    lines = path.read_text().splitlines()
    spans = [span for span in (function_span(lines, header) for header in headers) if span]
    hits = []
    for index, line in enumerate(lines):
        if line.strip().startswith("//") or not pattern(line):
            continue
        if any(span[0] <= index <= span[1] for span in spans):
            continue
        hits.append(f"{path.name}:{index + 1}: {line.strip()}")
    return hits


def section(text, start, end):
    return text[text.index(start):text.index(end, text.index(start))]


def calls_outside(text, call, allowed_headers):
    """Lines that call `call` outside every function or property whose declaration contains one of `allowed_headers`."""
    lines = text.splitlines()
    spans = [span for span in (function_span(lines, header) for header in allowed_headers) if span]
    return [f"{index + 1}: {line.strip()}" for index, line in enumerate(lines)
            if call in line and "func " not in line and not line.strip().startswith("//")
            and not any(span[0] <= index <= span[1] for span in spans)]


SHARE_PLACES = ["private var paneTopRightButtons", "private var nowTopRightButtons", "private func nowEndLineView("]
EXPORT_BUTTON_PLACES = ["private var splitNowRow:", "private var splitNowRowMeasure:", "private func nowEndLineView("]
EXPORT_MENU_PLACES = ["private var paneTopRightButtons", "private var nowTopRightButtons"]


class PlaybackOneShareTests(unittest.TestCase):
    def test_the_player_has_one_share_door(self):
        """Every control on the player that opens Share Margins, or wears the share arrow, or says "Share", is
        `playbackShareButton`."""
        def is_share_control(line):
            if SENTENCE_GLYPH.search(line):
                return False
            return ("openPlaybackShare" in line and "func openPlaybackShare" not in line) \
                or (SHARE_ARROW in line and ("systemImage:" in line or "Image(systemName:" in line)) \
                or re.search(r'(Label|Text|Button)\("Share"', line) is not None
        offenders = []
        for path in player_files():
            allowed = {"PlaybackScreen.swift": [SHARE_HELPER], "NextMarginPill.swift": [END_SHARE_CALLOUT]}
            offenders += lines_outside(path, allowed.get(path.name, []), is_share_control)
        self.assertEqual([], offenders, "The player's only Share is playbackShareButton, and #6157's end pill its one "
                                        "callout (#5601). Remove the second Share, or move the first, and say why in the PR.")

    def test_share_is_drawn_only_at_the_top_right_and_on_nows_end_line(self):
        text = (SOURCES / "PlaybackScreen.swift").read_text()
        self.assertEqual([], calls_outside(text, "playbackShareButton(", SHARE_PLACES),
                         "Share belongs at the top right of each pane and on Now's end line only (#6166)")
        for place in ["private var paneTopRightButtons", "private var nowTopRightButtons"]:
            self.assertIn("playbackShareButton(", section(text, place, "\n    }\n"), place)

    def test_the_end_line_gives_way_to_the_end_share_pill(self):
        """One end-of-item share prompt (#6166, #6157): the end line's Share is left out while the pill is the callout."""
        text = (SOURCES / "PlaybackScreen.swift").read_text()
        self.assertIn("pillIsShareCallout: endSharePillShowing", section(text, "private func nowEndLine(", "\n    }\n"))
        self.assertIn("if case .share = MarginsTabSource(model: model).pillState(model: model)",
                      section(text, "private var endSharePillShowing", "\n    }\n"))

    def test_the_player_has_one_export_door(self):
        """Every control on the player that opens Export is `playbackExportButton` or `playbackExportMenuItem`, apart
        from the guided tour's teaching card."""
        def is_export_control(line):
            if TOUR_EXPORT in line:
                return False
            return re.search(r"\bopenExport\b", line) is not None \
                or (DOCUMENT in line and re.search(r'Export', line) is not None) \
                or re.search(r'(Label|Text|Button)\("Export"', line) is not None \
                or '"playback.export.button"' in line
        offenders = []
        for path in player_files():
            helpers = [EXPORT_HELPER, EXPORT_MENU_HELPER] if path.name == "PlaybackScreen.swift" else []
            offenders += lines_outside(path, helpers, is_export_control)
        self.assertEqual([], offenders, "The player's Export is playbackExportButton or the ⋯'s item (#5601).")

    def test_each_pane_draws_one_export_door_at_a_time(self):
        text = (SOURCES / "PlaybackScreen.swift").read_text()
        self.assertEqual([], calls_outside(text, "playbackExportButton(", EXPORT_BUTTON_PLACES))
        self.assertEqual([], calls_outside(text, "playbackExportMenuItem(", EXPORT_MENU_PLACES))
        now_top = section(text, "private var nowTopRightButtons", "\n    }\n")
        self.assertIn("includesExport: PlayerNowControls.menuIncludesExport(", now_top,
                      "Now's ⋯ lists Export only while the end line doesn't draw it")
        self.assertNotIn("playbackExportButton(", now_top)
        menu = (SOURCES / "PlaybackPaneMenu.swift").read_text()
        self.assertNotIn("openExport", menu)
        self.assertNotIn(DOCUMENT, menu)
        self.assertNotIn(SHARE_ARROW, menu)

    def test_nows_end_line_follows_the_sessionkit_rule(self):
        text = (SOURCES / "PlaybackScreen.swift").read_text()
        rows = section(text, "private func dockMarginRows(", "private func nowEndLine(")
        self.assertGreaterEqual(rows.count("nowEndLineView(nowEndLine("), 2, "the end line while listening and once finished")
        self.assertIn("PlayerNowControls.endLine(", section(text, "private func nowEndLine(", "\n    }\n"))

    def test_nothing_sits_under_the_transport_upright(self):
        """Library is the top-left button, More is the ⋯, speed and Next flank the transport (#6166)."""
        text = (SOURCES / "PlaybackScreen.swift").read_text()
        for gone in ["playbackDockBottomRow", '"playback.home.button"', '"playback.options.button"',
                     "playback.secondaryRow."]:
            self.assertNotIn(gone, text)
        self.assertIn("if activeSplit == nil {\n                    ToolbarItemGroup(placement: .topBarTrailing)", text)
        self.assertIn("if selectedPane == .now { nowTopRightButtons } else { paneTopRightButtons }", text)

    def test_the_scan_sees_the_doors(self):
        """A scan that reads nothing would pass on a renamed file; it must find every place."""
        lines = (SOURCES / "PlaybackScreen.swift").read_text().splitlines()
        for header in [SHARE_HELPER, EXPORT_HELPER, EXPORT_MENU_HELPER] + SHARE_PLACES + EXPORT_BUTTON_PLACES:
            self.assertIsNotNone(function_span(lines, header), header)
        pill = (SOURCES / "NextMarginPill.swift").read_text().splitlines()
        self.assertIsNotNone(function_span(pill, END_SHARE_CALLOUT))
        self.assertGreaterEqual(len(player_files()), 10)


if __name__ == "__main__":
    unittest.main()
