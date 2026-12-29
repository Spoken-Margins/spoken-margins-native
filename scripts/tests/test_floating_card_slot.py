"""A link note's card floats over Now and holds no room (#6653 audit; the owner's rule of 2026-12-18, #6478).

Play raises a quote link's "Link note · about 31:05" card by itself and takes it away 30 s later. In the pinned slot
above the title it pushed every Now control down and back up. It now floats over the pane (`floatingCard`), and the
slot's copy of `PinnedMarginCardView` skips it. A review then found the same move by another road: the title went
compact, and the speech ask, the footnote card and "Hear what changed" stepped aside, whenever `pinnedMarginCard` was
non-nil, floating or not. So every "is the slot held" check reads `marginCardHoldsSlot`, never `pinnedMarginCard != nil`.
This scan keeps both: a new check spelled the old way, or the floating copy taken out of the player, fails the PR.
"""
import os
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SOURCES = Path(os.environ.get("FLOATING_CARD_SOURCES", ROOT / "App/SpokenMarginsApp/Sources/SpokenMarginsApp"))

NIL_CHECK = re.compile(r"pinnedMarginCard\s*[!=]=\s*nil")


class FloatingCardSlotTests(unittest.TestCase):
    def test_slot_checks_ignore_floating_cards(self):
        offenders = []
        for path in sorted(SOURCES.glob("*.swift")):
            for number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
                if NIL_CHECK.search(line.split("//")[0]):
                    offenders.append(f"{path.name}:{number}: {line.strip()}")
        self.assertEqual(offenders, [], "use `marginCardHoldsSlot`: a floating card holds no slot\n" + "\n".join(offenders))

    def test_player_draws_floating_cards_over_the_pane(self):
        screen = (SOURCES / "PlaybackScreen.swift").read_text(encoding="utf-8")
        floating = screen.find(".floatingCard(")
        self.assertGreaterEqual(floating, 0, "PlaybackScreen no longer floats a card over the pane")
        self.assertIn("PinnedMarginCardView(placement: .floating)", screen[floating:floating + 400])
        self.assertIn("NowPlaceCards(place: .slot", screen, "the slot's own copy is gone")
        self.assertIn("NowPlaceCards(place: .spot", screen, "the cards of an item with no room (#7112) are gone")
        card = (SOURCES / "PinnedMarginCardView.swift").read_text(encoding="utf-8")
        self.assertIn("guard placement != .floating else { return model.floatingMarginCard }", card)

    def test_a_floating_card_never_takes_the_slot_cards_place(self):
        """#6849 audit: the link note's landing came first in `pinnedMarginCard`, so it emptied the slot of the
        countdown card and moved Now's buttons. The slot reads only the landings that don't float."""
        model = (SOURCES / "Gate1AppModel+PinnedMarginCard.swift").read_text(encoding="utf-8")
        start = model.index("var pinnedMarginCard: PinnedMarginCard?")
        slot = model[start:model.index("private var slotSilentMarginLanding", start)]
        self.assertIn("slotSilentMarginLanding", slot)
        self.assertNotIn("shownSilentMarginLanding", slot)
        self.assertIn("shownSilentMarginLanding.flatMap { $0.subject.floatsOverPane ? nil : $0 }", model)


if __name__ == "__main__":
    unittest.main()
