import Foundation
import SessionKit

// #4342: the listener's Margins that can become notes in Zotero, read from the Library. It reads only: nothing here
// writes the Library or makes a request. The app runs it off the main thread.

/// One of the listener's own Margins on a paper, with words.
public struct ZoteroMargin: Equatable, Sendable {
    /// `"<sessionId>:<marginId>"`, the ledger's key (the same key Readwise uses).
    public var key: String
    public var itemId: String
    /// The Margin's words, trimmed.
    public var words: String
    /// The passage around it, built as Readwise's highlight text is.
    public var passage: String
    /// The 1-based PDF page, when the item's document knows it.
    public var page: Int?
    public var isWritten: Bool
    public var recordedAt: Date?
    /// `ZoteroNoteBody.ref(sessionId:marginId:)`.
    public var ref: String

    public init(
        sessionId: String, marginId: String, itemId: String, words: String, passage: String, page: Int?,
        isWritten: Bool, recordedAt: Date?
    ) {
        key = ReadwiseHighlight.key(sessionId: sessionId, marginId: marginId)
        self.itemId = itemId
        self.words = words
        self.passage = passage
        self.page = page
        self.isWritten = isWritten
        self.recordedAt = recordedAt
        ref = ZoteroNoteBody.ref(sessionId: sessionId, marginId: marginId)
    }
}

/// An item that holds the listener's Margins and is a paper (it has a DOI or arXiv id), or a PDF that has neither.
public struct ZoteroPaper: Equatable, Sendable {
    public var itemId: String
    /// The item's Library title.
    public var title: String
    public var authors: [String]
    public var year: Int?
    /// Normalized (`ZoteroPaperReader.normalizedDOI`).
    public var doi: String?
    /// Without a version, as `BibliographicReferenceExtractor` gives it.
    public var arxivId: String?
    public var isPDF: Bool

    public init(itemId: String, title: String, authors: [String] = [], year: Int? = nil, doi: String?, arxivId: String?, isPDF: Bool) {
        self.itemId = itemId
        self.title = title
        self.authors = authors
        self.year = year
        self.doi = doi
        self.arxivId = arxivId
        self.isPDF = isPDF
    }

    public var hasIdentifier: Bool { doi != nil || arxivId != nil }
}

/// What one gather found: every Margin with words on a paper or a PDF, and those items.
public struct ZoteroGathering: Equatable, Sendable {
    public var margins: [ZoteroMargin]
    /// By item id.
    public var papers: [String: ZoteroPaper]

    public init(margins: [ZoteroMargin] = [], papers: [String: ZoteroPaper] = [:]) {
        self.margins = margins
        self.papers = papers
    }
}

public enum ZoteroMarginGatherer {
    /// Gathers the listener's own active Margins with words, on items that are papers or PDFs, from the session export
    /// built with references. Friends' Margins live in imported layers, never in these sessions, so they are never
    /// gathered; the listener's own replies are. A Margin on a deleted item, a deleted Margin, and a Margin with no
    /// words yet (a recording still being transcribed) are left out: the `ReadwiseHighlight` rule.
    public static func gather(sessions: [Session], repository: SessionRepository) throws -> ZoteroGathering {
        let engine = SessionEngine(
            profile: RuntimeCapabilityProfile(id: "zotero-notes", displayName: "Zotero notes", capabilities: [:]),
            repository: repository
        )
        var result = ZoteroGathering()
        var items: [String: (Item, ZoteroPaper?)] = [:]
        for session in sessions.sorted(by: { $0.id < $1.id }) {
            let entry: (Item, ZoteroPaper?)
            if let known = items[session.itemId] {
                entry = known
            } else {
                guard let item = try? repository.loadItem(id: session.itemId), item.deletedAt == nil, !item.isKeptOutOfNotes else { continue } // #5603
                entry = (item, paper(for: item) {
                    try (repository as? StructuredDocumentRepository)?.loadStructuredDocument(itemId: item.id)
                })
                items[session.itemId] = entry
            }
            guard let paper = entry.1 else { continue }
            let margins = try repository.loadInterjections(sessionId: session.id)
                .filter { $0.status == "active" && ReadwiseHighlight.hasWords(wordsBeforeExport($0)) }
            guard !margins.isEmpty else { continue }
            let export = try engine.buildExport(options: ExportOptions(
                sessionId: session.id,
                includeFullText: false, includeReference: true, includeListeningMap: false,
                includeInterjections: true, includeTurns: false,
                scope: "selected_interjections", interjectionIds: margins.map(\.id)
            ))
            let byId = Dictionary(margins.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for exported in export.interjections {
                guard let stored = byId[exported.id], ReadwiseHighlight.hasWords(exported.transcript) else { continue }
                let words = (exported.transcript ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let passage = [exported.anchorBefore, exported.anchorAfter]
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                    .joined(separator: " ")
                result.margins.append(ZoteroMargin(
                    sessionId: exported.sessionId, marginId: exported.id, itemId: paper.itemId, words: words,
                    passage: passage, page: exported.hasPlace ? exported.page : nil,
                    isWritten: exported.captureKind == .written, recordedAt: stored.recordedAt(in: session)
                ))
                result.papers[paper.itemId] = paper
            }
        }
        result.margins.sort { $0.key < $1.key }
        return result
    }

    /// The words a Margin's export will carry, read from the stored row so a Margin with none costs no export.
    private static func wordsBeforeExport(_ margin: Interjection) -> String? {
        margin.captureKind == .written ? margin.transcript : margin.cleanedTranscript ?? margin.transcript
    }

    /// The item as a paper: its DOI or arXiv id from the first of these that has one: the bibliography the PDF's import
    /// stored (#206); its stored document's pages 1–2, through `BibliographicReferenceExtractor` (PDFs imported before
    /// #206); a `doi.org` source link (#4341's abstract items). A PDF with none is still returned, without an
    /// identifier, so "No DOI found" can list it (a DOI added on Skipped is applied by the pass). Any other item
    /// without an identifier is nil.
    public static func paper(for item: Item, document: () throws -> StructuredDocument?) -> ZoteroPaper? {
        let isPDF = item.mediaType == "pdf"
        let stored = item.documentStructure?.bibliography
        var doi = ZoteroPaperReader.normalizedDOI(stored?.doi)
        var arxivId = normalizedArXivId(stored?.arxivId)
        if doi == nil, arxivId == nil, isPDF, let structured = try? document() {
            let found = BibliographicReferenceExtractor.extract(pageTexts: firstPages(of: structured))
            doi = ZoteroPaperReader.normalizedDOI(found?.doi)
            arxivId = normalizedArXivId(found?.arxivId)
        }
        if doi == nil, arxivId == nil {
            doi = [item.externalReference, item.sourceURL].lazy.compactMap { $0 }.compactMap(PaperLibraryIndex.doi(inAddress:)).first
        }
        guard doi != nil || arxivId != nil || isPDF else { return nil }
        let title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return ZoteroPaper(
            itemId: item.id, title: title.isEmpty ? (stored?.title ?? "Untitled") : title,
            authors: stored?.authors ?? [], year: stored?.year, doi: doi, arxivId: arxivId, isPDF: isPDF
        )
    }

    /// Lower-cased, without an `arXiv:` prefix or a version: `2011.01808`, `hep-th/9901001`.
    public static func normalizedArXivId(_ raw: String?) -> String? {
        guard var text = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !text.isEmpty else { return nil }
        for prefix in ["https://arxiv.org/abs/", "http://arxiv.org/abs/", "arxiv.org/abs/", "arxiv:"] where text.hasPrefix(prefix) {
            text.removeFirst(prefix.count)
            text = text.trimmingCharacters(in: .whitespaces)
            break
        }
        if let range = text.range(of: #"v[0-9]+$"#, options: .regularExpression) { text.removeSubrange(range) }
        let modern = text.range(of: #"^[0-9]{4}\.[0-9]{4,5}$"#, options: .regularExpression) != nil
        let old = text.range(of: #"^[a-z]+(-[a-z]+)?(\.[a-z]{2})?/[0-9]{7}$"#, options: .regularExpression) != nil
        return modern || old ? text : nil
    }

    /// The text of the document's first two pages, one string per page.
    static func firstPages(of document: StructuredDocument) -> [String] {
        let early = document.segments.filter { ($0.pageIndex ?? Int.max) <= 1 }.sorted { $0.range.start < $1.range.start }
        guard let end = early.map(\.range.end).max(), end > 0 else { return [] }
        let characters = Array(document.text.prefix(end))
        var pages = ["", ""]
        for segment in early {
            let start = max(0, min(segment.range.start, characters.count))
            let stop = max(start, min(segment.range.end, characters.count))
            pages[segment.pageIndex ?? 0] += String(characters[start..<stop]) + "\n"
        }
        return pages.filter { !$0.isEmpty }
    }
}
