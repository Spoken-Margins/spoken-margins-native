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
        hold.note(.listener(.startedMargin))
        XCTAssertTrue(hold.allowsReturnOnItsOwn(sessionId: "s1"), "the next morning's moment, started from the paused source, returns to it")
    }

    /// Next chapter (or Skim) the next morning: its summary plays from the paused source and must play on at the chapter
    /// start, as a plain jump does. The press never makes the source play before the summary ends, so `.sourcePlayed`
    /// can't end the hold for it (audit of #6394 on 6820cbc).
    func testANextChapterOrSkimPressEndsTheHoldSoItsSummaryPlaysOn() {
        for command in [CompactControlCommand.jumpToChapter, .skimForward, .skimBackward] {
            var hold = ended()
            hold.note(.listener(.command(command, pausesPlayback: false)))
            XCTAssertTrue(hold.allowsReturnOnItsOwn(sessionId: "s1"), "\(command): the summary the listener asked for plays on")
        }
    }

    /// The bedtime pattern (audit of #6394 on a3f6137): the listener pauses a friend's Margin, a moment's voice or a
    /// summary, the timer runs out while it is paused, and Play the next morning resumes the voice, not the source. When
    /// that voice ends, the source comes back.
    func testPlayThatResumesAPausedVoiceOrSummaryEndsTheHold() {
        for act in [SleepTimerSourceHold.ListenerAct.resumedVoice,
                    .command(.play, pausesPlayback: false),
                    .command(.togglePlayPause, pausesPlayback: false)] {
            var hold = ended()
            hold.note(.listener(act))
            XCTAssertTrue(hold.allowsReturnOnItsOwn(sessionId: "s1"), "\(act)")
        }
    }

    /// A pause starts nothing: a half-asleep listener pausing the voice that played on past the timer keeps the source
    /// paused when that voice is later stopped by something the app does.
    func testAPauseKeepsTheHold() {
        for act in [SleepTimerSourceHold.ListenerAct.command(.pause, pausesPlayback: true),
                    .command(.togglePlayPause, pausesPlayback: true)] {
            var hold = ended()
            hold.note(.listener(act))
            XCTAssertFalse(hold.allowsReturnOnItsOwn(sessionId: "s1"), "\(act)")
        }
    }

    /// Every command but a pause ends the hold, so a command added later ends it too rather than being missed.
    func testEveryCommandButAPauseEndsTheHold() {
        for command in CompactControlCommand.allCases where command != .pause {
            var hold = ended()
            hold.note(.listener(.command(command, pausesPlayback: false)))
            XCTAssertTrue(hold.allowsReturnOnItsOwn(sessionId: "s1"), "\(command)")
        }
    }

    /// Return to Source, Skip on a moment's voice, Next Margin, hiding or muting a sounding voice, Margins off, and
    /// dismissing a card are the listener's own returns: none is held.
    func testTheListenersOwnReturnsEndTheHold() {
        for act in [SleepTimerSourceHold.ListenerAct.leftVoice, .stoppedVoice, .dismissedCard, .startedMargin, .armedTimer] {
            var hold = ended()
            hold.note(.listener(act))
            XCTAssertTrue(hold.allowsReturnOnItsOwn(sessionId: "s1"), "\(act)")
        }
    }

    /// A friend's Margin, a moment or a summary paused at bedtime; the timer runs out; the listener's Play the next
    /// morning resumes that voice. When it ends the source plays on, as before the timer (audit of #6394 on a3f6137).
    func testTheListenersPlayOnAPausedVoiceEndsTheHold() {
        var hold = ended()
        hold.note(.listener(.resumedVoice))
        XCTAssertFalse(hold.isHolding)
        XCTAssertTrue(hold.allowsReturnOnItsOwn(sessionId: "s1"), "the voice the listener resumed brings the source back")
    }

    func testArmingANewTimerEndsTheHold() {
        var hold = ended()
        hold.note(.listener(.armedTimer))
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
