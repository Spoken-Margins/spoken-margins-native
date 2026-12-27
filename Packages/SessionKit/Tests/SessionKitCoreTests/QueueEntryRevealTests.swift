import XCTest
@testable import SessionKit

/// The Library's queue entry waits for the swipe to settle before it shows (#5360).
final class QueueEntryRevealTests: XCTestCase {
    func testFirstAddWaitsForTheSwipeToSettleBeforeShowing() {
        var reveal = QueueEntryReveal()
        reveal.appeared(isQueued: false)
        guard case let .showAfter(delay, generation) = reveal.queueChanged(isQueued: true, topInView: true) else {
            return XCTFail("the first add must wait, not show at once")
        }
        XCTAssertEqual(delay, QueueEntryReveal.settleDelay)
        XCTAssertGreaterThanOrEqual(delay, .milliseconds(1_100),
            "a row inserted while UIKit still holds the swiped row leaves it blank (measured up to 1.1 s after the tap)")
        XCTAssertFalse(reveal.showsEntry(isQueued: true), "nothing may grow the list while the swiped row slides back")
        XCTAssertTrue(reveal.settleFinished(generation: generation, topInView: true))
        XCTAssertTrue(reveal.showsEntry(isQueued: true))
    }

    func testASecondAddInsideTheWaitStartsItAgain() {
        var reveal = QueueEntryReveal()
        reveal.appeared(isQueued: false)
        XCTAssertNil(reveal.queuedAnother(), "nothing waits, so nothing restarts")
        guard case let .showAfter(_, first) = reveal.queueChanged(isQueued: true, topInView: true),
              case let .showAfter(_, second)? = reveal.queuedAnother() else { return XCTFail("both adds wait") }
        XCTAssertFalse(reveal.settleFinished(generation: first, topInView: true), "the second swiped row is still held")
        XCTAssertTrue(reveal.settleFinished(generation: second, topInView: true))
        XCTAssertNil(reveal.queuedAnother(), "a shown entry never goes back to waiting")
    }

    func testQueueThatEmptiesInsideTheWaitNeverShows() {
        var reveal = QueueEntryReveal()
        reveal.appeared(isQueued: false)
        guard case let .showAfter(_, generation) = reveal.queueChanged(isQueued: true, topInView: true) else { return XCTFail() }
        XCTAssertEqual(reveal.queueChanged(isQueued: false, topInView: true), .hideNow, "nothing was shown, so nothing to hold")
        XCTAssertFalse(reveal.settleFinished(generation: generation, topInView: true))
        XCTAssertFalse(reveal.showsEntry(isQueued: false))
    }

    func testOnlyTheLatestWaitShows() {
        var reveal = QueueEntryReveal()
        reveal.appeared(isQueued: false)
        guard case let .showAfter(_, first) = reveal.queueChanged(isQueued: true, topInView: true) else { return XCTFail() }
        _ = reveal.queueChanged(isQueued: false, topInView: true)
        guard case let .showAfter(_, second) = reveal.queueChanged(isQueued: true, topInView: true) else { return XCTFail() }
        XCTAssertFalse(reveal.settleFinished(generation: first, topInView: true))
        XCTAssertFalse(reveal.showsEntry(isQueued: true))
        XCTAssertTrue(reveal.settleFinished(generation: second, topInView: true))
        XCTAssertFalse(reveal.settleFinished(generation: second, topInView: true), "a finished wait comes in once")
    }

    func testFirstDrawWithTheNewQueueBeforeTheChangeIsReportedShowsNothing() {
        var reveal = QueueEntryReveal()
        reveal.appeared(isQueued: false)
        // SwiftUI draws the body with the queue's new value before onChange runs.
        XCTAssertFalse(reveal.showsEntry(isQueued: true), "a one-frame entry is the jump")
    }

    func testQueueHoldingItemsWhenTheLibraryAppearsShowsAtOnce() {
        var reveal = QueueEntryReveal()
        reveal.appeared(isQueued: true)
        XCTAssertTrue(reveal.showsEntry(isQueued: true))
        XCTAssertFalse(reveal.showsEntry(isQueued: false))
    }

    func testAppearingAgainCancelsAWaitAndShowsAtOnce() {
        var reveal = QueueEntryReveal()
        reveal.appeared(isQueued: false)
        guard case let .showAfter(_, generation) = reveal.queueChanged(isQueued: true, topInView: true) else { return XCTFail() }
        reveal.appeared(isQueued: true)
        XCTAssertTrue(reveal.showsEntry(isQueued: true))
        XCTAssertFalse(reveal.settleFinished(generation: generation, topInView: true))
    }

    func testEmptyingAShownQueueHidesItsWordsAtOnce() {
        var reveal = QueueEntryReveal()
        reveal.appeared(isQueued: true)
        guard case .hideAfter = reveal.queueChanged(isQueued: false, topInView: true) else { return XCTFail() }
        XCTAssertFalse(reveal.showsEntry(isQueued: false))
        var away = QueueEntryReveal()
        away.appeared(isQueued: true)
        XCTAssertEqual(away.queueChanged(isQueued: false, topInView: false), .hideNow, "off screen, nothing to hold")
    }

    func testAnEntryArrivingAtTheTopGetsItsOwnRowAndLosesItWithTheQueue() {
        var reveal = QueueEntryReveal()
        reveal.appeared(isQueued: false)
        guard case let .showAfter(_, generation) = reveal.queueChanged(isQueued: true, topInView: true) else { return XCTFail() }
        XCTAssertFalse(reveal.hasOwnRow, "no row is added while the swiped row slides back")
        XCTAssertTrue(reveal.settleFinished(generation: generation, topInView: true))
        XCTAssertTrue(reveal.hasOwnRow)
        reveal.appeared(isQueued: true)
        XCTAssertTrue(reveal.hasOwnRow, "coming back to the Library moves no row")
        guard case let .hideAfter(_, leaving) = reveal.queueChanged(isQueued: false, topInView: true) else { return XCTFail() }
        XCTAssertTrue(reveal.settleFinished(generation: leaving, topInView: true))
        XCTAssertFalse(reveal.hasOwnRow)
    }

    func testAnEntryArrivingAwayFromTheTopJoinsTheTopRow() {
        var reveal = QueueEntryReveal()
        reveal.appeared(isQueued: false)
        guard case let .showAfter(_, generation) = reveal.queueChanged(isQueued: true, topInView: false) else { return XCTFail() }
        XCTAssertTrue(reveal.settleFinished(generation: generation, topInView: false))
        XCTAssertTrue(reveal.showsEntry(isQueued: true))
        XCTAssertFalse(reveal.hasOwnRow, "a new row there would push the rows under the listener (#1990)")
    }

    func testAnOwnRowEmptiedAwayFromTheTopStaysSoNothingShifts() {
        var reveal = QueueEntryReveal()
        reveal.appeared(isQueued: false)
        guard case let .showAfter(_, generation) = reveal.queueChanged(isQueued: true, topInView: true) else { return XCTFail() }
        XCTAssertTrue(reveal.settleFinished(generation: generation, topInView: true))
        _ = reveal.queueChanged(isQueued: false, topInView: false)
        XCTAssertTrue(reveal.hasOwnRow)
        XCTAssertFalse(reveal.showsEntry(isQueued: false))
        reveal.reachedTop(isQueued: false)
        XCTAssertFalse(reveal.hasOwnRow, "back at the top the empty row goes, or the next add grows it in place")
    }

    func testARowHeldSwipedHoldsTheEntryAndClosingItStartsTheDelayAgain() {
        var wait = QueueEntryReveal.SwipeWait(quietFor: QueueEntryReveal.settleDelay)
        let samples = Int(QueueEntryReveal.settleDelay / QueueEntryReveal.SwipeWait.interval)
        for _ in 0..<samples - 1 { XCTAssertFalse(wait.sampled(rowSwiped: false)) }
        for _ in 0..<samples * 3 { XCTAssertFalse(wait.sampled(rowSwiped: true), "a row is held open") }
        for _ in 0..<samples - 1 {
            XCTAssertFalse(wait.sampled(rowSwiped: false), "UIKit still holds the row that just closed")
        }
        XCTAssertTrue(wait.sampled(rowSwiped: false))
    }

    func testAViewStopsSamplingOnceItsWaitIsOver() {
        var reveal = QueueEntryReveal()
        reveal.appeared(isQueued: false)
        guard case let .showAfter(_, generation) = reveal.queueChanged(isQueued: true, topInView: true) else { return XCTFail() }
        XCTAssertTrue(reveal.isWaiting(generation: generation))
        _ = reveal.queueChanged(isQueued: false, topInView: true)
        XCTAssertFalse(reveal.isWaiting(generation: generation))
    }

    /// A reveal whose entry is on screen.
    private func shown(topInView: Bool = true) -> QueueEntryReveal {
        var reveal = QueueEntryReveal()
        reveal.appeared(isQueued: false)
        if case let .showAfter(_, generation) = reveal.queueChanged(isQueued: true, topInView: topInView) {
            _ = reveal.settleFinished(generation: generation, topInView: topInView)
        }
        return reveal
    }

    func testAnEmptiedEntryKeepsItsRoomUntilNoRowIsSwiped() {
        var reveal = shown()
        XCTAssertTrue(reveal.keepsRoom(isQueued: false), "the draw before the change is reported must not move the rows")
        guard case let .hideAfter(delay, generation) = reveal.queueChanged(isQueued: false, topInView: true) else {
            return XCTFail("the room must wait for the swiped row")
        }
        XCTAssertEqual(delay, QueueEntryReveal.settleDelay)
        XCTAssertFalse(reveal.showsEntry(isQueued: false))
        XCTAssertTrue(reveal.keepsRoom(isQueued: false))
        reveal.reachedTop(isQueued: false)
        XCTAssertTrue(reveal.hasOwnRow, "a scroll report must not drop the row mid-wait")
        XCTAssertTrue(reveal.settleFinished(generation: generation, topInView: true))
        XCTAssertFalse(reveal.keepsRoom(isQueued: false))
        XCTAssertFalse(reveal.hasOwnRow)
    }

    func testAnItemQueuedAgainWhileTheEntryLeavesShowsAtOnce() {
        var reveal = shown()
        guard case let .hideAfter(_, generation) = reveal.queueChanged(isQueued: false, topInView: true) else { return XCTFail() }
        XCTAssertEqual(reveal.queueChanged(isQueued: true, topInView: true), .showNow, "its room never went")
        XCTAssertTrue(reveal.showsEntry(isQueued: true))
        XCTAssertTrue(reveal.hasOwnRow)
        XCTAssertFalse(reveal.settleFinished(generation: generation, topInView: true))
    }

    func testAnEntryInTheTopRowKeepsItsRoomTooAndAppearingAgainDropsIt() {
        var reveal = QueueEntryReveal()
        reveal.appeared(isQueued: true)
        guard case .hideAfter = reveal.queueChanged(isQueued: false, topInView: true) else { return XCTFail() }
        XCTAssertTrue(reveal.keepsRoom(isQueued: false))
        reveal.appeared(isQueued: false)
        XCTAssertFalse(reveal.keepsRoom(isQueued: false))
    }
}
