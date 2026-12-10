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

    /// Begins `key` and settles `inputs` twice, so the plan is confirmed.
    private func confirmed(_ key: PlayerSplitColumnPlan.Key, _ inputs: PlayerSplitColumnPlan.Inputs)
        -> (PlayerSplitColumnPlan.Hold, PlayerSplitColumnPlan?) {
        var hold = PlayerSplitColumnPlan.Hold()
        _ = hold.begin(key: key)
        _ = hold.settle(key: key, inputs: inputs)
        let plan = hold.settle(key: key, inputs: inputs)
        XCTAssertTrue(hold.isConfirmed)
        return (hold, plan)
    }

    /// Review on 6706318 and on this PR: the first settle under a new key can still read the old pane's heights. It is
    /// provisional, and a later settle with the new heights decides afresh, until two settles in a row agree.
    func testTheFirstSettleIsProvisionalUntilTwoAgree() {
        var hold = PlayerSplitColumnPlan.Hold()
        _ = hold.begin(key: key(.now))
        let stale = inputs(column: 309, core: 300, row: 50, title: 50)
        XCTAssertEqual(hold.settle(key: key(.now), inputs: stale)?.nowFolded, true, "the old orientation's heights")
        XCTAssertFalse(hold.isConfirmed)
        let laidOut = inputs(column: 319, core: 164, row: 44, title: 50)
        XCTAssertEqual(hold.settle(key: key(.now), inputs: laidOut)?.nowFolded, false, "a provisional fold comes back")
        XCTAssertFalse(hold.isConfirmed)
        _ = hold.settle(key: key(.now), inputs: laidOut)
        XCTAssertTrue(hold.isConfirmed)
        var wobbling = PlayerSplitColumnPlan.Hold()
        _ = wobbling.begin(key: key())
        for step in 0..<PlayerSplitColumnPlan.Hold.provisionalLimit {
            _ = wobbling.settle(key: key(), inputs: inputs(column: 300 + Double(step % 2), core: 204, title: 58))
        }
        XCTAssertTrue(wobbling.isConfirmed, "a wobbling height can't keep the plan open")
    }

    /// Audit on 342df1f: a pane change moves the key and the inputs in one update, so the app queued two settles in the
    /// same turn. Both read Now's stale dock height, agreed, and confirmed the pill over the pane; the real compact
    /// heights then could not bring it back, and the pill covered the first Margin's words. Settles from one layout pass
    /// never confirm, so the next pass with the real heights decides afresh.
    func testTwoSettlesFromOneLayoutPassNeverConfirm() {
        var (hold, _) = confirmed(key(.now), inputs(column: 300, core: 204, row: 44, title: 58))
        XCTAssertNil(hold.begin(key: key(.margins)))
        let staleNowDock = inputs(column: 300, core: 260, title: 58, ahead: true)
        XCTAssertEqual(hold.settle(key: key(.margins), inputs: staleNowDock, pass: 1)?.pill, .overPane)
        XCTAssertEqual(hold.settle(key: key(.margins), inputs: staleNowDock, pass: 1)?.pill, .overPane)
        XCTAssertFalse(hold.isConfirmed, "two settles queued in one turn read one layout")
        let compactDock = inputs(column: 300, core: 204, title: 58, ahead: true)
        XCTAssertEqual(hold.settle(key: key(.margins), inputs: compactDock, pass: 2)?.pill, .columnLane,
                       "the real compact heights decide afresh")
        XCTAssertFalse(hold.isConfirmed)
        let settled = hold.settle(key: key(.margins), inputs: compactDock, pass: 3)
        XCTAssertTrue(hold.isConfirmed)
        XCTAssertEqual(settled?.pill, .columnLane)
        XCTAssertEqual(settled?.title, false)
        var stuck = PlayerSplitColumnPlan.Hold()
        _ = stuck.begin(key: key())
        for _ in 0..<(PlayerSplitColumnPlan.Hold.provisionalLimit * 2) {
            _ = stuck.settle(key: key(), inputs: compactDock, pass: 7)
        }
        XCTAssertFalse(stuck.isConfirmed, "settles from one pass don't count toward the limit")
    }

    /// Audit on 81b9ff5: the app counted a pass per settle, so a re-settle it queued itself was always a pass of its
    /// own. Run before the layout its provisional plan asked for, it read the first settle's stale heights, agreed with
    /// them, and confirmed the pill over the first Margin. A pass is a layout the column drew after the last settle.
    func testASettleBeforeTheLayoutItAskedForNeverConfirms() {
        var (hold, _) = confirmed(key(.now), inputs(column: 300, core: 204, row: 44, title: 58))
        hold.layoutPassed(echo: hold.layoutEcho)
        XCTAssertNil(hold.begin(key: key(.margins)))
        let staleNowDock = inputs(column: 300, core: 260, title: 58, ahead: true)
        let echo = hold.layoutEcho
        XCTAssertEqual(hold.settleForLayout(key: key(.margins), inputs: staleNowDock)?.pill, .overPane)
        XCTAssertTrue(hold.awaitsLayout)
        XCTAssertNotEqual(hold.layoutEcho, echo, "a provisional settle asks for a layout")
        XCTAssertEqual(hold.settleForLayout(key: key(.margins), inputs: staleNowDock)?.pill, .overPane)
        XCTAssertFalse(hold.isConfirmed, "no layout has run since the first settle")
        hold.layoutPassed(echo: hold.layoutEcho)
        let compactDock = inputs(column: 300, core: 204, title: 58, ahead: true)
        XCTAssertEqual(hold.settleForLayout(key: key(.margins), inputs: compactDock)?.pill, .columnLane)
        XCTAssertFalse(hold.isConfirmed)
        hold.layoutPassed(echo: hold.layoutEcho)
        XCTAssertEqual(hold.settleForLayout(key: key(.margins), inputs: compactDock)?.pill, .columnLane)
        XCTAssertTrue(hold.isConfirmed)
        XCTAssertFalse(hold.awaitsLayout)
    }

    /// Review of the fix above: the hidden height flipped with the count of provisional settles, which a new key resets.
    /// A key confirmed on its third settle left the height at 1; the next key's first settle, run before a render, set it
    /// to 1 again, so no layout reported itself and the plan stayed provisional for the whole key. Each provisional
    /// settle asks for the height the last reported layout didn't have.
    func testEveryProvisionalSettleAsksForALayoutThatChangesTheHeight() {
        var hold = PlayerSplitColumnPlan.Hold()
        _ = hold.begin(key: key(.now))
        let reads = [inputs(column: 309, core: 300, row: 50, title: 50), inputs(column: 319, core: 164, row: 44, title: 50),
                     inputs(column: 319, core: 164, row: 44, title: 50)]
        for read in reads {
            _ = hold.settleForLayout(key: key(.now), inputs: read)
            hold.layoutPassed(echo: hold.layoutEcho)
        }
        XCTAssertTrue(hold.isConfirmed, "confirmed on its third settle")
        // Quick key changes, each settled before a render: the height drawn is still the last one reported.
        let laidOut = hold.layoutEcho
        for pane in [PlayerDockLayout.Pane.margins, .timeline, .now, .margins] {
            _ = hold.begin(key: key(pane))
            _ = hold.settleForLayout(key: key(pane), inputs: inputs(column: 300, core: 204, row: 44, title: 58))
            XCTAssertTrue(hold.awaitsLayout)
            XCTAssertNotEqual(hold.layoutEcho, laidOut, "\(pane): the settle's layout changes the hidden height")
            _ = hold.settleForLayout(key: key(pane), inputs: inputs(column: 300, core: 204, row: 44, title: 58))
            XCTAssertNotEqual(hold.layoutEcho, laidOut, "\(pane): a second settle before the layout keeps asking")
        }
    }

    /// Audit on 81b9ff5: on Margins past the last Margin the column held the title, so the pane left its own title line
    /// out. A drag back before a Margin gave the title's room to the pill, and the pane's line came back, moving the list
    /// a line while the listener read. The pane's line follows the first confirmed plan, and changes only with the key.
    func testTheMarginsPanesTitleLineChangesOnlyWithTheKey() {
        var hold = PlayerSplitColumnPlan.Hold()
        _ = hold.begin(key: key())
        XCTAssertFalse(hold.columnHoldsTitle, "nothing is decided while the key is measured")
        let past = inputs(column: 300, core: 204, title: 58)
        _ = hold.settle(key: key(), inputs: past)
        _ = hold.settle(key: key(), inputs: past)
        XCTAssertTrue(hold.columnHoldsTitle)
        let draggedBack = hold.settle(key: key(), inputs: inputs(column: 300, core: 204, title: 58, ahead: true))
        XCTAssertEqual(draggedBack?.title, false, "the pill takes the title's room")
        XCTAssertTrue(hold.columnHoldsTitle, "the pane's own title line stays out under the same key")
        _ = hold.begin(key: key(size: 3))
        XCTAssertFalse(hold.columnHoldsTitle, "a new key decides again")
    }

    func testNowWaitsForItsRowToBeMeasured() {
        var hold = PlayerSplitColumnPlan.Hold()
        _ = hold.begin(key: key(.now))
        XCTAssertNil(hold.settle(key: key(.now), inputs: inputs(column: 319, core: 164, row: 0, title: 50)))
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
        var (hold, first) = confirmed(key(), inputs(column: 300, core: 204, title: 58))
        XCTAssertEqual(first?.title, true)
        let arrived = hold.settle(key: key(), inputs: inputs(column: 300, core: 204, title: 58, ahead: true))
        XCTAssertEqual(arrived, PlayerSplitColumnPlan(showLine: false, title: false, pill: .columnLane, nowFolded: false))
    }

    func testTheLastMarginPassingHandsNothingBack() {
        var (hold, _) = confirmed(key(), inputs(column: 300, core: 204, title: 58, ahead: true))
        let passed = hold.settle(key: key(), inputs: inputs(column: 300, core: 204, title: 58, ahead: false))
        XCTAssertEqual(passed, PlayerSplitColumnPlan(showLine: false, title: false, pill: .columnLane, nowFolded: false),
                       "the lane stays the pill's, and the title stays on the Now page until the next key")
        _ = hold.begin(key: key(size: 3))
        _ = hold.settle(key: key(size: 3), inputs: inputs(column: 300, core: 204, title: 58))
        XCTAssertEqual(hold.settle(key: key(size: 3), inputs: inputs(column: 300, core: 204, title: 58))?.title, true,
                       "a new key gives it back")
    }

    func testUnderOneKeyPartsOnlyGiveWay() {
        var (hold, first) = confirmed(key(.now), inputs(column: 309, core: 200, row: 50, title: nil))
        XCTAssertEqual(first?.nowFolded, false)
        XCTAssertEqual(hold.settle(key: key(.now), inputs: inputs(column: 309, core: 270, row: 50, title: 50))?.nowFolded,
                       true, "a sleep tag grows the core")
        XCTAssertEqual(hold.settle(key: key(.now), inputs: inputs(column: 309, core: 200, row: 50, title: nil))?.nowFolded,
                       true, "the core shrinking again unfolds nothing")
        var (titled, plan) = confirmed(key(.now), inputs(column: 319, core: 164, row: 44, title: 50, withShow: 140))
        XCTAssertEqual(plan, PlayerSplitColumnPlan(showLine: false, title: true, pill: .overPane, nowFolded: false))
        XCTAssertEqual(titled.settle(key: key(.now), inputs: inputs(column: 319, core: 164, row: 44, title: 50, withShow: 90))?
                           .showLine, false, "the show line doesn't come back under the same key")
    }

    func testALaneThatNoLongerFitsGivesWayAndStaysOver() {
        var (hold, first) = confirmed(key(), inputs(column: 300, core: 204, title: nil, ahead: true))
        XCTAssertEqual(first?.pill, .columnLane)
        XCTAssertEqual(hold.settle(key: key(), inputs: inputs(column: 300, core: 260, title: nil, ahead: true))?.pill,
                       .overPane, "a sleep tag grew the rows: the pill floats rather than push Record out")
        XCTAssertEqual(hold.settle(key: key(), inputs: inputs(column: 300, core: 204, title: nil, ahead: true))?.pill,
                       .overPane, "and doesn't come back under the same key")
    }

    /// Device conditions, `burst`: a key change and a Margin coming up in the same turn settle to one plan.
    func testAKeyChangeAndAMarginAheadInOneTurnSettleToOnePlan() {
        var (hold, _) = confirmed(key(.now), inputs(column: 300, core: 204, row: 44, title: 50))
        XCTAssertNil(hold.begin(key: key(.margins)))
        let settled = hold.settle(key: key(.margins), inputs: inputs(column: 300, core: 204, title: 58, ahead: true))
        XCTAssertEqual(settled, PlayerSplitColumnPlan.decide(
            pane: .margins, inputs: inputs(column: 300, core: 204, title: 58, ahead: true)))
    }
}
