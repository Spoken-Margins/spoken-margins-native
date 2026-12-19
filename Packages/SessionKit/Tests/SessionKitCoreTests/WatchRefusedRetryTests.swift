import Foundation
import XCTest
@testable import SessionKit

/// #6532: the Watch deletes its only copy of a spoken Margin only on an answer that proves the phone holds that exact
/// recording. Both halves run here: the phone's real file worker on real files, and the Watch's ledger the answers
/// are applied to. The bug: Retry on a Margin the phone refused got "already filed" for audio the phone had thrown
/// away at the refusal, and the Watch deleted the last copy.
final class WatchRefusedRetryTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "watch-retry-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func sha(_ text: String) -> String {
        let url = root.appending(path: "sha-\(UUID().uuidString)")
        try? Data(text.utf8).write(to: url)
        return (try? WatchMarginFolderStore<WatchMarginInbox.Entry>.digest(of: url).sha256) ?? ""
    }

    /// The Watch's recording, as the Watch records and sends it.
    private func spoken(_ id: String, at offset: TimeInterval) -> WatchMarginTransfer {
        WatchMarginTransfer(id: id, wallStart: t0.addingTimeInterval(offset), durationMs: 2_000, sha256: sha("audio-\(id)"))
    }

    /// WatchConnectivity hands the phone one copy of the file.
    private func deliver(_ worker: LiveSessionFileWorker, _ transfer: WatchMarginTransfer) throws {
        let received = root.appending(path: "received-\(UUID().uuidString).m4a")
        try Data("audio-\(transfer.id)".utf8).write(to: received)
        try worker.storeIncoming(fileAt: received, transfer: transfer)
    }

    private func ledgerHolding(_ transfer: WatchMarginTransfer) -> WatchMarginLedger {
        var ledger = WatchMarginLedger()
        ledger.record(transfer, fileName: "\(transfer.id).m4a", now: t0)
        _ = ledger.markSent(transfer.id, now: t0)
        return ledger
    }

    /// A worker whose "Lecture" session, covering the first 10 minutes, the listener deleted on the phone.
    private func workerWithADeletedSession() async throws -> LiveSessionFileWorker {
        let worker = LiveSessionFileWorker(clock: { .distantPast }, root: root)
        let lecture = LiveSession(id: "lecture", startedAt: t0, endedAt: t0.addingTimeInterval(600))
        try await worker.save(lecture, generation: 1)
        await worker.discard(sessionId: "lecture", generation: 2)
        return worker
    }

    private func onlyAnswer(_ pass: LiveSessionFileWorker.Pass) throws -> WatchMarginAnswer {
        XCTAssertEqual(pass.answers.count, 1)
        return try XCTUnwrap(pass.answers.first)
    }

    // MARK: The bug

    func testRetryOnAMarginThePhoneRefusedKeepsTheWatchsCopy() async throws {
        let worker = try await workerWithADeletedSession()
        let margin = spoken("m1", at: 300)
        var ledger = ledgerHolding(margin)

        try deliver(worker, margin)
        let first = try onlyAnswer(await worker.fileWatchInbox(now: t0.addingTimeInterval(900)))
        XCTAssertEqual(ledger.apply(first, now: t0), .rejected)

        ledger.retry("m1")
        let resent = try XCTUnwrap(ledger.markSent("m1", now: t0.addingTimeInterval(1)))
        try deliver(worker, resent)
        let second = try onlyAnswer(await worker.fileWatchInbox(now: t0.addingTimeInterval(901)))

        XCTAssertFalse(second.confirmsFiled, "the phone threw the refused recording away; it must not say it holds it")
        XCTAssertEqual(second.outcome, .rejected)
        XCTAssertEqual(ledger.apply(second, now: t0.addingTimeInterval(2)), .rejected)
        XCTAssertEqual(ledger.holdingIds, ["m1"], "the Watch keeps the last copy")
        let words = LiveSessionFiling.RejectReason.sessionDeleted.words
        XCTAssertEqual(ledger.display("m1", now: t0.addingTimeInterval(2)), .couldNotFile(words))
        let sessions = await worker.allSessions()
        XCTAssertEqual(sessions, [], "the retry did not bring the deleted session back")
    }

    func testARetryAfterThePhoneRestartedIsStillRefusedAndTheCopyKept() async throws {
        let first = try await workerWithADeletedSession()
        let margin = spoken("m1", at: 300)
        try deliver(first, margin)
        _ = await first.fileWatchInbox(now: t0.addingTimeInterval(900))

        let restarted = LiveSessionFileWorker(clock: { .distantPast }, root: root)
        try deliver(restarted, margin)
        let answer = try onlyAnswer(await restarted.fileWatchInbox(now: t0.addingTimeInterval(901)))
        XCTAssertFalse(answer.confirmsFiled)
        XCTAssertEqual(answer.reason, LiveSessionFiling.RejectReason.sessionDeleted.words)
    }

    func testAMarginTheListenerDeletedOnThePhoneIsRefusedAgainNotFiled() async throws {
        let worker = LiveSessionFileWorker(clock: { .distantPast }, root: root)
        try await worker.save(LiveSession(id: "live", startedAt: t0), generation: 1)
        let margin = spoken("m1", at: 10)
        await worker.forgetMargin(id: margin.marginId)
        try deliver(worker, margin)
        _ = await worker.fileWatchInbox(now: t0.addingTimeInterval(20))

        try deliver(worker, margin)
        let again = try onlyAnswer(await worker.fileWatchInbox(now: t0.addingTimeInterval(30)))
        XCTAssertFalse(again.confirmsFiled)
        XCTAssertEqual(again.reason, WatchMarginAnswer.deletedOrMovedWords)
        XCTAssertNil(again.filedWords, "never 'Filed in your iPhone'")
    }

    // MARK: Siblings: a real repeat still lets go

    func testATransferDeliveredTwiceIsAlreadyFiledAndTheWatchLetsGo() async throws {
        let worker = LiveSessionFileWorker(clock: { .distantPast }, root: root)
        try await worker.save(LiveSession(id: "live", startedAt: t0), generation: 1)
        let margin = spoken("m1", at: 10)
        var ledger = ledgerHolding(margin)
        try deliver(worker, margin)
        _ = await worker.fileWatchInbox(now: t0.addingTimeInterval(20)) // its answer was lost

        try deliver(worker, margin)
        let again = try onlyAnswer(await worker.fileWatchInbox(now: t0.addingTimeInterval(30)))
        XCTAssertEqual(again.outcome, .alreadyFiled)
        XCTAssertEqual(again.receipt.sha256, margin.sha256)
        XCTAssertEqual(ledger.apply(again, now: t0), .filed(fileName: "m1.m4a"))
    }

    func testARepeatOfAMarginWhoseRecordingWentMissingPutsTheRecordingBack() async throws {
        let worker = LiveSessionFileWorker(clock: { .distantPast }, root: root)
        try await worker.save(LiveSession(id: "live", startedAt: t0), generation: 1)
        let margin = spoken("m1", at: 10)
        try deliver(worker, margin)
        _ = await worker.fileWatchInbox(now: t0.addingTimeInterval(20))
        let destination = try XCTUnwrap(worker.recordingURL(for: margin.audioPath))
        try FileManager.default.removeItem(at: destination)

        try deliver(worker, margin)
        let again = try onlyAnswer(await worker.fileWatchInbox(now: t0.addingTimeInterval(30)))
        XCTAssertEqual(again.outcome, .alreadyFiled)
        XCTAssertEqual(try Data(contentsOf: destination), Data("audio-m1".utf8), "said 'filed' only with the recording in place")
    }

    func testARepeatOfAMarginFiledOntoAnEpisodeIsAlreadyFiled() async throws {
        let worker = LiveSessionFileWorker(clock: { .distantPast }, root: root)
        let margin = spoken("pod", at: 100)
        let run = LiveSessionFiling.PlayerRun(itemId: "ep", startedAt: t0, endedAt: t0.addingTimeInterval(200), startPositionMs: 5_000, rate: 1)
        try deliver(worker, margin)
        let pass = await worker.fileWatchInbox(playerRuns: [run], now: t0.addingTimeInterval(200))
        let placement = try XCTUnwrap(pass.placements.first)
        _ = await worker.completePlacement(placement) // the item took it; that answer was lost

        try deliver(worker, margin)
        let again = try onlyAnswer(await worker.fileWatchInbox(now: t0.addingTimeInterval(300)))
        XCTAssertEqual(again.outcome, .alreadyFiled)
        XCTAssertTrue(again.confirmsFiled)
    }

    // MARK: Hello

    func testHelloDoesNotSayFiledForAMarginWhoseRecordingIsGone() async throws {
        let worker = LiveSessionFileWorker(clock: { .distantPast }, root: root)
        try await worker.save(LiveSession(id: "live", startedAt: t0), generation: 1)
        let margin = spoken("m1", at: 10)
        try deliver(worker, margin)
        _ = await worker.fileWatchInbox(now: t0.addingTimeInterval(20))
        let destination = try XCTUnwrap(worker.recordingURL(for: margin.audioPath))
        try FileManager.default.removeItem(at: destination)

        let hello = WatchEnvelope(seq: 1, sentAt: t0, clock: nil, message: .hello(holding: ["m1"]))
        let reply = await worker.applyWatch(hello, now: t0.addingTimeInterval(60))
        XCTAssertEqual(reply.answers, [], "unanswered, so the Watch sends the recording again")
    }

    // MARK: Deletions come first, on every path (review of #6557)

    /// Filed, its answer lost, then the listener deleted the Margin on the phone. Deleting a Margin leaves its recording
    /// file on disk, so a check of the file alone would say "already filed" for something deleted.
    private func filedThenDeleted(_ margin: WatchMarginTransfer) async throws -> LiveSessionFileWorker {
        let worker = LiveSessionFileWorker(clock: { .distantPast }, root: root)
        try await worker.save(LiveSession(id: "live", startedAt: t0), generation: 1)
        try deliver(worker, margin)
        _ = await worker.fileWatchInbox(now: t0.addingTimeInterval(20)) // its answer was lost
        await worker.forgetMargin(id: margin.marginId)
        let destination = try XCTUnwrap(worker.recordingURL(for: margin.audioPath))
        XCTAssertTrue(FileManager.default.fileExists(atPath: destination.path), "the recording stays after the delete")
        return worker
    }

    func testARepeatOfAMarginDeletedAfterFilingIsRefusedNotAlreadyFiled() async throws {
        let margin = spoken("m1", at: 10)
        let worker = try await filedThenDeleted(margin)
        try deliver(worker, margin)
        let again = try onlyAnswer(await worker.fileWatchInbox(now: t0.addingTimeInterval(30)))
        XCTAssertFalse(again.confirmsFiled)
        XCTAssertEqual(again.reason, WatchMarginAnswer.deletedOrMovedWords)
    }

    func testHelloAndARepeatGiveTheSameAnswerForADeletedMargin() async throws {
        let margin = spoken("m1", at: 10)
        let worker = try await filedThenDeleted(margin)
        let hello = WatchEnvelope(seq: 1, sentAt: t0, clock: nil, message: .hello(holding: ["m1"]))
        let reply = await worker.applyWatch(hello, now: t0.addingTimeInterval(25))
        try deliver(worker, margin)
        let again = try onlyAnswer(await worker.fileWatchInbox(now: t0.addingTimeInterval(30)))
        let helloAnswer = try XCTUnwrap(reply.answers.first)
        XCTAssertEqual(helloAnswer.outcome, again.outcome)
        XCTAssertEqual(helloAnswer.reason, again.reason)
    }

    // MARK: A Margin moved onto an item (review of #6557)

    /// Filed into a session, its answer lost, then moved onto an item: the session store records its id the way it
    /// records a delete, and the item's copy lives only in the app's database.
    private func filedThenMoved(_ margin: WatchMarginTransfer) async throws -> LiveSessionFileWorker {
        let worker = LiveSessionFileWorker(clock: { .distantPast }, root: root)
        try await worker.save(LiveSession(id: "live", startedAt: t0), generation: 1)
        try deliver(worker, margin)
        _ = await worker.fileWatchInbox(now: t0.addingTimeInterval(20))
        _ = try await worker.removeMovedMargins(ids: [margin.marginId], fromSession: "live")
        return worker
    }

    func testALateRepeatOfAMovedMarginIsNeverCalledDeleted() async throws {
        let margin = spoken("m1", at: 10)
        let worker = try await filedThenMoved(margin)
        try deliver(worker, margin)
        let again = try onlyAnswer(await worker.fileWatchInbox(now: t0.addingTimeInterval(30)))
        XCTAssertFalse(again.confirmsFiled, "the phone can't prove where it went, so the Watch keeps its copy")
        XCTAssertEqual(again.reason, WatchMarginAnswer.deletedOrMovedWords)
        let sessions = await worker.allSessions()
        XCTAssertEqual(sessions.flatMap(\.margins).map(\.id), [], "the repeat did not put it back in the session")
    }

    func testHelloForAMovedMarginGivesTheSameWords() async throws {
        let margin = spoken("m1", at: 10)
        let worker = try await filedThenMoved(margin)
        let hello = WatchEnvelope(seq: 1, sentAt: t0, clock: nil, message: .hello(holding: ["m1"]))
        let reply = await worker.applyWatch(hello, now: t0.addingTimeInterval(25))
        let answer = try XCTUnwrap(reply.answers.first)
        XCTAssertFalse(answer.confirmsFiled)
        XCTAssertEqual(answer.reason, WatchMarginAnswer.deletedOrMovedWords)
    }

    func testAMovedMarginDeletedFromItsItemGetsTheSameWords() async throws {
        // Deleting the item's copy is a database change; the session store already recorded the id at the move.
        let margin = spoken("m1", at: 10)
        let worker = try await filedThenMoved(margin)
        await worker.forgetMargin(id: margin.marginId)
        try deliver(worker, margin)
        let again = try onlyAnswer(await worker.fileWatchInbox(now: t0.addingTimeInterval(30)))
        XCTAssertFalse(again.confirmsFiled)
        XCTAssertEqual(again.reason, WatchMarginAnswer.deletedOrMovedWords)
    }

    // MARK: Putting a recording back never leaves half a file or loses one (review of #6557)

    /// A session that already holds Margin `margin` (filed before), with the inbox knowing nothing of it.
    private func workerHolding(_ margin: WatchMarginTransfer) async throws -> LiveSessionFileWorker {
        let worker = LiveSessionFileWorker(clock: { .distantPast }, root: root)
        var session = LiveSession(id: "live", startedAt: t0)
        var held = LiveSessionMargin(id: margin.marginId, text: "", markedAt: margin.wallStart)
        held.audioPath = margin.audioPath
        session.margins.append(held)
        try await worker.save(session, generation: 1)
        return worker
    }

    private func plant(_ text: String, at url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func files(besides url: URL) throws -> [String] {
        let names = try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)
        return names.filter { $0 != url.lastPathComponent }.sorted()
    }

    func testAHalfCopiedRecordingIsReplacedByAWholeCopyAndKeptAside() async throws {
        let margin = spoken("m1", at: 10)
        let worker = try await workerHolding(margin)
        let destination = try XCTUnwrap(worker.recordingURL(for: margin.audioPath))
        try plant("audi", at: destination) // the app died mid-copy

        try deliver(worker, margin)
        let answer = try onlyAnswer(await worker.fileWatchInbox(now: t0.addingTimeInterval(30)))
        XCTAssertEqual(answer.outcome, .alreadyFiled)
        XCTAssertEqual(answer.receipt.sha256, margin.sha256)
        XCTAssertEqual(try Data(contentsOf: destination), Data("audio-m1".utf8))
        let aside = try files(besides: destination)
        XCTAssertEqual(aside.count, 1, "the file it replaced is kept, not overwritten: \(aside)")
    }

    func testARepeatReplacesAHalfCopiedRecordingToo() async throws {
        let margin = spoken("m1", at: 10)
        let worker = LiveSessionFileWorker(clock: { .distantPast }, root: root)
        try await worker.save(LiveSession(id: "live", startedAt: t0), generation: 1)
        try deliver(worker, margin)
        _ = await worker.fileWatchInbox(now: t0.addingTimeInterval(20))
        let destination = try XCTUnwrap(worker.recordingURL(for: margin.audioPath))
        try plant("audi", at: destination)

        try deliver(worker, margin)
        let answer = try onlyAnswer(await worker.fileWatchInbox(now: t0.addingTimeInterval(30)))
        XCTAssertEqual(answer.outcome, .alreadyFiled)
        XCTAssertEqual(try Data(contentsOf: destination), Data("audio-m1".utf8))
    }

    func testADifferentRecordingIsNeverOverwrittenWithoutAChecksumAndTheInboxKeepsItsCopy() async throws {
        // A Watch that sent no checksum: nothing proves the new copy is the right one.
        let margin = WatchMarginTransfer(id: "m1", wallStart: t0.addingTimeInterval(10), durationMs: 2_000)
        let worker = try await workerHolding(margin)
        let destination = try XCTUnwrap(worker.recordingURL(for: margin.audioPath))
        try plant("another recording", at: destination)

        try deliver(worker, margin)
        let answer = try onlyAnswer(await worker.fileWatchInbox(now: t0.addingTimeInterval(30)))
        XCTAssertEqual(answer.outcome, .rejected)
        XCTAssertEqual(answer.reason, WatchMarginAnswer.differentCopyWords)
        XCTAssertEqual(try Data(contentsOf: destination), Data("another recording".utf8))
        let inbox = try WatchMarginInbox(directory: try XCTUnwrap(worker.receivedDirectory))
        XCTAssertNotEqual(inbox.entry(margin.captureId)?.state, .incorporated, "not marked dealt with")
        let stored = try XCTUnwrap(inbox.audioURL(margin.captureId))
        XCTAssertEqual(try Data(contentsOf: stored), Data("audio-m1".utf8), "the inbox keeps the arriving copy")
    }

    func testAnInterruptedCopyLeavesTheDestinationAsItWasAndNoHalfFile() throws {
        let source = root.appending(path: "source.m4a")
        try plant("audio-m1", at: source)
        let destination = root.appending(path: "recordings/watch-m1.m4a")
        let interrupted: (URL, URL) throws -> Void = { _, to in
            try Data("aud".utf8).write(to: to)
            throw CocoaError(.fileWriteOutOfSpace)
        }
        let hold = WatchRecordingHold.ensure(destination, from: source, expected: sha("audio-m1"), watchSent: sha("audio-m1"), copy: interrupted)
        XCTAssertEqual(hold, .missing)
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: destination.deletingLastPathComponent().path), [])
    }

    func testAFullDiskLeavesADifferentRecordingInPlace() throws {
        let source = root.appending(path: "source.m4a")
        try plant("audio-m1", at: source)
        let destination = root.appending(path: "recordings/watch-m1.m4a")
        try plant("older", at: destination)
        let full: (URL, URL) throws -> Void = { _, _ in throw CocoaError(.fileWriteOutOfSpace) }
        let hold = WatchRecordingHold.ensure(destination, from: source, expected: sha("audio-m1"), watchSent: sha("audio-m1"), copy: full)
        XCTAssertEqual(hold, .different)
        XCTAssertEqual(try Data(contentsOf: destination), Data("older".utf8))
        XCTAssertEqual(try files(besides: destination), [])
    }

    // MARK: A new Watch with a phone from before this fix

    /// What a phone before #6532 answered a retried refusal: "already filed", the same bytes, no place.
    private func oldPhonesAnswer(_ transfer: WatchMarginTransfer) -> WatchMarginAnswer {
        let receipt = WatchMarginReceipt(captureId: transfer.captureId, sha256: transfer.sha256, status: .duplicate)
        return WatchMarginAnswer(receipt: receipt, outcome: .alreadyFiled)
    }

    private func refusedThenRetried(_ transfer: WatchMarginTransfer) -> WatchMarginLedger {
        var ledger = ledgerHolding(transfer)
        let receipt = WatchMarginReceipt(captureId: transfer.captureId, sha256: transfer.sha256, status: .stored)
        let words = LiveSessionFiling.RejectReason.sessionDeleted.words
        _ = ledger.apply(WatchMarginAnswer(receipt: receipt, outcome: .rejected, reason: words), now: t0)
        ledger.retry(transfer.id)
        _ = ledger.markSent(transfer.id, now: t0.addingTimeInterval(1))
        return ledger
    }

    func testAnOldPhonesAlreadyFiledAfterARefusalIsNoProofAndTheCopyStays() {
        let margin = spoken("m1", at: 300)
        var ledger = refusedThenRetried(margin)
        XCTAssertEqual(ledger.apply(oldPhonesAnswer(margin), now: t0.addingTimeInterval(2)), .rejected)
        XCTAssertEqual(ledger.holdingIds, ["m1"])
        let words = LiveSessionFiling.RejectReason.sessionDeleted.words
        XCTAssertEqual(ledger.display("m1", now: t0.addingTimeInterval(2)), .couldNotFile(words))
    }

    func testAfterARefusalAFilingThatNamesItsSessionStillLetsGo() {
        let margin = spoken("m1", at: 300)
        var ledger = refusedThenRetried(margin)
        var answer = oldPhonesAnswer(margin)
        answer.sessionId = "lecture-2"
        answer.filedIn = "Lecture"
        XCTAssertEqual(ledger.apply(answer, now: t0.addingTimeInterval(2)), .filed(fileName: "m1.m4a"))

        var other = refusedThenRetried(spoken("m2", at: 300))
        let filed = WatchMarginAnswer(
            receipt: WatchMarginReceipt(captureId: "m2", sha256: sha("audio-m2"), status: .stored), outcome: .filed,
            sessionId: "quick-1", filedIn: "a quick session"
        )
        XCTAssertEqual(other.apply(filed, now: t0.addingTimeInterval(2)), .filed(fileName: "m2.m4a"))
    }

    func testARefusalIsRememberedAcrossTheWatchsSavedState() throws {
        let margin = spoken("m1", at: 300)
        let ledger = refusedThenRetried(margin)
        let data = try JSONEncoder().encode(ledger)
        var reloaded = try JSONDecoder().decode(WatchMarginLedger.self, from: data)
        XCTAssertEqual(reloaded.apply(oldPhonesAnswer(margin), now: t0.addingTimeInterval(2)), .rejected)
        XCTAssertEqual(reloaded.holdingIds, ["m1"])
    }

    func testARefusalSavedByTheBuildBeforeThisOneIsStillNoProofAfterRetry() throws {
        // The previous Watch build saved a refused Margin with its reason only in the status.
        let margin = spoken("m1", at: 300)
        var refused = ledgerHolding(margin)
        let receipt = WatchMarginReceipt(captureId: "m1", sha256: margin.sha256, status: .stored)
        let words = LiveSessionFiling.RejectReason.sessionDeleted.words
        _ = refused.apply(WatchMarginAnswer(receipt: receipt, outcome: .rejected, reason: words), now: t0)
        let older = try savedWithoutRefusal(refused)

        var ledger = try JSONDecoder().decode(WatchMarginLedger.self, from: older)
        ledger.retry("m1")
        _ = ledger.markSent("m1", now: t0.addingTimeInterval(1))
        XCTAssertEqual(ledger.apply(oldPhonesAnswer(margin), now: t0.addingTimeInterval(2)), .rejected)
        XCTAssertEqual(ledger.holdingIds, ["m1"])
    }

    /// The ledger as a Watch build before #6532 saved it: the same keys, with no `refusedFor`.
    private func savedWithoutRefusal(_ ledger: WatchMarginLedger) throws -> Data {
        let saved = try JSONEncoder().encode(ledger)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: saved) as? [String: Any])
        let held = try XCTUnwrap(object["held"] as? [[String: Any]])
        XCTAssertTrue(held.contains { $0["refusedFor"] != nil }, "the field this strips is really written")
        object["held"] = held.map { row -> [String: Any] in
            var old = row
            old["refusedFor"] = nil
            return old
        }
        return try JSONSerialization.data(withJSONObject: object)
    }

    func testAWatchStateSavedByTheBuildBeforeThisOneStillLoads() throws {
        // A held Margin as the previous Watch build saved it: the same keys, with no record of a refusal.
        let older = try savedWithoutRefusal(refusedThenRetried(spoken("m1", at: 300)))
        let ledger = try JSONDecoder().decode(WatchMarginLedger.self, from: older)
        XCTAssertEqual(ledger.holdingIds, ["m1"])
    }
}
