"""#6512: cards and lines that arrive on their own float, keep their room, or wait for the next visit.

The layout tests (`ListRowsStayPutTests`) mount the pieces that can be drawn without the app model; these check, in the
source, the places that need the whole screen: that Now's cards and the Library's copied-link card float as overlays
instead of taking room above the rows, and that the screens holding arrivals start a visit.
"""
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
APP = ROOT / "App/SpokenMarginsApp/Sources/SpokenMarginsApp"


def _strip(text: str) -> str:
    return re.sub(r"//[^\n]*", "", text)


class RowsStayPutTests(unittest.TestCase):
    def test_now_cards_float_over_the_pane_instead_of_its_top_inset(self):
        playback = _strip((APP / "PlaybackScreen.swift").read_text())
        pane = playback[playback.index("private func paneStack"):playback.index("private var floatingCardsCap")]
        # The whole stack is held to the pane's visible height and scrolls past it (audit on a3656c9).
        self.assertRegex(pane, r"\.overlay\(alignment: \.bottom\) \{\s*FloatingStackCap\(cap: [^\n]*\) \{ floatingCards \}")
        self.assertNotIn("pinnedSlotCards", pane.split("floatingCards")[0])
        # The page's end room is the tallest the cards have been this visit, never their live height (audit on a3656c9).
        self.assertIn(".padding(.bottom, CGFloat(floatingEndRoom.points))", playback)
        self.assertNotIn("floatingCardsHeight", playback)
        # The dock leaves Now the floating stack's floor and its lift, whether or not a card is up.
        self.assertIn("reserve: CGFloat(BoundedDockHeight.nowPaneReserve(\n                floatingCardLift: pillFloatsOverPane",
                      playback)
        self.assertNotIn("ArrivalFollowCard()", playback[playback.index("private func nowScrollView"):
                                                         playback.index("private func paneStack")])
        # The dock never gives way to a card, and the title keeps its size while one is up.
        self.assertIn("cardShowing: false", playback)
        self.assertIn("private static let titleMode = PlaybackTitleMode.full", playback)
        # On its side the pane line may stand in for the title (#5490), but a friend's card never makes it compact.
        self.assertNotRegex(playback, r"PlaybackTitleMode\.choose\(cardSlotHeld: (?!false)")

    def test_the_closed_footnote_is_held_outside_the_twice_drawn_slot(self):
        playback = _strip((APP / "PlaybackScreen.swift").read_text())
        self.assertIn("FootnoteCardPinnedView(closed: $closedFootnote)", playback)
        footnote = _strip((APP / "FootnoteCardView.swift").read_text())
        self.assertIn("@Binding var closed: FootnoteCard?", footnote)

    def test_the_library_link_offer_floats_above_the_pill_with_room_at_the_lists_end(self):
        library = _strip((APP / "ExperienceLibraryScreen.swift").read_text())
        body = library[library.index("var body: some View"):]
        list_part = body[:body.index(".overlay(alignment: .bottom)")]
        self.assertNotIn("ClipboardLinkOfferCard(", list_part)
        self.assertIn(".padding(.bottom, miniPlayerClearance + 12)", body)
        # The list's end room holds until the next visit: a card leaving on its own never shortens it (audit on a3656c9).
        self.assertIn("CGFloat(clipboardEndRoom.points) + 12", body)
        self.assertNotIn("clipboardCardHeight", library)

    def test_screens_that_hold_arrivals_start_a_visit(self):
        for name in ["ExperienceLibraryScreen.swift", "ExperienceMarginsScreen.swift", "ExperienceSourcesScreen.swift",
                     "ExperienceItemDetailScreen.swift"]:
            source = _strip((APP / name).read_text())
            self.assertIn("HoldsArrival(", source, name)
            self.assertIn(".arrivalVisit(", source, name)

    def test_timeline_rows_mark_the_playing_row_in_a_kept_slot(self):
        timeline = _strip((APP / "PlaybackTimelineListView.swift").read_text())
        self.assertNotIn("currentLineLabel(", timeline)
        self.assertIn("private var playingMark: some View {\n        KeepsRoom {", timeline)


if __name__ == "__main__":
    unittest.main()
