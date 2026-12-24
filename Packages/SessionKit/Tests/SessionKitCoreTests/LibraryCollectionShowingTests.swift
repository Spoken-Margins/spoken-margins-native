import Foundation
import XCTest
@testable import SessionKit
import SessionKitPersistence

/// #6026: a collection's screen opens on its unfinished items. Cole, 2026-12-18: a 134-item collection said "1 unfinished"
/// and every row on screen was finished. Rows come from a real temporary store through `LibraryRowBuilder`, so
/// "finished" is whatever `ItemFinishedRule` says.
final class LibraryCollectionShowingTests: XCTestCase {
    private var store: SQLiteSessionStore!
    private let context = StartupAudioContext(hasAcceptedCurrentTerms: true, hasSupertonicVoice: true)
    private let base = Date(timeIntervalSince1970: 1_790_000_000)

    override func setUpWithError() throws {
        store = try SQLiteSessionStore(path: FileManager.default.temporaryDirectory
            .appendingPathComponent("collection-showing-\(UUID().uuidString).sqlite").path)
    }

    override func tearDownWithError() throws { store = nil }

    /// Saves items `i1`…`iN`; the ids in `finished` are marked complete.
    private func progress(count: Int, unfinished: Set<Int>) throws -> LibraryCollectionProgress {
        for number in 1...count {
            var item = Item(id: "i\(number)", title: "Item \(number)", mediaType: "text", text: "Body", externalReference: nil, status: "ready")
            if !unfinished.contains(number) { item.sourceCompletedAt = base }
            try store.saveItem(item)
        }
        let built = LibraryRowBuilder.rows(from: try LibraryReadSnapshot.read(store: store), context: context)
        let rows = Dictionary(uniqueKeysWithValues: built.map { ($0.id, $0) })
        let collection = ItemCollection(id: "ai", name: "AI", itemIDs: (1...count).map { "i\($0)" }, createdAt: base)
        return LibraryCollectionProgress(collection: collection, rows: rows)
    }

    func testBigMostlyFinishedCollectionOpensOnItsOneUnfinishedItemInItsPlace() throws {
        let progress = try progress(count: 134, unfinished: [57])
        XCTAssertEqual(progress.detailLine, "134 items · 1 unfinished")

        let shown = LibraryCollectionShownList(progress, showing: .unfinished)
        XCTAssertEqual(shown.entries.map(\.itemID), ["i57"])
        XCTAssertEqual(shown.entries.first?.number, 57, "the row keeps its place in the collection")
        XCTAssertEqual(shown.hiddenLine, "133 finished hidden")
        XCTAssertNil(shown.emptyCard)
        XCTAssertEqual(LibraryCollectionShowing.unfinished.accessibilityValue(progress), "Showing unfinished, 1 of 134")
    }

    func testFinishedAndAllKeepTheCollectionsOrder() throws {
        let progress = try progress(count: 5, unfinished: [2, 4])
        XCTAssertEqual(LibraryCollectionShownList(progress, showing: .finished).entries.map(\.number), [1, 3, 5])
        XCTAssertEqual(LibraryCollectionShownList(progress, showing: .finished).hiddenLine, "2 unfinished hidden")
        let all = LibraryCollectionShownList(progress, showing: .all)
        XCTAssertEqual(all.entries.map(\.number), [1, 2, 3, 4, 5])
        XCTAssertNil(all.hiddenLine)
    }

    func testFilterNeverChangesWhatContinueAndAddToQueueDo() throws {
        let progress = try progress(count: 6, unfinished: [3, 5])
        let plan = LibraryCollectionPlayPlan.resume(progress)
        XCTAssertEqual(plan?.startItemID, "i3")
        XCTAssertEqual(plan?.queuedItemIDs, ["i5"])
        XCTAssertEqual(LibraryCollectionQueueing.itemsToQueue(progress), ["i3", "i5"])
    }

    func testAllFinishedShowsACardWithShowAll() throws {
        let progress = try progress(count: 3, unfinished: [])
        let shown = LibraryCollectionShownList(progress, showing: .unfinished)
        XCTAssertTrue(shown.entries.isEmpty)
        XCTAssertNil(shown.hiddenLine, "the card says it, not a second line")
        XCTAssertEqual(shown.emptyCard?.title, "All 3 finished")
        XCTAssertEqual(LibraryCollectionShownList(progress, showing: .finished).entries.count, 3)
        XCTAssertEqual(LibraryCollectionShownList.showAllWords, "Show all")
    }

    func testNothingFinishedYetUnderFinished() throws {
        let progress = try progress(count: 2, unfinished: [1, 2])
        XCTAssertEqual(LibraryCollectionShownList(progress, showing: .finished).emptyCard?.title, "Nothing finished yet")
        XCTAssertNil(LibraryCollectionShownList(progress, showing: .unfinished).emptyCard)
    }

    func testEmptyCollectionHasNoCard() {
        let progress = LibraryCollectionProgress(collection: ItemCollection(id: "e", name: "E", itemIDs: [], createdAt: base), rows: [:])
        XCTAssertNil(LibraryCollectionShownList(progress, showing: .unfinished).emptyCard)
    }

    /// The Library's rule (#4103): a finished item with a friend's new Margins stays in Unfinished, so it can be found.
    func testFinishedItemWithAFriendsNewMarginsStaysInUnfinished() {
        var withNew = LibraryItemRow(id: "a", title: "A", status: "ready", canDelete: true, isCompleted: true)
        withNew.sharedMargins = SharedMarginTally(total: 2, new: 1)
        let heard = LibraryItemRow(id: "b", title: "B", status: "ready", canDelete: true, isCompleted: true)
        let progress = LibraryCollectionProgress(
            collection: ItemCollection(id: "c", name: "C", itemIDs: ["a", "b"], createdAt: base), rows: ["a": withNew, "b": heard])
        XCTAssertEqual(LibraryCollectionShownList(progress, showing: .unfinished).entries.map(\.itemID), ["a"])
        XCTAssertEqual(LibraryCollectionShownList(progress, showing: .finished).entries.map(\.itemID), ["a", "b"])
    }

    func testPickIsKeptPerCollectionAndUnpickedOpensOnUnfinished() throws {
        let suite = "collection-showing-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = LibraryCollectionShowingStore(defaults: defaults)
        XCTAssertEqual(store.showing(for: "ai"), .unfinished)
        store.save(.all, for: "ai")
        store.save(.finished, for: "follow:news")
        XCTAssertEqual(LibraryCollectionShowingStore(defaults: defaults).showing(for: "ai"), .all)
        XCTAssertEqual(store.showing(for: "follow:news"), .finished)
        XCTAssertEqual(store.showing(for: "other"), .unfinished)
        defaults.set(["ai": "bogus"], forKey: "libraryCollectionShowing")
        XCTAssertEqual(store.showing(for: "ai"), .unfinished)
    }
}
