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
        # Bounded on Now only; the compact dock on Timeline and Margins is short enough at every size (#5803).
        self.assertIn(".boundedScrollDock( dynamicTypeSize.isAccessibilitySize && !dockIsCompact,", controls)

    def test_the_pane_switch_is_pinned_outside_the_dock_scroll(self):
        # #5458: the whole dock scrolled, so the Now / Timeline / Margins switch at its top sat off screen at
        # accessibility sizes. Since #5803 it is the dock's bottom row on every pane: the bounded dock's footer, pinned
        # under the scrolling rows, its height out of the cap, and in the scroll as its last row only while the dock
        # gives way to a card (#5483).
        playback = _strip((APP / "PlaybackScreen.swift").read_text())
        switch = playback[playback.index("private var dockPaneSwitch"):playback.index("private var playbackControls")]
        self.assertIn("PlaybackPaneSwitchView(", switch)
        body = playback[playback.index("private var dockBody"):playback.index("private var compactDock")]
        self.assertIn("} footer: {", body)
        self.assertGreater(body.index("dockPaneSwitch"), body.index("} footer: {"))
        self.assertIn("outsideHeight: Self.dockTopPadding + Self.dockBottomPadding,", body)
        self.assertEqual(playback.count("PlaybackPaneSwitchView("), 2, "the dock's switch and the split's")
        dock = _strip((APP / "PlaybackBoundedDock.swift").read_text())
        self.assertIn("BoundedDockHeight.scrollingHeight(", dock)
        self.assertIn("pinned: Double(pinnedHeight + spacing + outsideHeight + footerHeight), floor: floor,", dock)
        yielding = dock[dock.index("if yieldsToCard {"):dock.index("} else {", dock.index("if yieldsToCard {"))]
        self.assertIn("measuredFooter", yielding, "the switch joins the scroll while the dock gives way to a card")
        # Otherwise one footer outside the bounded/unbounded branches, so folding the dock never rebuilds the switch.
        self.assertIn("if !(isActive && yieldsToCard) { measuredFooter }", dock)

    def test_the_margins_filter_stays_one_row_with_its_words_capped(self):
        # #5623, #5775: at accessibility sizes the filter stacked into three 44 pt rows and took half a landscape pane.
        chips = _strip((APP / "PlaybackMarginsFilterView.swift").read_text())
        self.assertNotIn("VStackLayout", chips)
        self.assertIn("HStack(spacing: 4)", chips)
        self.assertIn(".dynamicTypeSize(...Self.textCap)", chips)
        self.assertIn("static let textCap = NextMarginPillFrame.textCap", chips)
        self.assertIn(".minimumScaleFactor(0.75)", chips)
        self.assertIn(".accessibilityShowsLargeContentViewer", chips)

    def test_the_margins_count_stays_under_the_filter_with_its_words_capped(self):
        # #5623, audit on 12a86c7: the count's uncapped 51 pt line at accessibility5 left the first Margin past a short
        # pane, and moving it to the list's end departed from the Design. It stays under the filter and stops growing.
        pane = _strip((APP / "PlaybackMarginsView.swift").read_text())
        line = pane[pane.index("struct MarginsCountLine"):pane.index("struct MarginsAutoplayMenu")]
        count = line[line.index("Text(count)"):line.index('.accessibilityIdentifier("playback.margins.count")')]
        self.assertIn(".dynamicTypeSize(...PlaybackMarginsFilterView.textCap)", count)
        body = pane[pane.index("struct PlaybackMarginsView"):pane.index("struct MarginsEmptyOutline")]
        self.assertIn("MarginsFilterControls(filter: $filter, count: header.count,", body)
        self.assertIn("MarginsCountLine(count: nil,", body)

    def test_the_column_plan_settles_again_whenever_its_inputs_change(self):
        # #5623, audit on eda0757: settling only while nothing was held kept a column lane after the rows grew, and the
        # column's scroll hid the lane with the pill in it. PlayerSplitColumnPlanTests covers what a settle may change.
        playback = _strip((APP / "PlaybackScreen.swift").read_text())
        handler = playback[playback.index(".onChange(of: columnPlanInputs)"):]
        handler = handler[:handler.index("\n")]
        self.assertIn("settleColumnPlanSoon()", handler)
        self.assertNotIn("heldColumnPlan", handler)

    def test_the_column_plan_confirms_only_after_a_delivered_layout_pass(self):
        # #5623, audit on 81b9ff5: the app bumped its pass on every settle and re-settled on a Task hop, so a re-settle
        # that ran before any new layout read the old pane's heights, agreed with the first settle, and confirmed the
        # pill over the first Margin. The pass moves only in the probe's geometry action, and a provisional plan asks the
        # probe for its re-settle. PlayerSplitColumnPlanTests covers the Settler.
        playback = _strip((APP / "PlaybackScreen.swift").read_text())
        self.assertEqual(playback.count("columnSettler.layoutPassed()"), 1)
        probe = playback[playback.index("private var columnLayoutProbeView"):]
        probe = probe[:probe.index(".accessibilityHidden(true)")]
        self.assertIn(".frame(width: CGFloat(columnLayoutProbe & 1)", probe)
        action = probe[probe.index(".onGeometryChange("):]
        self.assertIn("columnSettler.layoutPassed()", action)
        settle = playback[playback.index("private func settleColumnPlanSoon()"):playback.index("private var columnLayoutProbeView")]
        self.assertNotIn("layoutPassed", settle)
        self.assertNotIn("pass:", settle)
        self.assertIn("if columnSettler.wantsSettleAfterLayout, !columnLayoutProbePending {", settle)
        self.assertIn("columnLayoutProbePending = false", action, "the pending request clears when its pass arrives")
        tail = settle[settle.index("columnSettler.settle("):]
        self.assertNotIn("settleColumnPlanSoon()", tail, "a re-settle waits for the probe, not the next turn")
        self.assertIn("{ columnLayoutProbeView }", playback, "the probe is drawn in the column")

    def test_the_margins_panes_title_line_is_held_per_key(self):
        # #5623 Design, audit on 81b9ff5: the pane's own title line read the live title, so a Margin coming up under one
        # key brought the line back and moved the list down a line while the listener read.
        playback = _strip((APP / "PlaybackScreen.swift").read_text())
        self.assertIn(".environment(\\.marginsPaneColumnNamesItem, marginsPaneTitleInColumn)", playback)
        rule = playback[playback.index("private var marginsPaneTitleInColumn"):]
        rule = rule[:rule.index("\n    }")]
        self.assertIn("columnSettler.columnNamesItemForPane", rule)
        self.assertNotIn("titleInSplitColumn", rule)
        self.assertNotIn("heldColumnPlan", rule)

    def test_the_compact_transport_glyphs_stop_growing_inside_their_circles(self):
        # #5803, Test Desk on 8de22e4: the compact dock's 44 pt circles stay that size at every text size, and at
        # accessibility5 the growing glyph was clipped to "15", so back and forward looked the same.
        playback = _strip((APP / "PlaybackScreen.swift").read_text())
        for style in ("private struct RoundPlaybackButtonStyle", "private struct MainPlaybackButtonStyle"):
            body = playback[playback.index(style):playback.index("\n}\n", playback.index(style))]
            self.assertIn(".modifier(CompactTransportGlyph(isOn: compactTransport))", body, style)
        glyph = playback[playback.index("private struct CompactTransportGlyph"):]
        glyph = glyph[:glyph.index("\n}\n")]
        self.assertIn(".dynamicTypeSize(...Self.cap)", glyph)
        self.assertIn(".accessibilityShowsLargeContentViewer()", glyph)
        cap = re.search(r"static let cap: DynamicTypeSize = \.(\w+)", glyph).group(1)
        layout = (ROOT / "Packages/SessionKit/Sources/SessionKit/PlayerDockLayout.swift").read_text()
        self.assertIn(f"public static let compactGlyphCap: TextSize = .{cap}", layout, "the app's cap is the tested one")

    def test_the_compact_dock_rows_keep_their_full_height(self):
        # Test Desk on 8de22e4: at accessibility5 Record's microphone was cut at its top and bottom in the compact dock.
        dock = _strip((APP / "PlaybackCompactDock.swift").read_text())
        body = dock[dock.index("var body: some View"):dock.index("private var progressBand")]
        self.assertIn(".fixedSize(horizontal: false, vertical: true)", body)

    def test_record_stays_one_word_on_one_line(self):
        # "Recor / d" in the split column (#5803); then a second line beside the bookmark, which made the compact dock so
        # tall that an iPhone SE at accessibility5 lost the list above it (#6928). One line on every dock.
        buttons = _strip((APP / "MarginAddButtons.swift").read_text())
        record = buttons[buttons.index('systemImage: "mic.fill")'):buttons.index(".buttonStyle(InterjectButtonStyle())")]
        self.assertIn(".lineLimit(1)", record)
        self.assertIn(".minimumScaleFactor(0.5)", record)
        # The split column's two squares stop growing at 44 pt, so the word has the room to draw whole.
        self.assertIn("if inSplitColumn { return min(scaledPencil, 32) }", buttons)

    def test_the_text_skip_icon_stops_growing_inside_nows_circle(self):
        # #5979: at accessibility5 on Now the sentence buttons lost their arrowheads to the 62 pt circle.
        icon = _strip((APP / "PlaybackTextSkipIcon.swift").read_text())
        self.assertIn(".dynamicTypeSize(...Self.cap)", icon)
        cap = re.search(r"static let cap: DynamicTypeSize = \.(\w+)", icon).group(1)
        layout = (ROOT / "Packages/SessionKit/Sources/SessionKit/PlayerDockLayout.swift").read_text()
        self.assertIn(f"public static let textSkipIconCap: TextSize = .{cap}", layout, "the app's cap is the tested one")
        # The tested width model assumes Now's transport draws at .title2 in a 62 pt circle.
        playback = _strip((APP / "PlaybackScreen.swift").read_text())
        style = playback[playback.index("private struct RoundPlaybackButtonStyle"):]
        style = style[:style.index("\n}\n")]
        self.assertIn(": 62", style)
        self.assertIn(".font(compactTransport ? .title3 : .title2)", style)

    def test_the_pill_fades_out_with_its_lane(self):
        # Test Desk on f6c8651 (#5803): the pill follows the clock itself and turned empty before the lane's fade-out.
        dock = _strip((APP / "PlaybackCompactDock.swift").read_text())
        lane = dock[dock.index("struct NextMarginPillLane"):]
        self.assertIn("NextMarginPill(holdsLastShapeWhileHidden: !returnsToSource", lane)
        pill = _strip((APP / "NextMarginPill.swift").read_text())
        self.assertIn("live == .hidden && holdsLastShapeWhileHidden ? lastShown : live", pill)
        self.assertIn(".allowsHitTesting(state == live)", pill)

    def test_the_transport_and_the_rows_under_it_stay_in_view(self):
        # #5458 follow-up: in landscape at large text a fixed floor left play/pause above the scroll's visible top.
        playback = _strip((APP / "PlaybackScreen.swift").read_text())
        controls = playback[playback.index("private var playbackControls"):playback.index("private var marginRow")]
        self.assertIn("playbackTransport(skim: activeSplit != nil, flanks: activeSplit == nil)"
                      "\n                .dockKeepsInView(activeSplit == nil && !keepsMarginRowInView, preferred: keepsMarginRowInView)",
                      controls)
        # #7062: while her Margin plays, play/pause stays in view too where it fits over Record with her card.
        self.assertIn("marginRow.dockNeedsInView()", controls)
        # #6157 (Test Desk on 6592e6e, AX5 on Now): while a friend's Margin plays the dock gives way to her card down to
        # one row, and that row is Record and the pencil, so she can be answered; the transport keeps it otherwise.
        self.assertIn("private var keepsMarginRowInView: Bool { activeSplit == nil && model.playingImportedCommentary != nil }",
                      controls)
        self.assertIn("{ dockMarginRows(compact: false) }.dockKeepsInView()", controls)
        dock = _strip((APP / "PlaybackBoundedDock.swift").read_text())
        self.assertIn("BoundedDockHeight.keepInViewFloor(", dock)
        # #5483: on an iPhone SE in landscape at accessibility3 and 5 those rows don't fit under the pinned switch. The
        # scroll then rests with play/pause at its top, not at the bottom, and the dock leaves the Now pane its reserve.
        self.assertIn("BoundedDockHeight.scrollAnchorY(", dock)
        self.assertIn("scroller.scrollTo(DockKeepInView.keepID, anchor: .top)", dock)
        self.assertIn("availableHeight: paneAreaHeight", controls)
        self.assertIn("reserve: Double(reserve)", dock)
        self.assertIn("BoundedDockHeight.yieldsToCard(", dock)
        # The reserve gives way for the whole of an item with a friend's card, so the card keeps Listen and Dismiss in view
        # and the dock never changes height when one comes (#7112).
        self.assertIn("cardShowing: showsCardRoom, reserve: CGFloat(BoundedDockHeight.nowPaneReserve)", controls)
        self.assertIn("private var pinnedTopHeight: CGFloat {", playback)

    def test_a_phone_on_its_side_splits_with_the_same_rows(self):
        # #5490: in iPhone landscape the stacked dock left the pane about 130 pt at accessibility-large. The player splits
        # there: the dock's own rows in a column, the switch under the pane (#5803), from the host-tested rule.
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
        self.assertRegex(playback, r"playbackPosition\s*\.environment\([^\n]*\)\s*\.dockKeepsInView\(activeSplit != nil\)")
        # The title goes in the column only when it fits whole (never cut off): its heights come from TextKit.
        self.assertIn("splitTitleHeights.measure(", split)
        self.assertIn("PlaybackPaneSwitchView(", split[split.index("private func splitSwitchRow"):])
        # The stacked dock is drawn only when the screen does not split, and the pane is the same view either way.
        # The dock may carry its own height reader (#5707: the friend's card is capped at the room above it).
        self.assertRegex(playback, r"if let split = activeSplit \{\s*AnyView\(splitSwitchRow\(split\)\)\s*\} else if "
                                   r"!timelineDock\.hidesDock \{\s*AnyView\(playbackControls\)"
                                   r"(?:\s*\.onGeometryChange\([^\n]*\)[^\n]*)?\s*\}")
        self.assertEqual(playback.count("paneStack(proxy: proxy)"), 1)

    def test_the_split_keeps_timelines_find_beside_the_switch_and_the_player_has_one_export(self):
        # Audit on 3de0bed and b226fde: hiding the bar in the split also hid the Timeline's own Export, and the switch
        # row put back only Find. Since #5803 the player's Export on Timeline is its own, in the ⋯ beside Share, so the
        # Timeline's own Export is gone from the player in both orientations; the standalone Timeline keeps it.
        playback = _strip((APP / "PlaybackScreen.swift").read_text())
        row = playback[playback.index("private func splitSwitchRow"):playback.index("private var playbackHeader")]
        timeline_row = row[row.index("if selectedPane == .timeline"):]
        self.assertIn("FindInTextPresentation.buttonLabel", timeline_row)
        self.assertNotIn("TimelineExportButton(", playback)
        rail = _strip((APP / "ExperienceTimelineRailScreen.swift").read_text())
        self.assertIn("struct TimelineExportButton: View", rail)
        toolbar = rail[rail.index(".toolbar {"):rail.index("ToolbarItemGroup(placement: .keyboard)")]
        self.assertRegex(toolbar, r"if onReturnToPlayback == nil \{\s*ToolbarItem\(placement: \.topBarTrailing\) "
                                  r"\{\s*TimelineExportButton\(")

    def test_on_its_side_the_skim_controls_join_the_transport_and_the_waiting_text_stays(self):
        # #5623 Design: on an iPhone SE at the largest size the chapter row's own line was the first thing a short
        # column lost, with the Skim arrows on it (#5976). On its side its controls sit at the transport's ends, and its
        # waiting text, which also says why a start gave up (#5905), takes the times' place under the bar while it
        # lasts, as the compact dock does (Design §5; audit on 342df1f: in Back's row it was cut on an iPhone SE).
        playback = _strip((APP / "PlaybackScreen.swift").read_text())
        rows = playback[playback.index("private var dockRows"):playback.index("private func dockMarginRows")]
        self.assertRegex(rows, r"if activeSplit == nil \{\s*PlaybackChapterRowView\(")
        self.assertRegex(rows, r"playbackPosition\s*\.environment\(\\\.playbackScrubberStatus, splitScrubberStatus\)")
        column = playback[playback.index("private func splitColumn"):playback.index("private func splitSwitchRow")]
        self.assertNotIn("playbackStartSlotText", column)
        split = _strip((APP / "PlaybackSplitLayout.swift").read_text())
        scrubber = split[split.index("struct PlaybackScrubberRow<"):split.index("struct PlaybackScrubberRowLayout")]
        self.assertRegex(scrubber, r"if let status \{\s*VStack\(spacing: 6\) \{\s*bar\s*"
                                   r"PlaybackScrubberStatusLine\(status: status\)")
        line = split[split.index("struct PlaybackScrubberStatusLine"):]
        self.assertIn(".fixedSize(horizontal: false, vertical: true)", line)
        self.assertNotIn("lineLimit", line[:line.index("\n}\n")])
        self.assertIn("playbackTransport(skim: activeSplit != nil, flanks: activeSplit == nil)", rows)
        row = playback[playback.index("PlaybackChapterRowView("):playback.index("playbackPosition", playback.index("PlaybackChapterRowView("))]
        self.assertIn("waitingText: model.playbackStartSlotText", row)
        transport = playback[playback.index("private func playbackTransport("):playback.index("private var playbackRateControl")]
        self.assertIn("if skim { chapterControl(.backward) }", transport)
        self.assertIn("if skim { chapterControl(.forward) }", transport)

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
