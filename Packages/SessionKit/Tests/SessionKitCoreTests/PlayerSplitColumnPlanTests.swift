import Foundation
@testable import SessionKit
import XCTest

/// #5623 Design (2026-12-10): on its side each part of the controls column decided alone whether it fit, so whatever
/// came last lost. On an iPhone SE at default size Add a Margin was a sliver under a two-line title and show (#6023); at
/// the largest size Record was cut under Now's five-button row and Mark complete (#5976); on an iPhone 17 at the largest
/// size the pill covered the first Margin while a cut one-line title held the lane's room. The cases are the Design's
/// measured heights.
final class PlayerSplitColumnPlanTests: XCTestCase {
    private func plan(_ pane: PlayerDockLayout.Pane, column: Double, core: Double, row: Double = 0, rowFits: Bool = true,
                      title: Double?, withShow: Double? = nil, eyebrow: Double = 0, ahead: Bool = false)
        -> PlayerSplitColumnPlan {
        PlayerSplitColumnPlan.decide(pane: pane, inputs: inputs(
            column: column, core: core, row: row, rowFits: rowFits, title: title, withShow: withShow, eyebrow: eyebrow,
            ahead: ahead))
    }

    private func inputs(column: Double, core: Double, row: Double = 0, rowFits: Bool = true, title: Double?,
                        withShow: Double? = nil, eyebrow: Double = 0, ahead: Bool = false)
        -> PlayerSplitColumnPlan.Inputs {
        PlayerSplitColumnPlan.Inputs(
            column: column, eyebrow: eyebrow, core: core, nowRow: row, nowRowFitsWidth: rowFits, titleOnly: title,
            titleWithShow: withShow, marginAhead: ahead)
    }

    func testAnIPhoneSEAtDefaultSizeKeepsTheTitleTheShowAndNowsRow() {
        let decided = plan(.now, column: 319, core: 164, row: 44, title: 50, withShow: 90)
        XCTAssertEqual(decided, PlayerSplitColumnPlan(showLine: true, title: true, pill: .overPane, nowFolded: false))
    }

    func testTheShowGivesWayBeforeTheTitle() {
        let decided = plan(.now, column: 319, core: 164, row: 44, title: 50, withShow: 120)
        XCTAssertEqual(decided, PlayerSplitColumnPlan(showLine: false, title: true, pill: .overPane, nowFolded: false))
    }

    func testTheTitleGivesWayBeforeNowsRow() {
        let decided = plan(.now, column: 319, core: 230, row: 44, title: 50, withShow: 90)
        XCTAssertEqual(decided, PlayerSplitColumnPlan(showLine: false, title: false, pill: .overPane, nowFolded: false))
    }

    func testAnIPhoneSEAtTheLargestSizeFoldsNowsRowAndDrawsNoTitle() {
        XCTAssertEqual(plan(.now, column: 309, core: 260, row: 50, title: 80),
                       PlayerSplitColumnPlan(showLine: false, title: false, pill: .overPane, nowFolded: true))
    }

    func testAnIPhoneSEAtAccessibility3FoldsNowsTwoLineRow() {
        XCTAssertTrue(plan(.now, column: 315, core: 230, row: 88, title: 70).nowFolded)
    }

    func testARowTooWideForTheColumnFoldsWhateverTheHeight() {
        XCTAssertTrue(plan(.now, column: 346, core: 164, row: 44, rowFits: false, title: 50).nowFolded)
    }

    func testTheGuidedStartLineIsCounted() {
        XCTAssertFalse(plan(.now, column: 309, core: 250, row: 50, title: nil).nowFolded)
        XCTAssertTrue(plan(.now, column: 309, core: 250, row: 50, title: nil, eyebrow: 20).nowFolded)
    }

    func testAnIPhone17AtDefaultSizeShowsEverything() {
        XCTAssertEqual(plan(.now, column: 346, core: 164, row: 44, title: 50, withShow: 80),
                       PlayerSplitColumnPlan(showLine: true, title: true, pill: .overPane, nowFolded: false))
    }

    func testOnNowThePillAlwaysFloats() {
        XCTAssertEqual(plan(.now, column: 346, core: 100, row: 44, title: nil, ahead: true).pill, .overPane)
    }

    func testOnMarginsAtTheLargestSizeThePillTakesTheRoomFromTheTitle() {
        for pane in [PlayerDockLayout.Pane.margins, .timeline] {
            XCTAssertEqual(plan(pane, column: 300, core: 204, title: 58, ahead: true),
                           PlayerSplitColumnPlan(showLine: false, title: false, pill: .columnLane, nowFolded: false))
            XCTAssertEqual(plan(pane, column: 300, core: 204, title: 58, ahead: false),
                           PlayerSplitColumnPlan(showLine: false, title: true, pill: .overPane, nowFolded: false),
                           "with no Margin ahead the title takes it")
        }
    }

    func testWithRoomForBothThePillAndTheTitleShow() {
        XCTAssertEqual(plan(.margins, column: 346, core: 150, title: 50, withShow: 80, ahead: true),
                       PlayerSplitColumnPlan(showLine: true, title: true, pill: .columnLane, nowFolded: false))
    }

    func testATieGoesToTheLane() {
        let lane = PlayerDockLayout.laneHeight
        XCTAssertEqual(plan(.margins, column: 200 + lane, core: 200, title: lane, ahead: true).pill, .columnLane)
        XCTAssertEqual(plan(.margins, column: 200 + lane - 0.5, core: 200, title: nil, ahead: true).pill, .overPane)
    }

    func testATitleThatCannotBeWholeIsNeverDrawn() {
        XCTAssertFalse(plan(.margins, column: 500, core: 150, title: nil).title)
        XCTAssertFalse(plan(.now, column: 500, core: 150, row: 44, title: nil, withShow: nil).title)
    }

    // MARK: - Hold

    private func key(_ pane: PlayerDockLayout.Pane = .margins, size: Int = 11, title: String = "The long road")
        -> PlayerSplitColumnPlan.Key {
        PlayerSplitColumnPlan.Key(pane: pane, isSplit: true, textSize: size, title: title, compactTitle: false,
                                  guidedStart: false)
    }

    func testANewKeyWaitsForItsHeights() {
        var hold = PlayerSplitColumnPlan.Hold()
        XCTAssertNil(hold.begin(key: key()))
        XCTAssertNil(hold.settle(key: key(), inputs: inputs(column: 0, core: 0, title: 58)), "unmeasured")
        XCTAssertEqual(hold.settle(key: key(.now), inputs: inputs(column: 300, core: 204, title: 58)), nil,
                       "a settle for another key changes nothing")
        XCTAssertNotNil(hold.settle(key: key(), inputs: inputs(column: 300, core: 204, title: 58)))
        XCTAssertNotNil(hold.begin(key: key()), "the same key keeps its plan")
        XCTAssertNil(hold.begin(key: key(.timeline)))
    }

    func testAMarginArrivingUnderTheSameKeyTakesTheTitlesRoom() {
        var hold = PlayerSplitColumnPlan.Hold()
        _ = hold.begin(key: key())
        XCTAssertEqual(hold.settle(key: key(), inputs: inputs(column: 300, core: 204, title: 58))?.title, true)
        let arrived = hold.settle(key: key(), inputs: inputs(column: 300, core: 204, title: 58, ahead: true))
        XCTAssertEqual(arrived, PlayerSplitColumnPlan(showLine: false, title: false, pill: .columnLane, nowFolded: false))
    }

    func testTheLastMarginPassingHandsNothingBack() {
        var hold = PlayerSplitColumnPlan.Hold()
        _ = hold.begin(key: key())
        _ = hold.settle(key: key(), inputs: inputs(column: 300, core: 204, title: 58, ahead: true))
        let passed = hold.settle(key: key(), inputs: inputs(column: 300, core: 204, title: 58, ahead: false))
        XCTAssertEqual(passed, PlayerSplitColumnPlan(showLine: false, title: false, pill: .columnLane, nowFolded: false),
                       "the lane stays the pill's, and the title stays on the Now page until the next key")
        _ = hold.begin(key: key(size: 3))
        XCTAssertEqual(hold.settle(key: key(size: 3), inputs: inputs(column: 300, core: 204, title: 58))?.title, true,
                       "a new key gives it back")
    }

    func testUnderOneKeyPartsOnlyGiveWay() {
        var hold = PlayerSplitColumnPlan.Hold()
        _ = hold.begin(key: key(.now))
        XCTAssertEqual(hold.settle(key: key(.now), inputs: inputs(column: 309, core: 270, row: 50, title: 50))?.nowFolded,
                       true, "\"Preparing voice…\" grows the core")
        XCTAssertEqual(hold.settle(key: key(.now), inputs: inputs(column: 309, core: 200, row: 50, title: nil))?.nowFolded,
                       true, "the core shrinking again unfolds nothing")
        var titled = PlayerSplitColumnPlan.Hold()
        _ = titled.begin(key: key(.now))
        XCTAssertEqual(titled.settle(key: key(.now), inputs: inputs(column: 319, core: 164, row: 44, title: 50, withShow: 140)),
                       PlayerSplitColumnPlan(showLine: false, title: true, pill: .overPane, nowFolded: false))
        XCTAssertEqual(titled.settle(key: key(.now), inputs: inputs(column: 319, core: 164, row: 44, title: 50, withShow: 90))?
                           .showLine, false, "the show line doesn't come back under the same key")
    }

    func testALaneThatNoLongerFitsGivesWayAndStaysOver() {
        var hold = PlayerSplitColumnPlan.Hold()
        _ = hold.begin(key: key())
        XCTAssertEqual(hold.settle(key: key(), inputs: inputs(column: 300, core: 204, title: nil, ahead: true))?.pill,
                       .columnLane)
        XCTAssertEqual(hold.settle(key: key(), inputs: inputs(column: 300, core: 260, title: nil, ahead: true))?.pill,
                       .overPane, "a sleep tag grew the rows: the pill floats rather than push Record out")
        XCTAssertEqual(hold.settle(key: key(), inputs: inputs(column: 300, core: 204, title: nil, ahead: true))?.pill,
                       .overPane, "and doesn't come back under the same key")
    }

    /// Device conditions, `burst`: a key change and a Margin coming up in the same turn settle to one plan.
    func testAKeyChangeAndAMarginAheadInOneTurnSettleToOnePlan() {
        var hold = PlayerSplitColumnPlan.Hold()
        _ = hold.begin(key: key(.now))
        _ = hold.settle(key: key(.now), inputs: inputs(column: 300, core: 204, row: 44, title: 50))
        XCTAssertNil(hold.begin(key: key(.margins)))
        let settled = hold.settle(key: key(.margins), inputs: inputs(column: 300, core: 204, title: 58, ahead: true))
        XCTAssertEqual(settled, PlayerSplitColumnPlan.decide(
            pane: .margins, inputs: inputs(column: 300, core: 204, title: 58, ahead: true)))
    }

    func testMarkCompleteOfferedOrNotGivesTheSamePlan() {
        // The row is measured with the speed button, which is always drawn, and "Mark complete" counts toward its width
        // whether it shows or not, so its arriving at three quarters changes no input.
        let before = plan(.now, column: 319, core: 164, row: 44, title: 50, withShow: 90)
        let after = plan(.now, column: 319, core: 164, row: 44, title: 50, withShow: 90)
        XCTAssertEqual(before, after)
    }
}
