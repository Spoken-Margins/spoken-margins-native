import Foundation
import XCTest
@testable import SessionKit

/// The Watch recording screen (#6527) and the Waiting row's Delete (#6525): the meeting hint lines and the voices note,
/// Marks on the Watch's ledger and in the phone's sessions, "Your place" setting the session's clock, the storage
/// warning, and the Delete sheet's words. The phone side runs on the real file worker with real files.
final class WatchRecordingScreenTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "watch-screen-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func envelope(_ message: WatchMessage, sentAt offset: TimeInterval = 0, clock: WatchClockStamp? = nil) -> WatchEnvelope {
        WatchEnvelope(seq: 1, sentAt: t0.addingTimeInterval(offset), clock: clock, message: message)
    }

    private func watchSession(_ id: String = "live-w", kind: WatchSessionKind = .meeting) -> WatchSessionInfo {
        WatchSessionInfo(id: id, kind: kind, title: kind.label, owner: .watch, startedAt: t0)
    }

    private func answer(_ id: String, _ outcome: WatchMarginAnswer.Outcome, sessionId: String? = nil, positionMs: Int? = nil) -> WatchMarginAnswer {
        WatchMarginAnswer(
            receipt: WatchMarginReceipt(captureId: WatchMarginTransfer.safeFileStem(id), sha256: "", status: .stored),
            outcome: outcome, sessionId: sessionId, filedIn: sessionId == nil ? nil : "Budget meeting", positionMs: positionMs,
            reason: outcome == .rejected ? WatchMarginAnswer.deletedOrMovedWords : nil
        )
    }

    private func stored(_ worker: LiveSessionFileWorker, _ id: String) async throws -> LiveSession {
        let session = await worker.session(id: id)
        return try XCTUnwrap(session)
    }

    // MARK: Items 5 and 6: the meeting hint and the voices note

    func testTheMeetingHintAsksAboutMuteFirstAndTheFirstMeetingMarginShowsTheVoicesNote() {
        let later = WatchSessionKind.meeting.hintLines(firstMeetingMargin: false)
        XCTAssertEqual(later.first, "Muted in the call?")
        XCTAssertEqual(later.second, "Who, or what about?")
        let first = WatchSessionKind.meeting.hintLines(firstMeetingMargin: true)
        XCTAssertEqual(first.first, "Others may be heard.")
        XCTAssertEqual(first.second, "Use headphones on calls.")
        for kind in [WatchSessionKind.audiobook, .paper, .other] {
            for firstMargin in [true, false] {
                let lines = kind.hintLines(firstMeetingMargin: firstMargin)
                XCTAssertEqual(lines.first, kind.hint, "\(kind) keeps its hint")
                XCTAssertNil(lines.second)
            }
        }
        XCTAssertTrue(WatchSessionKind.meeting.showsVoicesNote(alreadyShown: false))
        XCTAssertFalse(WatchSessionKind.meeting.showsVoicesNote(alreadyShown: true))
        XCTAssertFalse(WatchSessionKind.audiobook.showsVoicesNote(alreadyShown: false), "only a meeting's hint is the note")
    }

    // MARK: Item 3: Marks on the Watch's ledger

    func testAMarkIsHeldWithNoRecordingAndIsSentAsAMessageNeverAFile() throws {
        var ledger = WatchMarginLedger()
        ledger.record(WatchMarginTransfer(id: "m1", wallStart: t0, durationMs: 2_000, sha256: "aa"), fileName: "m1.m4a", now: t0)
        ledger.recordMark(WatchMarginTransfer(id: "mark-1", wallStart: t0, durationMs: 999, sessionId: "live-w", sha256: "zz"), now: t0)
        let mark = try XCTUnwrap(ledger.held("mark-1"))
        XCTAssertTrue(mark.isMark)
        XCTAssertNil(mark.recordingFileName)
        XCTAssertFalse(mark.fileName.isEmpty, "never an empty name: it resolves to the recordings folder")
        XCTAssertEqual(mark.transfer.durationMs, 0)
        XCTAssertEqual(mark.transfer.sha256, "")
        XCTAssertEqual(ledger.waitingCount, 2, "a Mark counts as waiting")
        XCTAssertEqual(ledger.recordingFileNames, ["m1.m4a"])
        XCTAssertEqual(ledger.dueMarks(now: t0), ["mark-1"])

        // The recordings folder holds m1 and, by mistake, a file named like the Mark: only m1 is ever sent as a file.
        let directory = root.appending(path: "WatchMargins", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("m1".utf8).write(to: directory.appending(path: "m1.m4a"))
        try Data("x".utf8).write(to: directory.appending(path: mark.fileName))
        let sendable = WatchRecordingFolder.sendable(ledger.due(now: t0, inFlight: []), in: ledger, directory: directory)
        XCTAssertEqual(sendable.map(\.id), ["m1"])
    }

    func testFilingOrDeletingAMarkRemovesNoRecording() {
        var ledger = WatchMarginLedger()
        ledger.record(WatchMarginTransfer(id: "a", wallStart: t0, durationMs: 1_000), fileName: "a.m4a", now: t0)
        ledger.record(WatchMarginTransfer(id: "b", wallStart: t0, durationMs: 1_000), fileName: "b.m4a", now: t0)
        ledger.recordMark(WatchMarginTransfer(id: "mark-1", wallStart: t0, durationMs: 0), now: t0)
        ledger.recordMark(WatchMarginTransfer(id: "mark-2", wallStart: t0, durationMs: 0), now: t0)
        XCTAssertEqual(ledger.apply(answer("mark-1", .filed, sessionId: "live-w", positionMs: 70_000), now: t0), .filedMark)
        XCTAssertEqual(ledger.delete("mark-2"), nil, "a deleted Mark names no file to remove")
        XCTAssertEqual(ledger.recordingFileNames, ["a.m4a", "b.m4a"])
        XCTAssertNotNil(ledger.held("a"))
        XCTAssertNotNil(ledger.held("b"))
        XCTAssertTrue(ledger.deleted.contains("mark-2"))
    }

    func testEveryRemovalRefusesAnEmptyOrFolderName() {
        XCTAssertFalse(WatchRecordingFolder.isRecordingName(""))
        XCTAssertFalse(WatchRecordingFolder.isRecordingName("."))
        XCTAssertFalse(WatchRecordingFolder.isRecordingName(".."))
        XCTAssertFalse(WatchRecordingFolder.isRecordingName("../WatchLinkState.json"))
        XCTAssertFalse(WatchRecordingFolder.isRecordingName("sub/a.m4a"))
        XCTAssertFalse(WatchRecordingFolder.isRecordingName("mark-1.mark"))
        XCTAssertTrue(WatchRecordingFolder.isRecordingName("0f3a-11.m4a"))
    }

    func testHeldRowsFromAnEarlierBuildReadAsMargins() throws {
        let saved = """
        {"held":[{"transfer":{"id":"m1","wallStart":1800000000,"durationMs":2000,"sha256":"","attempt":1},
        "fileName":"m1.m4a","status":{"saved":{}},"savedAt":1800000000}],"filed":[],"deleted":[]}
        """
        let ledger = try WatchContractCoding.decoder.decode(WatchMarginLedger.self, from: Data(saved.utf8))
        let row = try XCTUnwrap(ledger.held("m1"))
        XCTAssertFalse(row.isMark)
        XCTAssertEqual(row.recordingFileName, "m1.m4a")
        // A Mark saved by this build reads back as a Mark.
        var withMark = ledger
        withMark.recordMark(WatchMarginTransfer(id: "mark-1", wallStart: t0, durationMs: 0), now: t0)
        let again = try WatchContractCoding.decoder.decode(WatchMarginLedger.self, from: WatchContractCoding.encoder.encode(withMark))
        XCTAssertEqual(again.held("mark-1")?.isMark, true)
    }

    func testTheMarkRowSaysWhereTheMarkLandedWhileItIsNewsThenGoesPlain() {
        var ledger = WatchMarginLedger()
        ledger.recordMark(WatchMarginTransfer(id: "mark-1", wallStart: t0, durationMs: 0, sessionId: "live-w"), now: t0)
        XCTAssertEqual(ledger.markState("mark-1", now: t0.addingTimeInterval(1))?.symbol, "applewatch")
        XCTAssertEqual(ledger.markState("mark-1", now: t0.addingTimeInterval(20))?.symbol, "hourglass")
        _ = ledger.apply(answer("mark-1", .filed, sessionId: "live-w", positionMs: 70_000), now: t0.addingTimeInterval(21))
        let filed = ledger.markState("mark-1", now: t0.addingTimeInterval(22))
        XCTAssertEqual(filed?.symbol, "checkmark")
        XCTAssertEqual(filed?.words, "at 1:10")
        XCTAssertEqual(filed?.spoken, "Marked, filed in Budget meeting, about 1:10")
        XCTAssertNil(ledger.markState("mark-1", now: t0.addingTimeInterval(21 + WatchContract.filedIsNewsFor + 1)), "plain Mark again")

        var refused = WatchMarginLedger()
        refused.recordMark(WatchMarginTransfer(id: "mark-2", wallStart: t0, durationMs: 0), now: t0)
        _ = refused.apply(answer("mark-2", .rejected), now: t0)
        XCTAssertEqual(refused.markState("mark-2", now: t0)?.symbol, "exclamationmark.triangle")
    }

    // MARK: Item 3: the Mark message

    func testTheMarkMessageRoundTripsAndAnEarlierDecoderDropsIt() throws {
        let mark = WatchEnvelope(seq: 4, sentAt: t0, clock: nil, message: .mark(WatchMarginTransfer(id: "mark-1", wallStart: t0, durationMs: 0, sessionId: "live-w")))
        let data = try WatchContractCoding.encoder.encode(mark)
        XCTAssertEqual(try WatchContractCoding.decoder.decode(WatchEnvelope.self, from: data), mark)
        let clock = WatchEnvelope(seq: 5, sentAt: t0, clock: nil, message: .sessionClock(id: "live-w", at: t0, clockMs: 4_980_000))
        XCTAssertEqual(try WatchContractCoding.decoder.decode(WatchEnvelope.self, from: WatchContractCoding.encoder.encode(clock)), clock)
        // A phone build before #6527 knows only the earlier cases: the whole message fails to decode, and it is dropped.
        XCTAssertNil(try? WatchContractCoding.decoder.decode(EarlierEnvelope.self, from: data))
        XCTAssertNil(WatchEnvelope(dictionary: [WatchContract.envelopeKey: Data("{\"v\":2,\"seq\":1,\"sentAt\":1,\"message\":{\"later\":{}}}".utf8)]))
    }

    /// The contract's envelope as a phone build before #6527 decodes it.
    private struct EarlierEnvelope: Decodable {
        enum Message: Decodable {
            case hello(holding: [String])
            case marginDetails(WatchMarginTransfer)
            case withdraw(id: String)
        }
        var seq: Int
        var message: Message
    }

    // MARK: Item 3: the phone files a Watch Mark

    func testThePhoneFilesAWatchMarkIntoTheSessionAsABlindMarginAndAnswersARepeat() async throws {
        let worker = LiveSessionFileWorker(clock: { .distantPast }, root: root)
        _ = await worker.applyWatch(envelope(.sessionStart(watchSession())), now: t0)
        let mark = WatchMarginTransfer(id: "mark-1", wallStart: t0.addingTimeInterval(70), durationMs: 0, sessionId: "live-w")
        let reply = await worker.applyWatch(envelope(.mark(mark), sentAt: 70), now: t0.addingTimeInterval(71))
        let first = try XCTUnwrap(reply.answers.first)
        XCTAssertEqual(first.outcome, .filed)
        XCTAssertTrue(first.confirmsFiled)
        XCTAssertEqual(first.sessionId, "live-w")
        XCTAssertEqual(first.positionMs, 70_000)
        let session = try await stored(worker, "live-w")
        let margin = try XCTUnwrap(session.margins.first { $0.id == mark.marginId })
        XCTAssertTrue(margin.isBlindMark)
        XCTAssertNil(margin.audioPath)
        XCTAssertEqual(margin.text, "")
        XCTAssertEqual(margin.spokenOn, "watch")

        // The sure lane's copy, and a hello, answer "already filed" at once: a Mark never waits for a recording.
        let repeatReply = await worker.applyWatch(envelope(.mark(mark), sentAt: 70), now: t0.addingTimeInterval(72))
        XCTAssertEqual(repeatReply.answers.first?.outcome, .alreadyFiled)
        XCTAssertEqual(repeatReply.answers.first?.sessionId, "live-w")
        let hello = await worker.applyWatch(envelope(.hello(holding: [mark.id]), sentAt: 80), now: t0.addingTimeInterval(80))
        XCTAssertEqual(hello.answers.first?.outcome, .alreadyFiled)
        XCTAssertTrue(hello.answers.first?.confirmsFiled == true)
        let again = try await stored(worker, "live-w")
        XCTAssertEqual(again.margins.filter { $0.id == mark.marginId }.count, 1, "one Mark, however often it arrives")
    }

    func testAWatchMarkNeverGoesOntoThePlayingItem() async throws {
        let worker = LiveSessionFileWorker(clock: { .distantPast }, root: root)
        _ = await worker.applyWatch(envelope(.sessionStart(watchSession())), now: t0)
        let mark = WatchMarginTransfer(id: "mark-1", wallStart: t0.addingTimeInterval(30), durationMs: 0, sessionId: "live-w")
        // `applyWatch` passes no player runs: the rule is `allowsPlayerItem: false`, checked here at the filing call.
        let answer = await worker.fileWatchMark(mark, now: t0.addingTimeInterval(31))
        XCTAssertEqual(answer.sessionId, "live-w")
        XCTAssertNotEqual(answer.filedIn, WatchMarginAnswer.thisEpisode)
    }

    func testAWatchMarkDeletedOnThePhoneIsRefusedAgain() async throws {
        let worker = LiveSessionFileWorker(clock: { .distantPast }, root: root)
        _ = await worker.applyWatch(envelope(.sessionStart(watchSession())), now: t0)
        let mark = WatchMarginTransfer(id: "mark-1", wallStart: t0.addingTimeInterval(30), durationMs: 0, sessionId: "live-w")
        _ = await worker.applyWatch(envelope(.mark(mark)), now: t0.addingTimeInterval(31))
        _ = await worker.applyWatch(envelope(.withdraw(id: mark.id)), now: t0.addingTimeInterval(32))
        let reply = await worker.applyWatch(envelope(.mark(mark)), now: t0.addingTimeInterval(33))
        XCTAssertEqual(reply.answers.first?.outcome, .rejected)
        XCTAssertEqual(reply.answers.first?.reason, WatchMarginAnswer.deletedOrMovedWords)
        let session = try await stored(worker, "live-w")
        XCTAssertFalse(session.margins.contains { $0.id == mark.marginId })
    }

    // MARK: Item 4: Your place sets the session's clock

    func testYourPlaceSetsThePhoneSessionsClockByWhenItWasSet() async throws {
        let worker = LiveSessionFileWorker(clock: { .distantPast }, root: root)
        _ = await worker.applyWatch(envelope(.sessionStart(watchSession(kind: .audiobook))), now: t0)
        // At t0+600 the book was at 1 h 23 m: the session's start is 1 h 13 m.
        _ = await worker.applyWatch(envelope(.sessionClock(id: "live-w", at: t0.addingTimeInterval(600), clockMs: 4_980_000)), now: t0.addingTimeInterval(605))
        var session = try await stored(worker, "live-w")
        XCTAssertEqual(session.startPositionMs, 4_980_000 - 600_000)
        XCTAssertEqual(session.sourceClockSetAt, t0.addingTimeInterval(600))

        // An older Set arriving late changes nothing.
        _ = await worker.applyWatch(envelope(.sessionClock(id: "live-w", at: t0.addingTimeInterval(300), clockMs: 0)), now: t0.addingTimeInterval(606))
        session = try await stored(worker, "live-w")
        XCTAssertEqual(session.startPositionMs, 4_380_000)

        // The open session screen saves its copy from before the Set: the Watch's clock stays.
        var screen = session
        screen.startPositionMs = nil
        screen.sourceClockSetAt = nil
        screen.title = "Dune"
        try await worker.save(screen, generation: 1)
        session = try await stored(worker, "live-w")
        XCTAssertEqual(session.startPositionMs, 4_380_000, "a screen save after a Watch Set keeps the Watch's clock")
        XCTAssertEqual(session.title, "Dune")

        // The screen's own Set later wins.
        try LiveSessionEdit.setSourceClock(positionMs: 0, at: t0.addingTimeInterval(700), on: &screen)
        try await worker.save(screen, generation: 2)
        session = try await stored(worker, "live-w")
        XCTAssertEqual(session.startPositionMs, -700_000)
    }

    func testAnEndSavedByTheScreenAfterAWatchSetStaysEnded() async throws {
        let worker = LiveSessionFileWorker(clock: { .distantPast }, root: root)
        _ = await worker.applyWatch(envelope(.sessionStart(watchSession(kind: .audiobook))), now: t0)
        var screen = try await stored(worker, "live-w")
        try await worker.save(screen, generation: 1) // the screen has taken in the start
        _ = await worker.applyWatch(envelope(.sessionClock(id: "live-w", at: t0.addingTimeInterval(600), clockMs: 4_980_000)), now: t0.addingTimeInterval(601))
        screen.endedAt = t0.addingTimeInterval(900)
        try await worker.save(screen, generation: 2)
        let session = try await stored(worker, "live-w")
        XCTAssertEqual(session.endedAt, t0.addingTimeInterval(900), "the screen's End is not undone by the Watch's Set")
        XCTAssertEqual(session.startPositionMs, 4_380_000)
    }

    func testYourPlaceIsIgnoredForAnEndedOrUnknownSession() async throws {
        let worker = LiveSessionFileWorker(clock: { .distantPast }, root: root)
        _ = await worker.applyWatch(envelope(.sessionStart(watchSession())), now: t0)
        _ = await worker.applyWatch(envelope(.sessionEnd(id: "live-w", endedAt: t0.addingTimeInterval(60))), now: t0.addingTimeInterval(60))
        _ = await worker.applyWatch(envelope(.sessionClock(id: "live-w", at: t0.addingTimeInterval(61), clockMs: 600_000)), now: t0.addingTimeInterval(62))
        _ = await worker.applyWatch(envelope(.sessionClock(id: "nope", at: t0.addingTimeInterval(61), clockMs: 600_000)), now: t0.addingTimeInterval(62))
        let session = try await stored(worker, "live-w")
        XCTAssertNil(session.startPositionMs)
    }

    func testAWatchOwnedSessionsStateLineReadsTheSetPlaceAtOnce() {
        var model = WatchSessionModel()
        _ = model.start(kind: .audiobook, id: "live-w", now: t0)
        XCTAssertEqual(model.setClock(clockMs: WatchPlaceValue(hours: 1, minutes: 23).ms, at: t0.addingTimeInterval(600), now: t0.addingTimeInterval(601)), "live-w")
        let home = model.home(now: t0.addingTimeInterval(600), phoneReachable: false)
        XCTAssertEqual(home.line(now: t0.addingTimeInterval(600)), "Audiobook · on Watch · about 1:23:00")
        var empty = WatchSessionModel()
        XCTAssertNil(empty.setClock(clockMs: 0, at: t0, now: t0), "no session, nothing to send")
    }

    func testThePlaceValueStartsFromTheSessionsEstimateAndClamps() {
        let info = WatchSessionInfo(id: "s", kind: .audiobook, title: "", owner: .watch, startedAt: t0, startPositionMs: 3_600_000)
        XCTAssertEqual(WatchPlaceValue.starting(session: info, now: t0.addingTimeInterval(23 * 60 + 40)), WatchPlaceValue(hours: 1, minutes: 23))
        XCTAssertEqual(WatchPlaceValue.starting(session: nil, now: t0), WatchPlaceValue(hours: 0, minutes: 0))
        XCTAssertEqual(WatchPlaceValue(ms: -5), WatchPlaceValue(hours: 0, minutes: 0))
        XCTAssertEqual(WatchPlaceValue(ms: 200 * 3_600_000), WatchPlaceValue(hours: 99, minutes: 59))
        XCTAssertEqual(WatchPlaceValue(hours: 1, minutes: 23).short, "1h 23m")
        XCTAssertEqual(WatchPlaceValue(hours: 1, minutes: 1).spoken, "1 hour 1 minute")
        XCTAssertEqual(WatchPlaceValue(hours: 1, minutes: 23).ms, 4_980_000)
        XCTAssertFalse(WatchSessionKind.paper.hasWatchPlaceField, "paper books' page is struck for now")
        XCTAssertEqual(WatchSessionKind.meeting.placeFieldTitle, "Meeting clock")
        XCTAssertEqual(WatchSessionKind.audiobook.placeFieldTitle, "Your place")
    }

    // MARK: Item 1: storage

    func testStorageWarnsUnderFiftyMegabytesAndRefusesUnderFive() {
        XCTAssertEqual(WatchStorage.level(freeBytes: nil), .fine, "nothing is said on a guess")
        XCTAssertEqual(WatchStorage.level(freeBytes: 50_000_000), .fine)
        XCTAssertEqual(WatchStorage.level(freeBytes: 49_999_999), .low(secondsLeft: 12_499))
        XCTAssertEqual(WatchStorage.level(freeBytes: 5_000_000), .low(secondsLeft: 1_250))
        XCTAssertEqual(WatchStorage.level(freeBytes: 4_999_999), .full)
        XCTAssertTrue(WatchStorage.refusesRecording(freeBytes: 0))
        XCTAssertFalse(WatchStorage.refusesRecording(freeBytes: nil))
        XCTAssertEqual(WatchStorage.warning(freeBytes: 44_000_000)?.bold, "Watch almost full:")
        XCTAssertEqual(WatchStorage.warning(freeBytes: 44_000_000)?.rest, " about 3 h left.")
        XCTAssertEqual(WatchStorage.leftWords(secondsLeft: 1_250), "about 20 min left.")
        XCTAssertEqual(WatchStorage.leftWords(secondsLeft: 59 * 60 + 59), "about 50 min left.")
        XCTAssertEqual(WatchStorage.leftWords(secondsLeft: 60 * 60), "about 1 h left.")
        XCTAssertEqual(WatchStorage.leftWords(secondsLeft: 300), "under 10 min left.")
        XCTAssertNil(WatchStorage.warning(freeBytes: 3_000_000), "a full Watch says so on the tap, not in the warning")
        XCTAssertNotEqual(WatchStorage.fullSymbol, WatchStorage.warningSymbol, "full and low differ in shape, not colour")
    }

    func testTheStatusSlotKeepsOneOrder() {
        XCTAssertEqual(WatchStatusSlot.pick(problem: true, news: true, storageLow: true, lastFiled: true), .problem)
        XCTAssertEqual(WatchStatusSlot.pick(problem: false, news: true, storageLow: true, lastFiled: true), .news)
        XCTAssertEqual(WatchStatusSlot.pick(problem: false, news: false, storageLow: true, lastFiled: true), .storage)
        XCTAssertEqual(WatchStatusSlot.pick(problem: false, news: false, storageLow: false, lastFiled: true), .lastFiled)
        XCTAssertEqual(WatchStatusSlot.pick(problem: false, news: false, storageLow: false, lastFiled: false), .nothing)
    }

    /// A refused Margin outranks the low-storage warning in both slots (#6551's Design, step 5): a refusal is read from
    /// the display itself, never from a flag one slot might leave false. News that is still held, a filed sentence and
    /// nothing at all each keep their place around the warning.
    func testARefusalOutranksTheStorageWarningInBothSlots() {
        var ledger = WatchMarginLedger()
        ledger.record(WatchMarginTransfer(id: "m1", wallStart: t0, durationMs: 1_000), fileName: "m1.m4a", now: t0)
        _ = ledger.apply(answer("m1", .rejected), now: t0)
        // Long after the refusal, and with "news" read false as a slot could: the refusal still shows.
        let later = t0.addingTimeInterval(3_600)
        for news in [true, false] {
            XCTAssertEqual(WatchStatusSlot.pick(display: ledger.display("m1", now: later), news: news, storageLow: true), .problem)
        }
        var filed = WatchMarginLedger()
        filed.record(WatchMarginTransfer(id: "m2", wallStart: t0, durationMs: 1_000), fileName: "m2.m4a", now: t0)
        XCTAssertEqual(WatchStatusSlot.pick(display: filed.display("m2", now: t0), news: true, storageLow: true), .news)
        _ = filed.apply(answer("m2", .filed, sessionId: "live-w"), now: t0)
        XCTAssertEqual(WatchStatusSlot.pick(display: filed.display("m2", now: later), news: false, storageLow: true), .storage)
        XCTAssertEqual(WatchStatusSlot.pick(display: filed.display("m2", now: later), news: false, storageLow: false), .lastFiled)
        XCTAssertEqual(WatchStatusSlot.pick(display: nil, news: false, storageLow: true), .storage)
        XCTAssertEqual(WatchStatusSlot.pick(display: nil, news: true, storageLow: false), .nothing, "news with nothing to say says nothing")
    }

    /// Both slots on Home rank through the one call; neither passes a refusal flag of its own (#6551's Design, step 5).
    func testBothSlotsUseTheOneRanking() throws {
        let source = try String(contentsOf: Self.watchAppSource, encoding: .utf8)
        let calls = source.components(separatedBy: "WatchStatusSlot.pick(").dropFirst()
        XCTAssertEqual(calls.count, 2)
        for call in calls {
            let arguments = String(call.prefix { $0 != ")" })
            XCTAssertTrue(arguments.contains("display:"), "ranks by the display: \(arguments)")
            XCTAssertFalse(arguments.contains("problem:"), "no slot ranks with its own problem flag: \(arguments)")
        }
    }

    // MARK: #6525: Delete asks first

    func testTheDeleteSheetNamesWhatItDeletesAndClosesOnceThePhoneFilesIt() throws {
        var ledger = WatchMarginLedger()
        let utc = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let wallStart = try XCTUnwrap(Calendar(identifier: .gregorian).date(from: DateComponents(timeZone: utc, year: 2026, month: 12, day: 22, hour: 10, minute: 42)))
        ledger.record(WatchMarginTransfer(id: "m1", wallStart: wallStart, durationMs: 18_400), fileName: "m1.m4a", now: t0)
        ledger.recordMark(WatchMarginTransfer(id: "mark-1", wallStart: wallStart, durationMs: 0), now: t0)
        let margin = WatchDeleteAsk(try XCTUnwrap(ledger.held("m1")), timeZone: utc)
        XCTAssertEqual(margin.title, "Delete this Margin?")
        XCTAssertEqual(margin.detail, "Not on iPhone yet · 0:18")
        XCTAssertEqual(margin.retryLabel, "Retry the 10:42 Margin")
        XCTAssertEqual(margin.deleteLabel, "Delete the 10:42 Margin")
        let mark = WatchDeleteAsk(try XCTUnwrap(ledger.held("mark-1")), timeZone: utc)
        XCTAssertEqual(mark.title, "Delete this Mark?")
        XCTAssertEqual(mark.detail, "Not on iPhone yet")

        XCTAssertTrue(WatchDeleteAsk.stillAsks("m1", in: ledger))
        _ = ledger.apply(answer("m1", .filed, sessionId: "live-w"), now: t0)
        XCTAssertFalse(WatchDeleteAsk.stillAsks("m1", in: ledger), "filed while the sheet was open: it closes, nothing deleted")
        XCTAssertFalse(ledger.deleted.contains("m1"))
    }

    /// The Waiting row never deletes on a tap: only the sheet's Delete calls `link.delete` (#6525).
    func testTheWaitingRowDeletesOnlyThroughTheSheet() throws {
        let source = try String(contentsOf: Self.watchAppSource, encoding: .utf8)
        let row = try XCTUnwrap(Self.body(of: "struct WatchWaitingRow", in: source))
        XCTAssertFalse(row.contains("link.delete("), "the row's Delete opens the sheet")
        let sheet = try XCTUnwrap(Self.body(of: "struct WatchDeleteSheet", in: source))
        XCTAssertTrue(sheet.contains("link.delete(item.id)"))
        XCTAssertTrue(sheet.contains("WatchDeleteAsk.stillAsks"))
    }

    /// The sample-data launch is debug only: every file that names it sits inside `#if DEBUG`.
    func testTheDebugScreensAreLeftOutOfReleaseBuilds() throws {
        let folder = Self.watchAppSource.deletingLastPathComponent()
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter { $0.pathExtension == "swift" }
        for file in files {
            let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n")
            var depth = 0
            var debug: [Bool] = []
            for line in lines {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("#if") {
                    debug.append(trimmed == "#if DEBUG")
                    depth += 1
                } else if trimmed.hasPrefix("#endif"), depth > 0 {
                    debug.removeLast()
                    depth -= 1
                } else if trimmed.hasPrefix("#else"), !debug.isEmpty {
                    debug[debug.count - 1] = false // the other branch of `#if DEBUG` is the release build's
                }
                let named = ["WatchDebugScreen", "installSample(", "showSampleRecording(", "showSampleFailure("].contains { trimmed.contains($0) }
                if named, !trimmed.hasPrefix("//"), !trimmed.hasPrefix("///") {
                    XCTAssertTrue(debug.contains(true), "\(file.lastPathComponent): \(trimmed) is outside #if DEBUG")
                }
            }
        }
    }

    private static var watchAppSource: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "App/SpokenMarginsWatchApp/Sources/SpokenMarginsWatchApp.swift")
    }

    /// The text from `header` to the next top-level declaration.
    private static func body(of header: String, in source: String) -> String? {
        guard let start = source.range(of: header) else { return nil }
        let rest = source[start.upperBound...]
        let end = rest.range(of: "\n/// ")?.lowerBound ?? rest.range(of: "\nstruct ")?.lowerBound ?? rest.endIndex
        return String(rest[..<end])
    }
}
