import Foundation
import XCTest
@testable import SessionKit

/// #5584: a collection's Library row previews the entry its ▶ starts, with words from one table, and the preview and ▶
/// never disagree.
final class LibraryCollectionRowWordsTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_790_000_000)

    // MARK: Fixtures

    private func item(
        _ id: String, title: String? = nil, listened: Double? = nil, percent: Int? = nil, finished: Bool = false,
        marginsNew: Int = 0
    ) -> LibraryItemRow {
        var row = LibraryItemRow(
            id: id, title: title ?? "Title \(id)", status: "ready", canDelete: true, hasContinuationSession: percent != nil,
            continuationProgressPercent: percent, isCompleted: finished, mediaType: "text",
            addedAt: base, lastListenedAt: listened.map { base.addingTimeInterval($0) }, storageRecencyRank: .max)
        row.sharedMargins = SharedMarginTally(total: marginsNew, new: marginsNew)
        return row
    }

    private func member(_ number: Int, state: LibraryFolderRecord.MemberState) -> LibraryFolderRecord.Member {
        LibraryFolderRecord.Member(key: "\(number).pdf", kind: .pdf, name: "\(number).pdf", itemID: "i\(number)",
                                   addedAt: base, state: state)
    }

    private func row(
        _ items: [LibraryItemRow], name: String = "From Sam", order: [String]? = nil,
        importing: Int = 0, processed: Int = 0, notAdded: Int = 0
    ) -> LibraryCollectionRow {
        let ids = order ?? items.map(\.id)
        let collection = ItemCollection(id: "c", name: name, itemIDs: ids, createdAt: base)
        var record: LibraryFolderRecord?
        if importing > 0 || processed > 0 || notAdded > 0 {
            let members = (0..<processed).map { member(100 + $0, state: .added) }
                + (0..<importing).map { member(200 + $0, state: .adding) }
            record = LibraryFolderRecord(id: "c", sourcePath: "/x", importedAt: base,
                                         notAdded: (0..<notAdded).map { .init(key: "n\($0)", name: "n\($0)", reason: "r") },
                                         members: members)
        }
        let progress = LibraryCollectionProgress(
            collection: collection, imported: record, rows: Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) }))
        return LibraryCollectionRow(progress: progress, createdAt: base, playPlan: LibraryCollectionPlayPlan.resume(progress),
                                    isImported: record != nil)
    }

    private func line2(_ row: LibraryCollectionRow) -> String { LibraryCollectionRowWords.nextLine(row).plain }
    private func line3(_ row: LibraryCollectionRow) -> String? { LibraryCollectionRowWords.countLine(row)?.plain }

    // MARK: 1. The preview is what ▶ plays, in every plan case

    func testTheNextEntryIsAlwaysThePlansStartItem() {
        let cases: [(String, [LibraryItemRow], String?)] = [
            ("nothing heard, entry 1 finished", [item("i1", finished: true), item("i2"), item("i3")], "i2"),
            ("a part-way entry that isn't first", [item("i1"), item("i2"), item("i3", listened: 30, percent: 40)], "i3"),
            ("the first unfinished entry", [item("i1", listened: 10, finished: true), item("i2"), item("i3")], "i2"),
            ("all finished with new Margins", [item("i1", finished: true), item("i2", finished: true, marginsNew: 2)], "i2"),
            ("all finished", [item("i1", finished: true), item("i2", finished: true)], "i1"),
            ("empty", [], nil),
        ]
        for (name, items, expected) in cases {
            let row = row(items)
            XCTAssertEqual(row.nextEntry?.itemID, row.playPlan?.startItemID, name)
            XCTAssertEqual(row.nextEntry?.itemID, expected, name)
        }
    }

    // MARK: 2. Preview and ▶ move together

    func testFinishingTheNextEntryMovesThePreviewAndDropsTheCount() {
        let before = row([item("i1", title: "The Long Way Round the Cape", listened: 10, percent: 50), item("i2", title: "Reading the Tide Tables Out Loud"), item("i3")])
        XCTAssertEqual(line2(before), "The Long Way Round the Cape")
        XCTAssertEqual(line3(before), "3 of 3 unfinished")
        let after = row([item("i1", title: "The Long Way Round the Cape", listened: 10, finished: true), item("i2", title: "Reading the Tide Tables Out Loud", listened: 20, percent: 1), item("i3")])
        XCTAssertEqual(line2(after), "Reading the Tide Tables Out Loud")
        XCTAssertEqual(line3(after), "2 of 3 unfinished")
        XCTAssertEqual(after.nextEntry?.itemID, after.playPlan?.startItemID)
    }

    func testReorderingTheMembersMovesThePreviewWithThePlan() {
        let items = [item("i1"), item("i2"), item("i3")]
        XCTAssertEqual(row(items).nextEntry?.itemID, "i1")
        let reordered = row(items, order: ["i3", "i1", "i2"])
        XCTAssertEqual(reordered.nextEntry?.itemID, "i3")
        XCTAssertEqual(reordered.playPlan?.startItemID, "i3")
    }

    // MARK: 3. Under every filter, every listed row previews its own ▶

    func testEveryListedRowPreviewsItsPlanUnderEachFilter() {
        let rows = [item("done1", finished: true), item("done2", finished: true), item("part", listened: 5, percent: 30),
                    item("fresh"), item("heard", finished: true, marginsNew: 1), item("other", listened: 9, percent: 10)]
        let collections = [
            ItemCollection(id: "done", name: "Done", itemIDs: ["done1", "done2"], createdAt: base),
            ItemCollection(id: "going", name: "Going", itemIDs: ["fresh", "part", "done1"], createdAt: base),
            ItemCollection(id: "club", name: "Club", itemIDs: ["done2", "heard"], createdAt: base),
            ItemCollection(id: "mixed", name: "Mixed", itemIDs: ["part", "other", "fresh"], createdAt: base),
            ItemCollection(id: "empty", name: "Empty", createdAt: base),
        ]
        var listedAny = 0
        for filter in LibraryListeningStateFilter.allCases {
            let listing = LibraryCollectionListEngine.listing(
                rows: rows, collections: collections, query: LibraryQuery(listeningState: filter), mode: .collections,
                currentItemID: nil)
            for case .collection(let row, _) in listing {
                listedAny += 1
                XCTAssertEqual(row.nextEntry?.itemID, row.playPlan?.startItemID, "\(filter) \(row.name)")
                if let next = row.nextEntry, row.playPlan?.label != .playAgain {
                    XCTAssertEqual(LibraryCollectionRowWords.nextLine(row).text, next.row.title, "\(filter) \(row.name)")
                }
            }
        }
        XCTAssertGreaterThan(listedAny, 5)
    }

    // MARK: 4. The table, and its neighbours

    func testTheWordsForEachState() {
        typealias Want = (line2: String, symbol: String?, line3: String?, highlight: String?)
        let cases: [(String, LibraryCollectionRow, Want)] = [
            ("empty", row([]), ("No items", nil, nil, nil)),
            ("one unfinished", row([item("i1", title: "Only")]), ("Only", nil, "1 item", nil)),
            ("one finished", row([item("i1", finished: true)]), ("Finished", "checkmark.circle", nil, nil)),
            ("five, four unfinished", row([item("i1", title: "A", listened: 3, finished: true), item("i2", title: "B"), item("i3"), item("i4"), item("i5")]),
             ("B", nil, "4 of 5 unfinished", nil)),
            ("nothing heard yet", row([item("i1", title: "First"), item("i2"), item("i3")]), ("First", nil, "3 of 3 unfinished", nil)),
            ("all six finished", row((1...6).map { item("i\($0)", finished: true) }), ("All 6 finished", "checkmark.circle", nil, nil)),
            ("all finished, new Margins", row([item("i1", finished: true), item("i2", finished: true), item("i3", finished: true),
                                               item("i4", title: "Chapter 4: The Orchard in Winter", finished: true, marginsNew: 1)]),
             ("Chapter 4: The Orchard in Winter", "quote.opening", "All 4 finished · new Margins", "new Margins")),
            ("one item, finished, new Margins", row([item("i1", title: "Solo", finished: true, marginsNew: 1)]),
             ("Solo", "quote.opening", "Finished · new Margins", "new Margins")),
            ("unfinished, new Margins on a finished entry", row([item("i1", finished: true, marginsNew: 1), item("i2", title: "Two")]),
             ("Two", nil, "1 of 2 unfinished", nil)),
            ("importing 0 of 12", row([], importing: 12), ("No items", nil, "Adding 0 of 12…", nil)),
            ("importing 3 of 12", row([item("i1", title: "Brief for Thursday")], importing: 9, processed: 3),
             ("Brief for Thursday", nil, "Adding 3 of 12…", nil)),
            ("importing, all finished so far", row([item("i1", title: "Brief", finished: true)], importing: 2, processed: 1),
             ("Brief", nil, "Adding 1 of 3…", nil)),
            ("two not added", row([item("i1", title: "One"), item("i2")], notAdded: 2), ("One", nil, "2 of 2 unfinished · 2 not added", nil)),
            ("all finished, two not added", row((1...6).map { item("i\($0)", finished: true) }, notAdded: 2),
             ("All 6 finished · 2 not added", "checkmark.circle", nil, nil)),
            ("every file failed", row([], notAdded: 3), ("No items", nil, "3 not added", nil)),
        ]
        for (name, row, want) in cases {
            let next = LibraryCollectionRowWords.nextLine(row)
            let count = LibraryCollectionRowWords.countLine(row)
            XCTAssertEqual(next.plain, want.line2, name)
            XCTAssertEqual(next.symbol, want.symbol, name)
            XCTAssertNil(next.highlight, name)
            XCTAssertEqual(count?.plain, want.line3, name)
            XCTAssertEqual(count?.highlight, want.highlight, name)
            XCTAssertNil(count?.symbol, name)
        }
    }

    func testTitlesPassThroughUncutAndUnchanged() {
        let long = String(repeating: "A very long title about tides and harbours ", count: 8)
        XCTAssertEqual(line2(row([item("i1", title: long), item("i2")])), long, "the view truncates, never the words")
        let accented = "Cafe\u{301} notes 🌊 — e\u{301}te\u{301}"
        XCTAssertEqual(line2(row([item("i1", title: accented), item("i2")])), accented)
        XCTAssertTrue(LibraryCollectionRowWords.accessibilityLabel(row([item("i1", title: accented), item("i2")]), isPlayingNow: false)
            .contains(accented))
    }

    func testVoiceOverReadsTheRow() {
        func spoken(_ row: LibraryCollectionRow, playing: Bool = false) -> String {
            LibraryCollectionRowWords.accessibilityLabel(row, isPlayingNow: playing)
        }
        let sam = row([item("i1", title: "The Long Way Round the Cape", listened: 4, percent: 20), item("i2"), item("i3"),
                       item("i4"), item("i5", finished: true)])
        XCTAssertEqual(spoken(sam), "From Sam, collection. Up next: The Long Way Round the Cape. 4 of 5 unfinished.")
        XCTAssertEqual(spoken(sam, playing: true), "From Sam, collection. Now playing: The Long Way Round the Cape. 4 of 5 unfinished.")
        XCTAssertEqual(spoken(row((1...6).map { item("i\($0)", finished: true) }, name: "Thesis readings")),
                       "Thesis readings, collection. All 6 finished.")
        XCTAssertEqual(spoken(row([item("i1", finished: true)], name: "One")), "One, collection. Finished.")
        XCTAssertEqual(spoken(row([item("i1", finished: true), item("i2", finished: true), item("i3", finished: true),
                                   item("i4", title: "Chapter 4: The Orchard in Winter", finished: true, marginsNew: 1)], name: "Book club")),
                       "Book club, collection. All 4 finished. New Margins on Chapter 4: The Orchard in Winter.")
        XCTAssertEqual(spoken(row([item("i1", title: "Brief for Thursday, December 4")], name: "Daily brief", importing: 9, processed: 3)),
                       "Daily brief, collection. Up next: Brief for Thursday, December 4. Adding 3 of 12.")
        XCTAssertEqual(spoken(row([item("i1", title: "One")], name: "X", notAdded: 2)), "X, collection. Up next: One. 1 item. 2 not added.")
        XCTAssertEqual(spoken(row([], name: "HIST 210")), "HIST 210, collection. No items.")
        XCTAssertEqual(spoken(row([], name: "HIST 210", notAdded: 3)), "HIST 210, collection. No items. 3 not added.")
        XCTAssertEqual(spoken(row([item("i1", title: "Why?"), item("i2")], name: "Q")), "Q, collection. Up next: Why? 2 of 2 unfinished.")
    }

    func testThePlayButtonSaysWhatItStarts() {
        func label(_ row: LibraryCollectionRow, playing: Bool = false) -> String? {
            LibraryCollectionRowWords.playAccessibilityLabel(row, isPlayingNow: playing)
        }
        func symbol(_ row: LibraryCollectionRow, playing: Bool = false) -> String? {
            LibraryCollectionRowWords.playSymbol(row, isPlayingNow: playing)
        }
        let going = row([item("i1", title: "The Long Way Round the Cape", listened: 3, percent: 20), item("i2")])
        XCTAssertEqual(label(going), "Continue From Sam: The Long Way Round the Cape")
        XCTAssertEqual(symbol(going), "play.circle.fill")
        let fresh = row([item("i1", title: "A Field Guide to Quiet Mornings"), item("i2")], name: "Morning brief")
        XCTAssertEqual(label(fresh), "Play all of Morning brief: A Field Guide to Quiet Mornings")
        let done = row([item("i1", title: "Field Notes on the Shore", finished: true), item("i2", finished: true)], name: "Thesis readings")
        XCTAssertEqual(label(done), "Play Thesis readings again: Field Notes on the Shore")
        XCTAssertEqual(symbol(done), "arrow.counterclockwise.circle.fill")
        let tide = row([item("i1", title: "Reading the Tide Tables Out Loud", listened: 3, percent: 20)])
        XCTAssertEqual(label(tide, playing: true), "Pause Reading the Tide Tables Out Loud")
        XCTAssertEqual(symbol(tide, playing: true), "pause.circle.fill")
        XCTAssertNil(label(row([])), "an empty collection has no ▶")
        XCTAssertNil(symbol(row([])))
        XCTAssertNil(symbol(row([], importing: 3)), "no ▶ until the first item is in")
    }
}
