import Foundation
import SessionKit
import SessionKitPersistence
import ShippedPacketReader
import ShippedSessionKit
import XCTest

/// The database the last shipped build opens (#5523): two drafts of one document are two ordinary item rows, unchanged
/// in shape, and the link between them is a kind of its own that the shipped build never selects. The rows are the ones
/// `SQLiteSessionStore` wrote, read from the file.
final class DraftLinkShippedReaderTests: XCTestCase {
    func testTheShippedBuildReadsBothDraftsAndNeverSeesTheLink() throws {
        let path = try StoredRecordFile.temporaryPath(for: self)
        let store = try SQLiteSessionStore(path: path)
        let first = SessionKit.Item(
            id: "item-browser-draft-a", title: "The Long Way Round", mediaType: "text", text: "First draft words.",
            externalReference: "shared-file://share-sheet/the-long-way-round.md", status: "ready",
            externalReferenceType: "file", createdAt: Date(timeIntervalSince1970: 1_780_000_000))
        var second = first
        second.id = "item-browser-draft-b"
        second.text = "First draft words, revised."
        second.createdAt = Date(timeIntervalSince1970: 1_780_000_100)
        try store.saveItem(first)
        try store.saveItem(second)
        try store.saveDraftLink(DraftLink(
            itemId: second.id, previousItemId: first.id, state: .linked, decidedBy: .match,
            at: Date(timeIntervalSince1970: 1_780_000_100)))

        for item in [first, second] {
            let stored = try StoredRecordFile.payload(path: path, kind: "item", id: item.id)
            XCTAssertFalse(String(decoding: stored, as: UTF8.self).contains("previousItemId"), "an item row gains no draft field")
            let shipped = try StoredRecordFile.decodeInShippedBuild(ShippedSessionKit.Item.self, from: stored)
            XCTAssertEqual(shipped.id, item.id)
            XCTAssertEqual(shipped.text, item.text)
        }
        let link = try StoredRecordFile.payload(path: path, kind: DraftLink.recordKind, id: second.id)
        XCTAssertTrue(String(decoding: link, as: UTF8.self).contains(first.id))
        XCTAssertEqual(try SQLiteSessionStore(path: path).loadDraftLinks().map(\.previousItemId), [first.id])
    }
}
