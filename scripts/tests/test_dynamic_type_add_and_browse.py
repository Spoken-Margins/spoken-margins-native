"""Browse podcasts, the Add Source picker and the paste bar adapt at accessibility text sizes (#1934).

At the largest sizes the Follow control grew to about 200 pt beside the title, the route picker kept two columns
that broke words, and the Paste button sat beside a crushed text column. This scan fails when any of them loses
its accessibility-size layout.
"""
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
APP = ROOT / "App" / "SpokenMarginsApp" / "Sources" / "SpokenMarginsApp"


def _strip(text: str) -> str:
    return re.sub(r"//[^\n]*", "", text)


class AddAndBrowseDynamicTypeTests(unittest.TestCase):
    def test_both_catalog_rows_share_one_layout_that_stacks_the_follow_control(self):
        drawer = _strip((APP / "CatalogDrawer.swift").read_text())
        layout = drawer[drawer.index("struct CatalogShowRowLayout"):drawer.index("struct CatalogGuidedRow")]
        # It stacks from the largest standard size, not only at the accessibility sizes: stacking later left the
        # Pack screen's titles so narrow that "Freakonomics" broke mid-word (#5652).
        self.assertIn("if dynamicTypeSize >= Self.stackedFrom {", layout)
        self.assertRegex(layout, r"static var stackedFrom: DynamicTypeSize \{ \.(xxxLarge|xxLarge|xLarge|large) \}")
        self.assertIn("VStack(alignment: .leading", layout)
        # One show row serves the guided drawer, Browse and search's Shows (#6005), beside the episode row (#5449).
        self.assertEqual(drawer.count("CatalogShowRowLayout(artworkURL:"), 2, "the show row (#5602, #6005) and the episode row (#5449)")
        self.assertNotIn("ArtworkThumbnail(url: entry.artworkURL", drawer, "a row must not lay out its own artwork")

    def test_the_artwork_goes_above_the_text_at_accessibility_sizes(self):
        # Beside the artwork, "Experimental History" broke mid-word at AX5 (#5652).
        drawer = _strip((APP / "CatalogDrawer.swift").read_text())
        layout = drawer[drawer.index("struct CatalogShowRowLayout"):drawer.index("struct CatalogGuidedRow")]
        ax = layout[layout.index("if dynamicTypeSize.isAccessibilitySize {"):layout.index("} else if dynamicTypeSize >= Self.stackedFrom {")]
        self.assertNotIn("HStack", ax)
        self.assertIn("artwork", ax)

    def test_author_lines_wrap_at_accessibility_sizes(self):
        # The drawer's one show row names its author line `detail` (#6005); the Pack screen's row says `author`.
        detail = "Text(detail).font(.caption).foregroundStyle(AppColors.secondaryText).lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)"
        self.assertEqual(_strip((APP / "CatalogDrawer.swift").read_text()).count(detail), 1)
        wrap = "Text(author).font(.caption).foregroundStyle(AppColors.secondaryText).lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)"
        self.assertEqual(_strip((APP / "CatalogPackScreen.swift").read_text()).count(wrap), 1)

    def test_the_pack_button_separator_starts_at_the_row_edge(self):
        # The centred Follow all N label pulled the line under it to mid-screen (#5652).
        screen = _strip((APP / "CatalogPackScreen.swift").read_text())
        button = screen[screen.index("struct CatalogPackButton"):screen.index("struct CatalogPackScreen")]
        self.assertIn(".alignmentGuide(.listRowSeparatorLeading) { _ in 0 }", button)

    def test_catalog_titles_get_more_lines_at_accessibility_sizes(self):
        drawer = _strip((APP / "CatalogDrawer.swift").read_text())
        self.assertEqual(drawer.count("lineLimit(dynamicTypeSize.isAccessibilitySize ? 4 : 2)"), 2)  # the show row (#6005) and the episode row (#5449)

    def test_the_route_picker_uses_one_column_at_accessibility_sizes(self):
        flow = _strip((APP / "ExperienceAddSourceFlow.swift").read_text())
        grid = flow[flow.index("LazyVGrid(columns:"):]
        self.assertTrue(grid.startswith("LazyVGrid(columns: dynamicTypeSize.isAccessibilitySize ? [GridItem(.flexible())]"))

    def test_the_paste_bar_stays_one_row_at_accessibility_sizes(self):
        # #5754, #5876: the bar is capped at accessibility2 and drops its link icon and long placeholder, so it stays
        # one row on an SE instead of stacking to about 160 pt.
        bar = _strip((APP / "PasteAndGoBar.swift").read_text())
        self.assertIn(".dynamicTypeSize(...DynamicTypeSize.accessibility2)", bar)
        self.assertIn('dynamicTypeSize.isAccessibilitySize ? "Link" : "Paste text or a link"', bar)
        self.assertNotIn("VStackLayout", bar)


if __name__ == "__main__":
    unittest.main()
