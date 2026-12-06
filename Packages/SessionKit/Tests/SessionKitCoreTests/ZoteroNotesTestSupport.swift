import Foundation
import XCTest
import SessionKit
import SessionKitPersistence
@testable import SessionKitFeeds

/// #4342: a real temporary SQLite Library holding papers and the listener's Margins, for the Zotero notes tests.
final class ZoteroLibraryFixture: @unchecked Sendable {
    let directory: URL
    let store: SQLiteSessionStore
    let created = Date(timeIntervalSince1970: 1_795_000_000) // 2026-11-18

    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("zotero-notes-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        store = try SQLiteSessionStore(path: directory.appendingPathComponent("library.sqlite").path)
    }

    deinit { try? FileManager.default.removeItem(at: directory) }

    var ledgerURL: URL { ZoteroSentLedger.fileURL(applicationSupport: directory.appendingPathComponent("Application Support")) }
    var ledger: ZoteroSentLedger { ZoteroSentLedger(fileURL: ledgerURL) }

    /// A PDF whose import stored a bibliography (#206), or none when `doi` and `arxiv` are both nil and `bibliography` false.
    @discardableResult
    func addPDF(
        id: String, title: String? = nil, doi: String? = nil, arxiv: String? = nil, authors: [String] = ["John F. Cryan", "Ted Dinan"],
        year: Int? = 2019, bibliography: Bool = true, document: StructuredDocument? = nil
    ) throws -> Item {
        var structure = PDFDocumentStructure(extractionEngine: .pdfKit, analysisStatus: .complete, pageCount: 2, analyzedPageCount: 2)
        if bibliography, doi != nil || arxiv != nil {
            structure.bibliography = PDFBibliography(doi: doi, arxivId: arxiv, authors: authors, year: year, title: title)
        }
        let item = Item(
            id: id, title: title ?? "Paper \(id)", mediaType: "pdf", text: document?.text ?? "Page one text.\nPage two text.",
            externalReference: nil, status: "ready", createdAt: created, documentStructure: structure
        )
        try store.saveItem(item)
        if let document { try store.saveStructuredDocument(document, itemId: id) }
        try saveSession(itemId: id)
        return item
    }

    /// A non-PDF item, with a link.
    @discardableResult
    func addArticle(id: String, title: String? = nil, link: String? = "https://example.com/essay", mediaType: String = "text") throws -> Item {
        let item = Item(
            id: id, title: title ?? "Article \(id)", mediaType: mediaType, text: "Some article text.", externalReference: link,
            status: "ready", externalReferenceType: link == nil ? nil : "url", sourceURL: link, createdAt: created
        )
        try store.saveItem(item)
        try saveSession(itemId: id)
        return item
    }

    func saveSession(itemId: String) throws {
        try store.saveSession(Session(
            id: "session-" + itemId, itemId: itemId, createdAt: created, status: "in_progress", phase: .itemPlayback,
            currentTargetType: .itemTextTTS, currentTargetId: itemId, position: Position(), completionPercent: 0, playbackRate: 1
        ))
    }

    /// A Margin on the item's session. `words` nil with `kind: .audio` is a recording whose transcript is pending.
    @discardableResult
    func addMargin(
        itemId: String, id: String, words: String?, kind: InterjectionCaptureKind = .written, startChar: Int = 0,
        before: String = "The vagus route", after: String = "is the strongest evidence here.", status: String = "active",
        createdAt: Date? = nil, replyTo: MarginReplyLink? = nil
    ) throws -> Interjection {
        var margin = Interjection(
            id: id, itemId: itemId, sessionId: "session-" + itemId, targetType: .item, targetId: itemId,
            createdAt: createdAt ?? created.addingTimeInterval(60), roughPercent: 10,
            anchor: Anchor(anchorType: .text, startChar: startChar, endChar: startChar + 4, anchorBefore: before, anchorAfter: after),
            audioPath: nil, audioStatus: kind == .written ? "discarded" : "saved",
            transcriptionStatus: words == nil ? "pending" : "transcribed", transcript: words, cleanedTranscript: nil,
            displayText: words, status: status, captureKind: kind
        )
        margin.replyTo = replyTo
        try store.saveInterjection(margin)
        return margin
    }

    func gather() throws -> ZoteroGathering {
        try ZoteroMarginGatherer.gather(sessions: store.loadSessions(), repository: store)
    }

    /// A two-page structured document: page one holds `pageOne`, page two `pageTwo`.
    static func document(pageOne: String, pageTwo: String) -> StructuredDocument {
        let text = pageOne + "\n" + pageTwo
        return StructuredDocument(
            extraction: .init(engine: "pdfkit", version: 1, sourceSHA256: nil, pageCount: 2, textSHA256: nil),
            text: text,
            segments: [
                .init(id: "s1", role: .body, range: .init(start: 0, length: pageOne.count), pageIndex: 0),
                .init(id: "s2", role: .body, range: .init(start: pageOne.count + 1, length: pageTwo.count), pageIndex: 1),
            ],
            markers: []
        )
    }
}

/// The time a test pass runs at, moved by hand.
final class ZoteroTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Date
    init(_ start: Date = Date(timeIntervalSince1970: 1_796_000_000)) { value = start }
    var now: Date { lock.withLock { value } }
    func advance(_ seconds: TimeInterval) { lock.withLock { value = value.addingTimeInterval(seconds) } }
}

/// A value a test's `@Sendable` callbacks change from another thread.
final class ZoteroTestBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value { lock.withLock { stored } }
    func mutate(_ body: (inout Value) -> Void) { lock.withLock { body(&stored) } }
}

/// A Boolean the pass reads from another thread.
final class ZoteroTestFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Bool
    init(_ value: Bool) { self.value = value }
    var isSet: Bool { lock.withLock { value } }
    func set(_ newValue: Bool) { lock.withLock { value = newValue } }
}

extension XCTestCase {
    /// One pass against the fake with its write key, at the clock's time.
    func zoteroPass(
        _ fixture: ZoteroLibraryFixture, _ server: FakeZoteroServer, clock: ZoteroTestClock, gathering: ZoteroGathering? = nil,
        keyIsCurrent: @escaping @Sendable () -> Bool = { true }, batchSize: Int = 50
    ) async throws -> ZoteroPassOutcome {
        let api = ZoteroNotesAPI(transport: server.transport, apiKey: FakeZoteroServer.writeKey, userID: server.userID)
        return try await ZoteroNoteSyncPass.run(
            gathering: try gathering ?? fixture.gather(), api: api, ledger: fixture.ledger, now: { clock.now },
            batchSize: batchSize, keyIsCurrent: keyIsCurrent
        )
    }
}
