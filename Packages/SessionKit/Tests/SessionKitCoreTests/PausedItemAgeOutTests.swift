import XCTest
@testable import SessionKit

/// The owner stopped an episode with a minute of ads left and left the app: its paused Live Activity stayed, and the Watch
/// kept "On this episode" for it with the phone in reach, one tap from a Margin he never meant (#6708). A paused item now
/// goes from both after five minutes; a pause an interruption caused (a call) keeps the card thirty.
final class PausedItemAgeOutTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func paused(at time: Date) -> WatchNowPlaying {
        WatchNowPlaying(itemId: "ep", title: "Episode", isPlaying: false, positionMs: 3_000_000, positionAt: time)
    }

    private func model(board nowPlaying: WatchNowPlaying, madeAt: Date, appliedAt: Date) -> WatchSessionModel {
        var model = WatchSessionModel()
        model.apply(WatchBoard(phoneTime: madeAt, nowPlaying: nowPlaying), receivedAt: appliedAt)
        return model
    }

    // MARK: The Watch

    func testAPausedItemLeavesTheWatchAfterFiveMinutesEvenWithThePhoneInReach() {
        let limit = WatchContract.pausedItemShownFor
        XCTAssertEqual(limit, 5 * 60)
        let model = model(board: paused(at: t0), madeAt: t0, appliedAt: t0)
        XCTAssertEqual(model.nowPlaying(now: t0.addingTimeInterval(limit), phoneReachable: true)?.itemId, "ep",
                       "a short pause keeps the item")
        XCTAssertNil(model.nowPlaying(now: t0.addingTimeInterval(limit + 1), phoneReachable: true),
                     "the phone was paused five minutes ago and is in reach: still no On this episode")
    }

    func testTheComplicationTapAndRecordDropItToo() {
        let later = t0.addingTimeInterval(WatchContract.pausedItemShownFor + 60)
        let model = model(board: paused(at: t0), madeAt: t0, appliedAt: t0)
        XCTAssertNil(model.nowPlayingForOneTap(now: later, phoneReachable: true))
        XCTAssertNil(model.nowPlayingForRecord(now: later, phoneReachable: true))
        XCTAssertEqual(WatchRecordingTarget.forOneTap(nowPlaying: model.nowPlayingForOneTap(now: later, phoneReachable: true), sessionRuns: false),
                       .session, "the tap no longer lands on the episode the listener left")
    }

    func testAPlayingItemNeverAgesOutThisWay() {
        let playing = WatchNowPlaying(itemId: "ep", title: "Episode", isPlaying: true, positionMs: 0, positionAt: t0)
        let model = model(board: playing, madeAt: t0, appliedAt: t0)
        XCTAssertEqual(model.nowPlaying(now: t0.addingTimeInterval(3_600), phoneReachable: true)?.itemId, "ep",
                       "an hour of playback: the phone in reach still names it (#6523 asks again before Record)")
    }

    func testTheAgeRunsFromThePauseNotFromABoardSentAgainLater() {
        // The phone sends the board again for other reasons (a session starts) with the same paused item on it.
        let resentAt = t0.addingTimeInterval(WatchContract.pausedItemShownFor)
        let model = model(board: paused(at: t0), madeAt: resentAt, appliedAt: resentAt)
        XCTAssertNil(model.nowPlaying(now: resentAt.addingTimeInterval(2), phoneReachable: true))
    }

    func testTheAgeUsesThePhonesClock() {
        // The Watch runs 120 s ahead: the phone paused at t0, which is t0 + 120 on the Watch.
        var model = model(board: paused(at: t0), madeAt: t0, appliedAt: t0)
        model.clock = WatchClockStamp(offset: 120, measuredAt: t0)
        let watchNow = t0.addingTimeInterval(120 + WatchContract.pausedItemShownFor - 1)
        XCTAssertEqual(model.nowPlaying(now: watchNow, phoneReachable: true)?.itemId, "ep")
        XCTAssertNil(model.nowPlaying(now: watchNow.addingTimeInterval(2), phoneReachable: true))
    }

    func testAPauseFromTheWatchStartsTheClockThenAndPlayBringsItBack() {
        let playing = WatchNowPlaying(itemId: "ep", title: "Episode", isPlaying: true, positionMs: 0, positionAt: t0)
        var model = model(board: playing, madeAt: t0, appliedAt: t0)
        let pausedAt = t0.addingTimeInterval(600)
        model.noteTransport(.pause, now: pausedAt)
        XCTAssertNotNil(model.nowPlaying(now: pausedAt.addingTimeInterval(60), phoneReachable: true))
        XCTAssertNil(model.nowPlaying(now: pausedAt.addingTimeInterval(WatchContract.pausedItemShownFor + 1), phoneReachable: true))
        // Play on the phone: its next board brings the item back.
        let resumed = pausedAt.addingTimeInterval(3_600)
        model.apply(WatchBoard(phoneTime: resumed, nowPlaying: WatchNowPlaying(
            itemId: "ep", title: "Episode", isPlaying: true, positionMs: 600_000, positionAt: resumed)), receivedAt: resumed)
        XCTAssertEqual(model.nowPlaying(now: resumed.addingTimeInterval(1), phoneReachable: true)?.itemId, "ep")
    }

    func testDoneAfterALongWatchMarginStillPlaysThePausedItem() {
        // #6695: a Margin longer than five minutes. The Watch no longer names the item, but Done still plays it again.
        let playing = WatchNowPlaying(itemId: "ep", title: "Episode", isPlaying: true, positionMs: 0, positionAt: t0)
        var model = model(board: playing, madeAt: t0, appliedAt: t0)
        let plan = WatchRecordingPlan.begin(target: .episode, nowPlaying: model.nowPlaying(now: t0, phoneReachable: true), phoneNow: t0)
        model.noteTransport(.pause, now: t0)
        let done = t0.addingTimeInterval(WatchContract.pausedItemShownFor + 120)
        let current = model.nowPlaying(now: done, phoneReachable: true)
        XCTAssertNil(current)
        XCTAssertEqual(plan.resumeOnEnd(nowPlaying: current), .play)
        XCTAssertEqual(plan.resumeItemOnDone(nowPlaying: current), "ep")
    }

    // MARK: The phone's card and the Watch go together

    func testThePhoneCardAndTheWatchUseTheSameTime() {
        XCTAssertEqual(LiveActivityLifecycle.pausedIdleLimit, WatchContract.pausedItemShownFor)
        XCTAssertEqual(LiveActivityLifecycle.pausedIdleLimit, 5 * 60)
        XCTAssertEqual(LiveActivityLifecycle.interruptedPauseLimit, 30 * 60, "a call keeps the card it always kept (#3321)")
    }

    func testTheListenersPauseEndsTheCardAfterFiveMinutes() {
        var lifecycle = LiveActivityLifecycle()
        _ = lifecycle.observe(sessionId: "s1", isListening: true, isPaused: false, now: t0)
        let pausedAt = t0.addingTimeInterval(1)
        XCTAssertEqual(lifecycle.observe(sessionId: "s1", isListening: false, isPaused: true, now: pausedAt),
                       .show(staleDate: pausedAt.addingTimeInterval(5 * 60)))
        XCTAssertEqual(lifecycle.observe(sessionId: "s1", isListening: false, isPaused: true, now: pausedAt.addingTimeInterval(5 * 60)),
                       .end(.idleLimit))
    }

    func testALockedPauseHandsIOSTheFiveMinuteDeadline() {
        // The listener paused and left the app: iOS removes the card even though the app never runs again (#193).
        var lifecycle = LiveActivityLifecycle()
        _ = lifecycle.observe(sessionId: "s1", isListening: true, isPaused: false, now: t0)
        _ = lifecycle.observe(sessionId: "s1", isListening: false, isPaused: true, now: t0)
        let grace = lifecycle.scheduleHandOff(appInBackground: true, now: t0)!
        XCTAssertEqual(lifecycle.handOffIfDue(appInBackground: true, now: grace), t0.addingTimeInterval(5 * 60))
    }

    func testAPauseAPhoneCallCausedKeepsTheCardThirtyMinutes() {
        var lifecycle = LiveActivityLifecycle()
        _ = lifecycle.observe(sessionId: "s1", isListening: true, isPaused: false, now: t0)
        lifecycle.audioInterruptionBegan()
        let pausedAt = t0.addingTimeInterval(1)
        XCTAssertEqual(lifecycle.observe(sessionId: "s1", isListening: false, isPaused: true, now: pausedAt),
                       .show(staleDate: pausedAt.addingTimeInterval(30 * 60)))
        XCTAssertEqual(lifecycle.observe(sessionId: "s1", isListening: false, isPaused: true, now: pausedAt.addingTimeInterval(10 * 60)),
                       .show(staleDate: pausedAt.addingTimeInterval(30 * 60)), "still there after a ten-minute call")
        // Resuming and pausing by hand afterwards is the listener's pause again: five minutes.
        _ = lifecycle.observe(sessionId: "s1", isListening: true, isPaused: false, now: pausedAt.addingTimeInterval(11 * 60))
        let second = pausedAt.addingTimeInterval(12 * 60)
        XCTAssertEqual(lifecycle.observe(sessionId: "s1", isListening: false, isPaused: true, now: second),
                       .show(staleDate: second.addingTimeInterval(5 * 60)))
    }

    func testAnInterruptionThatPausedNothingLeavesTheNextPauseAtFiveMinutes() {
        var lifecycle = LiveActivityLifecycle()
        _ = lifecycle.observe(sessionId: "s1", isListening: true, isPaused: false, now: t0)
        lifecycle.audioInterruptionBegan()
        XCTAssertNil(lifecycle.audioInterruptionEnded(.audioMayStart))
        _ = lifecycle.observe(sessionId: "s1", isListening: true, isPaused: false, now: t0.addingTimeInterval(5))
        let pausedAt = t0.addingTimeInterval(60)
        XCTAssertEqual(lifecycle.observe(sessionId: "s1", isListening: false, isPaused: true, now: pausedAt),
                       .show(staleDate: pausedAt.addingTimeInterval(5 * 60)))
        XCTAssertNotNil(lifecycle.scheduleHandOff(appInBackground: true, now: pausedAt), "the listener's pause hands off again")
    }
}
