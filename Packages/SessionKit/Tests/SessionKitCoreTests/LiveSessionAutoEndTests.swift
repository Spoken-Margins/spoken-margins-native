import Foundation
import XCTest
@testable import SessionKit

/// #5628: a live session nobody ended ends itself 8 hours after its start, at its last Margin, and says so. Every test
/// fixes the time; none waits on the clock.
final class LiveSessionAutoEndTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private let hour: TimeInterval = 60 * 60
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "live-auto-end-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func session(id: String = "live", marginsAt offsets: [TimeInterval] = [], kind: ElsewhereKind = .other) -> LiveSession {
        var session = LiveSession(id: id, kind: kind, title: "Week 6, Kant", startedAt: t0)
        for (index, offset) in offsets.enumerated() {
            session.add(session.margin(id: "\(id)-m\(index)", text: "Margin \(index)", markedAt: t0.addingTimeInterval(offset)))
        }
        return session
    }

    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Date
        init(_ value: Date) { self.value = value }
        var now: Date {
            get { lock.withLock { value } }
            set { lock.withLock { value = newValue } }
        }
    }

    // MARK: The rule

    func testTheRuleAcrossItsNeighbours() {
        struct Row {
            var name: String
            var session: LiveSession
            var now: TimeInterval
            var endsAt: TimeInterval?
        }
        var quick = session(marginsAt: [60])
        quick.isQuick = true
        var tapped = session(marginsAt: [60])
        tapped.endedAt = t0.addingTimeInterval(600)
        var watch = tapped
        watch.endReason = LiveSessionWatchSessions.EndReason.watch.rawValue
        var replaced = tapped
        replaced.endReason = LiveSessionWatchSessions.EndReason.replaced.rawValue
        var saved = session(marginsAt: [60])
        saved.savedItemId = "item"
        var stated = session(marginsAt: [60])
        stated.statedStartedAt = t0.addingTimeInterval(-3 * hour)
        let rows: [Row] = [
            Row(name: "7 h 59 m: still running", session: session(marginsAt: [60]), now: 8 * hour - 60, endsAt: nil),
            Row(name: "8 h: ends at its last Margin", session: session(marginsAt: [60, 7_200]), now: 8 * hour, endsAt: 7_200),
            Row(name: "3 days: ends at its last Margin", session: session(marginsAt: [60, 7_200]), now: 72 * hour, endsAt: 7_200),
            Row(name: "no Margins: ends at its start", session: session(), now: 9 * hour, endsAt: 0),
            Row(name: "quick sessions keep their own rule", session: quick, now: 9 * hour, endsAt: nil),
            Row(name: "ended by a tap: untouched", session: tapped, now: 9 * hour, endsAt: nil),
            Row(name: "ended on the Watch: untouched", session: watch, now: 9 * hour, endsAt: nil),
            Row(name: "replaced: untouched", session: replaced, now: 9 * hour, endsAt: nil),
            Row(name: "saved: untouched", session: saved, now: 9 * hour, endsAt: nil),
            Row(name: "clock set backward: nothing ends", session: session(marginsAt: [60]), now: -2 * hour, endsAt: nil),
            Row(name: "a book session ends the same way", session: session(marginsAt: [60], kind: .audiobook), now: 9 * hour, endsAt: 60),
            Row(name: "a stated earlier start doesn't move the 8 hours", session: stated, now: 6 * hour, endsAt: nil),
        ]
        for row in rows {
            let ended = LiveSessionAutoEnd.apply(row.session, now: t0.addingTimeInterval(row.now))
            guard let endsAt = row.endsAt else {
                XCTAssertNil(ended, row.name)
                continue
            }
            XCTAssertEqual(ended?.endedAt, t0.addingTimeInterval(endsAt), row.name)
            XCTAssertEqual(ended?.endReason, "auto", row.name)
            XCTAssertNil(ended?.endTappedAt, "nobody tapped anything: \(row.name)")
            XCTAssertEqual(ended?.kind, row.session.kind, row.name)
            XCTAssertEqual(ended?.title, row.session.title, row.name)
            XCTAssertEqual(ended?.margins.compactMap(\.filingNote), [], row.name)
        }
    }

    func testMarginsFiledAfterTheEightHoursAreNotedAndDontMoveTheEnd() throws {
        // A build before this one let Siri keep filing into a forgotten session.
        let ended = try XCTUnwrap(LiveSessionAutoEnd.apply(session(marginsAt: [60, 9 * hour]), now: t0.addingTimeInterval(10 * hour)))
        XCTAssertEqual(ended.endedAt, t0.addingTimeInterval(60))
        XCTAssertEqual(ended.margins.map(\.filingNote), [nil, LiveSessionFiling.afterEndNote])
    }

    func testSettleMovesTheEndToALateMarginTakenInsideTheEightHours() throws {
        var ended = try XCTUnwrap(LiveSessionAutoEnd.apply(session(marginsAt: [60]), now: t0.addingTimeInterval(9 * hour)))
        var late = ended.margin(id: "late", text: "From the Watch", markedAt: t0.addingTimeInterval(7 * hour))
        late.filingNote = LiveSessionFiling.afterEndNote
        ended.add(late)
        LiveSessionAutoEnd.settle(&ended)
        XCTAssertEqual(ended.endedAt, t0.addingTimeInterval(7 * hour))
        XCTAssertEqual(ended.margins.map(\.filingNote), [nil, nil], "inside the 8 hours it is part of the session")
    }

    func testAnAutomaticEndOffersNoResumeAnywhere() throws {
        let ended = try XCTUnwrap(LiveSessionAutoEnd.apply(session(marginsAt: [60]), now: t0.addingTimeInterval(8 * hour)))
        let sessions = [ended.id: ended]
        XCTAssertNil(LiveSessionWatchSessions.resumableUntil(id: ended.id, sessions: sessions))
        XCTAssertNil(LiveSessionWatchSessions.resume(id: ended.id, at: t0.addingTimeInterval(60 + 30), sessions: sessions))
        XCTAssertNil(LiveSessionEndedActivity.plan(for: ended, now: t0.addingTimeInterval(61)))
        let board = LiveSessionWatchSessions.board(sessions: [ended], now: t0.addingTimeInterval(61))
        XCTAssertNil(board.running)
        XCTAssertNil(board.recentlyEnded)
    }

    func testAnAutoEndedSessionReadsBackFromJSON() throws {
        let ended = try XCTUnwrap(LiveSessionAutoEnd.apply(session(marginsAt: [60]), now: t0.addingTimeInterval(8 * hour)))
        let data = try JSONEncoder().encode(ended)
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains(#""endReason":"auto""#))
        let decoded = try JSONDecoder().decode(LiveSession.self, from: data)
        XCTAssertEqual(decoded, ended)
        XCTAssertTrue(LiveSessionAutoEnd.endedAutomatically(decoded))
    }

    // MARK: The words

    func testTheWordsSayItEndedAutomatically() throws {
        var ended = try XCTUnwrap(LiveSessionAutoEnd.apply(session(marginsAt: [60, 2 * hour + 43 * 60]), now: t0.addingTimeInterval(9 * hour)))
        let utc = try XCTUnwrap(TimeZone(identifier: "UTC"))
        // t0 is 08:00 UTC; the last Margin 10:43.
        XCTAssertEqual(
            LiveSessionBegunMargin.endedLine(for: ended, timeZone: utc),
            "This session ended automatically at \(WatchContractFormat.timeOfDay(t0.addingTimeInterval(2 * hour + 43 * 60), timeZone: utc)). Saving still adds this Margin to it."
        )
        XCTAssertTrue(LiveSessionText.notes(ended).text.hasPrefix("Live session. Ended automatically."), LiveSessionText.notes(ended).text)
        let markdown = LiveSessionMarkdown.render(LiveSessionRecord(itemId: "item", session: ended, transcript: nil, placed: []), timeZone: utc)
        XCTAssertTrue(markdown.contains("\n- Ended: automatically\n"), markdown)
        XCTAssertTrue(markdown.contains("- Kind: Lecture, video or something else"), markdown)
        XCTAssertTrue(OutsideBookWords.blockHeading(ended, timeZone: utc).hasSuffix(" Ended automatically."))

        ended.title = ""
        XCTAssertTrue(LiveSessionMarkdown.render(LiveSessionRecord(itemId: "item", session: ended, transcript: nil, placed: []), timeZone: utc)
            .hasPrefix("# Live session\n"))
        var tapped = session(marginsAt: [60])
        tapped.endedAt = t0.addingTimeInterval(120)
        XCTAssertFalse(LiveSessionText.notes(tapped).text.contains("automatically"))
        XCTAssertFalse(OutsideBookWords.blockHeading(tapped, timeZone: utc).contains("automatically"))
    }

    func testTheFinishCardShowsTheLastMarginWhereItEnded() throws {
        let ended = try XCTUnwrap(LiveSessionAutoEnd.apply(session(marginsAt: [60, 2 * hour, 9 * hour]), now: t0.addingTimeInterval(10 * hour)))
        let last = try XCTUnwrap(LiveSessionAutoEndWords.lastMargin(of: ended))
        XCTAssertEqual(last.markedAt, t0.addingTimeInterval(2 * hour), "the Margin after the 8 hours is not where it ended")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let locale = Locale(identifier: "en_US")
        let today = LiveSessionAutoEndWords.endedHere(last, now: t0.addingTimeInterval(3 * hour), calendar: calendar, locale: locale)
        XCTAssertTrue(today.hasPrefix("Ended here · 10:00"), today)
        XCTAssertFalse(today.contains("Jan"), today)
        let later = LiveSessionAutoEndWords.endedHere(last, now: t0.addingTimeInterval(48 * hour), calendar: calendar, locale: locale)
        XCTAssertTrue(later.contains("Jan 15"), later)
        XCTAssertNil(LiveSessionAutoEndWords.lastMargin(of: try XCTUnwrap(LiveSessionAutoEnd.apply(session(), now: t0.addingTimeInterval(9 * hour)))))
    }

    func testTheDeskClockOffsetReadsOnlyASaneNumberOfHours() {
        let key = LiveSessionClockOverride.environmentKey
        XCTAssertNil(LiveSessionClockOverride.offset(environment: [:], arguments: []))
        XCTAssertEqual(LiveSessionClockOverride.offset(environment: [key: "9"], arguments: []), 9 * hour)
        XCTAssertEqual(LiveSessionClockOverride.offset(environment: [key: " 8.5 "], arguments: []), 8.5 * hour)
        XCTAssertEqual(LiveSessionClockOverride.offset(environment: [key: "9"], arguments: ["--live-session-clock-offset-hours=10"]), 10 * hour,
                       "the argument wins")
        for bad in ["", "nine", "-9", "0", "nan", "inf", "100000"] {
            XCTAssertNil(LiveSessionClockOverride.offset(environment: [key: bad], arguments: []), bad)
        }
        #if DEBUG
        let moved = LiveSessionClockOverride.appClock(environment: [key: "9"], arguments: [])()
        XCTAssertEqual(moved.timeIntervalSinceNow, 9 * hour, accuracy: 60)
        #endif
        XCTAssertEqual(LiveSessionClockOverride.appClock(environment: [:], arguments: [])().timeIntervalSinceNow, 0, accuracy: 60)
    }

    // MARK: The worker

    func testEveryReadSeesTheSessionEndedAndTheFilesAgree() async throws {
        let clock = Clock(t0.addingTimeInterval(hour))
        let worker = LiveSessionFileWorker(clock: { clock.now }, root: root)
        try await worker.save(session(marginsAt: [60, 7_200]), generation: 1)
        let running = await worker.runningSession()
        XCTAssertEqual(running?.id, "live")

        // The cached store crosses the 8 hours with no reload.
        clock.now = t0.addingTimeInterval(9 * hour)
        let afterwards = await worker.runningSession()
        XCTAssertNil(afterwards)
        let stored = await worker.session(id: "live")
        XCTAssertEqual(stored?.endedAt, t0.addingTimeInterval(7_200))
        XCTAssertEqual(stored?.endReason, "auto")
        let rows = await worker.summaries()
        XCTAssertEqual(rows.map(\.isRunning), [false])
        XCTAssertEqual(rows.map(\.endedAutomatically), [true])
        XCTAssertEqual(rows.map(\.resumableUntil), [nil])
        XCTAssertEqual(rows.map(\.title), ["Week 6, Kant"])

        // On disk: the session's file and current.json, read by a fresh worker that applies no rule of its own.
        let fresh = LiveSessionFileWorker(clock: { .distantPast }, root: root)
        let reread = await fresh.session(id: "live")
        XCTAssertEqual(reread?.endReason, "auto")
        XCTAssertEqual(reread?.endedAt, t0.addingTimeInterval(7_200))
        XCTAssertEqual(LiveSessionStore.load(from: root)?.endReason, "auto")
        XCTAssertEqual(LiveSessionStore.load(from: root)?.endedAt, t0.addingTimeInterval(7_200))
    }

    func testARelaunchPastEightHoursEndsItOnTheFirstRead() async throws {
        let before = LiveSessionFileWorker(clock: { .distantPast }, root: root)
        try await before.save(session(marginsAt: [60]), generation: 1)
        let relaunched = LiveSessionFileWorker(clock: { [t0] in t0.addingTimeInterval(30 * 3_600) }, root: root)
        let rows = await relaunched.summaries()
        XCTAssertEqual(rows.map(\.endedAutomatically), [true], "the first Library draw shows it ended, never Live first")
        XCTAssertEqual(rows.map(\.endedAt), [t0.addingTimeInterval(60)])
    }

    func testAStaleScreenSaveKeepsItEndedButATappedEndWins() async throws {
        let clock = Clock(t0.addingTimeInterval(hour))
        let worker = LiveSessionFileWorker(clock: { clock.now }, root: root)
        let screen = session(marginsAt: [60])
        try await worker.save(screen, generation: 1)
        clock.now = t0.addingTimeInterval(9 * hour)
        _ = await worker.runningSession()

        // The screen saves its running copy, written before it took the end in.
        try await worker.save(screen, generation: 2)
        let kept = await worker.session(id: "live")
        XCTAssertEqual(kept?.endReason, "auto")
        XCTAssertEqual(kept?.endedAt, t0.addingTimeInterval(60))

        // The listener taps End on a screen that hasn't seen the automatic end: their stop wins.
        var tapped = screen
        tapped.endedAt = t0.addingTimeInterval(2 * hour)
        try await worker.save(tapped, generation: 3)
        let wins = await worker.session(id: "live")
        XCTAssertNil(wins?.endReason)
        XCTAssertEqual(wins?.endedAt, t0.addingTimeInterval(2 * hour))
    }

    func testALateWatchMarginTakenInsideTheEightHoursJoinsAndMovesTheEnd() async throws {
        let clock = Clock(t0.addingTimeInterval(9 * hour))
        let worker = LiveSessionFileWorker(clock: { clock.now }, root: root, makeId: { "q" })
        try await LiveSessionFileWorker(clock: { .distantPast }, root: root).save(session(marginsAt: [60]), generation: 1)
        let ended = await worker.session(id: "live")
        XCTAssertEqual(ended?.endedAt, t0.addingTimeInterval(60))

        let inside = WatchMarginTransfer(id: "hour-7", wallStart: t0.addingTimeInterval(7 * hour), durationMs: 2_000)
        let after = WatchMarginTransfer(id: "hour-8-10", wallStart: t0.addingTimeInterval(8 * hour + 600), durationMs: 2_000)
        for transfer in [inside, after] {
            let received = root.appending(path: "received-\(transfer.id).m4a")
            try Data("audio".utf8).write(to: received)
            try worker.storeIncoming(fileAt: received, transfer: transfer)
        }
        let pass = await worker.fileWatchInbox(now: t0.addingTimeInterval(9 * hour))
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: pass.answers.map { ($0.receipt.captureId, $0.sessionId) }), ["hour-7": "live", "hour-8-10": "quick-q"])
        let moved = await worker.session(id: "live")
        XCTAssertEqual(moved?.endedAt, t0.addingTimeInterval(7 * hour))
        XCTAssertEqual(moved?.margins.map(\.filingNote), [nil, nil])
        XCTAssertEqual(moved?.endReason, "auto")
    }

    func testANewStartFindsTheForgottenSessionEndedAtItsLastMarginNotReplaced() async throws {
        let clock = Clock(t0.addingTimeInterval(hour))
        let worker = LiveSessionFileWorker(clock: { clock.now }, root: root)
        try await worker.save(session(marginsAt: [60]), generation: 1)
        clock.now = t0.addingTimeInterval(26 * hour)
        let tomorrow = LiveSession(id: "tomorrow", kind: .meeting, startedAt: clock.now)
        try await worker.save(tomorrow, generation: 1)
        let forgotten = await worker.session(id: "live")
        XCTAssertEqual(forgotten?.endReason, "auto")
        XCTAssertEqual(forgotten?.endedAt, t0.addingTimeInterval(60), "not stretched into a day-long session by tomorrow's Start")
        XCTAssertNil(forgotten?.endNote)
        let running = await worker.runningSession()
        XCTAssertEqual(running?.id, "tomorrow")
    }
}
