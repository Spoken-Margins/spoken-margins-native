import Foundation
import XCTest
@testable import SessionKit

/// #6551: a phone with no room for a Watch Margin says so, the Watch keeps the recording until the phone confirms it
/// filed it, and a send nobody answers backs off instead of going out again every ten minutes. The phone's half runs on
/// its real file worker and real files; the Watch's half is its ledger.
final class WatchFullPhoneTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private var root: URL!

    /// Which step fails, and with what, while a test says so.
    private final class Fault: @unchecked Sendable {
        private let lock = NSLock()
        private var failing: (stage: WatchStoreStage, error: any Error)?

        func set(_ stage: WatchStoreStage, _ error: any Error = CocoaError(.fileWriteOutOfSpace)) {
            lock.withLock { failing = (stage, error) }
        }

        func clear() { lock.withLock { failing = nil } }

        func check(_ stage: WatchStoreStage) throws {
            if let failing = lock.withLock({ failing }), failing.stage == stage { throw failing.error }
        }
    }

    private let fault = Fault()

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "watch-full-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func makeWorker() -> LiveSessionFileWorker {
        let fault = fault
        return LiveSessionFileWorker(clock: { .distantPast }, root: root, storeFault: { try fault.check($0) })
    }

    private func spoken(_ id: String, at offset: TimeInterval = 100) -> WatchMarginTransfer {
        let url = root.appending(path: "sha-\(UUID().uuidString)")
        try? Data("audio-\(id)".utf8).write(to: url)
        let sha = (try? WatchMarginFolderStore<WatchMarginInbox.Entry>.digest(of: url).sha256) ?? ""
        return WatchMarginTransfer(id: id, wallStart: t0.addingTimeInterval(offset), durationMs: 2_000, sha256: sha)
    }

    @discardableResult
    private func deliver(_ worker: LiveSessionFileWorker, _ transfer: WatchMarginTransfer) throws -> URL {
        let received = root.appending(path: "received-\(UUID().uuidString).m4a")
        try Data("audio-\(transfer.id)".utf8).write(to: received)
        try worker.storeIncoming(fileAt: received, transfer: transfer)
        return received
    }

    private func landed(_ worker: LiveSessionFileWorker) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: worker.inboxDirectory!.path)) ?? []).sorted()
    }

    private func message(_ message: WatchMessage) -> WatchEnvelope {
        WatchEnvelope(seq: 1, sentAt: t0, clock: nil, message: message)
    }

    /// A Watch ledger that has recorded and sent this Margin.
    private func sent(_ transfer: WatchMarginTransfer) -> WatchMarginLedger {
        var ledger = WatchMarginLedger()
        ledger.record(transfer, fileName: "\(transfer.id).m4a", now: t0)
        _ = ledger.markSent(transfer.id, now: t0)
        return ledger
    }

    private var posix: NSError { NSError(domain: NSPOSIXErrorDomain, code: Int(POSIXErrorCode.ENOSPC.rawValue)) }

    // MARK: What counts as full

    func testOnlyOutOfSpaceRefuses() {
        let margin = spoken("m1")
        let full: [any Error] = [
            CocoaError(.fileWriteOutOfSpace), posix,
            CocoaError(.fileWriteUnknown, userInfo: [NSUnderlyingErrorKey: posix]),
            SessionKitError.persistenceFailed("step_save:13:database or disk is full"),
            SessionKitError.persistenceFailed("step_insert_new_margin:13"),
            SessionKitError.persistenceFailed("database or disk is full")
        ]
        for error in full {
            let answer = WatchStoreRefusal.answer(transfer: margin, error: error)
            XCTAssertEqual(answer?.outcome, .rejected, "\(error)")
            XCTAssertEqual(answer?.reason, "iPhone full. Free space, then Retry.", "\(error)")
            XCTAssertEqual(answer?.confirmsFiled, false, "a refusal never lets the Watch delete: \(error)")
        }
        let other: [any Error] = [
            CocoaError(.fileWriteNoPermission), CocoaError(.fileWriteUnknown),
            NSError(domain: NSPOSIXErrorDomain, code: Int(POSIXErrorCode.EPERM.rawValue)),
            SessionKitError.persistenceFailed("step_save:5:database is locked")
        ]
        for error in other { XCTAssertNil(WatchStoreRefusal.answer(transfer: margin, error: error), "\(error)") }
    }

    // MARK: Landing

    func testAFullPhoneThatCannotLandTheFileRefusesAndTheWatchKeepsIt() async throws {
        let worker = makeWorker()
        let margin = spoken("m1")
        fault.set(.landing)
        var failure: (any Error)?
        do { try deliver(worker, margin) } catch { failure = error }
        let answer = await worker.refuseUnlanded(margin, error: try XCTUnwrap(failure))
        XCTAssertEqual(answer?.reason, WatchMarginAnswer.notStoredWords)
        var ledger = sent(margin)
        XCTAssertEqual(ledger.apply(try XCTUnwrap(answer), now: t0), .rejected)
        XCTAssertEqual(ledger.holdingIds, ["m1"])
        XCTAssertEqual(ledger.due(now: t0.addingTimeInterval(86_400), inFlight: []), [], "no resend until Retry")
    }

    func testAPermissionFailureAnswersNothing() async throws {
        let answer = await makeWorker().refuseUnlanded(spoken("m1"), error: CocoaError(.fileWriteNoPermission))
        XCTAssertNil(answer)
    }

    func testALandingFailureOfAMarginAlreadyFiledAnswersFiled() async throws {
        let worker = makeWorker()
        let margin = spoken("m1")
        try deliver(worker, margin)
        _ = await worker.fileWatchInbox(now: t0.addingTimeInterval(200))
        let answer = await worker.refuseUnlanded(margin, error: CocoaError(.fileWriteOutOfSpace))
        XCTAssertEqual(answer?.confirmsFiled, true)
    }

    // MARK: Filing

    func testAFilingFailureKeepsTheLandedFilesAndFilesThemOnceThereIsRoom() async throws {
        let worker = makeWorker()
        let margin = spoken("m1")
        try deliver(worker, margin)
        fault.set(.filing)
        let full = await worker.fileWatchInbox(now: t0.addingTimeInterval(200))
        XCTAssertEqual(full.answers.map(\.reason), [WatchMarginAnswer.notStoredWords])
        XCTAssertEqual(landed(worker), ["watch-m1.full", "watch-m1.json", "watch-m1.m4a"])
        var ledger = sent(margin)
        XCTAssertEqual(ledger.apply(full.answers[0], now: t0), .rejected)

        let again = await worker.fileWatchInbox(now: t0.addingTimeInterval(210))
        XCTAssertEqual(again.answers, [], "not repeated with every pass")
        let hello = await worker.applyWatch(message(.hello(holding: ["m1"])), now: t0.addingTimeInterval(220))
        XCTAssertEqual(hello.answers.map(\.reason), [WatchMarginAnswer.notStoredWords], "a hello is told again")

        fault.clear()
        let filed = await worker.fileWatchInbox(now: t0.addingTimeInterval(300))
        XCTAssertEqual(filed.answers.map(\.outcome), [.filed])
        XCTAssertEqual(ledger.apply(filed.answers[0], now: t0), .filed(fileName: "m1.m4a"))
        XCTAssertEqual(ledger.apply(filed.answers[0], now: t0), .ignored, "the confirmation arriving twice changes nothing")
        XCTAssertEqual(ledger.holdingIds, [])
        XCTAssertEqual(landed(worker), ["watch-m1.full"], "only the empty note that it was once refused")
    }

    func testRetryThatFailsAgainIsToldAgainAndOneThatWorksFiles() async throws {
        let worker = makeWorker()
        let margin = spoken("m1")
        try deliver(worker, margin)
        fault.set(.filing)
        let first = await worker.fileWatchInbox(now: t0.addingTimeInterval(200))
        var ledger = sent(margin)
        _ = ledger.apply(try XCTUnwrap(first.answers.first), now: t0)

        ledger.retry("m1")
        XCTAssertEqual(ledger.due(now: t0, inFlight: []), ["m1"])
        _ = ledger.markSent("m1", now: t0)
        try deliver(worker, margin)
        await worker.watchMarginArrived(captureId: margin.captureId)
        let second = await worker.fileWatchInbox(now: t0.addingTimeInterval(260))
        XCTAssertEqual(second.answers.map(\.reason), [WatchMarginAnswer.notStoredWords])
        XCTAssertEqual(ledger.apply(second.answers[0], now: t0), .rejected)

        fault.clear()
        ledger.retry("m1")
        _ = ledger.markSent("m1", now: t0)
        try deliver(worker, margin)
        await worker.watchMarginArrived(captureId: margin.captureId)
        let third = await worker.fileWatchInbox(now: t0.addingTimeInterval(300))
        XCTAssertEqual(ledger.apply(try XCTUnwrap(third.answers.first), now: t0), .filed(fileName: "m1.m4a"))
    }

    func testAFullPhoneRefusesAMarginAimedAtASessionToo() async throws {
        let worker = makeWorker()
        _ = await worker.applyWatch(message(.sessionStart(WatchSessionInfo(id: "s1", kind: .paper, title: "Paper", owner: .watch, startedAt: t0))), now: t0)
        var margin = spoken("m1")
        margin.sessionId = "s1"
        try deliver(worker, margin)
        fault.set(.filing)
        let full = await worker.fileWatchInbox(now: t0.addingTimeInterval(200))
        XCTAssertEqual(full.answers.map(\.outcome), [.rejected])
        fault.clear()
        let filed = await worker.fileWatchInbox(now: t0.addingTimeInterval(300))
        XCTAssertEqual(filed.answers.map(\.sessionId), ["s1"])
    }

    func testAPlacementNeitherTheItemNorASessionCanTakeIsRefusedAndKept() async throws {
        let worker = makeWorker()
        let margin = spoken("pod")
        try deliver(worker, margin)
        let run = LiveSessionFiling.PlayerRun(itemId: "ep", startedAt: t0, endedAt: t0.addingTimeInterval(800), startPositionMs: 650_000, rate: 1)
        let pass = await worker.fileWatchInbox(playerRuns: [run], now: t0.addingTimeInterval(200))
        let placement = try XCTUnwrap(pass.placements.first)
        let quiet = await worker.refusePlacement(placement, errors: [CocoaError(.fileWriteNoPermission)])
        XCTAssertNil(quiet)
        let answer = await worker.refusePlacement(placement, errors: [SessionKitError.persistenceFailed("step_save:13:database or disk is full")])
        XCTAssertEqual(answer?.reason, WatchMarginAnswer.notStoredWords)
        XCTAssertEqual(landed(worker), ["watch-pod.full", "watch-pod.json", "watch-pod.m4a"])
    }

    // MARK: Delete wins

    func testDeleteAfterARefusalMeansNothingIsFiledOnceThereIsRoom() async throws {
        let worker = makeWorker()
        let margin = spoken("m1")
        try deliver(worker, margin)
        fault.set(.filing)
        _ = await worker.fileWatchInbox(now: t0.addingTimeInterval(200))
        fault.clear()
        await worker.dropLandedWatchMargin(id: "m1")
        let after = await worker.fileWatchInbox(now: t0.addingTimeInterval(300))
        XCTAssertEqual(after.answers, [])
        XCTAssertEqual(after.filed, [])
        XCTAssertEqual(landed(worker), ["watch-m1.full"])
    }

    func testDeleteStillWinsWhenALaunchPassFiledItOnTheItemFirst() async throws {
        let margin = spoken("pod")
        let run = LiveSessionFiling.PlayerRun(itemId: "ep", startedAt: t0, endedAt: t0.addingTimeInterval(800), startPositionMs: 650_000, rate: 1)
        let first = makeWorker()
        try deliver(first, margin)
        fault.set(.filing)
        _ = await first.fileWatchInbox(playerRuns: [run], now: t0.addingTimeInterval(200))
        fault.clear()

        // The app was ended. Its next launch files the kept copy before the Watch's Delete is read.
        let relaunched = makeWorker()
        let pass = await relaunched.fileWatchInbox(playerRuns: [run], now: t0.addingTimeInterval(300))
        _ = await relaunched.completePlacement(try XCTUnwrap(pass.placements.first))
        let keeps = await relaunched.keepsOnItem(watchMarginId: "pod")
        XCTAssertFalse(keeps, "the Watch showed it as not filed, so Delete takes it off the item")
    }

    func testAMarginTheWatchOnlySawWaitingStaysOnItsItem() async throws {
        let worker = makeWorker()
        let run = LiveSessionFiling.PlayerRun(itemId: "ep", startedAt: t0, endedAt: t0.addingTimeInterval(800), startPositionMs: 650_000, rate: 1)
        try deliver(worker, spoken("pod"))
        let pass = await worker.fileWatchInbox(playerRuns: [run], now: t0.addingTimeInterval(200))
        _ = await worker.completePlacement(try XCTUnwrap(pass.placements.first))
        let keeps = await worker.keepsOnItem(watchMarginId: "pod")
        XCTAssertTrue(keeps)
    }

    func testARetryThatArrivesIsAWaitingMarginAgainSoItStaysOnItsItem() async throws {
        let margin = spoken("pod")
        let run = LiveSessionFiling.PlayerRun(itemId: "ep", startedAt: t0, endedAt: t0.addingTimeInterval(800), startPositionMs: 650_000, rate: 1)
        let worker = makeWorker()
        try deliver(worker, margin)
        fault.set(.filing)
        _ = await worker.fileWatchInbox(playerRuns: [run], now: t0.addingTimeInterval(200))
        fault.clear()

        try deliver(worker, margin) // the Retry's copy
        await worker.watchMarginArrived(captureId: margin.captureId)
        let pass = await worker.fileWatchInbox(playerRuns: [run], now: t0.addingTimeInterval(300))
        _ = await worker.completePlacement(try XCTUnwrap(pass.placements.first))
        let keeps = await worker.keepsOnItem(watchMarginId: "pod")
        XCTAssertTrue(keeps, "the Watch showed it waiting, not refused (#6521)")
    }

    func testALateLandingRefusalLeavesANewerCopyAlone() async throws {
        let worker = makeWorker()
        let margin = spoken("m1")
        try deliver(worker, margin) // the second try landed before the first one's refusal ran
        let answer = await worker.refuseUnlanded(margin, error: CocoaError(.fileWriteOutOfSpace))
        XCTAssertNil(answer)
        XCTAssertEqual(landed(worker), ["watch-m1.json", "watch-m1.m4a"])
    }

    func testAFailedLandingLeavesAnEarlierKeptCopyWhole() async throws {
        let worker = makeWorker()
        let margin = spoken("m1")
        try deliver(worker, margin)
        let missing = root.appending(path: "never-arrived.m4a")
        XCTAssertThrowsError(try worker.storeIncoming(fileAt: missing, transfer: margin))
        XCTAssertEqual(landed(worker), ["watch-m1.json", "watch-m1.m4a"])
    }

    // MARK: Marks

    func testAMarkIsNotRefusedWhenThereIsRoom() async throws {
        let worker = makeWorker()
        let mark = WatchMarginTransfer(id: "mark-1", wallStart: t0.addingTimeInterval(10), durationMs: 0)
        let reply = await worker.applyWatch(message(.mark(mark)), now: t0.addingTimeInterval(20))
        XCTAssertEqual(reply.answers.map(\.outcome), [.filed])
    }

    // MARK: The Watch: a failed transfer and a silent phone

    func testAFullPhoneFoundByTheTransferItselfRefuses() {
        var ledger = sent(spoken("m1"))
        ledger.transferFailed("m1", error: "full", phoneFull: true)
        XCTAssertEqual(ledger.display("m1", now: t0), .couldNotFile(WatchMarginAnswer.notStoredWords))
        XCTAssertEqual(ledger.due(now: t0.addingTimeInterval(86_400), inFlight: []), [])
        ledger.retry("m1")
        XCTAssertEqual(ledger.due(now: t0, inFlight: []), ["m1"])
    }

    func testAPhoneThatFiledItAfterAFullTransferStillLetsTheWatchGo() throws {
        var ledger = sent(spoken("m1"))
        ledger.transferFailed("m1", error: "full", phoneFull: true)
        let receipt = WatchMarginReceipt(captureId: "m1", sha256: "", status: .duplicate)
        let filed = WatchMarginAnswer(receipt: receipt, outcome: .filed, filedIn: "this episode")
        XCTAssertEqual(ledger.apply(filed, now: t0), .filed(fileName: "m1.m4a"))
    }

    func testAnUnansweredMarginBacksOffToTwoHours() {
        var ledger = sent(spoken("m1"))
        var last = t0
        for minutes in [10.0, 20, 40, 80, 120, 120] {
            XCTAssertEqual(ledger.due(now: last.addingTimeInterval(minutes * 60 - 1), inFlight: []), [], "\(minutes)")
            let next = last.addingTimeInterval(minutes * 60)
            XCTAssertEqual(ledger.due(now: next, inFlight: []), ["m1"], "\(minutes)")
            _ = ledger.markSent("m1", now: next)
            last = next
        }
        ledger.retry("m1")
        _ = ledger.markSent("m1", now: last)
        XCTAssertEqual(ledger.due(now: last.addingTimeInterval(600), inFlight: []), ["m1"], "Retry starts the wait again")
    }

    func testHelloSendsAgainOnlyAfterTenMinutes() {
        var ledger = sent(spoken("m1"))
        ledger.unansweredAfterHello(answered: [], inFlight: [], now: t0.addingTimeInterval(599))
        XCTAssertEqual(ledger.due(now: t0.addingTimeInterval(599), inFlight: []), [])
        ledger.unansweredAfterHello(answered: [], inFlight: [], now: t0.addingTimeInterval(600))
        XCTAssertEqual(ledger.due(now: t0.addingTimeInterval(600), inFlight: []), ["m1"])
    }

    func testAFourthFailedTransferInARowWaits() {
        var ledger = sent(spoken("m1"))
        for attempt in 1...3 {
            ledger.transferFailed("m1", error: "lost", now: t0)
            XCTAssertEqual(ledger.due(now: t0, inFlight: []), ["m1"], "\(attempt)")
            _ = ledger.markSent("m1", now: t0)
        }
        ledger.transferFailed("m1", error: "lost", now: t0)
        XCTAssertEqual(ledger.due(now: t0, inFlight: []), [])
    }

    func testATransferThatFailsLateStillWaitsFromTheFailure() {
        var ledger = sent(spoken("m1"))
        for _ in 1...3 { _ = ledger.markSent("m1", now: t0) }
        let failed = t0.addingTimeInterval(90 * 60) // held by WatchConnectivity past its 80 minute wait
        ledger.transferFailed("m1", error: "timed out", now: failed)
        XCTAssertEqual(ledger.due(now: failed.addingTimeInterval(80 * 60 - 1), inFlight: []), [])
        XCTAssertEqual(ledger.due(now: failed.addingTimeInterval(80 * 60), inFlight: []), ["m1"])
    }

    func testADamagedCopyIsSentAgainAtOnceOnlyTheFirstTime() {
        var ledger = sent(spoken("m1"))
        let damaged = WatchMarginAnswer(
            receipt: WatchMarginReceipt(captureId: "m1", sha256: "", status: .checksumMismatch), outcome: .rejected)
        XCTAssertEqual(ledger.apply(damaged, now: t0), .willResend)
        XCTAssertEqual(ledger.due(now: t0, inFlight: []), ["m1"])
        _ = ledger.markSent("m1", now: t0)
        XCTAssertEqual(ledger.apply(damaged, now: t0), .willResend)
        XCTAssertEqual(ledger.due(now: t0, inFlight: []), [])
    }

    func testARowSavedByAnEarlierBuildWaitsTenMinutes() throws {
        let ledger = sent(spoken("m1"))
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: WatchContractCoding.encoder.encode(ledger)) as? [String: Any])
        var rows = try XCTUnwrap(object["held"] as? [[String: Any]])
        rows[0]["unansweredSends"] = nil
        object["held"] = rows
        let old = try WatchContractCoding.decoder.decode(WatchMarginLedger.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(old.held("m1")?.unansweredSends)
        XCTAssertEqual(old.due(now: t0.addingTimeInterval(600), inFlight: []), ["m1"])
    }

    // MARK: What the Watch shows

    func testTheLinkTheRestartAndTheNotice() {
        var ledger = sent(spoken("m1"))
        XCTAssertEqual(ledger.waitingLink?.words, "1 waiting")
        XCTAssertNil(ledger.shownMarginId(lastMarginId: nil))
        ledger.record(spoken("m2"), fileName: "m2.m4a", now: t0.addingTimeInterval(1))
        let before = ledger.refusedIds
        ledger.transferFailed("m1", error: "full", phoneFull: true)
        XCTAssertEqual(ledger.refusedIds.subtracting(before), ["m1"])
        XCTAssertEqual(ledger.waitingLink?.words, "1 not filed")
        XCTAssertEqual(ledger.waitingLink?.spoken, "1 not filed. Opens Waiting.")
        XCTAssertEqual(ledger.shownMarginId(lastMarginId: nil), "m1", "after a restart the refused one shows")
        XCTAssertEqual(ledger.shownMarginId(lastMarginId: "m2"), "m2")
        let refusal = ledger.display("m1", now: t0)
        XCTAssertTrue(WatchStatusSlot.noticeGivesWay(WatchRecordingCut.note, to: refusal))
        XCTAssertFalse(WatchStatusSlot.noticeGivesWay("Nothing was heard", to: refusal))
        XCTAssertFalse(WatchStatusSlot.noticeGivesWay(WatchRecordingCut.note, to: ledger.display("m2", now: t0)))
        XCTAssertEqual(WatchDeleteAsk(ledger.held("m1")!, timeZone: TimeZone(identifier: "UTC")!).detail, "Not filed · 0:02")
    }
}
