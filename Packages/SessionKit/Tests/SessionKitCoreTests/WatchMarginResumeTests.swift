import XCTest
@testable import SessionKit

/// Done on the Watch plays the paused item again (#6695): the Watch marks the Margin, the phone resumes once from its
/// own record of the pause, by whichever lane arrives first, and never when the listener moved or the news is late.
final class WatchMarginResumeTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private typealias Hold = WatchMarginResumeHold
    private typealias Player = WatchMarginResumeHold.Player

    private func player(_ item: String? = "ep", playing: Bool = false, paused: Bool = true, at positionMs: Int? = 60_000,
                        recording: Bool = false) -> Player {
        Player(itemId: item, isPlaying: playing, isPaused: paused, positionMs: positionMs, isRecording: recording)
    }

    /// A 20 s Margin recorded from t0 on the Watch's clock, which runs `offset` seconds ahead of the phone's.
    private func margin(resumes item: String? = "ep", start: Date? = nil, seconds: Double = 20, offset: Double? = nil) -> WatchMarginTransfer {
        WatchMarginTransfer(
            id: "m1", wallStart: start ?? t0, durationMs: Int(seconds * 1_000),
            clock: offset.map { WatchClockStamp(offset: $0, measuredAt: t0) }, resumesItemId: item)
    }

    private func held(at pausedAt: Date? = nil, positionMs: Int? = 60_000, attempts: Int = 0) -> Hold {
        Hold(itemId: "ep", positionMs: positionMs, pausedAt: pausedAt ?? t0.addingTimeInterval(0.4), attempts: attempts)
    }

    // MARK: The hold

    func testAWatchPauseOfAPlayingItemIsHeld() {
        let hold = Hold.afterWatchPause(before: player(playing: true, paused: false, at: 59_600), after: player(), at: t0)
        XCTAssertEqual(hold, Hold(itemId: "ep", positionMs: 60_000, pausedAt: t0))
    }

    func testAWatchPauseThatFoundTheItemPausedHoldsNothing() {
        // Done-when 3: the Watch's board said "playing" but the listener had paused; Done must not start it.
        XCTAssertNil(Hold.afterWatchPause(before: player(), after: player(), at: t0))
        XCTAssertNil(Hold.afterWatchPause(before: player(nil, playing: true, paused: false), after: player(nil), at: t0))
        XCTAssertNil(Hold.afterWatchPause(before: player(playing: true, paused: false), after: player("other"), at: t0),
                     "the item changed under the pause")
        XCTAssertNil(Hold.afterWatchPause(before: player(playing: true, paused: false), after: player(playing: true, paused: false), at: t0),
                     "a pause the player refused")
    }

    func testAPauseWhoseSnapshotSettlesLaterIsStillHeld() {
        // A pause routed through a Margin voice or the skim bridge may not show "paused" in the same turn.
        let hold = Hold.afterWatchPause(before: player(playing: true, paused: false, at: 59_600), after: player(paused: false, at: nil), at: t0)
        XCTAssertEqual(hold, Hold(itemId: "ep", positionMs: 59_600, pausedAt: t0))
    }

    // MARK: The decision

    func testDoneResumesThePausedItemWhenItsNewsArrivesInTime() {
        let end = t0.addingTimeInterval(20)
        XCTAssertEqual(Hold.decide(hold: held(), margin: margin(), player: player(), now: end.addingTimeInterval(1)), .resume)
        XCTAssertEqual(Hold.decide(hold: held(), margin: margin(), player: player(), now: end.addingTimeInterval(Hold.arrivalWindow)), .resume,
                       "a file that crossed to a locked phone in 30 s still resumes")
    }

    func testEveryReasonNotToResume() {
        let now = t0.addingTimeInterval(21)
        let rows: [(String, Hold?, WatchMarginTransfer, Player, Hold.Outcome)] = [
            ("Discard, or the Watch paused nothing", held(), margin(resumes: nil), player(), .notAsked),
            ("no pause carried out on a playing item", nil, margin(), player(), .noHold),
            ("hold for another item", Hold(itemId: "other", positionMs: 60_000, pausedAt: t0), margin(), player(), .notThisMargin),
            ("hold from an earlier pause", held(at: t0.addingTimeInterval(-60)), margin(), player(), .notThisMargin),
            ("listener loaded another item", held(), margin(), player("other"), .otherItem),
            ("listener already pressed Play", held(), margin(), player(playing: true, paused: false), .notPaused),
            ("nothing loaded any more", held(), margin(), player(nil, paused: false, at: nil), .otherItem),
            ("listener skipped and is paused elsewhere", held(), margin(), player(at: 75_000), .moved),
            ("listener skipped back", held(), margin(), player(at: 45_000), .moved),
            ("a Margin records on the phone", held(), margin(), player(recording: true), .recording),
            ("resumed and refused twice already", held(attempts: Hold.maxAttempts), margin(), player(), .attemptsUsed),
        ]
        for (name, hold, margin, player, expected) in rows {
            XCTAssertEqual(Hold.decide(hold: hold, margin: margin, player: player, now: now), expected, name)
        }
        XCTAssertEqual(Hold.decide(hold: held(), margin: margin(), player: player(), now: t0.addingTimeInterval(20 + Hold.arrivalWindow + 1)),
                       .late, "a start minutes later would surprise someone who has moved on")
    }

    func testALateCopyOfAnEarlierMarginLeavesTheCurrentHold() {
        // Audit on abea1b5: Margin A's file reached the phone after Margin B had paused the item again. A's answer must not
        // end B's hold, or Done on B resumes nothing.
        let earlier = margin(start: t0.addingTimeInterval(-120))
        let holdForNext = held()
        let outcome = Hold.decide(hold: holdForNext, margin: earlier, player: player(), now: t0.addingTimeInterval(5))
        XCTAssertEqual(outcome, .notThisMargin)
        XCTAssertFalse(outcome.spendsHold)
        XCTAssertEqual(Hold.decide(hold: holdForNext, margin: margin(), player: player(), now: t0.addingTimeInterval(25)), .resume)
        XCTAssertFalse(Hold.decide(hold: holdForNext, margin: margin(resumes: "other"), player: player(), now: t0).spendsHold,
                       "a Margin that paused another item")
        XCTAssertFalse(Hold.decide(hold: holdForNext, margin: margin(resumes: nil), player: player(), now: t0).spendsHold)
        XCTAssertFalse(Hold.decide(hold: nil, margin: margin(), player: player(), now: t0).spendsHold)
    }

    func testAnAnswerAboutThisMarginSpendsTheHold() {
        // The other lane's copy must find nothing once this Margin's news was answered.
        for (p, now) in [(player(playing: true, paused: false), t0.addingTimeInterval(25)), (player(at: 90_000), t0.addingTimeInterval(25)),
                         (player(recording: true), t0.addingTimeInterval(25)), (player("other"), t0.addingTimeInterval(25)),
                         (player(), t0.addingTimeInterval(120))] {
            XCTAssertTrue(Hold.decide(hold: held(), margin: margin(), player: p, now: now).spendsHold)
        }
        XCTAssertTrue(Hold.decide(hold: held(attempts: Hold.maxAttempts), margin: margin(), player: player(), now: t0.addingTimeInterval(25))
            .spendsHold)
    }

    func testPlaceSlackAllowsTheEngineSettlingButNotASkip() {
        let now = t0.addingTimeInterval(21)
        XCTAssertEqual(Hold.decide(hold: held(), margin: margin(), player: player(at: 61_500), now: now), .resume)
        XCTAssertEqual(Hold.decide(hold: held(), margin: margin(), player: player(at: 62_001), now: now), .moved)
    }

    func testTextReadAloudHasNoMediaTimeAndStillResumes() {
        let now = t0.addingTimeInterval(21)
        XCTAssertEqual(Hold.decide(hold: held(positionMs: nil), margin: margin(), player: player(at: nil), now: now), .resume)
        XCTAssertEqual(Hold.decide(hold: held(positionMs: nil), margin: margin(), player: player(at: 3_000), now: now), .moved,
                       "a media item now where text was is not the same place")
    }

    func testTheWatchClockOffsetIsTakenOff() {
        // The Watch runs 5 s ahead: its t0+5 is the phone's t0, when the phone paused.
        let ahead = margin(start: t0.addingTimeInterval(5), offset: 5)
        XCTAssertEqual(ahead.phoneStart, t0)
        XCTAssertEqual(ahead.phoneEnd, t0.addingTimeInterval(20))
        XCTAssertEqual(Hold.decide(hold: held(at: t0), margin: ahead, player: player(), now: t0.addingTimeInterval(21)), .resume)
        XCTAssertEqual(Hold.decide(hold: held(at: t0), margin: ahead, player: player(), now: t0.addingTimeInterval(20 + Hold.arrivalWindow + 1)),
                       .late)
    }

    func testALongMarginStillResumesOnItsEndNotItsStart() {
        let tenMinutes = margin(seconds: 600)
        XCTAssertEqual(Hold.decide(hold: held(), margin: tenMinutes, player: player(), now: t0.addingTimeInterval(605)), .resume)
    }

    // MARK: The Watch's side

    func testDoneMarksTheItemTheWatchPausedAndNothingElse() {
        let playing = WatchNowPlaying(itemId: "ep", title: "Episode", isPlaying: true, positionMs: 60_000, positionAt: t0)
        var paused = playing
        paused.isPlaying = false
        let plan = WatchRecordingPlan.begin(target: .episode, nowPlaying: playing, phoneNow: t0)
        XCTAssertEqual(plan.resumeItemOnDone(nowPlaying: paused), "ep")
        XCTAssertEqual(plan.resumeItemOnDone(nowPlaying: nil), "ep", "a board out of reach still marks it; the phone checks")
        var other = paused
        other.itemId = "next"
        XCTAssertNil(plan.resumeItemOnDone(nowPlaying: other), "the listener moved on to another item")
        XCTAssertNil(WatchRecordingPlan.begin(target: .session, nowPlaying: paused, phoneNow: t0).resumeItemOnDone(nowPlaying: paused),
                     "already paused before Record: Done starts nothing")
        XCTAssertNil(WatchRecordingPlan.begin(target: .session, nowPlaying: nil, phoneNow: t0).resumeItemOnDone(nowPlaying: nil))
    }

    // MARK: The contract

    func testTheMarkTravelsInTheFilesMetadataAndTheDetailsAndIsOptional() throws {
        let marked = margin()
        XCTAssertEqual(WatchMarginTransfer(metadata: marked.metadata)?.resumesItemId, "ep")
        let data = try WatchContractCoding.encoder.encode(marked)
        XCTAssertEqual(try WatchContractCoding.decoder.decode(WatchMarginTransfer.self, from: data).resumesItemId, "ep")

        let unmarked = margin(resumes: nil)
        XCTAssertNil(unmarked.metadata[WatchMarginTransfer.Key.resumesItemId], "an older phone sees exactly what it saw before")
        XCTAssertFalse(String(decoding: try WatchContractCoding.encoder.encode(unmarked), as: UTF8.self).contains("resumesItemId"))
        // What a Watch build before #6695 sent, and a blank mark, read as no mark.
        var older = marked.metadata
        older.removeValue(forKey: WatchMarginTransfer.Key.resumesItemId)
        XCTAssertNil(WatchMarginTransfer(metadata: older)?.resumesItemId)
        older[WatchMarginTransfer.Key.resumesItemId] = "  "
        XCTAssertNil(WatchMarginTransfer(metadata: older)?.resumesItemId)
        let legacyJSON = #"{"id":"m1","wallStart":1800000000,"durationMs":20000}"#
        XCTAssertNil(try WatchContractCoding.decoder.decode(WatchMarginTransfer.self, from: Data(legacyJSON.utf8)).resumesItemId)
    }
}
