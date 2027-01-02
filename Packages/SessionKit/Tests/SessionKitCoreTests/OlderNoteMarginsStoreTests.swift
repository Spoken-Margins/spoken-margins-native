import Foundation
import XCTest
@testable import SessionKit
import SessionKitPersistence

/// #5551 on a real store: an older per-source folder's unwritten items after a switch, the rename's Margin lookup, and the
/// switch card's example Margin.
final class OlderNoteMarginsStoreTests: XCTestCase {
    private var path = ""
    private var store: SQLiteSessionStore!

    override func setUpWithError() throws {
        path = FileManager.default.temporaryDirectory.appending(path: "older-margins-\(UUID().uuidString).sqlite").path
        store = try SQLiteSessionStore(path: path)
        for index in 1...2 {
            try store.saveItem(Item(id: "item-\(index)", title: "Article \(index)", mediaType: "text", text: "Opening. Middle. End.", externalReference: nil, status: "ready"))
            try store.saveSession(Session(
                id: "s-\(index)", itemId: "item-\(index)", createdAt: Date(timeIntervalSince1970: 1_777_000_000), status: "active",
                phase: .itemPlayback, currentTargetType: .itemTextTTS, currentTargetId: "item-\(index)",
                position: Position(charOffset: 5), completionPercent: 10, playbackRate: 1
            ))
        }
    }

    override func tearDown() {
        store = nil
        try? FileManager.default.removeItem(atPath: path)
    }

    private func addMargin(_ id: String, item: Int, words: String?, at seconds: TimeInterval) throws {
        try store.saveInterjection(Interjection(
            id: id, itemId: "item-\(item)", sessionId: "s-\(item)", targetType: .item, targetId: "item-\(item)",
            createdAt: Date(timeIntervalSince1970: 1_777_000_000 + seconds), roughPercent: 10,
            anchor: Anchor(anchorType: .text, startChar: 9, endChar: 15, anchorBefore: "Opening.", anchorAfter: "End."),
            audioPath: nil, audioStatus: "none", transcriptionStatus: "transcribed", transcript: words, cleanedTranscript: nil,
            displayText: words, status: "active", isStarredForSharing: nil, captureKind: .written
        ))
    }

    func testEarlierMarginsAreKeptAndOnlyThose() throws {
        try addMargin("a", item: 1, words: "Before on one.", at: 100)
        try addMargin("b", item: 2, words: "Before on two.", at: 100)
        let switchedAt = Date(timeIntervalSince1970: 1_777_000_500)
        let plain = try GrownNotesComposer.items(store: store, marginsSince: switchedAt)
        XCTAssertTrue(plain.isEmpty, "without earlierMargins, Margins before the switch are left out")
        try addMargin("a2", item: 1, words: "Also before on one.", at: 200)
        let owed = try GrownNotesComposer.items(store: store, marginsSince: switchedAt, earlierMargins: ["a"])
        XCTAssertEqual(owed.map(\.id), ["item-1"])
        XCTAssertEqual(owed.first?.margins.map(\.id), ["a"], "only the owed Margin, not the item's others")
    }

    func testEarlierMarginsLeaveOutWhatTheOldFolderWroteOrNeverMeantTo() throws {
        try addMargin("a", item: 1, words: "One.", at: 100)
        try addMargin("b", item: 2, words: "Two.", at: 100)
        try addMargin("b2", item: 2, words: "Two, per-Margin.", at: 50)
        let wrote: Set<String> = [
            ListeningEdition.digest(ItemMarginNote.noteID(itemId: "item-1")), OlderNotesRenamer.noteDigest(sessionID: "s-2", marginID: "b2"),
        ]
        XCTAssertEqual(try OlderNoteMargins.earlierMargins(store: store, journalDigests: wrote, itemNotesSince: nil), ["s-2::b"])
        // Item 2 finished before per-source was turned on: never meant to get a note.
        let since = Date(timeIntervalSince1970: 1_777_000_300)
        var item = try store.loadItem(id: "item-2")
        item.sourceCompletedAt = since.addingTimeInterval(-60)
        try store.saveItem(item)
        XCTAssertEqual(try OlderNoteMargins.earlierMargins(store: store, journalDigests: wrote, itemNotesSince: since), [])
        item.sourceCompletedAt = since.addingTimeInterval(60)
        try store.saveItem(item)
        XCTAssertEqual(try OlderNoteMargins.earlierMargins(store: store, journalDigests: wrote, itemNotesSince: since), ["s-2::b"])
    }

    func testTheLookupIsKeyedTheWayTheOldWriterJournalled() throws {
        try addMargin("a", item: 1, words: "One.", at: 100)
        let margins = try OlderNoteMargins.load(store: store)
        let found = try XCTUnwrap(margins[ListeningEdition.digest("s-1:a")])
        XCTAssertEqual(found.title, "Article 1")
        XCTAssertEqual(found.margin.words, "One.")
        // The same key the old composer gives the note.
        let composed = try MarginNoteComposer.compose(store: store)
        XCTAssertEqual(composed.notes.first?.id, "s-1:a")
    }

    func testTheExampleIsTheNewestMarginTheFolderHoldsANoteFor() throws {
        try addMargin("old", item: 1, words: "Held.", at: 100)
        try addMargin("new", item: 2, words: "Newest, not held.", at: 300)
        let held: Set<String> = [OlderNotesRenamer.noteDigest(sessionID: "s-1", marginID: "old")]
        let example = try XCTUnwrap(try OlderNoteMargins.example(store: store, journalDigests: held, perSource: false))
        XCTAssertEqual(example.margin.id, "old")
        XCTAssertEqual(example.oldNoteDigest, held.first)
        // With none held, the newest Margin with words in the Library, and no old name.
        let any = try XCTUnwrap(try OlderNoteMargins.example(store: store, journalDigests: [], perSource: false))
        XCTAssertEqual(any.margin.id, "new")
        XCTAssertNil(any.oldNoteDigest)
        // A per-source folder looks for the item's note.
        let itemHeld: Set<String> = [ListeningEdition.digest(ItemMarginNote.noteID(itemId: "item-2"))]
        XCTAssertEqual(try OlderNoteMargins.example(store: store, journalDigests: itemHeld, perSource: true)?.margin.id, "new")
    }

    func testNoMarginWithWordsGivesNoExample() throws {
        try addMargin("empty", item: 1, words: nil, at: 100)
        XCTAssertNil(try OlderNoteMargins.example(store: store, journalDigests: [], perSource: false))
    }
}
