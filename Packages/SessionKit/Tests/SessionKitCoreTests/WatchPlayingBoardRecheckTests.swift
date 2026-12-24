import XCTest
@testable import SessionKit

/// With the phone in reach, an old "playing" board is asked about again before Record trusts it (#6523). The phone sends
/// a board only when something changes, so a board made long ago may come from a phone app that crashed or was ended
/// while playing. Before the fix a reachable phone's board was trusted at any age: Home kept "On this episode" with its
/// clock running on, and Record aimed the Margin at an extrapolated position.
final class WatchPlayingBoardRecheckTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private let recheck = WatchContract.playingBoardRecheckAfter

    private func playing(_ isPlaying: Bool = true) -> WatchNowPlaying {
        WatchNowPlaying(itemId: "ep", title: "Episode", isPlaying: isPlaying, positionMs: 600_000, positionAt: t0)
    }

    private func model(made: Date, nowPlaying: WatchNowPlaying? = nil, receivedAt: Date) -> WatchSessionModel {
        var model = WatchSessionModel()
        model.apply(WatchBoard(phoneTime: made, nowPlaying: nowPlaying ?? playing()), receivedAt: receivedAt)
        return model
    }

    // MARK: Record's item

    func testRecordDoesNotAimAMarginByAnOldPlayingBoardFromAReachablePhone() {
        // The audit's path: the phone app ended ten minutes into playing; the Watch stayed in reach and heard nothing since.
        let now = t0.addingTimeInterval(600)
        let model = model(made: t0, receivedAt: t0)
        XCTAssertNil(model.nowPlayingForRecord(now: now, phoneReachable: true), "a ten-minute-old playing board is unknown")
        let plan = WatchRecordingPlan.begin(
            target: .episode, nowPlaying: model.nowPlayingForRecord(now: now, phoneReachable: true), phoneNow: model.phoneTime(of: now))
        XCTAssertNil(plan.itemTarget, "no position extrapolated ten minutes past what the phone last said")
        XCTAssertFalse(plan.pausedPhone, "no pause, so no Play sent later to an item nobody was hearing")
    }

    func testAFreshAnswerFromThePhoneIsTrustedAgain() {
        let now = t0.addingTimeInterval(600)
        var model = model(made: t0, receivedAt: t0)
        // The phone answers the Watch's question: still playing, now at 20 minutes.
        let answer = WatchNowPlaying(itemId: "ep", title: "Episode", isPlaying: true, positionMs: 1_200_000, positionAt: now)
        model.apply(WatchBoard(phoneTime: now, nowPlaying: answer), receivedAt: now)
        XCTAssertFalse(model.playingBoardNeedsRecheck(now: now, phoneReachable: true))
        let plan = WatchRecordingPlan.begin(
            target: .episode, nowPlaying: model.nowPlayingForRecord(now: now, phoneReachable: true), phoneNow: model.phoneTime(of: now))
        XCTAssertEqual(plan.itemTarget?.positionMs, 1_200_000)
        XCTAssertTrue(plan.pausedPhone, "pause at Record still holds (#3494)")
    }

    func testAPhoneThatRelaunchedWithNothingPlayingClearsTheItem() {
        let now = t0.addingTimeInterval(600)
        var model = model(made: t0, receivedAt: t0)
        model.apply(WatchBoard(phoneTime: now), receivedAt: now)
        XCTAssertNil(model.nowPlayingForRecord(now: now, phoneReachable: true))
        XCTAssertNil(model.nowPlaying(now: now, phoneReachable: true), "Home drops \"On this episode\" too")
        XCTAssertFalse(model.playingBoardNeedsRecheck(now: now, phoneReachable: true), "nothing left to ask about")
    }

    func testARecentPlayingBoardNeedsNoQuestion() {
        for age in [0, recheck / 2, recheck] {
            let now = t0.addingTimeInterval(age)
            let model = model(made: t0, receivedAt: now)
            XCTAssertFalse(model.playingBoardNeedsRecheck(now: now, phoneReachable: true), "age \(age)")
            XCTAssertEqual(model.nowPlayingForRecord(now: now, phoneReachable: true)?.itemId, "ep", "age \(age)")
        }
    }

    func testAnOldBoardReappliedAtActivationIsJudgedByWhenThePhoneMadeIt() {
        // WatchConnectivity re-applies the last context at activation "now" (#6426); the phone made it an hour ago.
        let now = t0.addingTimeInterval(3_600)
        let model = model(made: t0, receivedAt: now)
        XCTAssertTrue(model.playingBoardNeedsRecheck(now: now, phoneReachable: true))
        XCTAssertNil(model.nowPlayingForRecord(now: now, phoneReachable: true))
    }

    func testTheMeasuredClockOffsetIsUsed() {
        // The Watch runs 120 s ahead: a board stamped t0 was made at t0 + 120 on the Watch's clock, 20 s before now.
        let now = t0.addingTimeInterval(140)
        var model = model(made: t0, receivedAt: now)
        XCTAssertTrue(model.playingBoardNeedsRecheck(now: now, phoneReachable: true), "no offset: 140 s old")
        model.clock = WatchClockStamp(offset: 120, measuredAt: now)
        XCTAssertFalse(model.playingBoardNeedsRecheck(now: now, phoneReachable: true), "20 s old on the Watch's clock")
    }

    // MARK: What is left alone

    func testAPausedBoardIsTrustedWithoutAskingUntilItAgesOut() {
        // A paused item's position does not run on, so a paused board aims the Margin where the phone stopped, with no
        // question to the phone. Past `pausedItemShownFor` the item is gone from the Watch altogether (#6708).
        let now = t0.addingTimeInterval(WatchContract.pausedItemShownFor - 1)
        let model = model(made: t0, nowPlaying: playing(false), receivedAt: t0)
        XCTAssertFalse(model.playingBoardNeedsRecheck(now: now, phoneReachable: true))
        XCTAssertEqual(model.nowPlayingForRecord(now: now, phoneReachable: true)?.positionMs, 600_000)
        let hourLater = t0.addingTimeInterval(3_600)
        XCTAssertFalse(model.playingBoardNeedsRecheck(now: hourLater, phoneReachable: true))
        XCTAssertNil(model.nowPlayingForRecord(now: hourLater, phoneReachable: true), "paused an hour ago: no episode to aim at")
    }

    func testOutOfReachTheBoardsAgeRuleIsUnchanged() {
        // #6426's rule: out of reach, a board up to a minute old stands and an older one is dropped, for Home and Record alike.
        for age in [0, 30, 59, 61, 600, 7_200] as [TimeInterval] {
            let now = t0.addingTimeInterval(age)
            let model = model(made: t0, receivedAt: t0)
            XCTAssertFalse(model.playingBoardNeedsRecheck(now: now, phoneReachable: false), "age \(age)")
            XCTAssertEqual(model.nowPlayingForRecord(now: now, phoneReachable: false), model.nowPlaying(now: now, phoneReachable: false), "age \(age)")
        }
    }

    func testHomeStillTrustsAReachablePhonesBoardWhileTheQuestionIsOut() {
        // Home's buttons do not jump while the Watch asks: they change when the phone's answer arrives (#6478).
        let now = t0.addingTimeInterval(600)
        let model = model(made: t0, receivedAt: t0)
        XCTAssertEqual(model.nowPlaying(now: now, phoneReachable: true)?.itemId, "ep")
    }

    // MARK: How often the Watch asks

    func testTheWatchAsksAtMostOncePerInterval() {
        let now = t0.addingTimeInterval(600)
        let model = model(made: t0, receivedAt: t0)
        XCTAssertTrue(model.playingBoardNeedsRecheck(now: now, phoneReachable: true, lastAskedAt: nil))
        XCTAssertFalse(model.playingBoardNeedsRecheck(now: now, phoneReachable: true, lastAskedAt: now.addingTimeInterval(-10)))
        XCTAssertTrue(model.playingBoardNeedsRecheck(now: now, phoneReachable: true, lastAskedAt: now.addingTimeInterval(-recheck)))
    }
}
