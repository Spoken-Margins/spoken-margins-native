import Foundation
@testable import SessionKit
import XCTest

/// #5803: on Timeline and Margins the player drew Now's whole dock, so the list kept about half the screen. Now keeps the
/// full dock; Timeline and Margins draw a compact one (`PlayerDockLayout`).
final class PlayerDockLayoutTests: XCTestCase {
    func testNowIsFullAndTimelineAndMarginsAreCompact() {
        XCTAssertEqual(PlayerDockLayout.decide(pane: .now, editorHidesDock: false), .full)
        XCTAssertEqual(PlayerDockLayout.decide(pane: .timeline, editorHidesDock: false), .compact)
        XCTAssertEqual(PlayerDockLayout.decide(pane: .margins, editorHidesDock: false), .compact)
    }

    func testTheTimelineEditorHidesTheDockOnEveryPane() {
        for pane in PlayerDockLayout.Pane.allCases {
            XCTAssertEqual(PlayerDockLayout.decide(pane: pane, editorHidesDock: true), .hidden, "\(pane)")
        }
    }

    func testMediaTimeIsElapsedOverTotal() {
        XCTAssertEqual(PlayerDockLayout.mediaTime(elapsedMs: 1_825_000, durationMs: 2_496_000), "30:25 / 41:36")
        XCTAssertEqual(PlayerDockLayout.mediaTime(elapsedMs: 3_730_000, durationMs: 13_681_000), "1:02:10 / 3:48:01")
        XCTAssertEqual(PlayerDockLayout.mediaTime(elapsedMs: 0, durationMs: 59_000), "0:00 / 0:59")
    }

    func testFinishedAndOutOfRangeTimesStayInsideTheItem() {
        XCTAssertEqual(PlayerDockLayout.mediaTime(elapsedMs: 13_681_000, durationMs: 13_681_000), "3:48:01 / 3:48:01")
        XCTAssertEqual(PlayerDockLayout.mediaTime(elapsedMs: 14_000_000, durationMs: 13_681_000), "3:48:01 / 3:48:01")
        XCTAssertEqual(PlayerDockLayout.mediaTime(elapsedMs: -5_000, durationMs: 60_000), "0:00 / 1:00")
    }

    func testVoiceOverReadsTheTimeInWords() {
        XCTAssertEqual(PlayerDockLayout.mediaTimeSpoken(elapsedMs: 1_825_000, durationMs: 2_496_000),
                       "30 minutes 25 seconds of 41 minutes 36 seconds")
        XCTAssertEqual(PlayerDockLayout.mediaTimeSpoken(elapsedMs: 3_601_000, durationMs: 3_660_000),
                       "1 hour 1 second of 1 hour 1 minute")
        XCTAssertEqual(PlayerDockLayout.mediaTimeSpoken(elapsedMs: 0, durationMs: 60_000), "0 seconds of 1 minute")
    }

    func testTextTimeJoinsNowsTwoScrubberStrings() {
        XCTAssertEqual(PlayerDockLayout.textTime(percent: 49, remaining: "6m left"), "49% · 6m left")
        XCTAssertEqual(PlayerDockLayout.textTime(percent: 49, remaining: nil), "49%")
        XCTAssertEqual(PlayerDockLayout.textTime(percent: 49, remaining: ""), "49%")
        XCTAssertEqual(PlayerDockLayout.textTime(percent: 140, remaining: nil), "100%")
    }

    func testTheTimeSitsBesideTheTransportOnlyWhenItFits() {
        // The transport is 44 + 56 + 44 with two 16 pt gaps: 176 pt. A 17 Pro's dock row is 402 - 44 = 358 pt.
        XCTAssertEqual(PlayerDockLayout.compactTransportWidth, 176)
        XCTAssertTrue(PlayerDockLayout.timeSitsBesideTransport(timeWidth: 120, rowWidth: 358, accessibilitySize: false))
        XCTAssertTrue(PlayerDockLayout.timeSitsBesideTransport(timeWidth: 170, rowWidth: 358, accessibilitySize: false))
        XCTAssertFalse(PlayerDockLayout.timeSitsBesideTransport(timeWidth: 171, rowWidth: 358, accessibilitySize: false))
        // At accessibility sizes it always takes its own line.
        XCTAssertFalse(PlayerDockLayout.timeSitsBesideTransport(timeWidth: 60, rowWidth: 358, accessibilitySize: true))
    }
}

/// Done when 3 of #5803: at the largest text size the list keeps real room above the compact dock, and the Next Margin
/// pill's lane is part of the dock rather than laid over the list (#5775).
final class CompactDockLayoutTests: XCTestCase {
    private struct Phone {
        let name: String
        let height: Double
        let topBar: Double
        let bottomSafeArea: Double
        let leastList: Double
    }

    private static let phones = [
        Phone(name: "iPhone 17 (393 × 852)", height: 852, topBar: 106, bottomSafeArea: 34, leastList: 300),
        Phone(name: "iPhone SE (375 × 667)", height: 667, topBar: 72, bottomSafeArea: 0, leastList: 240),
    ]

    func testTheListKeepsItsRoomAtAccessibility5WithThePillsLane() {
        for phone in Self.phones {
            let list = PlayerDockLayout.compactPaneHeight(
                screenHeight: phone.height, topBar: phone.topBar, size: .accessibility5, timeBeside: false,
                bottomSafeArea: phone.bottomSafeArea, laneShowing: true)
            XCTAssertGreaterThanOrEqual(list, phone.leastList, phone.name)
        }
    }

    /// The same thresholds fail for the dock Timeline and Margins drew before #5803: half the room under the bar (the
    /// bounded dock's cap at accessibility sizes), the pane switch, the bottom safe area, and the pill laid over the list
    /// with its 60 pt clearance. So the test above can fail for the bug it names.
    func testTheThresholdsFailForTheFullDock() {
        for phone in Self.phones {
            let room = phone.height - phone.topBar
            let fullDock = room * BoundedDockHeight.maxFraction + PlayerDockLayout.switchHeight + phone.bottomSafeArea
            let list = room - fullDock - NextMarginPillClearance.points
            XCTAssertLessThan(list, phone.leastList, phone.name)
        }
    }

    func testThePillsLaneIsPartOfTheDock() {
        let without = PlayerDockLayout.compactHeight(size: .large, timeBeside: true, bottomSafeArea: 34, laneShowing: false)
        let with = PlayerDockLayout.compactHeight(size: .large, timeBeside: true, bottomSafeArea: 34, laneShowing: true)
        XCTAssertEqual(with - without, PlayerDockLayout.laneHeight)
    }

    func testTheTimeStopsGrowingAtItsCap() {
        let atCap = PlayerDockLayout.compactHeight(
            size: PlayerDockLayout.timeTextCap, timeBeside: false, bottomSafeArea: 0, laneShowing: false)
        let atCapRowOnly = PlayerDockLayout.compactHeight(
            size: PlayerDockLayout.timeTextCap, timeBeside: true, bottomSafeArea: 0, laneShowing: false)
        let largest = PlayerDockLayout.compactHeight(size: .accessibility5, timeBeside: false, bottomSafeArea: 0, laneShowing: false)
        let largestRowOnly = PlayerDockLayout.compactHeight(size: .accessibility5, timeBeside: true, bottomSafeArea: 0, laneShowing: false)
        XCTAssertEqual(atCap - atCapRowOnly, largest - largestRowOnly, accuracy: 0.001)
    }

    func testAtTheDefaultSizeTheDockIsSlim() {
        // The time beside the transport: line, transport, Add a Margin and the switch, about 200 pt.
        let dock = PlayerDockLayout.compactHeight(size: .large, timeBeside: true, bottomSafeArea: 0, laneShowing: false)
        XCTAssertLessThanOrEqual(dock, 200)
    }

    func testTheTransportGlyphsStopGrowingWhileTheyFitTheirCircles() {
        // #5803, Test Desk on 8de22e4: at accessibility5 a `.title3` glyph (55 pt) in the 44 pt skip circle lost its
        // arrow, so back and forward both read "15". Past the cap the glyph stays at the cap's size; at the cap it is no
        // wider than half the skip circle, which leaves the text skip icon (chevron, gap, lines) inside it too.
        let cap = PlayerDockLayout.compactGlyphCap
        XCTAssertFalse(cap.isAccessibilitySize)
        XCTAssertLessThanOrEqual(cap.title3, PlayerDockLayout.compactSkipDiameter / 2)
        XCTAssertGreaterThan(PlayerDockLayout.TextSize.accessibility5.title3, PlayerDockLayout.compactSkipDiameter,
                             "uncapped, the largest glyph is wider than its circle")
        XCTAssertGreaterThanOrEqual(cap, .large, "the default size keeps its glyphs")
    }

    func testTheTextSkipIconFitsNowsCircleAtItsCap() {
        // #5979: at accessibility5 on Now the chevron beside the lines outgrew the 62 pt circle and lost its arrowheads.
        // The icon is drawn at no more than its cap, so the size it draws at accessibility5 is the cap's.
        let drawn = min(PlayerDockLayout.TextSize.accessibility5, PlayerDockLayout.textSkipIconCap)
        let width = PlayerDockLayout.textSkipIconWidth(size: drawn, glyphPoints: drawn.title2)
        XCTAssertTrue(PlayerDockLayout.glyphFits(width: width, diameter: PlayerDockLayout.fullSkipDiameter), "\(width) pt")
        let uncapped = PlayerDockLayout.textSkipIconWidth(size: .accessibility5, glyphPoints: PlayerDockLayout.TextSize.accessibility5.title2)
        XCTAssertFalse(PlayerDockLayout.glyphFits(width: uncapped, diameter: PlayerDockLayout.fullSkipDiameter),
                       "uncapped, the icon is wider than Now's circle")
    }

    func testTheTextSkipIconFitsTheCompactCircleAtTheCompactCap() {
        let drawn = min(PlayerDockLayout.TextSize.accessibility5, PlayerDockLayout.compactGlyphCap, PlayerDockLayout.textSkipIconCap)
        let width = PlayerDockLayout.textSkipIconWidth(size: drawn, glyphPoints: drawn.title3)
        XCTAssertTrue(PlayerDockLayout.glyphFits(width: width, diameter: PlayerDockLayout.compactSkipDiameter), "\(width) pt")
    }
}
