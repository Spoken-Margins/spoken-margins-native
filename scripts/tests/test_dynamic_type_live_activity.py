"""The Live Activity follows the listener's text size and its control row fits the Lock Screen (#1940).

The card had a fixed 10 pt skim-time caption and a fixed 16 pt glyph, one-line titles that shrank to nothing, and a
row of circles plus the next-chapter button and the mic that added up to about 420 pt on a Lock Screen that offers
about 327 pt. This scan fails when a fixed font size comes back, when the transport grows a second row (the card
would pass the 160 pt the Lock Screen allows), or when the base sizes no longer fit one row.
"""
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
WIDGET = ROOT / "App" / "SpokenMarginsGate2Widget" / "Sources" / "Gate2LiveActivityWidget.swift"
MIN_TOUCH_TARGET = 44
NARROW_LOCK_SCREEN_CONTENT_WIDTH = 311  # a 375 pt-wide phone
LOCK_SCREEN_MAX_HEIGHT = 160


def _text() -> str:
    return re.sub(r"//[^\n]*", "", WIDGET.read_text())


def _between(text: str, start: str, end: str) -> str:
    begin = text.index(start)
    return text[begin:text.index(end, begin)]


def _constant(text: str, name: str) -> float:
    return float(re.search(rf"static let {name}: CGFloat = ([0-9.]+)", text).group(1))


class LiveActivityDynamicTypeTests(unittest.TestCase):
    def test_no_font_has_a_fixed_point_size(self):
        for match in re.finditer(r"\.system\(size: ([^,)]+)", _text()):
            self.assertFalse(re.fullmatch(r"[0-9.]+", match.group(1).strip()),
                             f"fixed font size {match.group(1)}: use a text style or @ScaledMetric")

    def test_the_skim_caption_uses_a_text_style(self):
        self.assertRegex(_text(), r"Text\(caption\)\s*\.font\(\.caption2\.weight\(\.semibold\)\.monospacedDigit\(\)\)")

    def test_the_skim_glyphs_are_sized_by_frame_not_by_text_size(self):
        # At xxxLarge and above the arrows outgrew their 44 pt circles (Test Desk, PR #7147).
        button = _between(_text(), "private struct CompactRoundIntentButton", "private struct CompactActionIntentButton")
        self.assertEqual(button.count(".resizable()"), 1)
        self.assertNotIn(".font(.title2", button)
        self.assertNotIn(".font(.body", button)

    def test_the_small_view_glyph_and_frame_scale(self):
        small = _between(_text(), "struct Gate2LiveActivitySmallView", "struct Gate2LiveActivityView")
        self.assertIn("@ScaledMetric(relativeTo: .caption) private var glyphSize: CGFloat = 16", small)
        self.assertIn("@ScaledMetric(relativeTo: .caption) private var glyphFrame: CGFloat = 22", small)
        self.assertIn(".frame(width: glyphFrame, height: glyphFrame)", small)

    def test_titles_and_chapters_get_two_lines_at_accessibility_sizes(self):
        text = _text()
        self.assertIn("dynamicTypeSize.isAccessibilitySize ? 2 : 1", text)
        # The Dynamic Island lines, the small and medium titles and chapters, and the next-chapter title.
        self.assertGreaterEqual(text.count(".adaptiveLineLimit()"), 8)
        # What keeps a bare one-line limit is a short word or a button label that shrinks to fit.
        self.assertEqual(text.count(".lineLimit(1)"), 6)

    def test_the_circles_are_fixed_size_controls_that_never_drop_below_a_touch_target(self):
        text = _text()
        self.assertNotRegex(text, r"\.frame\(width: (50|56|60), height: (50|56|60)\)")
        self.assertNotIn("controlScale", text, "a circle that grows would not fit the row at large text sizes")
        helper = _between(text, "enum Gate2ControlSize", "private struct AdaptiveLineLimit")
        for name in ("skim", "capture"):
            self.assertGreaterEqual(_constant(helper, name), MIN_TOUCH_TARGET, name)

    def test_the_margin_control_is_a_glyph_in_a_fixed_circle(self):
        # The real Lock Screen card is often only a header tall (about 56 pt), so a Margin pill that took the card's
        # height became a near-circle and its "Margin" caption ran past the curve (#4764). The control is a fixed
        # large circle with only the glyph (#3692).
        text = _text()
        control = re.sub(r"\s+", " ", _between(text, "struct Gate2MarginControl", "private struct Gate2SharedMarginButtons"))
        self.assertNotIn("Text(", control, "no caption inside the Margin circle (#4764)")
        self.assertIn("Circle()", control)
        self.assertIn(".frame(width: Gate2ControlSize.capture, height: Gate2ControlSize.capture)", control)
        self.assertIn("glyphCeiling", control)
        # Pixels can't see a hit area.
        self.assertIn(".contentShape(Rectangle())", control)
        # Both builds, plus the phone build's start that opens the app while the item mixes (#6454).
        self.assertEqual(text.count('"Add a Margin"'), 3, "VoiceOver names the start control in every form")
        self.assertEqual(text.count('"Finish Margin"'), 2, "VoiceOver names the finish control in both builds")

    def test_the_controls_are_one_row_so_the_card_keeps_its_height(self):
        # A second row put the card at about 186 pt; the Lock Screen cuts off anything over 160 pt (audit on 71aed00).
        text = _text()
        row = _between(text, "private var controlRow", "private var skimCircles")
        self.assertNotIn("ViewThatFits", row)
        self.assertNotIn("VStack", row)
        self.assertNotIn("nextNavigation", row, "the next-chapter action sits in the header")
        self.assertLess(row.index("markButton"), row.index("recordButton"), "the Margin control is last: it never moves")
        header = _between(text, "private var header", "private var controlRow")
        self.assertIn("nextNavigation", header)
        # The friend's Margin card keeps the listener's text size: it has no row under it to protect.
        self.assertIn(".dynamicTypeSize(headerSizes)", header)
        self.assertIn("state.sharedMarginSenderLabel == nil ? Gate2ControlSize.headerCeiling : .accessibility5",
                      " ".join(text.split()))
        # A Skim summary takes the circles away and gives them back by itself: the Skims must not move (#6478).
        self.assertIn(".frame(height: Gate2ControlSize.capture)", row)

    def test_the_next_chip_adds_no_height_and_no_tap_area_over_text(self):
        # The audit on 9e1ce20: a line under the chapter title made a paused card about 173 pt, and its 15 pt hit area
        # reached up over the chapter title, so tapping the title skipped the chapter.
        text = _text()
        header = _between(text, "private var header", "private var controlRow")
        title_column, trailing = header.split("Spacer()", 1)
        self.assertNotIn("nextNavigation", title_column, "the chip is not under the titles")
        # The chip is above the state word, so words, not a record button, are under its tap area.
        self.assertLess(trailing.index("nextNavigation"), trailing.index("headlineWord"))
        chip = _between(text, "private func nextNavigationLabel", "private struct Gate2SharedMarginButtons")
        match = re.search(r"\.expandedHitArea\(top: ([0-9.]+), bottom: ([0-9.]+)\)", chip)
        self.assertIsNotNone(match, "the chip grows its tap area by hand, up and down by different amounts")
        top, bottom = float(match.group(1)), float(match.group(2))
        chip_height = _constant(_between(text, "enum Gate2ControlSize", "private struct AdaptiveLineLimit"), "nextChipHeight")
        self.assertGreaterEqual(chip_height + top + bottom, MIN_TOUCH_TARGET)
        self.assertLessEqual(top, 4, "above the chip is the state word; keep clear of it")
        # Below the chip: a 6 pt gap, the 4 pt progress bar and a 6 pt gap, then the transport row.
        self.assertLessEqual(bottom, 6 + 4 + 6)

    def test_the_card_height_budget_holds_even_when_paused(self):
        text = _text()
        helper = _between(text, "enum Gate2ControlSize", "private struct AdaptiveLineLimit")
        capture, chip = _constant(helper, "capture"), _constant(helper, "nextChipHeight")
        # 10 pt padding top and bottom; the header at its xxxLarge ceiling (about 28 + 2 + 22 pt of titles, taller
        # than the state word and chip); 6 + 10 pt under it; the control row. A paused card's prompt takes the chapter
        # line, so it adds no row (#3692).
        self.assertNotIn("Label(Gate2LiveActivityCopy.pausedPrompt", text, "a separate prompt row makes the card taller")
        base = 2 * 10 + max(28 + 2 + 22, 22 + chip) + 16 + capture
        self.assertLessEqual(base, LOCK_SCREEN_MAX_HEIGHT, base)

    def test_the_control_row_fits_the_narrowest_lock_screen(self):
        helper = _between(_text(), "enum Gate2ControlSize", "private struct AdaptiveLineLimit")
        skim, capture, gap, group, spacing = (
            _constant(helper, name) for name in ("skim", "capture", "captureGap", "groupGap", "rowSpacing")
        )
        self.assertLessEqual(2 * skim + spacing + group + 2 * capture + gap, NARROW_LOCK_SCREEN_CONTENT_WIDTH)


if __name__ == "__main__":
    unittest.main()
