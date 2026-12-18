import XCTest
import SessionKit

/// Once the sleep timer has ended the listening, nothing brings the source back on its own until it plays again.
/// A friend's Margin, a Margin moment or review, or a Skim summary playing over the paused source used to start it
/// again when it ended, with no timer left (audit 2026-12-18).
final class SleepTimerSourceHoldTests: XCTestCase {
    func testWithNoTimerEndedAVoiceMayBringTheSourceBack() {
        let hold = SleepTimerSourceHold()
        XCTAssertTrue(hold.allowsReturnOnItsOwn(sessionId: "s1"))
    }

    func testATimerThatEndedKeepsTheSourcePausedWhenAVoiceEnds() {
        var hold = SleepTimerSourceHold()
        hold.timerEnded(sessionId: "s1")
        XCTAssertFalse(hold.allowsReturnOnItsOwn(sessionId: "s1"))
        XCTAssertFalse(hold.allowsReturnOnItsOwn(sessionId: "s1"), "asking does not use the hold up: a review can end several voices")
    }

    func testTheSourcePlayingAgainEndsTheHold() {
        var hold = SleepTimerSourceHold()
        hold.timerEnded(sessionId: "s1")
        hold.sourcePlayed()
        XCTAssertTrue(hold.allowsReturnOnItsOwn(sessionId: "s1"), "the listener pressed Play: later Margins bring the source back as usual")
    }

    func testTheHoldBelongsToTheSessionTheTimerEnded() {
        var hold = SleepTimerSourceHold()
        hold.timerEnded(sessionId: "s1")
        XCTAssertTrue(hold.allowsReturnOnItsOwn(sessionId: "s2"), "another item opened since is not held")
        XCTAssertFalse(hold.allowsReturnOnItsOwn(sessionId: "s1"))
    }

    func testATimerEndingWithNoSessionHoldsNothing() {
        var hold = SleepTimerSourceHold()
        hold.timerEnded(sessionId: nil)
        XCTAssertTrue(hold.allowsReturnOnItsOwn(sessionId: nil))
        XCTAssertTrue(hold.allowsReturnOnItsOwn(sessionId: "s1"))
    }

    func testASecondEndingMovesTheHoldToTheNewSession() {
        var hold = SleepTimerSourceHold()
        hold.timerEnded(sessionId: "s1")
        hold.timerEnded(sessionId: "s2")
        XCTAssertTrue(hold.allowsReturnOnItsOwn(sessionId: "s1"))
        XCTAssertFalse(hold.allowsReturnOnItsOwn(sessionId: "s2"))
    }
}
