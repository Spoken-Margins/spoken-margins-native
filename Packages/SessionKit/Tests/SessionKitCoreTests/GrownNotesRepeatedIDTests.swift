import Foundation
import XCTest
@testable import SessionKit
import SessionKitPersistence

/// #7232: every session numbers its Margins from `ij-001`, so nothing in the grown notes may name one by its id alone.
final class GrownNotesRepeatedIDTests: XCTestCase {
    var root: URL!
    var folder: URL!
    var journal: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("grown-ids-" + UUID().uuidString)
        folder = root.appendingPathComponent("My Vault/Spoken Margins")
        journal = root.appendingPathComponent("support/GrownNotesJournal.json")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("My Vault"), withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    func destination(shape: GrownNotesShape = .item, links: Bool = false) -> GrownNotesDestination {
        GrownNotesDestination(
            id: "dest-1", name: "My Vault", bookmark: Data(), notesSubfolder: "My Vault/Spoken Margins", linksNotes: links,
            vaultName: "My Vault", pathInVault: "Spoken Margins", shape: shape)
    }

    @discardableResult
    func deliver(_ items: [GrownItem], _ destination: GrownNotesDestination) async throws -> GrownNotesWriter.Report {
        try await GrownNotesWriter(journalURL: journal).deliver(items: items, destination: destination, access: root, notesFolder: folder)
    }

    func files() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasSuffix(".md") }.sorted()
    }

    func texts() throws -> [String] {
        try files().map { try String(contentsOf: folder.appendingPathComponent($0), encoding: .utf8) }
    }

    func count(_ words: String) throws -> Int {
        try texts().reduce(0) { $0 + $1.components(separatedBy: words).count - 1 }
    }

    /// One recorded Margin as the store keeps it: its id is picked per session.
    func record(_ store: SQLiteSessionStore, item: String, session: String, minute: Int, words: String) throws {
        _ = try NewMarginId.store(Interjection(
            id: "", itemId: item, sessionId: session, targetType: .item, targetId: item,
            createdAt: Date(timeIntervalSince1970: 1_777_000_000 + Double(minute) * 60), roughPercent: 10,
            anchor: Anchor(anchorType: .text, startChar: 9, endChar: 15, anchorBefore: "Opening.", anchorAfter: "End."),
            audioPath: nil, audioStatus: "none", transcriptionStatus: "transcribed", transcript: words, cleanedTranscript: nil,
            displayText: words, status: "active", captureKind: .audio), in: store)
    }

    func listen(_ store: SQLiteSessionStore, item: String, title: String, session: String, minute: Int) throws {
        try store.saveItem(Item(id: item, title: title, mediaType: "text", text: "Opening. Middle. End.",
                                externalReference: "https://example.com/\(item)", status: "ready"))
        try store.saveSession(Session(
            id: session, itemId: item, createdAt: Date(timeIntervalSince1970: 1_777_000_000 + Double(minute) * 60),
            status: "active", phase: .itemPlayback, currentTargetType: .itemTextTTS, currentTargetId: item,
            position: Position(charOffset: 5), completionPercent: 10, playbackRate: 1))
    }

    func testEveryMarginOfThreeSourcesReachesItsOwnNote() async throws {
        let store = try SQLiteSessionStore(path: root.appendingPathComponent("db.sqlite").path)
        var all: [String] = []
        for (n, title) in ["Alpha Source", "Bravo Source", "Charlie Source"].enumerated() {
            let item = "item-\(n)", session = "session-\(n)"
            try listen(store, item: item, title: title, session: session, minute: n * 10)
            for m in 1...4 {
                let words = "Thought \(m) on \(title)."
                all.append(words)
                try record(store, item: item, session: session, minute: n * 10 + m, words: words)
                try await deliver(try GrownNotesComposer.items(store: store, sessionIds: [session]), destination())
            }
        }
        try await deliver(try GrownNotesComposer.items(store: store), destination())
        XCTAssertEqual(files(), ["Alpha Source.md", "Bravo Source.md", "Charlie Source.md"])
        XCTAssertEqual(try all.filter { try count($0) != 1 }, [])
    }

    func testANotePerMarginKeepsEachMarginsOwnWordsAndID() async throws {
        let store = try SQLiteSessionStore(path: root.appendingPathComponent("db.sqlite").path)
        for (n, title) in ["Alpha", "Bravo"].enumerated() {
            try listen(store, item: "item-\(n)", title: title, session: "session-\(n)", minute: n * 10)
            try record(store, item: "item-\(n)", session: "session-\(n)", minute: n * 10 + 1, words: "\(title) thought.")
            try await deliver(try GrownNotesComposer.items(store: store, sessionIds: ["session-\(n)"]), destination(shape: .margin))
        }
        XCTAssertEqual(files().count, 2)
        for (n, title) in ["Alpha", "Bravo"].enumerated() {
            let text = try XCTUnwrap(texts().first { $0.contains("\(title) thought.") })
            XCTAssertTrue(text.contains("grown:margin:session-\(n)::ij-001"), text)
            XCTAssertFalse(text.contains("\(n == 0 ? "Bravo" : "Alpha") thought."))
        }
    }

    func testTwoListensOfOneSourceGetTwoBlockIDsAndTheFirstKeepsItsOwn() async throws {
        let store = try SQLiteSessionStore(path: root.appendingPathComponent("db.sqlite").path)
        try listen(store, item: "item-0", title: "Alpha", session: "session-a", minute: 0)
        try record(store, item: "item-0", session: "session-a", minute: 1, words: "First listen.")
        try listen(store, item: "item-0", title: "Alpha", session: "session-b", minute: 10)
        try record(store, item: "item-0", session: "session-b", minute: 11, words: "Second listen.")
        try await deliver(try GrownNotesComposer.items(store: store), destination(links: true))
        let text = try XCTUnwrap(texts().first)
        let ids = text.split(whereSeparator: \.isWhitespace).filter { $0.hasPrefix("^m-") }.map(String.init)
        XCTAssertEqual(ids.count, 2)
        XCTAssertEqual(Set(ids).count, 2)
        XCTAssertTrue(text.range(of: "First listen.")!.lowerBound < text.range(of: ids[0])!.lowerBound)
        XCTAssertTrue(ids.contains("^" + VaultNoteNames.blockID(marginID: "ij-001")))
    }

    // MARK: The upgrade of a journal the old code wrote

    func margin(_ session: String, _ id: String, _ words: String) -> GrownMargin {
        GrownMargin(id: id, sessionId: session, words: words, mediaTimeMs: 1_000, roughPercent: 10)
    }

    func item(_ n: Int, _ title: String, _ margins: [GrownMargin]) -> GrownItem {
        GrownItem(id: "item-\(n)", title: title, source: nil, publisher: nil, margins: margins)
    }

    /// The old journal's shape: bare ids only.
    func writeOldJournal(_ records: [[String: Any]]) throws {
        var byID: [String: Any] = [:]
        for record in records { byID[record["noteID"] as! String] = record }
        try FileManager.default.createDirectory(at: journal.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: ["version": 1, "destinations": ["dest-1": byID]]).write(to: journal)
    }

    func oldRecord(_ noteID: String, item: Int, part: String, fileName: String, text: String, holds: [String], marginID: String? = nil) -> [String: Any] {
        var record: [String: Any] = [
            "noteID": noteID, "itemID": "item-\(item)", "part": part, "fileName": fileName, "nameFromWords": true,
            "intended": ListeningEdition.digest(text), "written": true, "holds": holds, "placeholders": [String](), "closed": false,
        ]
        record["marginID"] = marginID
        return record
    }

    func write(_ text: String, _ name: String) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: folder.appendingPathComponent(name))
    }

    /// The journal the audit's run left: Alpha's note holds `ij-001` and `ij-002`, and Bravo, whose Margins share those
    /// ids, has no note.
    func testAnOldJournalGetsEachMissingMarginOnceAndWritesNothingTwice() async throws {
        let alpha = item(0, "Alpha", [margin("s-a", "ij-001", "Alpha one."), margin("s-a", "ij-002", "Alpha two.")])
        let bravo = item(1, "Bravo", [margin("s-b", "ij-001", "Bravo one."), margin("s-b", "ij-002", "Bravo two.")])
        let old = GrownNote.itemNote(item: alpha, margins: alpha.margins, linksNotes: false)
        try write(old, "Alpha.md")
        try writeOldJournal([oldRecord("grown:item:item-0", item: 0, part: "item", fileName: "Alpha.md", text: old, holds: ["ij-001", "ij-002"])])
        try await deliver([alpha, bravo], destination())
        try await deliver([bravo, alpha], destination())
        XCTAssertEqual(files(), ["Alpha.md", "Bravo.md"])
        for words in ["Alpha one.", "Alpha two.", "Bravo one.", "Bravo two."] { XCTAssertEqual(try count(words), 1, words) }
    }

    /// A note per Margin: the shared `grown:margin:ij-001` note was last written with Bravo's words under Alpha's record.
    func testAnOldSharedMarginNoteIsReadByItsLinkWhicheverItemComesFirst() async throws {
        let alpha = item(0, "Alpha", [margin("s-a", "ij-001", "Alpha one.")])
        let bravo = item(1, "Bravo", [margin("s-b", "ij-001", "Bravo one.")])
        for order in [[alpha, bravo], [bravo, alpha]] {
            try? FileManager.default.removeItem(at: folder)
            let shared = GrownNote.marginNote(
                item: bravo, margin: bravo.margins[0], linksNotes: false, includesContext: false, noteID: "grown:margin:ij-001")
            try write(shared, "Alpha – Alpha one.md")
            try writeOldJournal([oldRecord(
                "grown:margin:ij-001", item: 0, part: "margin", fileName: "Alpha – Alpha one.md", text: shared, holds: ["ij-001"],
                marginID: "ij-001")])
            try await deliver(order, destination(shape: .margin))
            try await deliver(order, destination(shape: .margin))
            XCTAssertEqual(try count("Alpha one."), 1)
            XCTAssertEqual(try count("Bravo one."), 1)
            XCTAssertEqual(files().count, 2)
        }
    }

    /// A note the listener deleted stays gone: it held the oldest listen's Margin.
    func testADeletedOldNoteIsNotMadeAgain() async throws {
        var first = margin("s-a", "ij-001", "First listen.")
        var second = margin("s-b", "ij-001", "Second listen.")
        first.recordedAt = Date(timeIntervalSince1970: 100)
        second.recordedAt = Date(timeIntervalSince1970: 200)
        let alpha = item(0, "Alpha", [second, first])
        try write("", "other.md")
        try writeOldJournal([oldRecord("grown:item:item-0", item: 0, part: "item", fileName: "Alpha.md", text: "gone", holds: ["ij-001"])])
        try await deliver([alpha], destination())
        XCTAssertEqual(try count("First listen."), 0)
        XCTAssertEqual(try count("Second listen."), 1)
        XCTAssertFalse(files().contains("Alpha.md"))
    }

    /// An edited note of one item no longer swallows another item's Margin with the same id.
    func testAnEditedNoteDoesNotHoldAnotherItemsMargin() async throws {
        let alpha = item(0, "Alpha", [margin("s-a", "ij-001", "Alpha one.")])
        let bravo = item(1, "Bravo", [margin("s-b", "ij-001", "Bravo one.")])
        try await deliver([alpha], destination())
        let file = folder.appendingPathComponent("Alpha.md")
        try Data((try String(contentsOf: file, encoding: .utf8) + "mine\n").utf8).write(to: file)
        try await deliver([alpha, bravo], destination())
        XCTAssertEqual(try count("Bravo one."), 1)
        XCTAssertEqual(try count("Alpha one."), 1)
    }

    /// Both listens' `ij-001` were in one note; the listener deleted one paragraph. It stays deleted.
    func testADeletedParagraphOfTwoSharedIDsStaysDeleted() async throws {
        var first = margin("s-a", "ij-001", "First listen.")
        var second = margin("s-b", "ij-001", "Second listen.")
        first.recordedAt = Date(timeIntervalSince1970: 100)
        second.recordedAt = Date(timeIntervalSince1970: 200)
        let edited = GrownNote.itemNote(item: item(0, "Alpha", [second]), margins: [second], linksNotes: false)
        try write(edited, "Alpha.md")
        try writeOldJournal([oldRecord("grown:item:item-0", item: 0, part: "item", fileName: "Alpha.md", text: "before the edit", holds: ["ij-001", "ij-001"])])
        try await deliver([item(0, "Alpha", [first, second])], destination())
        XCTAssertEqual(try count("First listen."), 0)
        XCTAssertEqual(try count("Second listen."), 1)
    }

    /// A Margin note taken over from a lost record names no item. Moved away before the upgrade, it is still not made again.
    func testAMovedAdoptedMarginNoteIsNotMadeAgain() async throws {
        var record = oldRecord(
            "grown:margin:ij-001", item: 0, part: "margin", fileName: "Alpha – Alpha one.md", text: "moved", holds: ["ij-001"])
        record["itemID"] = ""
        try write("", "other.txt")
        try writeOldJournal([record])
        // "Alpha Beta"'s note is not Alpha's, though the title starts the same, and Alpha's Margin is still written.
        let beta = item(1, "Alpha Beta", [margin("s-b", "ij-001", "Beta one.")])
        let moved = GrownNote.marginStem(title: "Alpha Beta", margin: beta.margins[0]).stem + ".md"
        var owned = record
        owned["fileName"] = moved
        try writeOldJournal([owned])
        try await deliver([item(0, "Alpha", [margin("s-a", "ij-001", "Alpha one.")]), beta], destination(shape: .margin))
        XCTAssertEqual(try count("Alpha one."), 1)
        XCTAssertEqual(try count("Beta one."), 0)
    }

    /// A shared note iCloud hasn't downloaded may hold either item's words: neither is written until it can be read.
    func testAnotherItemWaitsForAnUndownloadedSharedNote() async throws {
        try write("", "other.txt")
        // The placeholder iCloud leaves for a file it hasn't downloaded.
        try write("", ".Alpha – Alpha one.md.icloud")
        try writeOldJournal([oldRecord(
            "grown:margin:ij-001", item: 0, part: "margin", fileName: "Alpha – Alpha one.md", text: "x", holds: ["ij-001"],
            marginID: "ij-001")])
        let report = try await deliver([item(1, "Bravo", [margin("s-b", "ij-001", "Bravo one.")])], destination(shape: .margin))
        XCTAssertEqual(report.waitingForDownload, 1)
        XCTAssertEqual(try count("Bravo one."), 0)
    }
}
