import Foundation
import XCTest
@testable import SessionKit
@testable import SessionKitPersistence

/// #6001: a share-sheet PDF's id is a cut-off slug of its title and file name, so two papers can get one id. The second
/// was taken for a newer reading of the first and written over it.
@MainActor
final class SameTitlePDFTests: XCTestCase {
    private var folder: URL!
    private var store: SQLiteSessionStore!
    private var engine: SessionEngine!

    private let alice = "Alice argues that the green light stands for envy and nothing else."
    private let bob = "Bob writes about bridges, toll roads and the price of steel in Ohio."
    private let longTitle = "Final Essay on American Literature"

    override func setUp() async throws { try startLibrary() }

    override func tearDown() async throws {
        engine = nil
        store = nil
        try? FileManager.default.removeItem(at: folder)
    }

    private func startLibrary() throws {
        if let folder { try? FileManager.default.removeItem(at: folder) }
        folder = FileManager.default.temporaryDirectory.appending(path: "same-title-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        store = try SQLiteSessionStore(path: folder.appending(path: "store.sqlite").path)
        engine = SessionEngine(
            profile: RuntimeCapabilityProfile(id: "pdf", displayName: "PDF", capabilities: [
                "sync": ["canonical_persistence"], "playback": ["realtime_tts"],
            ]), repository: store)
    }

    /// `file` stands for the PDF's bytes; nil is a PDF added before its hash was recorded. `header` is what a newer
    /// extractor reads that an older one didn't.
    private func document(_ title: String, _ body: String, file: String?, header: String? = nil) -> StructuredDocument {
        var lines = [StructuredDocumentLine(text: title, role: .title, pageIndex: 0)]
        if let header { lines.append(.init(text: header, role: .pageHeader, pageIndex: 0)) }
        lines.append(.init(text: body, role: .body, pageIndex: 0))
        return StructuredDocumentBuilder.build(
            lines: lines, engine: "pdfkit_baseline", version: 2, pageCount: 1,
            sourceSHA256: file.map { PDFOriginalStore.sha256(of: Data($0.utf8)) })
    }

    @discardableResult
    private func share(
        _ name: String, title: String, _ body: String, file: String?, header: String? = nil, web: Bool = false
    ) async throws -> Item {
        try await shareWithOutcome(name, title: title, body, file: file, header: header, web: web).item
    }

    private func shareWithOutcome(
        _ name: String, title: String, _ body: String, file: String?, header: String? = nil, web: Bool = false
    ) async throws -> (item: Item, outcome: ImportOutcome) {
        let document = document(title, body, file: file, header: header)
        return try await engine.importBrowserTextInBackgroundOffMainWithOutcome(BrowserTextHandoff(
            captureMode: .markdownFile,
            source: BrowserTextSource(url: (web ? "https://example.org/" : "shared-file://share-sheet/") + name, title: title),
            text: document.text, contentFormat: .plainText), structuredDocument: document)
    }

    /// The item as the store reads it back, to compare with after another import.
    private func saved(_ item: Item) throws -> Item { try store.loadItem(id: item.id) }

    /// A session paused at `words`, with a Margin on them.
    private func addMargin(on words: String, to item: Item) throws {
        let start = try offset(of: words, in: item)
        let sessionId = "session-\(item.id)"
        try store.saveSession(Session(
            id: sessionId, itemId: item.id, status: "in_progress", phase: .itemPlayback, currentTargetType: .itemTextTTS,
            currentTargetId: item.id, position: Position(charOffset: start), completionPercent: 40, playbackRate: 1))
        try store.saveInterjection(Interjection(
            id: "margin", itemId: item.id, sessionId: sessionId, targetType: .item, targetId: item.id,
            createdAt: Date(timeIntervalSince1970: 1), roughPercent: 10,
            anchor: Anchor(anchorType: .text, startChar: start, endChar: start + words.count, anchorBefore: "", anchorAfter: ""),
            audioPath: nil, audioStatus: "none", transcriptionStatus: "complete", transcript: nil, cleanedTranscript: nil,
            displayText: "Margin", status: "active"))
    }

    private func offset(of words: String, in item: Item) throws -> Int {
        let text = try XCTUnwrap(item.text)
        return text.distance(from: text.startIndex, to: try XCTUnwrap(text.range(of: words)).lowerBound)
    }

    private func assertMarginAndPlace(on words: String, itemId: String, line: UInt = #line) throws {
        let start = try offset(of: words, in: try store.loadItem(id: itemId))
        let sessionId = "session-\(itemId)"
        XCTAssertEqual(try store.loadInterjections(sessionId: sessionId).map(\.anchor.startChar), [start], line: line)
        XCTAssertEqual(try store.loadSession(id: sessionId)?.position.charOffset, start, line: line)
    }

    // MARK: - The same file twice (#6970)

    /// A PDF added as Files' picker and a several-file share add it: its own id each time, saved by the caller unless
    /// the planner finds the file here already.
    private func pick(_ name: String, title: String, _ body: String, file: String?) throws -> DraftImportPlanner.Plan {
        let document = document(title, body, file: file)
        let item = Item(
            id: "item-obsidian-\(UUID().uuidString)", title: title, mediaType: "pdf", text: document.text,
            externalReference: name, status: "ready", externalReferenceType: "file", createdAt: Date())
        let plan = try DraftImportPlanner.plan(
            item, fileNameStem: DraftMatch.fileNameStem(name), repository: store, document: document)
        if case .add(let added, _) = plan {
            try store.saveItem(added)
            try store.saveStructuredDocument(document, itemId: added.id)
        }
        return plan
    }

    private func reopenedId(_ plan: DraftImportPlanner.Plan) -> String? {
        if case .alreadyHere(let existing) = plan { return existing.id }
        return nil
    }

    private func count() throws -> Int { try store.listItems(includeDeleted: true).count }

    func testTheSameFilePickedAgainIsAlreadyHere() throws {
        guard case .add(let first, _) = try pick("essay.pdf", title: longTitle, alice, file: "alice") else {
            return XCTFail("the first import is added")
        }
        XCTAssertEqual(reopenedId(try pick("essay.pdf", title: longTitle, alice, file: "alice")), first.id)
        XCTAssertEqual(reopenedId(try pick("renamed.pdf", title: longTitle, alice, file: "alice")), first.id)
        XCTAssertEqual(try count(), 1)
    }

    func testAnotherFileUnderTheSameNameIsStillAdded() throws {
        _ = try pick("essay.pdf", title: longTitle, alice, file: "alice")
        XCTAssertNil(reopenedId(try pick("essay.pdf", title: longTitle, bob, file: "bob")))
        // The same printed words in another file, such as two filled-in copies of one form.
        XCTAssertNil(reopenedId(try pick("essay.pdf", title: longTitle, alice, file: "alice, filled in")))
        XCTAssertEqual(try count(), 3)
    }

    func testAFileSharedAloneThenInABatchIsOneItem() async throws {
        let first = try await share("essay.pdf", title: longTitle, alice, file: "alice")
        XCTAssertEqual(reopenedId(try pick("essay.pdf", title: longTitle, alice, file: "alice")), first.id)
        XCTAssertEqual(try count(), 1)
    }

    func testAFilePickedThenSharedAloneIsOneItem() async throws {
        guard case .add(let first, _) = try pick("essay.pdf", title: longTitle, alice, file: "alice") else {
            return XCTFail("the first import is added")
        }
        let again = try await shareWithOutcome("essay.pdf", title: longTitle, alice, file: "alice")
        XCTAssertEqual(again.item.id, first.id)
        XCTAssertEqual(again.outcome, .alreadyHere)
        XCTAssertEqual(try count(), 1)
    }

    func testTheSamePDFSharedAloneTwiceSaysAlreadyHere() async throws {
        let first = try await shareWithOutcome("essay.pdf", title: longTitle, alice, file: "alice")
        let again = try await shareWithOutcome("essay.pdf", title: longTitle, alice, file: "alice")
        XCTAssertEqual(first.outcome, .added)
        XCTAssertEqual(again.outcome, .alreadyHere)
        XCTAssertEqual(again.item.id, first.item.id)
        let other = try await shareWithOutcome("essay.pdf", title: longTitle, bob, file: "bob")
        XCTAssertNotEqual(other.outcome, .alreadyHere) // another file is added, and asked about as before
        XCTAssertNotEqual(other.item.id, first.item.id)
    }

    func testTwoDifferentPapersAreBothKept() async throws {
        for (title, first, second) in [
            ("Essay", "essay.pdf", "essay.pdf"), ("Essay", "alice.pdf", "bob.pdf"), (longTitle, "alice.pdf", "bob.pdf"),
        ] {
            for hashed in [true, false] {
                for web in [false, true] {
                    try startLibrary()
                    let row = "\(title) \(first) \(second) hashed \(hashed) web \(web)"
                    let a = try saved(await share(first, title: title, alice, file: hashed ? "A" : nil, web: web))
                    let b = try await share(second, title: title, bob, file: hashed ? "B" : nil, web: web)
                    XCTAssertNotEqual(a.id, b.id, row)
                    XCTAssertEqual(try store.listItems().count, 2, row)
                    XCTAssertEqual(try store.loadItem(id: a.id), a, row)
                    XCTAssertTrue(try XCTUnwrap(store.loadStructuredDocument(itemId: a.id)).text.contains(alice), row)
                    XCTAssertTrue(try XCTUnwrap(store.loadItem(id: b.id).text).contains(bob), row)
                }
            }
        }
    }

    /// Small revisions, with and without hashes: a changed word, sign, number or comma, words added, words cut.
    func testARevisedPDFOfTheSamePaperKeepsBothVersions() async throws {
        let draft = "The effect was strong (p < 0.05), and it held in adults. We stop here."
        for revised in [
            "The effect was weak (p < 0.05), and it held in adults. We stop here.",
            "The effect was strong (p > 0.05), and it held in adults. We stop here.",
            "The effect was strong (p < 0.01), and it held in adults. We stop here.",
            "The effect was strong (p < 0.05) and it held in adults. We stop here.",
            "The effect was strong (p < 0.05), and it held in adults. We stop here. More work is needed.",
            "The effect was strong (p < 0.05), and it held in adults.",
        ] {
            for (old, new) in [("1", "2"), (nil, "2"), (nil, nil)] as [(String?, String?)] {
                try startLibrary()
                let first = try saved(await share("paper.pdf", title: "Paper", draft, file: old))
                let second = try await share("paper.pdf", title: "Paper", revised, file: new)
                XCTAssertNotEqual(second.id, first.id, revised)
                XCTAssertEqual(try store.loadItem(id: first.id), first, revised)
                XCTAssertEqual(try store.listItems().count, 2, revised)
            }
        }
    }

    /// The same for a first version read by extraction v1, which stored no document.
    func testARevisionOfAPaperReadBeforeV2KeepsBothVersions() async throws {
        for body in ["We measured sleep in children.", "We measured sleep.", "We measured sleep in adults. It held."] {
            try startLibrary()
            let old = try saved(engine.importBrowserTextInBackground(BrowserTextHandoff(
                captureMode: .markdownFile, source: .init(url: "shared-file://share-sheet/paper.pdf", title: "Paper"),
                text: "# Paper\n\nWe measured sleep in adults.", contentFormat: .markdown)))
            let new = try await share("paper.pdf", title: "Paper", body, file: "2", header: "J Biol 12")
            XCTAssertNotEqual(new.id, old.id, body)
            XCTAssertEqual(try store.loadItem(id: old.id), old, body)
        }
    }

    /// A Margin or a place on words both papers share would have moved to the second paper.
    func testAPaperWithAMarginAndAPlaceKeepsThemWhenAnotherArrives() async throws {
        let a = try saved(await share("alice.pdf", title: longTitle, "In this essay I argue one thing. " + alice, file: "A"))
        try addMargin(on: "In this essay", to: a)
        let b = try await share("bob.pdf", title: longTitle, "Thank you. In this essay I argue one thing. " + bob, file: "B")
        XCTAssertNotEqual(a.id, b.id)
        XCTAssertEqual(try store.loadItem(id: a.id), a)
        try assertMarginAndPlace(on: "In this essay", itemId: a.id)
        XCTAssertEqual(try store.loadSessions(itemId: b.id), [])
    }

    func testAPaperInRecentlyDeletedStaysThereAndCanComeBack() async throws {
        var a = try await share("essay.pdf", title: "Essay", alice, file: "A")
        a.deletedAt = Date(timeIntervalSince1970: 1_700_000_000)
        try store.saveItem(a)
        let b = try await share("essay.pdf", title: "Essay", bob, file: "B")
        XCTAssertNotEqual(a.id, b.id)
        XCTAssertEqual(try store.loadItem(id: a.id).text, a.text)
        XCTAssertNotNil(try store.loadItem(id: a.id).deletedAt)
        let back = try await share("essay.pdf", title: "Essay", alice, file: "A")
        XCTAssertEqual(back.id, a.id)
        XCTAssertNil(try store.loadItem(id: a.id).deletedAt)
        XCTAssertEqual(try store.listItems().count, 2)
    }

    /// #556: the very same file, read by a newer extractor, is the one item with its Margin and place, whether it was
    /// the first paper with its title or the second.
    func testTheSamePDFReadAgainMovesItsOwnItem() async throws {
        let a = try await share("essay.pdf", title: "Essay", alice, file: "A")
        let b = try await share("essay.pdf", title: "Essay", bob, file: "B")
        try addMargin(on: "green light", to: a)
        try addMargin(on: "toll roads", to: b)
        let againB = try await share("essay.pdf", title: "Essay", bob, file: "B", header: "English 101")
        let againA = try await share("essay.pdf", title: "Essay", alice, file: "A", header: "English 101")
        XCTAssertEqual([againA.id, againB.id], [a.id, b.id])
        XCTAssertEqual(try store.listItems().count, 2)
        for item in [againA, againB] { XCTAssertTrue(try XCTUnwrap(store.loadItem(id: item.id).text).contains("English 101")) }
        try assertMarginAndPlace(on: "green light", itemId: a.id)
        try assertMarginAndPlace(on: "toll roads", itemId: b.id)
        // Bob's first text in another file: the id that text gives is Bob's item, which has since moved on.
        let other = try await share("essay.pdf", title: "Essay", bob, file: "C")
        XCTAssertFalse([a.id, b.id].contains(other.id))
        XCTAssertFalse(try XCTUnwrap(store.loadItem(id: other.id).text).contains("English 101"))
        XCTAssertEqual(try store.listItems().count, 3)
    }

    /// The same file, but the newer extraction lost the words a Margin is on: the item stays, as before (I13 rule 1d).
    func testTheSamePDFStaysWhenAMarginHasNoPlaceInTheNewText() async throws {
        let a = try await share("essay.pdf", title: "Essay", alice, file: "A")
        let b = try saved(await share("essay.pdf", title: "Essay", bob, file: "B"))
        try addMargin(on: "toll roads", to: b)
        let reread = bob.replacingOccurrences(of: "toll roads", with: "tollroads")
        for _ in 0..<2 {
            let edition = try await share("essay.pdf", title: "Essay", reread, file: "B")
            XCTAssertFalse([a.id, b.id].contains(edition.id))
            XCTAssertEqual(try store.loadItem(id: b.id), b)
            XCTAssertEqual(try store.listItems().count, 3, "the same reading again is one edition")
        }
        try assertMarginAndPlace(on: "toll roads", itemId: b.id)
    }

    /// #2062: a newer extractor may also read a better title, which gives another id.
    func testTheSamePDFUnderABetterTitleMovesItsOwnItem() async throws {
        for web in [false, true] {
            try startLibrary()
            let old = try await share("paper.pdf", title: "1 Introduction", alice, file: "A", web: web)
            try addMargin(on: "green light", to: old)
            let again = try await share("paper.pdf", title: "On Envy", alice, file: "A", header: "English 101", web: web)
            XCTAssertEqual(again.id, old.id)
            XCTAssertEqual(try store.listItems().count, 1)
            try assertMarginAndPlace(on: "green light", itemId: old.id)
        }
    }

    /// A PDF added before its hash was recorded, read again with other line breaks, is the one item; its hash is saved.
    func testAPDFWithNoHashIsRecognisedByItsWords() async throws {
        let old = try await share("paper.pdf", title: "Paper", "We reached an agree-\nment about sleep.", file: nil)
        try addMargin(on: "about sleep", to: old)
        let again = try await share("paper.pdf", title: "Paper", "We reached an agreement\nabout sleep.", file: "A")
        XCTAssertEqual(again.id, old.id)
        try assertMarginAndPlace(on: "about sleep", itemId: old.id)
        XCTAssertNotNil(try store.loadStructuredDocument(itemId: old.id)?.extraction.sourceSHA256)
    }

    /// Two filled-in copies of one form print the same words. Each file stays with its own item.
    func testFilesWithTheSameWordsKeepTheirOwnOriginals() async throws {
        let originals = PDFOriginalStore(root: folder.appending(path: "ItemOriginals"))
        var ids: [String] = []
        for file in ["A", "B", "C", "B", "A", "C"] {
            let item = try await share("form.pdf", title: "Form", "Name: Date:", file: file)
            try originals.write(Data(file.utf8), itemId: item.id) // what the app does with the id an import returns
            ids.append(item.id)
        }
        XCTAssertEqual(Set(ids).count, 3)
        XCTAssertEqual([ids[3], ids[4], ids[5]], [ids[1], ids[0], ids[2]], "each file finds its own item again")
        for (id, file) in zip(ids, ["A", "B", "C"]) {
            XCTAssertEqual(originals.sha256(itemId: id), PDFOriginalStore.sha256(of: Data(file.utf8)))
            XCTAssertEqual(try store.loadStructuredDocument(itemId: id)?.extraction.sourceSHA256, originals.sha256(itemId: id))
        }
    }

    /// A publisher serves one paper in new bytes on every download: the same words at one address stay one item.
    func testAWebPDFInNewBytesWithTheSameWordsIsOneItem() async throws {
        let old = try await share("paper.pdf", title: "Paper", alice, file: "Monday", web: true)
        let again = try await share("paper.pdf", title: "Paper", alice, file: "Tuesday", web: true)
        XCTAssertEqual(again.id, old.id)
        XCTAssertEqual(try store.listItems().count, 1)
    }
}
