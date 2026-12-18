import XCTest
import SessionKit

/// Once the sleep timer has ended the listening, nothing that was under way brings the source back on its own; anything
/// the listener starts afterwards ends the hold (#6391). One test per row of `SleepTimerSourceHold.note(_:)`.
final class SleepTimerSourceHoldTests: XCTestCase {
    private func ended(_ sessionId: String? = "s1") -> SleepTimerSourceHold {
        var hold = SleepTimerSourceHold()
        hold.note(.timerEnded(sessionId: sessionId))
        return hold
    }

    func testWithNoTimerEndedAVoiceMayBringTheSourceBack() {
        let hold = SleepTimerSourceHold()
        XCTAssertFalse(hold.isHolding)
        XCTAssertTrue(hold.allowsReturnOnItsOwn(sessionId: "s1"))
    }

    func testATimerThatEndedKeepsTheSourcePausedWhenAVoiceEnds() {
        let hold = ended()
        XCTAssertTrue(hold.isHolding)
        XCTAssertFalse(hold.allowsReturnOnItsOwn(sessionId: "s1"))
        XCTAssertFalse(hold.allowsReturnOnItsOwn(sessionId: "s1"), "asking does not use the hold up: a review can end several voices")
    }

    func testTheSourcePlayingAgainEndsTheHold() {
        var hold = ended()
        hold.note(.sourcePlayed)
        XCTAssertTrue(hold.allowsReturnOnItsOwn(sessionId: "s1"), "the listener pressed Play: later Margins bring the source back as usual")
    }

    func testAMarginMomentOrReviewTheListenerStartsEndsTheHold() {
        var hold = ended()
        hold.note(.listenerStartedMargin)
        XCTAssertTrue(hold.allowsReturnOnItsOwn(sessionId: "s1"), "the next morning's moment, started from the paused source, returns to it")
    }

    /// Next chapter (or Skim) the next morning: its summary plays from the paused source and must play on at the chapter
    /// start, as a plain jump does. The press never makes the source play before the summary ends, so `.sourcePlayed`
    /// can't end the hold for it (audit of #6394).
    func testANextChapterOrSkimPressEndsTheHoldSoItsSummaryPlaysOn() {
        var hold = ended()
        hold.note(.listenerNavigated)
        XCTAssertFalse(hold.isHolding)
        XCTAssertTrue(hold.allowsReturnOnItsOwn(sessionId: "s1"), "the summary the listener asked for lands and plays on")
    }

    /// A friend's Margin, a moment or a summary paused at bedtime; the timer runs out; the listener's Play the next
    /// morning resumes that voice. When it ends the source plays on, as before the timer (audit of #6394 on a3f6137).
    func testTheListenersPlayOnAPausedVoiceEndsTheHold() {
        var hold = ended()
        hold.note(.listenerResumed)
        XCTAssertFalse(hold.isHolding)
        XCTAssertTrue(hold.allowsReturnOnItsOwn(sessionId: "s1"), "the voice the listener resumed brings the source back")
    }

    func testArmingANewTimerEndsTheHold() {
        var hold = ended()
        hold.note(.timerArmed)
        XCTAssertTrue(hold.allowsReturnOnItsOwn(sessionId: "s1"))
    }

    func testOpeningAnotherItemEndsTheHold() {
        var hold = ended()
        hold.note(.sessionChanged(to: "s2"))
        XCTAssertFalse(hold.isHolding)
        XCTAssertTrue(hold.allowsReturnOnItsOwn(sessionId: "s1"), "coming back to the first item later is not held either")
    }

    func testClosingTheSessionEndsTheHold() {
        var hold = ended()
        hold.note(.sessionChanged(to: nil))
        XCTAssertTrue(hold.allowsReturnOnItsOwn(sessionId: "s1"))
    }

    func testTheSameSessionReportedAgainKeepsTheHold() {
        var hold = ended()
        hold.note(.sessionChanged(to: "s1"))
        XCTAssertFalse(hold.allowsReturnOnItsOwn(sessionId: "s1"))
    }

    func testAVoiceTheAppStartsOnItsOwnKeepsTheHold() {
        var hold = ended()
        hold.note(.automaticVoiceStarted)
        XCTAssertFalse(hold.allowsReturnOnItsOwn(sessionId: "s1"), "a card's auto-play or a review's next Margin was already under way")
    }

    func testTheHoldBelongsToTheSessionTheTimerEnded() {
        let hold = ended()
        XCTAssertTrue(hold.allowsReturnOnItsOwn(sessionId: "s2"))
    }

    func testATimerEndingWithNoSessionHoldsNothing() {
        let hold = ended(nil)
        XCTAssertFalse(hold.isHolding)
        XCTAssertTrue(hold.allowsReturnOnItsOwn(sessionId: nil))
        XCTAssertTrue(hold.allowsReturnOnItsOwn(sessionId: "s1"))
    }

    func testASecondEndingMovesTheHoldToTheNewSession() {
        var hold = ended("s1")
        hold.note(.timerEnded(sessionId: "s2"))
        XCTAssertTrue(hold.allowsReturnOnItsOwn(sessionId: "s1"))
        XCTAssertFalse(hold.allowsReturnOnItsOwn(sessionId: "s2"))
    }
}
