import XCTest
@testable import SessionKit

/// A board's age is when the phone made it, never when the Watch applied it (#6426). WatchConnectivity re-delivers the
/// last application context at every activation, so after a cold start away from the phone a board made hours ago is
/// applied "now". Every reader of the board's age (Home's item, the "as of" line, the end of a session the phone ended)
/// must judge it by `WatchBoard.phoneTime`, on the Watch's clock when an offset was measured.
final class WatchBoardAgeTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private let twoHours: TimeInterval = 7_200

    private func playing() -> WatchNowPlaying {
        WatchNowPlaying(itemId: "ep", title: "Episode", isPlaying: true, positionMs: 600_000, positionAt: t0)
    }

    private func phoneMeeting() -> WatchSessionInfo {
        WatchSessionInfo(id: "live-p", kind: .meeting, title: "Budget meeting", owner: .phone, startedAt: t0, startPositionMs: 0)
    }

    // MARK: Home's item and the Margin "On this episode"

    func testHomeShowsNoItemFromAnOldBoardReappliedAtLaunch() {
        let now = t0.addingTimeInterval(twoHours)
        var model = WatchSessionModel()
        model.apply(WatchBoard(phoneTime: t0, nowPlaying: playing()), receivedAt: now)
        XCTAssertNil(model.nowPlaying(now: now, phoneReachable: false), "made two hours ago, though applied just now")
        XCTAssertEqual(model.nowPlaying(now: now, phoneReachable: true)?.itemId, "ep", "the phone can be asked, so its board stands")
    }

    func testAFreshBoardThatArrivedLateStillShowsTheItem() {
        let made = t0.addingTimeInterval(twoHours - 30)
        let now = t0.addingTimeInterval(twoHours)
        var model = WatchSessionModel()
        model.apply(WatchBoard(phoneTime: made, nowPlaying: playing()), receivedAt: now)
        XCTAssertEqual(model.nowPlaying(now: now, phoneReachable: false)?.itemId, "ep")
    }

    func testHomeUsesTheMeasuredClockOffset() {
        // The Watch runs 120 s ahead: a board the phone stamped t0 was made at t0 + 120 on the Watch's clock.
        let now = t0.addingTimeInterval(150)
        var model = WatchSessionModel()
        model.apply(WatchBoard(phoneTime: t0, nowPlaying: playing()), receivedAt: now)
        XCTAssertNil(model.nowPlaying(now: now, phoneReachable: false), "no offset: 150 s old")
        model.clock = WatchClockStamp(offset: 120, measuredAt: now)
        XCTAssertEqual(model.nowPlaying(now: now, phoneReachable: false)?.itemId, "ep", "30 s old on the Watch's clock")
    }

    func testHomeAndTheComplicationJudgeTheSameBoardAlike() {
        for (made, applied) in [(0.0, 0.0), (0, 30), (0, 61), (0, twoHours), (twoHours - 59, twoHours), (twoHours - 61, twoHours)] {
            var model = WatchSessionModel()
            model.apply(WatchBoard(phoneTime: t0.addingTimeInterval(made), nowPlaying: playing()), receivedAt: t0.addingTimeInterval(applied))
            let now = t0.addingTimeInterval(applied)
            XCTAssertEqual(model.nowPlaying(now: now, phoneReachable: false), model.nowPlayingForOneTap(now: now, phoneReachable: false),
                           "made \(made), applied \(applied)")
        }
    }

    func testAMarginOnAnOldBoardIsNotAimedAtTheEpisodesEnd() {
        // The audit's path: the stale board moved the old position on by two hours, and the phone clamped it to the end.
        let now = t0.addingTimeInterval(twoHours)
        var model = WatchSessionModel()
        model.apply(WatchBoard(phoneTime: t0, nowPlaying: playing()), receivedAt: now)
        let plan = WatchRecordingPlan.begin(
            target: .episode, nowPlaying: model.nowPlaying(now: now, phoneReachable: false), phoneNow: model.phoneTime(of: now))
        XCTAssertNil(plan.itemTarget, "no item position guessed from a two-hour-old board")
        XCTAssertFalse(plan.pausedPhone, "nothing to pause on a phone that isn't playing")
    }

    // MARK: The "as of" line

    func testAnOldRunningBoardReappliedAtLaunchSaysAsOfWhenThePhoneMadeIt() {
        let now = t0.addingTimeInterval(3_600)
        var model = WatchSessionModel()
        model.apply(WatchBoard(running: phoneMeeting(), phoneTime: t0), receivedAt: now)
        let home = model.home(now: now, phoneReachable: false)
        XCTAssertEqual(home.place, .onPhone)
        XCTAssertEqual(home.asOf, t0, "an hour old by the phone's stamp, though applied just now")
        XCTAssertNil(model.home(now: now, phoneReachable: true).asOf, "reachable: no as-of")
    }

    func testTheAsOfTimeIsOnTheWatchsClock() {
        var model = WatchSessionModel()
        model.clock = WatchClockStamp(offset: 120, measuredAt: t0)
        let now = t0.addingTimeInterval(3_600)
        model.apply(WatchBoard(running: phoneMeeting(), phoneTime: t0), receivedAt: now)
        XCTAssertEqual(model.home(now: now, phoneReachable: false).asOf, t0.addingTimeInterval(120))
        XCTAssertNil(model.home(now: t0.addingTimeInterval(170), phoneReachable: false).asOf, "50 s old on the Watch's clock")
    }

    // MARK: A session the phone ended

    func testAWatchSessionEndedByAnOldBoardEndsWhenThePhoneMadeIt() throws {
        var model = WatchSessionModel()
        _ = model.start(kind: .other, id: "live-w", now: t0)
        let note = "Other ended at 10:20, when you started Budget meeting on iPhone"
        let made = t0.addingTimeInterval(60)
        let now = t0.addingTimeInterval(3_600)
        model.apply(WatchBoard(endNotes: ["live-w": note], phoneTime: made), receivedAt: now)
        XCTAssertEqual(model.endNote, note)
        XCTAssertEqual(try XCTUnwrap(model.lastEnded).endedAt, made, "ended no later than the board saying so was made")
        XCTAssertNil(model.resumable(now: now), "the ten-minute Resume ran out long ago")
    }
}
