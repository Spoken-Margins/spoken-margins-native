"""#6512: cards and lines that arrive on their own in the lists keep their room or wait for the next visit.

The layout tests (`ListRowsStayPutTests`) mount the pieces that can be drawn without the app model; these check, in the
source, the places that need the whole screen: that the screens holding arrivals start a visit, and that the Timeline
marks the playing row in a slot every row keeps. Now's floating cards are a separate pass (#6512, part b).
"""
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
APP = ROOT / "App/SpokenMarginsApp/Sources/SpokenMarginsApp"


def _strip(text: str) -> str:
    return re.sub(r"//[^\n]*", "", text)


class RowsStayPutTests(unittest.TestCase):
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
