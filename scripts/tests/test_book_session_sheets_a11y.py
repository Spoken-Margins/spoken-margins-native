"""#5882: the book session sheets' "+ Chapter" button and Book menu stay usable with VoiceOver and large text.

The End sheet's Book menu once spoke only "Choose ⌄", and "+ Chapter" had a ~20 pt target in a row that never
stacked. The words live in SessionKit (OutsideBookMenuWords, host-tested); this scan checks the sheet uses them.
"""
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SHEET = ROOT / 'App/SpokenMarginsApp/Sources/SpokenMarginsApp/LiveSessionStartSheet.swift'


def block_before(source: str, identifier: str, start_marker: str) -> str:
    """The source from the last `start_marker` before the identifier up to it: the modifiers of that one control."""
    end = source.index(f'.accessibilityIdentifier("{identifier}")')
    start = source.rindex(start_marker, 0, end)
    return source[start:end]


class BookSessionSheetsAccessibility(unittest.TestCase):
    def setUp(self):
        self.source = SHEET.read_text(encoding='utf-8')

    def test_book_menu_has_label_and_value(self):
        menu = block_before(self.source, 'liveSession.book.choose', 'Menu {')
        self.assertIn('.accessibilityLabel(OutsideBookMenuWords.accessibilityLabel)', menu)
        self.assertIn('.accessibilityValue(OutsideBookMenuWords.accessibilityValue(', menu)
        self.assertNotIn('" ⌄"', menu, 'the "⌄" comes from OutsideBookMenuWords.visibleLabel, never typed here')

    def test_add_chapter_has_44pt_target(self):
        button = block_before(self.source, 'liveSession.book.addChapter', 'if kind == .audiobook && !showsChapter')
        self.assertRegex(button, r'minimumTapTarget\(\)|expandedHitArea\([^)]*vertical:\s*1[4-9]')

    def test_place_row_stacks_at_accessibility_sizes(self):
        field = block_before(self.source, 'liveSession.book.place', 'private var placeField')
        self.assertRegex(field, r'stacksPlaceRow\s*\?\s*AnyLayout\(VStackLayout')
        self.assertRegex(self.source, r'var stacksPlaceRow: Bool \{ dynamicTypeSize\.isAccessibilitySize \}')


if __name__ == '__main__':
    unittest.main()
