import Foundation
import XCTest
@testable import SessionKit

/// #6552: a Watch Margin the phone wrote onto the item it was playing is answered with the place ("this episode") and
/// the time on every path: the first answer, a repeat, a hello and the fast lane. The Watch shows it on one line above
/// its buttons in the words of the button it landed on. The phone's half runs on its real file worker and real files;
/// the Watch's half is its ledger.
final class WatchEpisodePlacementAnswerTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "watch-episode-\(UUID().uuidString)", directoryHint: .isDirectory)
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

    private func spoken(_ id: String, at offset: TimeInterval) -> WatchMarginTransfer {
        WatchMarginTransfer(id: id, wallStart: t0.addingTimeInterval(offset), durationMs: 2_000, sha256: sha("audio-\(id)"))
    }

    private func deliver(_ worker: LiveSessionFileWorker, _ transfer: WatchMarginTransfer) throws {
        let received = root.appending(path: "received-\(UUID().uuidString).m4a")
        try Data("audio-\(transfer.id)".utf8).write(to: received)
        try worker.storeIncoming(fileAt: received, transfer: transfer)
    }

    private var run: LiveSessionFiling.PlayerRun {
        LiveSessionFiling.PlayerRun(itemId: "ep", startedAt: t0, endedAt: t0.addingTimeInterval(800), startPositionMs: 650_000, rate: 1)
    }

    /// The phone wrote the Margin onto the item at 12:30 and its answer was lost.
    private func placedOnTheItem(_ margin: WatchMarginTransfer) async throws -> (LiveSessionFileWorker, WatchMarginAnswer?) {
        let worker = LiveSessionFileWorker(clock: { .distantPast }, root: root)
        try deliver(worker, margin)
        let pass = await worker.fileWatchInbox(playerRuns: [run], now: t0.addingTimeInterval(200))
        let placement = try XCTUnwrap(pass.placements.first)
        return (worker, await worker.completePlacement(placement))
    }

    private func hello(_ ids: [String]) -> WatchEnvelope {
        WatchEnvelope(seq: 1, sentAt: t0, clock: nil, message: .hello(holding: ids))
    }

    // MARK: The phone's answers

    func testTheFirstAnswerNamesThisEpisodeAndTheTime() async throws {
        let (_, answer) = try await placedOnTheItem(spoken("pod", at: 100))
        XCTAssertEqual(answer?.outcome, .filed)
        XCTAssertEqual(answer?.filedIn, "this episode")
        XCTAssertNil(answer?.sessionId)
        XCTAssertEqual(answer?.filedWords, "Filed in this episode, about 12:30")
    }

    func testARepeatNamesThisEpisodeAndTheTime() async throws {
        let margin = spoken("pod", at: 100)
        let (worker, _) = try await placedOnTheItem(margin)
        try deliver(worker, margin)
        let again = await worker.fileWatchInbox(now: t0.addingTimeInterval(300))
        XCTAssertEqual(again.answers.count, 1)
        let answer = try XCTUnwrap(again.answers.first)
        XCTAssertEqual(answer.outcome, .alreadyFiled)
        XCTAssertEqual(answer.filedIn, "this episode", "not 'Filed in your iPhone'")
        XCTAssertEqual(answer.positionMs, 750_000)
        XCTAssertEqual(answer.filedWords, "Filed in this episode, about 12:30")
    }

    func testHelloNamesThisEpisodeAndTheTime() async throws {
        let margin = spoken("pod", at: 100)
        let (worker, _) = try await placedOnTheItem(margin)
        let reply = await worker.applyWatch(hello(["pod"]), now: t0.addingTimeInterval(300))
        XCTAssertEqual(reply.answers.map(\.filedIn), ["this episode"])
        XCTAssertEqual(reply.answers.first?.positionMs, 750_000)
        XCTAssertEqual(reply.answers.first?.outcome, .alreadyFiled)
    }

    func testAMarginsDetailsOnTheFastLaneNameThisEpisode() async throws {
        let margin = spoken("pod", at: 100)
        let (worker, _) = try await placedOnTheItem(margin)
        let details = WatchEnvelope(seq: 2, sentAt: t0, clock: nil, message: .marginDetails(margin))
        let reply = await worker.applyWatch(details, now: t0.addingTimeInterval(300))
        XCTAssertEqual(reply.answers.map(\.filedIn), ["this episode"])
    }

    func testAnEntryFromBeforeThisBuildKeepsTodaysAnswer() async throws {
        let margin = spoken("pod", at: 100)
        _ = try await placedOnTheItem(margin)
        // The build before this one kept no place on the inbox's record: take the new keys off the saved files.
        var stripped = 0
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
        for url in files where url.pathExtension == "json" {
            guard var object = try? JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any],
                  object["placedOnItem"] != nil else { continue }
            object["placedOnItem"] = nil
            object["itemPositionMs"] = nil
            try JSONSerialization.data(withJSONObject: object).write(to: url)
            stripped += 1
        }
        XCTAssertEqual(stripped, 1, "the inbox kept the place on disk")

        let restarted = LiveSessionFileWorker(clock: { .distantPast }, root: root)
        let reply = await restarted.applyWatch(hello(["pod"]), now: t0.addingTimeInterval(300))
        XCTAssertEqual(reply.answers.first?.outcome, .alreadyFiled)
        XCTAssertNil(reply.answers.first?.filedIn)
        XCTAssertNil(reply.answers.first?.positionMs)

        // And a restarted phone with this build's record still names the place.
        let fresh = try await placedOnTheItem(spoken("pod2", at: 110))
        _ = fresh
        let again = LiveSessionFileWorker(clock: { .distantPast }, root: root)
        let named = await again.applyWatch(hello(["pod2"]), now: t0.addingTimeInterval(300))
        XCTAssertEqual(named.answers.first?.filedIn, "this episode")
    }

    func testAMarginTheItemRefusedStillNamesItsSession() async throws {
        let worker = LiveSessionFileWorker(clock: { .distantPast }, root: root, makeId: { "q" })
        let margin = spoken("pod", at: 100)
        try deliver(worker, margin)
        let pass = await worker.fileWatchInbox(playerRuns: [run], now: t0.addingTimeInterval(200))
        let placement = try XCTUnwrap(pass.placements.first)
        let session = await worker.fileAsQuickSession(placement, now: t0.addingTimeInterval(200))
        _ = await worker.completePlacement(placement, in: session)
        let reply = await worker.applyWatch(hello(["pod"]), now: t0.addingTimeInterval(300))
        XCTAssertEqual(reply.answers.first?.filedIn, "a quick session")
    }

    // MARK: Stored records stay readable both ways

    func testTheInboxRecordReadsWithAndWithoutTheNewKeys() throws {
        let metadata = WatchMarginTransferMetadata(
            captureId: "pod", audioFileExtension: "m4a", byteCount: 3, sha256: "abc", durationMs: 2_000, recordedAt: t0, anchor: nil
        )
        var entry = WatchMarginInbox.Entry(
            metadata: metadata, state: .incorporated, transcriptionAttempts: 1, lastError: nil, marginId: "watch-margin-pod"
        )
        let old = try JSONEncoder().encode(entry)
        XCTAssertFalse(String(decoding: old, as: UTF8.self).contains("placedOnItem"), "nothing written when unset")
        XCTAssertNil(try JSONDecoder().decode(WatchMarginInbox.Entry.self, from: old).placedOnItem)

        entry.placedOnItem = true
        entry.itemPositionMs = 750_000
        let new = try JSONEncoder().encode(entry)
        XCTAssertEqual(try JSONDecoder().decode(WatchMarginInbox.Entry.self, from: new), entry)

        // The build before this one reads its own shape: the new keys are ignored.
        struct PreviousEntry: Decodable {
            var metadata: WatchMarginTransferMetadata
            var state: WatchMarginInbox.Entry.State
            var transcriptionAttempts: Int
            var lastError: String?
            var marginId: String?
        }
        XCTAssertEqual(try JSONDecoder().decode(PreviousEntry.self, from: new).state, .incorporated)
    }

    func testTheAnswerFormatOlderWatchesReadIsUnchanged() throws {
        let answer = WatchMarginAnswer(
            receipt: WatchMarginReceipt(captureId: "pod", sha256: "abc", status: .duplicate), outcome: .alreadyFiled,
            filedIn: "this episode", positionMs: 750_000
        )
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(answer)) as? [String: Any]
        XCTAssertEqual(Set(json?.keys.map { $0 } ?? []), ["receipt", "outcome", "filedIn", "positionMs"])
    }

    // MARK: The fast lane

    func testTheFastLaneReplyCarriesThePassAnswers() {
        func answer(_ id: String, _ outcome: WatchMarginAnswer.Outcome, _ filedIn: String?) -> WatchMarginAnswer {
            WatchMarginAnswer(receipt: WatchMarginReceipt(captureId: id, sha256: "", status: .stored), outcome: outcome, filedIn: filedIn)
        }
        let reply = WatchPhoneReply(phoneTime: t0, board: WatchBoard(phoneTime: t0), answers: [answer("a", .alreadyFiled, nil), answer("b", .alreadyFiled, "Lecture")])
        let merged = reply.adding([answer("a", .filed, "this episode"), answer("c", .filed, "this episode")])
        XCTAssertEqual(merged.answers.map(\.receipt.captureId), ["a", "b", "c"])
        XCTAssertEqual(merged.answers.map(\.outcome), [.filed, .alreadyFiled, .filed], "the pass's own answer wins")
        XCTAssertEqual(reply.adding([]), reply)
    }

    // MARK: The Watch's ledger

    private func ledgerRefusedThenRetried(_ transfer: WatchMarginTransfer) -> WatchMarginLedger {
        var ledger = WatchMarginLedger()
        ledger.record(transfer, fileName: "\(transfer.id).m4a", now: t0)
        _ = ledger.markSent(transfer.id, now: t0)
        let receipt = WatchMarginReceipt(captureId: transfer.captureId, sha256: transfer.sha256, status: .stored)
        _ = ledger.apply(WatchMarginAnswer(receipt: receipt, outcome: .rejected, reason: "Your iPhone couldn't file it."), now: t0)
        ledger.retry(transfer.id)
        _ = ledger.markSent(transfer.id, now: t0.addingTimeInterval(1))
        return ledger
    }

    func testAfterARefusalAnAlreadyFiledOnThisEpisodeLetsGo() {
        let margin = spoken("m1", at: 300)
        var ledger = ledgerRefusedThenRetried(margin)
        let answer = WatchMarginAnswer(
            receipt: WatchMarginReceipt(captureId: "m1", sha256: margin.sha256, status: .duplicate), outcome: .alreadyFiled,
            filedIn: "this episode", positionMs: 750_000
        )
        XCTAssertEqual(ledger.apply(answer, now: t0.addingTimeInterval(2)), .filed(fileName: "m1.m4a"))
        XCTAssertEqual(ledger.filed.last?.place, .item)
        XCTAssertEqual(ledger.filed.last?.positionMs, 750_000)
    }

    func testAfterARefusalAnAlreadyFiledNamingNoPlaceIsStillNoProof() {
        let margin = spoken("m1", at: 300)
        var ledger = ledgerRefusedThenRetried(margin)
        let answer = WatchMarginAnswer(
            receipt: WatchMarginReceipt(captureId: "m1", sha256: margin.sha256, status: .duplicate), outcome: .alreadyFiled
        )
        XCTAssertEqual(ledger.apply(answer, now: t0.addingTimeInterval(2)), .rejected)
        XCTAssertEqual(ledger.holdingIds, ["m1"])
    }

    func testFiledRowsSavedByAnEarlierBuildStillRead() throws {
        let json = """
        {"held":[],"deleted":[],"filed":[
          {"id":"a","words":"Filed in what was playing, about 12:30","filedAt":0},
          {"id":"b","words":"Filed in Lecture, about 1:10","sessionId":"lec","filedAt":0},
          {"id":"c","words":"Filed in a quick session","sessionId":"quick-1","filedAt":0},
          {"id":"d","words":"Filed in your iPhone","filedAt":0},
          {"id":"e","words":"Filed in this episode","place":"somewhere-new","positionMs":"x","filedAt":0}
        ]}
        """
        let ledger = try JSONDecoder().decode(WatchMarginLedger.self, from: Data(json.utf8))
        XCTAssertEqual(ledger.filed.map(\.id), ["a", "b", "c", "d", "e"], "no row is lost")
        XCTAssertEqual(ledger.filed.map(\.resolvedPlace), [.item, .session, .quick, .unknown, .unknown])
        XCTAssertNil(ledger.filed.last?.positionMs)
        // And a record this build writes reads back the same.
        let again = try JSONDecoder().decode(WatchMarginLedger.self, from: JSONEncoder().encode(ledger))
        XCTAssertEqual(again, ledger)
    }

    // MARK: The one line above the buttons

    private func filed(_ answer: WatchMarginAnswer, id: String = "m1") -> WatchMarginLedger {
        var ledger = WatchMarginLedger()
        let margin = WatchMarginTransfer(id: id, wallStart: t0, durationMs: 2_000)
        ledger.record(margin, fileName: "\(id).m4a", now: t0)
        _ = ledger.markSent(id, now: t0)
        _ = ledger.apply(answer, now: t0)
        return ledger
    }

    private func answer(_ filedIn: String?, session: String? = nil, positionMs: Int? = nil) -> WatchMarginAnswer {
        WatchMarginAnswer(
            receipt: WatchMarginReceipt(captureId: "m1", sha256: "", status: .stored), outcome: .filed,
            sessionId: session, filedIn: filedIn, positionMs: positionMs
        )
    }

    func testTheHeadlineIsOneShortLineInTheButtonsWords() {
        struct Row { let answer: WatchMarginAnswer; let words: String; let time: String?; let tint: WatchMarginLedger.Headline.Tint; let spoken: String }
        let rows = [
            Row(answer: answer("this episode", positionMs: 750_000), words: "On this episode", time: "12:30", tint: .episode,
                spoken: "Filed in this episode, about 12 minutes 30 seconds"),
            Row(answer: answer("what was playing", positionMs: 750_000), words: "On this episode", time: "12:30", tint: .episode,
                spoken: "Filed in what was playing, about 12 minutes 30 seconds"),
            Row(answer: answer("this episode"), words: "On this episode", time: nil, tint: .episode, spoken: "Filed in this episode"),
            Row(answer: answer("Lecture", session: "lec", positionMs: 70_000), words: "On the session", time: "1:10", tint: .session,
                spoken: "Filed in Lecture, about 1 minute 10 seconds"),
            Row(answer: answer("A very long session name that would never fit on one line of a 41 mm Watch", session: "long", positionMs: 3_723_000),
                words: "On the session", time: "1:02:03", tint: .session,
                spoken: "Filed in A very long session name that would never fit on one line of a 41 mm Watch, about 1 hour 2 minutes 3 seconds"),
            Row(answer: answer("a quick session", session: "quick-1", positionMs: 5_000), words: "In a quick session", time: nil, tint: .plain,
                spoken: "Filed in a quick session"),
            Row(answer: answer(nil), words: "Filed on your iPhone", time: nil, tint: .plain, spoken: "Filed in your iPhone"),
        ]
        for row in rows {
            let headline = filed(row.answer).headline("m1", now: t0)
            XCTAssertEqual(headline?.words, row.words, row.spoken)
            XCTAssertEqual(headline?.time, row.time, row.spoken)
            XCTAssertEqual(headline?.tint, row.tint, row.spoken)
            XCTAssertEqual(headline?.symbol, "checkmark", row.spoken)
            XCTAssertEqual(headline?.spoken, row.spoken)
            XCTAssertLessThanOrEqual(headline?.words.count ?? 99, 20, "fits one line on a 41 mm Watch")
        }
    }

    func testTheHeadlineForAMarginStillHeld() {
        var ledger = WatchMarginLedger()
        let margin = WatchMarginTransfer(id: "m1", wallStart: t0, durationMs: 2_000)
        ledger.record(margin, fileName: "m1.m4a", now: t0)
        XCTAssertEqual(ledger.headline("m1", now: t0)?.words, "Saved on Watch")
        XCTAssertEqual(ledger.headline("m1", now: t0.addingTimeInterval(WatchContract.waitingAfter))?.words, "Waiting for iPhone")
        _ = ledger.markSent("m1", now: t0)
        _ = ledger.apply(WatchMarginAnswer(
            receipt: WatchMarginReceipt(captureId: "m1", sha256: "", status: .stored), outcome: .rejected, reason: "Session deleted."
        ), now: t0)
        let refused = ledger.headline("m1", now: t0)
        XCTAssertEqual(refused?.words, "Not filed")
        XCTAssertEqual(refused?.symbol, "exclamationmark.triangle")
        XCTAssertEqual(refused?.spoken, "Not filed: Session deleted.")
        XCTAssertNil(ledger.headline("other", now: t0))
    }
}
