import Foundation
import XCTest
@testable import SessionKit

/// #7237: a Lock Screen Mark leaves its queue only once it is saved or refused. Real queue and file worker, real files.
final class LiveSessionMarkFilingTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private var root: URL!
    private let store = MarkDefaults()
    private var queue: LiveSessionMarkInbox { LiveSessionMarkInbox(store: store) }

    private final class MarkDefaults: LiveSessionMarkStore {
        var values: [String: Double] = [:]
        func markKeys(prefix: String) -> [String] { values.keys.filter { $0.hasPrefix(prefix) } }
        func markTime(forKey key: String) -> Double? { values[key] }
        func setMarkTime(_ time: Double, forKey key: String) { values[key] = time }
        func removeMark(forKey key: String) { values[key] = nil }
    }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "live-marks-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private var sessionsFolder: URL {
        root.appending(path: "LiveSession", directoryHint: .isDirectory).appending(path: "Sessions", directoryHint: .isDirectory)
    }

    /// The phone can't write a session: a plain file sits where the sessions folder must be made.
    private func blockSaves() throws {
        try FileManager.default.createDirectory(at: sessionsFolder.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: sessionsFolder)
    }

    private func worker() -> LiveSessionFileWorker { LiveSessionFileWorker(clock: { .distantPast }, root: root) }

    @MainActor
    private func marks(in files: LiveSessionFileWorker) async -> [String] {
        await files.allSessions().flatMap(\.margins).map(\.id)
    }

    @MainActor
    func testAMarkWhoseSaveFailedIsStillQueuedAndFiledAfterARelaunch() async throws {
        queue.enqueue(t0.addingTimeInterval(100))
        try blockSaves()
        let changed = await runFiling(queue, worker(), t0)
        XCTAssertFalse(changed)
        XCTAssertEqual(queue.waiting().count, 1)

        try FileManager.default.removeItem(at: sessionsFolder)
        let relaunched = worker()
        _ = await runFiling(queue, relaunched, t0)
        let filed = await marks(in: relaunched)
        XCTAssertEqual(filed.count, 1)
        XCTAssertEqual(queue.waiting(), [:])
    }

    @MainActor
    func testAMarkReadTwiceIsFiledOnce() async {
        queue.enqueue(t0.addingTimeInterval(100))
        let files = worker()
        let (inbox, start) = (queue, t0)
        let first = Task { @MainActor in await runFiling(inbox, files, start) }
        let second = Task { @MainActor in await runFiling(inbox, files, start) }
        _ = await first.value
        _ = await second.value
        let filed = await marks(in: files)
        XCTAssertEqual(filed.count, 1)
        XCTAssertEqual(queue.waiting(), [:])
    }

    @MainActor
    func testAMarkForADeletedSessionLeavesTheQueue() async throws {
        let files = worker()
        try await files.save(LiveSession(id: "meet", startedAt: t0, endedAt: t0.addingTimeInterval(600)), generation: 1)
        await files.discard(sessionId: "meet", generation: 2)
        queue.enqueue(t0.addingTimeInterval(100))
        _ = await runFiling(queue, files, t0)
        let filed = await marks(in: files)
        XCTAssertEqual(filed, [])
        XCTAssertEqual(queue.waiting(), [:])
    }

    @MainActor
    func testAMarkForThePlayingItemStaysWhenTheItemAndTheQuickSessionBothFail() async throws {
        queue.enqueue(t0.addingTimeInterval(100))
        try blockSaves()
        var asked = 0
        _ = await runFiling(queue, worker(), t0, playing: true) { _ in asked += 1; return false }
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(queue.waiting().count, 1)
    }

    @MainActor
    func testAMarkSavedOnThePlayingItemLeavesTheQueue() async {
        queue.enqueue(t0.addingTimeInterval(100))
        let changed = await runFiling(queue, worker(), t0, playing: true) { _ in true }
        XCTAssertTrue(changed)
        XCTAssertEqual(queue.waiting(), [:])
    }

    @MainActor
    func testAMarkTheItemRefusesIsKeptInAQuickSessionAndLeavesTheQueue() async {
        queue.enqueue(t0.addingTimeInterval(100))
        let files = worker()
        _ = await runFiling(queue, files, t0, playing: true)
        let filed = await marks(in: files)
        XCTAssertEqual(filed.count, 1)
        XCTAssertEqual(queue.waiting(), [:])
    }
}

@MainActor
private func runFiling(
    _ inbox: LiveSessionMarkInbox, _ files: LiveSessionFileWorker, _ t0: Date, playing: Bool = false,
    placeOnItem: (LiveSessionFileWorker.PlayerPlacement) -> Bool = { _ in false }
) async -> Bool {
    let runs = playing ? [LiveSessionFiling.PlayerRun(
        itemId: "item", startedAt: t0, endedAt: t0.addingTimeInterval(600), startPositionMs: 0, rate: 1)] : []
    return await LiveSessionMarkFiling.run(
        files: files, waiting: { inbox.waiting() }, remove: { inbox.remove($0) }, applyResumes: { false },
        playerRuns: { runs }, filesAttached: { [] }, prepare: {}, placeOnItem: placeOnItem,
        now: t0.addingTimeInterval(200))
}
