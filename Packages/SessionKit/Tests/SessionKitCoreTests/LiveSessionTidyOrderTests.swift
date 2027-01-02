import Foundation
import XCTest
@testable import SessionKit

/// #7238: tidying saves the sessions that took a quick session's Margins before it removes the quick session. Real
/// files; a save is made to fail by putting a folder where the session's file goes, as a full phone would let a delete
/// through and refuse a write.
final class LiveSessionTidyOrderTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private var root: URL!
    private var collection: LiveSessionCollection { LiveSessionCollection(root: root) }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "live-tidy-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func worker() -> LiveSessionFileWorker { LiveSessionFileWorker(clock: { .distantPast }, root: root) }

    private func margin(_ id: String, _ offset: TimeInterval) -> LiveSessionMargin {
        LiveSessionMargin(id: id, text: "", markedAt: t0.addingTimeInterval(offset))
    }

    private func quick(_ id: String, _ margins: [LiveSessionMargin]) -> LiveSession {
        var session = LiveSessionFiling.quickSession(id: id, holding: margins[0])
        for other in margins.dropFirst() { session.add(other) }
        return session
    }

    /// Makes `id`'s file unwritable, and returns what puts it back as a failed atomic write would have left it.
    private func block(_ id: String) throws -> () throws -> Void {
        let file = collection.url(for: id)
        let kept = try Data(contentsOf: file)
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
        try Data().write(to: file.appending(path: "blocker"))
        return {
            try FileManager.default.removeItem(at: file)
            try kept.write(to: file)
        }
    }

    private func ids(_ sessions: [LiveSession]) -> [String] { sessions.flatMap(\.margins).map(\.id).sorted() }

    func testAFiledWatchMarginSurvivesATidyThatCannotSave() async throws {
        let worker = worker()
        let audio = root.appending(path: "received.m4a")
        try Data("audio-pod".utf8).write(to: audio)
        let sha = try WatchMarginFolderStore<WatchMarginInbox.Entry>.digest(of: audio).sha256
        let transfer = WatchMarginTransfer(id: "pod", wallStart: t0.addingTimeInterval(100), durationMs: 2_000, sha256: sha)
        try worker.storeIncoming(fileAt: audio, transfer: transfer)
        let first = await worker.fileWatchInbox(now: t0.addingTimeInterval(200))
        XCTAssertEqual(first.answers.map(\.outcome), [.filed])
        let saved = try await worker.save(LiveSession(id: "live-named", startedAt: t0), generation: 1)
        XCTAssertTrue(saved)
        let unblock = try block("live-named")

        _ = await worker.fileWatchInbox(now: t0.addingTimeInterval(300))
        try unblock()

        let here = await worker.allSessions()
        XCTAssertEqual(ids(here), [transfer.marginId], "same process")
        let relaunched = await self.worker().allSessions()
        XCTAssertEqual(ids(relaunched), [transfer.marginId], "after a relaunch")

        // A later pass tidies again, and this time it goes through.
        _ = await worker.fileWatchInbox(now: t0.addingTimeInterval(400))
        XCTAssertEqual(collection.loadAll().map(\.id), ["live-named"])
        XCTAssertEqual(ids(collection.loadAll()), [transfer.marginId])
    }

    func testAPartlyCoveredQuickSessionIsNotRewrittenWhenTheNamedSaveFails() async throws {
        try collection.save(LiveSession(id: "named", startedAt: t0, endedAt: t0.addingTimeInterval(50)))
        try collection.save(quick("quick", [margin("covered", 10), margin("outside", 900)]))
        let unblock = try block("named")
        _ = await worker().fileWatchInbox(now: t0.addingTimeInterval(1_000))
        try unblock()
        XCTAssertEqual(ids(collection.loadAll()), ["covered", "outside"])
    }

    func testTwoQuickSessionsBothStayWhenTheMergedOneCannotBeSaved() async throws {
        try collection.save(quick("a", [margin("a1", 0), margin("a2", 100)]))
        try collection.save(quick("b", [margin("b1", 50)]))
        let worker = worker()
        _ = await worker.allSessions()
        let unblock = try block("a")
        _ = await worker.fileWatchInbox(now: t0.addingTimeInterval(1_000))
        let here = await worker.allSessions()
        XCTAssertEqual(ids(here), ["a1", "a2", "b1"])
        try unblock()
        XCTAssertEqual(ids(collection.loadAll()), ["a1", "a2", "b1"])
    }

    func testAStaleScreenSaveAfterALaterWriteFailedKeepsWhatAnEarlierSessionTook() async throws {
        let first = LiveSession(id: "n1", startedAt: t0, endedAt: t0.addingTimeInterval(50))
        try collection.save(first)
        try collection.save(LiveSession(id: "n2", startedAt: t0.addingTimeInterval(2_000), endedAt: t0.addingTimeInterval(2_050)))
        try collection.save(quick("a", [margin("a-in", 10), margin("a-out", 900)]))
        try collection.save(quick("b", [margin("b-in", 2_010), margin("b-out", 2_900)]))
        let worker = worker()
        _ = await worker.allSessions()
        let unblock = try block("b")
        _ = await worker.fileWatchInbox(now: t0.addingTimeInterval(3_000))
        try unblock()
        _ = try await worker.save(first, generation: 1)
        let here = await worker.allSessions()
        XCTAssertEqual(ids(here), ["a-in", "a-out", "b-in", "b-out"], "same process")
        let relaunched = await self.worker().allSessions()
        XCTAssertEqual(ids(relaunched), ["a-in", "a-out", "b-in", "b-out"], "after a relaunch")
    }

    func testAMarginDeletedAfterAHalfDoneTidyStaysDeleted() async throws {
        try await assertStaysGone { worker in await worker.forgetMargin(id: "watch-in") }
    }

    func testDiscardingTheQuickSessionAfterAHalfDoneTidyTakesTheOtherCopyToo() async throws {
        try await assertStaysGone { worker in await worker.discard(sessionId: "quick", generation: 1) }
    }

    func testAWatchDeleteAfterAHalfDoneTidyStaysDeleted() async throws {
        try await assertStaysGone { worker in
            _ = await worker.applyWatch(WatchEnvelope(seq: 1, sentAt: Date(), clock: nil, message: .withdraw(id: "in")))
        }
    }

    /// A screen save skips a quick session with nothing left, so the delete itself has to reach the file.
    func testDeletingTheOnlyMarginOfAQuickSessionStaysDeleted() async throws {
        try collection.save(quick("quick", [margin("only", 10)]))
        await worker().forgetMargin(id: "only")
        let relaunched = await worker().allSessions()
        XCTAssertEqual(ids(relaunched), [])
    }

    /// The named session is written, the quick one is not; then `delete` runs and the app is launched again.
    private func assertStaysGone(_ delete: (LiveSessionFileWorker) async -> Void) async throws {
        try collection.save(LiveSession(id: "named", startedAt: t0, endedAt: t0.addingTimeInterval(50)))
        try collection.save(quick("quick", [margin("watch-in", 10), margin("out", 900)]))
        let worker = worker()
        _ = await worker.allSessions()
        let unblock = try block("quick")
        _ = await worker.fileWatchInbox(now: t0.addingTimeInterval(1_000))
        try unblock()
        // `unblock` put the old quick file back, as a failed atomic write would have left it.
        await delete(worker)
        let relaunched = await self.worker().allSessions()
        XCTAssertFalse(ids(relaunched).contains("watch-in"))
    }

    /// The app ended after the session that took the Margin was saved and before the quick session was removed.
    func testARelaunchBetweenSaveAndRemoveShowsTheMarginOnce() async throws {
        var named = LiveSession(id: "named", startedAt: t0)
        var moved = margin("m", 10)
        moved.filingNote = LiveSessionFiling.movedFromQuickNote
        named.add(moved)
        try collection.save(named)
        try collection.save(quick("quick", [margin("m", 10)]))

        let worker = worker()
        let shown = await worker.allSessions()
        XCTAssertEqual(ids(shown), ["m"])

        _ = await worker.fileWatchInbox(now: t0.addingTimeInterval(100))
        XCTAssertEqual(collection.loadAll().map(\.id), ["named"])
        XCTAssertEqual(collection.loadAll().first?.margins.map(\.filingNote), [LiveSessionFiling.movedFromQuickNote])
    }

    func testAHalfFinishedMergeOfTwoQuickSessionsShowsTheMarginOnce() async throws {
        try collection.save(quick("a", [margin("a1", 0), margin("b1", 50), margin("a2", 100)]))
        try collection.save(quick("b", [margin("b1", 50)]))
        let worker = worker()
        let shown = await worker.allSessions()
        XCTAssertEqual(ids(shown), ["a1", "a2", "b1"])
        _ = await worker.fileWatchInbox(now: t0.addingTimeInterval(1_000))
        XCTAssertEqual(collection.loadAll().map(\.id), ["a"])
        XCTAssertEqual(ids(collection.loadAll()), ["a1", "a2", "b1"])
    }

    func testAMarginInASessionSavedAsNotesIsNotHiddenFromItsQuickSession() {
        var named = LiveSession(id: "named", startedAt: t0)
        named.add(margin("m", 10))
        named.savedItemId = "item"
        let both = ["named": named, "quick": quick("quick", [margin("m", 10)])]
        XCTAssertEqual(LiveSessionFiling.undoingHalfTidy(both), both)
    }
}
