import Foundation
import XCTest
@testable import SessionKit
import SessionKitPersistence
import SessionKitSharing

/// #5523's Design: two drafts of a shared file are two items, and each must sync as its own item. A Markdown file's
/// front matter `source:` becomes the item's address, and both drafts usually carry the same one, so a key made from
/// the address alone would give two drafts one sync record and put one draft's Margins on the other's words.
final class DraftSyncKeyTests: XCTestCase {
    private var paths: [String] = []

    override func tearDown() {
        for path in paths { try? FileManager.default.removeItem(atPath: path) }
        paths = []
        super.tearDown()
    }

    private static func withSource(_ body: String) -> String {
        """
        ---
        title: The Long Way Round
        source: https://example.com/a
        ---

        """ + body
    }

    private func makeEngine() throws -> (SQLiteSessionStore, SessionEngine) {
        let path = FileManager.default.temporaryDirectory.appending(path: "sessionkit-draft-sync-\(UUID().uuidString).sqlite").path
        paths.append(path)
        let store = try SQLiteSessionStore(path: path)
        let engine = SessionEngine(
            profile: .init(id: "import", displayName: "Import", capabilities: ["sync": ["canonical_persistence"]]),
            repository: store)
        return (store, engine)
    }

    private func key(_ item: Item) -> String? {
        SyncItemKey.derive(item: item, digests: PortableArticleAnchorResolver.itemTextDigests(item.text ?? ""))
    }

    func testTwoDraftsWithTheSameFrontMatterSourceGetDifferentSyncKeys() throws {
        let (store, engine) = try makeEngine()
        let first = try engine.importBrowserTextInBackground(
            DraftCollectionTests.shareHandoff(Self.withSource(DraftReimportTests.draftA)))
        let second = try engine.importBrowserTextInBackground(
            DraftCollectionTests.shareHandoff(Self.withSource(DraftReimportTests.draftB)))
        let draft1 = try store.loadItem(id: first.id)
        let draft2 = try store.loadItem(id: second.id)

        XCTAssertNotEqual(draft1.id, draft2.id, "the revised file must be its own item")
        XCTAssertEqual(try store.loadDraftLinks().map(\.itemId), [draft2.id], "draft 2 follows draft 1")
        XCTAssertEqual(draft1.externalReference, "https://example.com/a", "the front matter's source is the item's address")
        XCTAssertEqual(draft2.externalReference, "https://example.com/a")
        XCTAssertNotNil(key(draft1))
        XCTAssertNotNil(key(draft2))
        XCTAssertNotEqual(key(draft1), key(draft2), "two drafts share one sync record")
    }

    /// The other side: the same file shared twice is one item, so it keeps one key.
    func testTheSameFileSharedTwiceKeepsOneKey() throws {
        let (store, engine) = try makeEngine()
        let first = try engine.importBrowserTextInBackground(
            DraftCollectionTests.shareHandoff(Self.withSource(DraftReimportTests.draftA)))
        let again = try engine.importBrowserTextInBackground(
            DraftCollectionTests.shareHandoff(Self.withSource(DraftReimportTests.draftA)))

        XCTAssertEqual(first.id, again.id)
        XCTAssertEqual(key(try store.loadItem(id: first.id)), key(try store.loadItem(id: again.id)))
    }
}
