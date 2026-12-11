import Foundation
import XCTest
@testable import SessionKit
import SessionKitPersistence

/// #5630: the week's item on a real SQLite file. It is replaced by a delete that refuses anything but the week, and
/// anything holding a Margin, and it never shows in the Export Sessions list or a Shortcut's choices.
final class ListenBackStoreTests: XCTestCase {
    private var path = ""

    override func setUpWithError() throws {
        path = FileManager.default.temporaryDirectory.appending(path: "listen-back-\(UUID().uuidString).sqlite").path
    }

    override func tearDown() {
        for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + suffix) }
    }

    private func week(_ id: String = "listen-back-2026-12-02") -> Item {
        Item(id: id, title: "Your week · Dec 2–8", mediaType: ListenBackItem.mediaType, text: "Your week.", externalReference: id,
             status: "ready", externalReferenceType: ListenBackItem.referenceType,
             media: ItemMedia(sourceType: .nativeMediaFile, url: "file:///tmp/ListenBack/week.m4a", durationMs: 60_000))
    }

    private func margin(on itemId: String, session: String) -> Interjection {
        Interjection(
            id: "ij-1", itemId: itemId, sessionId: session, targetType: .item, targetId: itemId, createdAt: Date(), roughPercent: 0,
            anchor: Anchor(anchorType: .media, startChar: 0, endChar: 0, anchorBefore: "", anchorAfter: "", mediaTimeMs: 1_000),
            audioPath: nil, audioStatus: "discarded", transcriptionStatus: "transcribed", transcript: "x", cleanedTranscript: nil,
            displayText: "x", status: "active")
    }

    func testPurgeDeletesTheWeekAndItsSessions() throws {
        let store = try SQLiteSessionStore(path: path)
        let item = week()
        try store.saveItem(item)
        try store.saveTranscriptTimeline(SourceTranscriptTimeline(
            id: ListenBackItem.transcriptId(itemId: item.id), itemId: item.id, createdAt: Date(),
            timeline: MediaTimeline(segments: [], chapters: [], durationMs: 60_000)))
        XCTAssertNotNil(try store.loadTranscriptTimeline(itemId: item.id))
        XCTAssertTrue(try store.purgeGeneratedItem(id: item.id))
        XCTAssertNil(try store.loadItemSummary(id: item.id))
        XCTAssertNil(try store.loadTranscriptTimeline(itemId: item.id))
    }

    func testPurgeRefusesAListenersItem() throws {
        let store = try SQLiteSessionStore(path: path)
        let podcast = Item(id: "pod", title: "Planet Money", mediaType: "podcast", text: nil, externalReference: "https://e/x.mp3", status: "ready")
        try store.saveItem(podcast)
        XCTAssertFalse(try store.purgeGeneratedItem(id: "pod"))
        XCTAssertNotNil(try store.loadItemSummary(id: "pod"))
    }

    func testPurgeRefusesAWeekHoldingAMargin() throws {
        let store = try SQLiteSessionStore(path: path)
        let item = week()
        try store.saveItem(item)
        try store.saveInterjection(margin(on: item.id, session: "s"))
        XCTAssertFalse(try store.purgeGeneratedItem(id: item.id))
        XCTAssertEqual(try store.loadInterjections(itemId: item.id).count, 1)
    }

    func testTheWeekIsNeverOfferedToExportOrShortcuts() async throws {
        let store = try SQLiteSessionStore(path: path)
        try store.saveItem(week())
        XCTAssertTrue(try store.loadBatchExportRows().isEmpty)
        let reader = StoreReader(store)
        let choices = try await reader.shortcutItemChoices(startedOnly: false)
        XCTAssertFalse(choices.contains { $0.id.hasPrefix(ListenBackItem.idPrefix) })
    }
}
