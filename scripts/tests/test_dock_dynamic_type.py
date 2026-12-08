"""The pinned playback dock stays bounded at accessibility text sizes (#1933).

At the largest sizes the dock took about half a 6.1-inch screen and the chapter title was one line between two
buttons. This scan fails when the dock loses its bounded scroll or the chapter row loses its accessibility layout.
"""
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
APP = ROOT / "App" / "SpokenMarginsApp" / "Sources" / "SpokenMarginsApp"


def _strip(text: str) -> str:
    return re.sub(r"//[^\n]*", "", text)


class DockDynamicTypeTests(unittest.TestCase):
    def test_the_dock_scrolls_inside_a_bounded_height_at_accessibility_sizes(self):
        playback = _strip((APP / "PlaybackScreen.swift").read_text())
        start = playback.index("private var playbackControls")
        end = playback.index("private var marginRow")
        controls = re.sub(r"\s+", " ", playback[start:end])
        self.assertIn(".boundedScrollDock( dynamicTypeSize.isAccessibilitySize,", controls)

    def test_the_pane_switch_is_pinned_outside_the_dock_scroll(self):
        # #5458: the whole dock scrolled, so the Now / Timeline / Margins switch at its top sat off screen at
        # accessibility sizes. It is the pinned header now, and its height comes out of the cap.
        playback = _strip((APP / "PlaybackScreen.swift").read_text())
        controls = playback[playback.index("private var playbackControls"):playback.index("private var marginRow")]
        pinned = controls[controls.index(".boundedScrollDock("):controls.index(".padding(.horizontal, 22)")]
        self.assertIn("PlaybackPaneSwitchView(", pinned)
        self.assertEqual(controls.count("PlaybackPaneSwitchView("), 1)
        dock = _strip((APP / "PlaybackBoundedDock.swift").read_text())
        self.assertIn("BoundedDockHeight.scrollingHeight(", dock)

    def test_the_transport_and_the_rows_under_it_stay_in_view(self):
        # #5458 follow-up: in landscape at large text a fixed floor left play/pause above the scroll's visible top.
        playback = _strip((APP / "PlaybackScreen.swift").read_text())
        controls = playback[playback.index("private var playbackControls"):playback.index("private var marginRow")]
        self.assertIn("playbackTransport.dockKeepsInView(activeSplit == nil)", controls)
        dock = _strip((APP / "PlaybackBoundedDock.swift").read_text())
        self.assertIn("BoundedDockHeight.keepInViewFloor(", dock)
        # #5483: on an iPhone SE in landscape at accessibility3 and 5 those rows don't fit under the pinned switch. The
        # scroll then rests with play/pause at its top, not at the bottom, and the dock leaves the Now pane its reserve.
        self.assertIn("BoundedDockHeight.scrollAnchorY(", dock)
        self.assertIn("scroller.scrollTo(DockKeepInView.keepID, anchor: .top)", dock)
        self.assertIn("availableHeight: paneAreaHeight", controls)
        self.assertIn("reserve: Double(reserve)", dock)
        self.assertIn("BoundedDockHeight.yieldsToCard(", dock)
        # The reserve also holds the cards pinned over the panes, so a friend's card keeps Listen and Dismiss in view.
        self.assertIn("cardShowing: pinnedTopHeight > 0.5, reserve: CGFloat(BoundedDockHeight.nowPaneReserve)", controls)
        self.assertIn("pinnedTopHeight = $0", playback)

    def test_a_phone_on_its_side_splits_with_the_same_rows(self):
        # #5490: in iPhone landscape the stacked dock left the pane about 130 pt at accessibility-large. The player splits
        # there: the dock's own rows in a column, the switch on top of the pane, from the host-tested rule.
        playback = _strip((APP / "PlaybackScreen.swift").read_text())
        split = playback[playback.index("private var activeSplit"):playback.index("private var playbackHeader")]
        self.assertIn("PlayerSplitLayout.decide(", split)
        self.assertIn("isPhone: UIDevice.current.userInterfaceIdiom == .phone", split)
        column = split[split.index("private func splitColumn"):split.index("private func splitSwitchRow")]
        self.assertIn("dockRows", column)
        # The audit on 545e869: resting at the bottom alone left play/pause above the scroll's top (#5480); the column
        # keeps the transport in view by the bounded dock's own rule.
        self.assertIn(".splitColumnScroll(", column)
        dock = _strip((APP / "PlaybackBoundedDock.swift").read_text())
        scroll = dock[dock.index("struct SplitColumnScroll"):dock.index("func dockKeepsInView")]
        # #5968: the column keeps the progress bar, not the transport, so Mark complete can't push the bar and times
        # above its top; the bar's top of 0 (the column's first row) is a real place there.
        self.assertIn("PlayerSplitLayout.columnRestsOnKeptRow(", scroll)
        self.assertIn("scroller.scrollTo(DockKeepInView.keepID, anchor: .top)", scroll)
        self.assertIn("playbackPosition.dockKeepsInView(activeSplit != nil)", playback)
        # The title goes in the column only when it fits whole (never cut off).
        self.assertIn("splitTitleFit.fits(", split)
        self.assertIn("PlaybackPaneSwitchView(", split[split.index("private func splitSwitchRow"):])
        # The stacked dock is drawn only when the screen does not split, and the pane is the same view either way.
        self.assertIn("if activeSplit == nil, !timelineDock.hidesDock { AnyView(playbackControls) }", playback)
        self.assertEqual(playback.count("paneStack(proxy: proxy)"), 1)

    def test_the_split_keeps_timelines_find_and_export_beside_the_switch(self):
        # Audit on 3de0bed and b226fde: hiding the bar in the split also hid the Timeline's own Export, and the switch
        # row put back only Find. The Design keeps both at the pane's top right, as portrait has them; the Timeline and
        # the switch row draw the one TimelineExportButton.
        playback = _strip((APP / "PlaybackScreen.swift").read_text())
        row = playback[playback.index("private func splitSwitchRow"):playback.index("private var playbackHeader")]
        timeline_row = row[row.index("if selectedPane == .timeline"):]
        self.assertIn("FindInTextPresentation.buttonLabel", timeline_row)
        self.assertIn("TimelineExportButton(", timeline_row)
        rail = _strip((APP / "ExperienceTimelineRailScreen.swift").read_text())
        self.assertIn("struct TimelineExportButton: View", rail)
        toolbar = rail[rail.index("ToolbarItem(placement: .topBarTrailing)"):]
        self.assertIn("TimelineExportButton(", toolbar[:toolbar.index("ToolbarItemGroup(placement: .keyboard)")])

    def test_the_column_title_counts_the_skim_row_it_does_not_drop(self):
        # Audit on b226fde (not established): while a card is pinned and the compact line is the show, the Skim row
        # stays, yet its height was taken off the room the title needs. Only a row the column really drops comes off.
        playback = _strip((APP / "PlaybackScreen.swift").read_text())
        fit = playback[playback.index("private var titleInSplitColumn"):playback.index("private var chapterRowIsOptionalInSplit")]
        optional_row = fit[fit.index("let optionalRow"):fit.index("return splitTitleFit.fits(")]
        self.assertIn("columnTitleNamesItem", optional_row)
        shows = playback[playback.index("private var columnShowsItemTitle"):playback.index("private var dropsChapterRowInSplit")]
        self.assertIn("titleInSplitColumn && columnTitleNamesItem", re.sub(r"\s+", " ", shows))

    def test_the_split_keeps_the_skim_row_while_it_holds_waiting_text(self):
        # Merging #5905: the row's waiting text also says why a start gave up, after the status has left `.starting`.
        # The column must keep the row whenever the row draws that text, so it reads the same value the row is given.
        playback = _strip((APP / "PlaybackScreen.swift").read_text())
        optional = playback[playback.index("private var chapterRowIsOptionalInSplit"):playback.index("private var columnShowsItemTitle")]
        self.assertIn("model.playbackStartSlotText == nil", optional)
        self.assertNotIn(".starting", optional)
        row = playback[playback.index("PlaybackChapterRowView("):playback.index("playbackPosition", playback.index("PlaybackChapterRowView("))]
        self.assertIn("waitingText: model.playbackStartSlotText", row)

    def test_the_bound_comes_from_the_tested_rule(self):
        dock = _strip((APP / "PlaybackBoundedDock.swift").read_text())
        self.assertIn("BoundedDockHeight.height(", dock)
        self.assertIn("ScrollView(", dock)

    def test_a_dock_taller_than_its_cap_keeps_the_transport_in_view(self):
        dock = _strip((APP / "PlaybackBoundedDock.swift").read_text())
        self.assertIn(".defaultScrollAnchor(.bottom)", dock)

    def test_the_chapter_title_gets_more_lines_and_the_skim_controls_move_below_it(self):
        row = _strip((APP / "PlaybackChapterRowView.swift").read_text())
        self.assertIn("dynamicTypeSize.isAccessibilitySize ? 2 : 1", row)
        self.assertEqual(row.count(".lineLimit(1)"), 0, "no title is pinned to one line at every size")
        accessibility = row[row.index("if dynamicTypeSize.isAccessibilitySize {"):row.index("} else {")]
        self.assertIn("VStack", accessibility)

    def test_the_chapter_row_keeps_one_height_whatever_it_shows(self):
        # The dock never changes height while the listener scrubs or starts a source (#357, #430).
        row = _strip((APP / "PlaybackChapterRowView.swift").read_text())
        # The title, the waiting text, and the blank a title shown right above leaves in the split (#5490) reserve alike.
        self.assertEqual(row.count("reservesSpace: reservesTitleSpace"), 3, "title, waiting text and blank reserve alike")
        accessibility = row[row.index("if dynamicTypeSize.isAccessibilitySize {"):row.index("} else {")]
        self.assertNotIn("if backward", accessibility, "the control line is not removed when both sides are hidden")
        self.assertIn(".frame(minHeight: 44)", accessibility)


if __name__ == "__main__":
    unittest.main()
