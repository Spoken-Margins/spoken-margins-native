import Foundation
import SessionKit

// #4342: which entry of My Library a paper is. Zotero's search can't find a DOI: `q` searches titles, creators and year,
// and `qmode=everything` adds full text but not the DOI or Extra fields (checked 2026-12-06 against a public group's
// item whose DOI field holds the searched DOI: no hit in either mode). So the app keeps the Design's fallback, an index
// of My Library's DOIs and arXiv ids, built once and then kept current with `since`, and matches on the phone. Only
// My Library is read: a group's copy of a paper is never a match, since a note there would publish the Margin.

/// The identifiers each top-level entry of My Library carries.
public struct ZoteroLibraryIndex: Codable, Equatable, Sendable {
    public struct Identifiers: Codable, Equatable, Sendable {
        public var dois: [String]
        public var arxivIds: [String]
        public init(dois: [String] = [], arxivIds: [String] = []) {
            self.dois = dois
            self.arxivIds = arxivIds
        }
    }

    /// The library version the index is current to. While a first build is under way, the version of its first page.
    public var version: Int?
    /// Entry key to its identifiers. Entries with neither are left out.
    public var entries: [String: Identifiers]
    /// Where the first build goes on from (it is spread over passes for a large library); nil once built.
    public var buildStart: Int?
    /// Where a catch-up from `version` goes on from when it had more pages than one refresh reads; nil otherwise.
    /// `version` stays put until the catch-up reaches its last page, so no change past the pages read is lost.
    public var catchUpStart: Int?

    public init(version: Int? = nil, entries: [String: Identifiers] = [:], buildStart: Int? = 0, catchUpStart: Int? = nil) {
        self.version = version
        self.entries = entries
        self.buildStart = buildStart
        self.catchUpStart = catchUpStart
    }

    public var isComplete: Bool { buildStart == nil }
}

public enum ZoteroMatchResult: Equatable, Sendable {
    case single(String)
    case none
    case several(Int)
}

public enum ZoteroPaperMatch {
    /// Pages one refresh reads at most (100 items each); a larger first build goes on at the next pass.
    public static let maximumPagesPerRefresh = 50

    /// The entries whose DOI field, or an Extra "DOI:" line, normalizes equal to `doi`; for an arXiv paper, also those
    /// whose DOI is `10.48550/arxiv.<id>`, whose Extra has "arXiv: <id>", or whose `archiveID` is "arXiv:<id>".
    public static func match(doi: String?, arxivId: String?, in index: ZoteroLibraryIndex) -> ZoteroMatchResult {
        let doi = ZoteroPaperReader.normalizedDOI(doi)
        let arxiv = ZoteroMarginGatherer.normalizedArXivId(arxivId)
        guard doi != nil || arxiv != nil else { return .none }
        let arxivDOI = arxiv.map { "10.48550/arxiv." + $0 }
        let keys = index.entries.compactMap { key, ids -> String? in
            if let doi, ids.dois.contains(doi) { return key }
            if let arxivDOI, ids.dois.contains(arxivDOI) { return key }
            if let arxiv, ids.arxivIds.contains(arxiv) { return key }
            return nil
        }
        switch keys.count {
        case 0: return .none
        case 1: return .single(keys[0])
        default: return .several(keys.count)
        }
    }

    /// The identifiers of one library record: its DOI field and Extra "DOI:" lines, and arXiv ids from Extra
    /// "arXiv:" lines and `archiveID`. Notes, attachments and annotations carry none.
    public static func identifiers(of record: ZoteroLibraryRecord) -> ZoteroLibraryIndex.Identifiers {
        guard !["note", "attachment", "annotation"].contains(record.itemType) else { return .init() }
        var dois: [String] = []
        var arxivIds: [String] = []
        if let doi = ZoteroPaperReader.normalizedDOI(record.doi) { dois.append(doi) }
        for line in (record.extra ?? "").split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let name = parts[0].trimmingCharacters(in: .whitespaces).lowercased()
            let value = String(parts[1])
            if name == "doi", let doi = ZoteroPaperReader.normalizedDOI(value), !dois.contains(doi) { dois.append(doi) }
            if name == "arxiv", let id = ZoteroMarginGatherer.normalizedArXivId(value), !arxivIds.contains(id) { arxivIds.append(id) }
        }
        if let archive = record.archiveID, archive.lowercased().hasPrefix("arxiv:"),
           let id = ZoteroMarginGatherer.normalizedArXivId(archive), !arxivIds.contains(id) {
            arxivIds.append(id)
        }
        for doi in dois where doi.hasPrefix("10.48550/arxiv.") {
            if let id = ZoteroMarginGatherer.normalizedArXivId(String(doi.dropFirst("10.48550/arxiv.".count))), !arxivIds.contains(id) {
                arxivIds.append(id)
            }
        }
        return .init(dois: dois, arxivIds: arxivIds)
    }

    /// Brings the index up to date: a first build reads My Library page by page (up to `maximumPagesPerRefresh`, then
    /// goes on at the next call); a built index asks only for what changed since its version (304 when nothing did) and
    /// drops deleted and trashed entries. A catch-up longer than `maximumPagesPerRefresh` pages keeps its version and
    /// goes on from `catchUpStart` at the next call. Returns the index, the keys of entries Zotero listed as deleted or
    /// returned as trashed, and its `Backoff`, if it sent one.
    public static func refresh(
        _ current: ZoteroLibraryIndex?, api: ZoteroNotesAPI
    ) async throws -> (index: ZoteroLibraryIndex, deleted: Set<String>, backoff: TimeInterval?) {
        var index = current ?? ZoteroLibraryIndex()
        var backoff: TimeInterval?
        func note(_ seconds: TimeInterval?) { if let seconds { backoff = max(backoff ?? 0, seconds) } }
        if let start = index.buildStart {
            var offset = start
            for _ in 0..<maximumPagesPerRefresh {
                try Task.checkCancellation()
                let page = try await api.libraryItems(since: nil, start: offset)
                note(page.backoff)
                if index.version == nil { index.version = page.libraryVersion }
                apply(page.rows, to: &index)
                offset += page.rows.count
                let total = page.total ?? offset
                if page.rows.isEmpty || offset >= total {
                    index.buildStart = nil
                    break
                }
                index.buildStart = offset
                if backoff != nil { return (index, [], backoff) }
            }
            // A build that just finished catches up with what changed while it ran, below.
            if !index.isComplete || backoff != nil { return (index, [], backoff) }
        }
        guard let since = index.version else { return (index, [], backoff) }
        var offset = index.catchUpStart ?? 0
        var newest = since
        var gone: Set<String> = []
        var finished = false
        for pageNumber in 0..<maximumPagesPerRefresh {
            try Task.checkCancellation()
            let page = try await api.libraryItems(since: since, start: offset, ifModifiedSince: pageNumber == 0 ? since : nil)
            note(page.backoff)
            if page.notModified {
                index.catchUpStart = nil
                return (index, gone, backoff)
            }
            newest = max(newest, page.libraryVersion ?? newest)
            gone.formUnion(apply(page.rows, to: &index))
            offset += page.rows.count
            if page.rows.isEmpty || offset >= (page.total ?? offset) {
                finished = true
                break
            }
        }
        guard finished else {
            // More changed than one refresh reads: keep `since`, so nothing on the pages not yet read is lost.
            index.catchUpStart = offset
            return (index, gone, backoff)
        }
        let deleted = try await api.deletedItems(since: since)
        note(deleted.backoff)
        for key in deleted.rows { index.entries[key] = nil }
        gone.formUnion(deleted.rows)
        index.version = max(newest, deleted.libraryVersion ?? newest)
        index.catchUpStart = nil
        return (index, gone, backoff)
    }

    /// Folds records into the index and returns the keys of those in the trash, which are dropped like deleted ones.
    @discardableResult
    static func apply(_ records: [ZoteroLibraryRecord], to index: inout ZoteroLibraryIndex) -> Set<String> {
        var trashed: Set<String> = []
        for record in records {
            if record.deleted {
                index.entries[record.key] = nil
                trashed.insert(record.key)
                continue
            }
            let ids = identifiers(of: record)
            index.entries[record.key] = ids.dois.isEmpty && ids.arxivIds.isEmpty ? nil : ids
        }
        return trashed
    }
}
