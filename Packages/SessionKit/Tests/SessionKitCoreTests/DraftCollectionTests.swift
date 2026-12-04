import Foundation
import XCTest
@testable import SessionKit
import SessionKitPersistence

/// #5523: a plain list shows a document's newest draft and hides the older ones, but a collection that held draft 1
/// still listed draft 1, so the collection played words the listener had revised. The collection lists the newest
/// live draft in the older one's place, and its stored members never change. Drafts are made the way the share sheet
/// makes them, on a real SQLite file, and the rows are built from the store.
final class DraftCollectionTests: XCTestCase {
    private var paths: [String] = []
    private let context = StartupAudioContext(hasAcceptedCurrentTerms: true, hasSupertonicVoice: false)

    override func tearDown() {
        for path in paths { try? FileManager.default.removeItem(atPath: path) }
        paths = []
        super.tearDown()
    }

    private static let otherText = """
    # Notes on Bread

    Flour, water, salt and time. The rest is patience and a warm corner of the kitchen.

    A starter wants feeding every day, and forgives you when you forget.
    """

    /// A Markdown file shared from the share sheet, as the share drain hands it over.
    static func shareHandoff(_ text: String, fileName: String = "the-long-way-round.md") -> BrowserTextHandoff {
        BrowserTextHandoff(
            captureMode: .markdownFile,
            source: BrowserTextSource(url: "shared-file://share-sheet/\(fileName)", title: (fileName as NSString).deletingPathExtension),
            text: text,
            contentFormat: .markdown)
    }

    private struct Library {
        let store: SQLiteSessionStore
        let draft1: String
        let draft2: String
        let other: String
    }

    /// Draft 1, an unrelated item, then draft 2 of the same file, which the importer links as draft 1's next draft.
    private func makeLibrary() throws -> Library {
        let path = FileManager.default.temporaryDirectory.appending(path: "sessionkit-draft-collection-\(UUID().uuidString).sqlite").path
        paths.append(path)
        let store = try SQLiteSessionStore(path: path)
        let engine = SessionEngine(
            profile: .init(id: "import", displayName: "Import", capabilities: ["sync": ["canonical_persistence"]]),
            repository: store)
        let draft1 = try engine.importBrowserTextInBackground(Self.shareHandoff(DraftReimportTests.draftA))
        let other = try engine.importBrowserTextInBackground(Self.shareHandoff(Self.otherText, fileName: "notes-on-bread.md"))
        let draft2 = try engine.importBrowserTextInBackground(Self.shareHandoff(DraftReimportTests.draftB))
        XCTAssertEqual(try store.loadDraftLinks().map(\.previousItemId), [draft1.id], "draft 2 is linked to draft 1")
        return Library(store: store, draft1: draft1.id, draft2: draft2.id, other: other.id)
    }

    private func rows(_ library: Library) throws -> [LibraryItemRow] {
        LibraryRowBuilder.rows(from: try LibraryReadSnapshot.read(store: library.store), context: context)
    }

    private func progress(_ members: [String], rows: [LibraryItemRow]) -> LibraryCollectionProgress {
        let collection = ItemCollection(id: "c1", name: "Daily Brief", itemIDs: members, createdAt: Date(timeIntervalSince1970: 0))
        return LibraryCollectionProgress(
            collection: collection, rows: Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }))
    }

    // MARK: The repro

    func testACollectionHoldingTheFirstDraftListsTheNewestInItsPlace() throws {
        let library = try makeLibrary()
        let rows = try rows(library)
        XCTAssertEqual(rows.first { $0.id == library.draft1 }?.newestDraftId, library.draft2)
        XCTAssertNil(rows.first { $0.id == library.draft2 }?.newestDraftId, "the newest draft points nowhere")
        XCTAssertNil(rows.first { $0.id == library.other }?.newestDraftId)

        let progress = progress([library.draft1, library.other], rows: rows)

        XCTAssertEqual(progress.itemIDs, [library.draft2, library.other], "the collection still lists draft 1")
        XCTAssertEqual(progress.entries.map(\.row.id), [library.draft2, library.other], "the row shown is not the item listed")
        XCTAssertEqual(progress.entries.map(\.memberIDs), [[library.draft1], [library.other]])
        XCTAssertEqual(progress.entries.map(\.number), [1, 2])
        let plan = try XCTUnwrap(LibraryCollectionPlayPlan.resume(progress))
        XCTAssertEqual(plan.startItemID, library.draft2, "Play all starts the old draft")
        XCTAssertEqual(LibraryCollectionQueueing.itemsToQueue(progress), [library.draft2, library.other])
        let newest = { (id: String) in rows.first { $0.id == id }?.newestDraftId }
        XCTAssertEqual(LibraryCollectionProgress.storedIDs(of: [library.draft2], in: [library.draft1, library.other], newestDraftId: newest),
                       [library.draft2, library.draft1], "Remove from Collection must take out what is stored")
    }

    func testACollectionHoldingBothDraftsListsTheNewestOnceInTheFirstPlace() throws {
        let library = try makeLibrary()
        let progress = progress([library.draft1, library.other, library.draft2], rows: try rows(library))

        XCTAssertEqual(progress.itemIDs, [library.draft2, library.other])
        XCTAssertEqual(progress.itemCount, 2, "one document counts once")
        XCTAssertEqual(progress.detailLine, "2 items · 2 unfinished")
        XCTAssertEqual(progress.entries.first?.memberIDs, [library.draft1, library.draft2])
        let libraryRows = try rows(library)
        let newest = { (id: String) in libraryRows.first { $0.id == id }?.newestDraftId }
        XCTAssertEqual(
            LibraryCollectionProgress.storedIDs(
                of: [library.draft2, library.other], in: [library.draft1, library.other, library.draft2], newestDraftId: newest),
            [library.draft2, library.other, library.draft1])
    }

    func testANewestDraftHeldFirstKeepsItsPlace() throws {
        let library = try makeLibrary()
        let progress = progress([library.other, library.draft2, library.draft1], rows: try rows(library))

        XCTAssertEqual(progress.itemIDs, [library.other, library.draft2])
        XCTAssertEqual(progress.entries.last?.memberIDs, [library.draft2, library.draft1])
    }

    func testWithTheNewestDraftInRecentlyDeletedTheCollectionListsTheFirstAgain() throws {
        let library = try makeLibrary()
        try library.store.moveItemToTrash(id: library.draft2)
        let progress = progress([library.draft1, library.other], rows: try rows(library))

        XCTAssertEqual(progress.itemIDs, [library.draft1, library.other])
    }

    // MARK: The Library list reads the same answer

    func testTheCollectionsViewFoldsTheNewDraftIntoTheCollection() throws {
        let library = try makeLibrary()
        let rows = try rows(library)
        let collection = ItemCollection(id: "c1", name: "Daily Brief", itemIDs: [library.draft1], createdAt: Date(timeIntervalSince1970: 0))
        let query = LibraryQuery(listeningState: .all)

        let listing = LibraryCollectionListEngine.listing(
            rows: rows, collections: [collection], query: query, mode: .collections, currentItemID: nil)

        XCTAssertEqual(listing.map(\.id), [LibraryCollectionRow.rowID(collectionID: "c1"), library.other],
                       "draft 2 is listed on its own beside the collection that stands for it")
        XCTAssertEqual(
            LibraryCollectionListEngine.addedItemVisibility(
                itemId: library.draft2, rows: rows, collections: [collection], query: query, mode: .collections),
            "hidden:in_collection", "\"Added to Library\" must say the new draft went into the collection")

        let current = LibraryCollectionListEngine.listing(
            rows: rows, collections: [collection], query: query, mode: .collections, currentItemID: library.draft1)
        XCTAssertEqual(current.first?.id, LibraryCollectionRow.rowID(collectionID: "c1"))
        XCTAssertEqual(current.first?.isCurrent, true, "playing the stored draft marks its collection current")

        var search = query
        search.query = "long way"
        let found = LibraryCollectionListEngine.listing(
            rows: rows, collections: [collection], query: search, mode: .collections, currentItemID: nil)
        let names = Dictionary(found.compactMap(\.itemRow).map { ($0.id, $0.collectionNames) }, uniquingKeysWith: { first, _ in first })
        XCTAssertEqual(names[library.draft1], ["Daily Brief"], "a search finds the stored draft in its collection")
        XCTAssertEqual(names[library.draft2], ["Daily Brief"])
    }
}
