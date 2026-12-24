import Foundation
import XCTest
@testable import SessionKit
import SessionKitPersistence

/// #6181: a cold launch shows the player pill before its Library read is in. These tests read a real SQLite store and
/// check that the early pill names the session the launch's restore will restore (the first resumable session of an item
/// still in the Library, `Gate1AppModel.restoredSessionItemId`), and never a trashed item's.
final class LaunchResumePreviewTests: XCTestCase {
    private var root: URL!
    private var store: SQLiteSessionStore!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = try SQLiteSessionStore(path: root.appendingPathComponent("library.sqlite").path)
    }

    override func tearDownWithError() throws {
        store = nil
        try? FileManager.default.removeItem(at: root)
    }

    private func addItem(_ id: String, title: String) throws {
        try store.saveItem(Item(id: id, title: title, mediaType: "text", text: "Some words to hear.", externalReference: nil, status: "ready"))
    }

    private func addSession(_ id: String, item: String, minutesAgo: Double, status: String = "in_progress",
                            phase: SessionPhase = .itemPlayback, percent: Int = 40) throws {
        let at = Date(timeIntervalSinceNow: -60 * minutesAgo)
        try store.saveSession(Session(
            id: id, itemId: item, createdAt: at, updatedAt: at, completedAt: status == "finished" ? at : nil,
            status: status, phase: phase, currentTargetType: .itemTextTTS, currentTargetId: item,
            position: Position(charOffset: 5), completionPercent: percent, playbackRate: 1))
    }

    /// The restore's own pick, from the full Library read.
    private func restoredSessionId() throws -> String? {
        let data = try LibraryReadSnapshot.read(store: store)
        let live = Set(data.liveItems.map(\.id))
        return data.sessions.first { SessionContinuation.isResumableSession($0) && live.contains($0.itemId) }?.id
    }

    func testTheEarlyPillNamesTheNewestPausedItemWithItsContinuePercent() throws {
        try addItem("older", title: "Older essay")
        try addItem("newer", title: "  The Economics of Intelligence \n")
        try addSession("s-older", item: "older", minutesAgo: 60)
        try addSession("s-newer", item: "newer", minutesAgo: 5, percent: 37)

        let preview = try XCTUnwrap(try LaunchResumePreview.read(store: store))
        XCTAssertEqual(preview, LaunchResumePreview(sessionId: "s-newer", itemId: "newer",
                                                    title: "The Economics of Intelligence", percent: 37))
        XCTAssertEqual(preview.sessionId, try restoredSessionId())
    }

    func testATrashedItemsSessionIsSkippedForTheNextLiveOne() throws {
        try addItem("kept", title: "Kept")
        try addItem("trashed", title: "Trashed")
        try addSession("s-kept", item: "kept", minutesAgo: 30)
        try addSession("s-trashed", item: "trashed", minutesAgo: 1)
        try store.moveItemToTrash(id: "trashed")

        XCTAssertEqual(try LaunchResumePreview.read(store: store)?.itemId, "kept")
        XCTAssertEqual(try LaunchResumePreview.read(store: store)?.sessionId, try restoredSessionId())
    }

    func testFinishedAbandonedAndMissingItemsShowNoPill() throws {
        try addItem("done", title: "Done")
        try addItem("left", title: "Left")
        try addSession("s-done", item: "done", minutesAgo: 1, status: "finished", phase: .finished, percent: 100)
        try addSession("s-left", item: "left", minutesAgo: 2, phase: .abandoned)
        try addSession("s-gone", item: "never-saved", minutesAgo: 3)

        XCTAssertNil(try LaunchResumePreview.read(store: store))
        XCTAssertNil(try restoredSessionId())
    }

    func testAnEmptyStoreShowsNoPill() throws {
        XCTAssertNil(try LaunchResumePreview.read(store: store))
    }

    func testTheLookupsStopAfterTheCap() throws {
        for index in 0..<LaunchResumePreview.maxItemLookups {
            try addSession("s-gone-\(index)", item: "gone-\(index)", minutesAgo: Double(index + 1))
        }
        try addItem("far", title: "Far down")
        try addSession("s-far", item: "far", minutesAgo: 600)
        var lookups = 0
        let preview = try LaunchResumePreview.pick(sessions: store.loadSessions(), item: {
            lookups += 1
            return try self.store.loadItemSummary(id: $0)
        })
        XCTAssertNil(preview, "the early pill gives up rather than read on; the real pill still comes with the Library")
        XCTAssertEqual(lookups, LaunchResumePreview.maxItemLookups)
    }

    func testATapActsOnlyOnTheSessionItShowed() {
        let preview = LaunchResumePreview(sessionId: "s1", itemId: "i1", title: "T", percent: 0)
        XCTAssertTrue(preview.tapStillApplies(restoredSessionId: "s1", restoredItemId: "i1"))
        XCTAssertFalse(preview.tapStillApplies(restoredSessionId: "s2", restoredItemId: "i1"), "another session was restored")
        XCTAssertFalse(preview.tapStillApplies(restoredSessionId: nil, restoredItemId: nil), "nothing restored, or the read failed")
        XCTAssertFalse(preview.tapStillApplies(restoredSessionId: "s1", restoredItemId: "i2"))
    }
}
