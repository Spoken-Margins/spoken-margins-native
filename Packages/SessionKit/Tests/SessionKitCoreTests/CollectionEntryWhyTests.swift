import Foundation
import XCTest
@testable import SessionKit
import SessionKitPersistence
import SessionKitTestInputs

/// #6467: an AI's list may say, per entry, why it chose the piece; the collection keeps and shows it.
final class CollectionEntryWhyTests: XCTestCase {
    private func list(_ json: String) throws -> LinkListFile {
        guard case .linkList(let list) = LinkListFile.recognize(Data(json.utf8)) else {
            XCTFail("not read as a link list"); throw CancellationError()
        }
        return list
    }

    private let crashCourse = """
    { "schemaVersion": "spoken-margins.link-list.v1", "by": "Claude", "title": "Crash course: Soil",
      "entries": [
        { "url": "https://example.org/handbook-2", "why": "Starts from zero: what soil is made of." },
        { "url": "https://example.org/food-web", "why": "Answers chapter 2:\\n biology,   not minerals." },
        { "url": "https://example.org/tillage" },
        { "url": "https://example.org/show.xml", "follow": true, "why": "A show, not a piece" },
        { "url": "https://example.org/odd", "why": 7 }
      ] }
    """

    func testEntriesKeepTheirWhyAndTheListsBy() throws {
        let list = try list(crashCourse)
        XCTAssertEqual(list.entries.map(\.why), [
            "Starts from zero: what soil is made of.", "Answers chapter 2: biology, not minerals.", nil, nil, nil,
        ], "newlines and runs of spaces become one space; a follow's why and a non-string are ignored")
        XCTAssertEqual(list.by, "Claude")
        XCTAssertNil(list.stopReply, "a list with whys and no stops is still a plain list")
    }

    func testEveryRoutesRebuiltListKeepsTheLinesAndTheirWriter() throws {
        let parsed = try list(crashCourse)
        let plan = LinkListArrivalPlan.make(list: parsed, isOffline: false)
        XCTAssertEqual(plan.itemList.by, "Claude", "paste, Quick Folder and Shortcuts build the collection from itemList")
        XCTAssertEqual(plan.itemList.entries.compactMap(\.why).count, 2)
        // The Shortcuts folder's fallback copy (no source bytes) reads back with the same lines and writer.
        var bare = parsed
        bare.sourceJSON = nil
        guard case .linkList(let back) = LinkListFile.recognize(try LinkListHandoffFolder.encode(bare)) else { return XCTFail("must read back") }
        XCTAssertEqual(back.entries.map(\.why), parsed.entries.map(\.why))
        XCTAssertEqual(back.by, "Claude")
    }

    func testAListWithoutWhyReadsAsBefore() throws {
        let plain = try list("""
        { "schemaVersion": "spoken-margins.link-list.v1", "title": "T", "entries": [ { "url": "https://example.org/a" } ] }
        """)
        XCTAssertEqual(plain, LinkListFile(title: "T", entries: [.init(url: "https://example.org/a")]))
    }

    func testCleaningTable() {
        let long = String(repeating: "word ", count: 60)
        let rows: [(Any?, String?)] = [
            (nil, nil), ("", nil), ("   \n\t ", nil), (7, nil), (true, nil), (["a"], nil),
            ("  Plain line  ", "Plain line"),
            ("Two\nlines\r\nhere", "Two lines here"),
            ("zero\u{200B}width\u{2060}gone", "zerowidthgone"),
            ("Cafe\u{301} decomposed", "Caf\u{E9} decomposed"),
            ("CASE Stays", "CASE Stays"),
            ("“Curly” — punctuation’s kept", "“Curly” — punctuation’s kept"),
            // Joiners hold an emoji family and a Persian word together; a direction override and a bare \r go (#6794 audit).
            ("Family 👨\u{200D}👩\u{200D}👧 stays whole", "Family 👨\u{200D}👩\u{200D}👧 stays whole"),
            ("می\u{200C}خواهم", "می\u{200C}خواهم"),
            ("over\u{202E}ride and\rreturn", "override and return"),
            // A subdivision flag keeps its tags; loose tags (hidden text) and an unclosed flag's tags go (#6794 audit).
            ("Scotland \u{1F3F4}\u{E0067}\u{E0062}\u{E0073}\u{E0063}\u{E0074}\u{E007F} counts", "Scotland \u{1F3F4}\u{E0067}\u{E0062}\u{E0073}\u{E0063}\u{E0074}\u{E007F} counts"),
            ("hid\u{E0068}\u{E0069}den", "hidden"),
            ("open \u{1F3F4}\u{E0067}\u{E0062} flag", "open \u{1F3F4} flag"),
            // Direction marks keep a mixed line in order; an isolate goes.
            ("שלום\u{200F} (hello)", "שלום\u{200F} (hello)"),
            ("مرحبا\u{061C} and \u{200E}A", "مرحبا\u{061C} and \u{200E}A"),
            ("iso\u{2066}late\u{2069}d", "isolated"),
        ]
        for (raw, expected) in rows {
            XCTAssertEqual(CollectionEntryWhys.cleaned(raw), expected, "\(String(describing: raw))")
        }
        let cut = try? XCTUnwrap(CollectionEntryWhys.cleaned(long))
        XCTAssertLessThanOrEqual(cut?.count ?? 0, CollectionEntryWhys.maxCharacters)
        XCTAssertEqual(cut?.hasSuffix("word…"), true, "cut at a word, never mid-word")
        let unbroken = String(repeating: "x", count: 300)
        XCTAssertEqual(CollectionEntryWhys.cleaned(unbroken)?.count, CollectionEntryWhys.maxCharacters)
    }

    func testMergingKeepsOldLinesAndUpdatesTheOnesTheListCarries() throws {
        let first = try XCTUnwrap(CollectionEntryWhys.merging(
            try list(crashCourse), collectionID: "c", into: nil, now: Date(timeIntervalSince1970: 1)))
        XCTAssertEqual(first.whys.count, 2)
        XCTAssertEqual(first.by, "Claude")
        XCTAssertNil(CollectionEntryWhys.merging(try list(crashCourse), collectionID: "c", into: first, now: Date()),
                     "the same list again writes nothing")
        let second = try list("""
        { "schemaVersion": "spoken-margins.link-list.v1", "title": "Crash course: Soil",
          "entries": [ { "url": "https://example.org/food-web", "why": "Newer reason" } ] }
        """)
        let merged = try XCTUnwrap(CollectionEntryWhys.merging(second, collectionID: "c", into: first, now: Date()))
        XCTAssertEqual(merged.whys["https://example.org/food-web"], "Newer reason")
        XCTAssertEqual(merged.whys["https://example.org/handbook-2"], "Starts from zero: what soil is made of.")
        XCTAssertEqual(merged.by, "Claude", "a list without by keeps the writer it had")
        let none = try list("""
        { "schemaVersion": "spoken-margins.link-list.v1", "title": "T", "entries": [ { "url": "https://example.org/a" } ] }
        """)
        XCTAssertNil(CollectionEntryWhys.merging(none, collectionID: "c", into: nil, now: Date()))
    }

    func testTheLineFindsItsItemThroughTheFoldersMember() {
        let record = CollectionEntryWhys(id: "c", by: nil, whys: ["https://example.org/a": "Why A"], updatedAt: Date())
        let folder = LibraryFolderRecord(id: "c", sourcePath: "linklist:x", importedAt: Date(), members: [
            .init(key: "k#001", kind: .link, name: "A", address: "https://example.org/a", itemID: "item-a", addedAt: Date(), state: .added),
            .init(key: "k#002", kind: .link, name: "B", address: "https://example.org/b", itemID: "item-b", addedAt: Date(), state: .added),
        ])
        XCTAssertEqual(record.why(forItem: "item-a", folder: folder), "Why A")
        XCTAssertNil(record.why(forItem: "item-b", folder: folder), "an entry with no line shows none")
        XCTAssertNil(record.why(forItem: "item-a", folder: nil))
        var removed = folder
        removed.members[0].state = .removed
        XCTAssertNil(record.why(forItem: "item-a", folder: removed), "taken out of the collection, its line goes with it")
        XCTAssertEqual(CollectionEntryWhys.accessibilityLabel("Why A", by: nil), "Why your AI chose it: Why A")
        XCTAssertEqual(CollectionEntryWhys.accessibilityLabel("Why A", by: "Claude"), "Why Claude chose it: Why A")
    }

    func testStoredBesideTheCollectionReadWithTheLibraryAndDeletedWithIt() throws {
        let path = temporaryDatabasePath()
        let record = CollectionEntryWhys(id: "c", by: "Claude", whys: ["https://example.org/a": "Why A"], updatedAt: Date(timeIntervalSince1970: 5))
        do {
            let store = try SQLiteSessionStore(path: path)
            try store.saveItemCollection(ItemCollection(id: "c", name: "Course", itemIDs: ["item-a"], createdAt: Date(timeIntervalSince1970: 1)))
            try store.saveCollectionEntryWhys(record)
        }
        let store = try SQLiteSessionStore(path: path)
        XCTAssertEqual(try store.loadCollectionEntryWhys(), [record])
        XCTAssertEqual(try store.loadCollectionEntryWhys(id: "c"), record)
        XCTAssertEqual(try LibraryReadSnapshot.read(store: store).collectionEntryWhys, [record])
        XCTAssertEqual(try store.loadItemCollections().map(\.itemIDs), [["item-a"]], "the collection itself is unchanged")
        try store.deleteItemCollection(id: "c")
        XCTAssertEqual(try store.loadCollectionEntryWhys(), [])
    }

    func testTheResearchPromptsAskForWhyAndTheirExamplesCarryIt() throws {
        let course = AssistantSetupPrompt.make(
            job: .crashCourse(topic: "Soil", level: .basics, pace: .longDay, quickFolderName: nil), date: Date(timeIntervalSince1970: 0))
        XCTAssertTrue(course.contains(AssistantSetupPrompt.researchWhyLine))
        XCTAssertTrue(AssistantSetupPrompt.researchWhyLine.contains("argues against or adds to the one before"))
        guard case .linkList(let example) = LinkListText.find(in: course) else { return XCTFail("the example block must read") }
        XCTAssertTrue(example.entries.allSatisfy { $0.why != nil }, "every example entry shows a why")
        let next = ResearchNextRound.make(topic: "Soil", by: "Claude", sources: [], margins: [], skipped: [], includesMarginWords: false)
        XCTAssertTrue(next.contains(AssistantSetupPrompt.researchWhyLine))
        guard case .linkList(let nextExample) = LinkListText.find(in: next) else { return XCTFail("its example block must read") }
        XCTAssertNotNil(nextExample.entries.first?.why)
    }

    /// The writer's name is cleaned like the lines it signs (#6794 audit): `\r\n`, direction overrides and zero-width
    /// spaces never reach the VoiceOver label "Why <by> chose it".
    func testTheWritersNameIsCleanedLikeTheLines() {
        let rows: [(Any?, String?)] = [
            (nil, nil), ("", nil), (" \r\n ", nil), (3, nil),
            ("Claude", "Claude"),
            ("Clau\u{200B}de\r\nOpus", "Claude Opus"),
            ("\u{202E}edualC", "edualC"),
            (String(repeating: "a", count: 80), String(repeating: "a", count: StopLayerReply.maxByCharacters)),
        ]
        for (raw, expected) in rows {
            XCTAssertEqual(StopLayerReply.cleanedBy(raw), expected, "\(String(describing: raw))")
        }
    }
}

private func temporaryDatabasePath() -> String {
    FileManager.default.temporaryDirectory.appending(path: "entry-whys-\(UUID().uuidString).sqlite").path
}
