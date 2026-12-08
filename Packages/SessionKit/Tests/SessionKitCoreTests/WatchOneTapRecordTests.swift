import XCTest
@testable import SessionKit

/// The watch-face complication's one tap (#5621): which link starts a recording, where it records, and what a second
/// tap does.
final class WatchOneTapRecordTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func item(isPlaying: Bool) -> WatchNowPlaying {
        WatchNowPlaying(itemId: "ep", title: "Episode", isPlaying: isPlaying, positionMs: 60_000, positionAt: t0)
    }

    // MARK: The link

    func testOnlyTheWatchRecordLinkMatches() throws {
        // Literal strings: the live-session and compact-control links live in App/Gate2Shared, which these tests can't see.
        let accepted = ["spokenmargins://watch-record", "SPOKENMARGINS://WATCH-RECORD", "SpokenMargins://Watch-Record", "spokenmargins://watch-record/"]
        for text in accepted {
            XCTAssertTrue(WatchOneTapRecord.matches(try XCTUnwrap(URL(string: text))), text)
        }
        let refused = [
            "spokenmargins://live-session",
            "spokenmargins://live-session?action=mark",
            "spokenmargins://live-session?action=speak",
            "spokenmargins://compact-control?command=play",
            "spokenmargins-legacy://watch-record",
            "spokenmargins://watch-record/extra",
            "spokenmargins://watch-record?action=stop",
            "spokenmargins://watch-record#x",
            "spokenmargins://watch-recordx",
            "spokenmargins:watch-record",
            "https://watch-record",
            "spokenmargins://"
        ]
        for text in refused {
            XCTAssertFalse(WatchOneTapRecord.matches(try XCTUnwrap(URL(string: text))), text)
        }
    }

    func testTheComplicationsLinkIsOneThatMatches() {
        XCTAssertTrue(WatchOneTapRecord.matches(WatchOneTapRecord.url))
        XCTAssertEqual(WatchOneTapRecord.widgetKind, "RecordMargin")
    }

    // MARK: Where it records

    func testTheTargetIsWhatTheListenerIsHearingNow() {
        // The five rows of the Design's table, plus playing with no session.
        XCTAssertEqual(WatchRecordingTarget.forOneTap(nowPlaying: item(isPlaying: true), sessionRuns: true), .episode)
        XCTAssertEqual(WatchRecordingTarget.forOneTap(nowPlaying: item(isPlaying: true), sessionRuns: false), .episode)
        XCTAssertEqual(WatchRecordingTarget.forOneTap(nowPlaying: item(isPlaying: false), sessionRuns: true), .session,
                       "a paused item during a session was paused for the meeting")
        XCTAssertEqual(WatchRecordingTarget.forOneTap(nowPlaying: item(isPlaying: false), sessionRuns: false), .episode)
        XCTAssertEqual(WatchRecordingTarget.forOneTap(nowPlaying: nil, sessionRuns: true), .session)
        XCTAssertEqual(WatchRecordingTarget.forOneTap(nowPlaying: nil, sessionRuns: false), .session,
                       "nothing loaded: the session target, which the phone files into a quick session")
    }

    // MARK: A stale board

    private func model(boardMadeAt phoneTime: Date, appliedAt: Date) -> WatchSessionModel {
        var model = WatchSessionModel()
        model.apply(WatchBoard(phoneTime: phoneTime, nowPlaying: item(isPlaying: true)), receivedAt: appliedAt)
        return model
    }

    func testAnOldBoardReappliedAtLaunchCountsAsNothingPlaying() {
        let now = t0.addingTimeInterval(7_200)
        let old = model(boardMadeAt: t0, appliedAt: now)
        XCTAssertNil(old.nowPlayingForOneTap(now: now, phoneReachable: false), "made two hours ago, though applied just now")
        XCTAssertNotNil(old.nowPlaying(now: now, phoneReachable: false), "Home's rule judges by arrival, unchanged")
    }

    func testAFreshBoardOrAReachablePhoneNamesTheItem() {
        let now = t0.addingTimeInterval(30)
        XCTAssertEqual(model(boardMadeAt: t0, appliedAt: now).nowPlayingForOneTap(now: now, phoneReachable: false)?.itemId, "ep")
        let later = t0.addingTimeInterval(7_200)
        XCTAssertEqual(model(boardMadeAt: t0, appliedAt: later).nowPlayingForOneTap(now: later, phoneReachable: true)?.itemId, "ep",
                       "the phone can be asked, so its board stands")
    }

    func testTheBoardsAgeUsesTheMeasuredClockOffset() {
        // The Watch's clock runs 120 s ahead of the phone's: a board the phone stamped t0 was made at t0 + 120 on the Watch.
        let now = t0.addingTimeInterval(150)
        var ahead = model(boardMadeAt: t0, appliedAt: now)
        XCTAssertNil(ahead.nowPlayingForOneTap(now: now, phoneReachable: false), "no offset: 150 s old")
        ahead.clock = WatchClockStamp(offset: 120, measuredAt: now)
        XCTAssertEqual(ahead.nowPlayingForOneTap(now: now, phoneReachable: false)?.itemId, "ep", "30 s old on the Watch's clock")
    }

    func testNoBoardOrNoItemMeansNothing() {
        XCTAssertNil(WatchSessionModel().nowPlayingForOneTap(now: t0, phoneReachable: true))
        var empty = WatchSessionModel()
        empty.apply(WatchBoard(phoneTime: t0), receivedAt: t0)
        XCTAssertNil(empty.nowPlayingForOneTap(now: t0, phoneReachable: true))
    }

    // MARK: A second tap

    func testASecondTapOnlyShowsTheRecording() {
        XCTAssertEqual(WatchOneTapAction.decide(isRecording: false, isSwitching: false), .start)
        XCTAssertEqual(WatchOneTapAction.decide(isRecording: true, isSwitching: false), .showOnly, "never stops it")
        XCTAssertEqual(WatchOneTapAction.decide(isRecording: false, isSwitching: true), .showOnly, "a start or stop is in flight")
        XCTAssertEqual(WatchOneTapAction.decide(isRecording: true, isSwitching: true), .showOnly)
    }
}

/// The recording screen's level bars (#5621).
final class WatchLevelMeterTests: XCTestCase {
    func testSilenceRestsAndLoudSpeechFills() {
        XCTAssertEqual(WatchLevelMeter.fraction(averagePower: -160), 0)
        XCTAssertEqual(WatchLevelMeter.fraction(averagePower: -50), 0)
        XCTAssertEqual(WatchLevelMeter.fraction(averagePower: -31), 0.5, accuracy: 0.001)
        XCTAssertEqual(WatchLevelMeter.fraction(averagePower: -12), 1)
        XCTAssertEqual(WatchLevelMeter.fraction(averagePower: 0), 1)
        XCTAssertEqual(WatchLevelMeter.fraction(averagePower: .nan), 0)
        XCTAssertEqual(WatchLevelMeter.fraction(averagePower: -.infinity), 0)
    }

    func testTheBarsKeepTheMarksProportions() {
        XCTAssertEqual(WatchLevelMeter.height(bar: 2, fraction: 0), 0.3, accuracy: 0.001, "silence is 30% height")
        XCTAssertEqual(WatchLevelMeter.height(bar: 2, fraction: 1), 1, accuracy: 0.001)
        let loud = (0..<4).map { WatchLevelMeter.height(bar: $0, fraction: 1) }
        XCTAssertEqual(loud[0] / loud[2], 4.8 / 19, accuracy: 0.001)
        XCTAssertEqual(loud[1] / loud[3], 12.0 / 10, accuracy: 0.001)
        XCTAssertEqual(WatchLevelMeter.height(bar: 4, fraction: 1), 0)
    }
}
