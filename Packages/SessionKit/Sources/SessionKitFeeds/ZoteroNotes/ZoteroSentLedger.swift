import Foundation
import SessionKit

// #4342: what the app has sent to Zotero, as a JSON file in Application Support beside Readwise's, never in the
// database (so every earlier build still opens it). One account per Zotero user ID: Disconnect keeps it, and the same
// account connected again sends nothing twice.

/// Where a note stands.
public enum ZoteroNoteState: String, Codable, CaseIterable, Equatable, Sendable {
    /// Gathered, not yet in Zotero.
    case pending
    /// In Zotero, as the app last wrote or adopted it.
    case sent
    /// The entry it sat on left My Library (deleted, moved to the trash, or merged into another entry). The note may be
    /// gone with it, waiting in the trash, or moved to the merged entry, so it is read again (`ZoteroNotesAPI.note`) on
    /// every pass where its paper's wait is over, matched or not: missing is `deletedInZotero`; alive under a live entry
    /// is `sent` (or `changedInZotero`) again; under an entry still in the trash while the paper matches another live
    /// entry, `pending`, to be written on that entry. Not counted meanwhile. The raw value is the name an earlier version of #4342 wrote
    /// for "gone for good", so a ledger written then reads as this state and its notes recover.
    case needsCheck = "goneFromLibrary"
    /// The listener edited it in Zotero. Edits in Zotero win: it is never overwritten.
    case changedInZotero
    /// The listener deleted it in Zotero. It is never recreated.
    case deletedInZotero
}

/// One Margin's note, keyed in the ledger by `"<sessionId>:<marginId>"`.
public struct ZoteroNoteRecord: Codable, Equatable, Sendable {
    public var itemId: String
    public var noteKey: String?
    /// The entry the note sits on in Zotero. A Margin whose paper is matched to another entry moves its note there.
    public var parentKey: String?
    /// The note's Zotero version as last seen, for `If-Unmodified-Since-Version`.
    public var version: Int?
    public var sentAt: Date?
    /// Digest of what the note should say now (`ZoteroNoteBody.digest`), refreshed by each gather.
    public var inputsDigest: String
    /// Digest of what the note says in Zotero, as last written or read. A sent note whose `inputsDigest` differs waits
    /// to be updated.
    public var sentPlainDigest: String?
    public var state: ZoteroNoteState
    /// The Margin's page and the start of its words, for the preview card.
    public var page: Int?
    public var preview: String?
    /// The Margin was deleted (or its item was) after its note was sent. The note stays in Zotero; Undo clears this.
    public var marginGone: Bool?
    /// The note the app last wrote for this Margin on an entry that went to the trash, when the paper's identifier then
    /// matched another live entry and the Margin went back to `pending` to be written there. Adoption then takes a note
    /// with this Margin's `ref` only from the paper's current entry, so the copy left in the trash is never taken back.
    public var leftNoteKey: String?

    public init(
        itemId: String, noteKey: String? = nil, parentKey: String? = nil, version: Int? = nil, sentAt: Date? = nil, inputsDigest: String,
        sentPlainDigest: String? = nil, state: ZoteroNoteState = .pending, page: Int? = nil, preview: String? = nil,
        marginGone: Bool? = nil, leftNoteKey: String? = nil
    ) {
        self.itemId = itemId
        self.noteKey = noteKey
        self.parentKey = parentKey
        self.version = version
        self.sentAt = sentAt
        self.inputsDigest = inputsDigest
        self.sentPlainDigest = sentPlainDigest
        self.state = state
        self.page = page
        self.preview = preview
        self.marginGone = marginGone
        self.leftNoteKey = leftNoteKey
    }

    /// Counted as a note in Zotero: sent, or edited there.
    public var isInZotero: Bool { state == .sent || state == .changedInZotero }
    /// A sent note whose Margin changed since.
    public var needsUpdate: Bool { state == .sent && noteKey != nil && marginGone != true && inputsDigest != sentPlainDigest }
}

/// Why a paper's Margins aren't going out.
public enum ZoteroSkipReason: String, Codable, Equatable, Sendable {
    case notInMyLibrary
    case severalEntries
    case noDOI
    /// Zotero refused notes on the entry three times running; tried again after `refusedUntil`.
    case refused
}

/// One item with the listener's Margins, keyed in the ledger by item id.
public struct ZoteroPaperRecord: Codable, Equatable, Sendable {
    public var title: String
    public var authors: [String]
    public var year: Int?
    public var doi: String?
    public var arxivId: String?
    /// A DOI the listener added on Skipped. Kept only here, never in the Library.
    public var addedDOI: String?
    public var isPDF: Bool
    /// The matched entry in My Library.
    public var parentKey: String?
    public var skip: ZoteroSkipReason?
    /// How many entries share the DOI, for "2 entries with DOI …".
    public var entryCount: Int?
    /// When the next search for an unmatched paper is due; nil means at once.
    public var nextSearchAt: Date?
    /// Missed searches in a row: 10 minutes, then 1 hour, then 24 hours between them.
    public var searchCount: Int
    /// Refused notes in a row.
    public var refusals: Int
    public var refusedUntil: Date?

    public init(
        title: String, authors: [String] = [], year: Int? = nil, doi: String? = nil, arxivId: String? = nil,
        addedDOI: String? = nil, isPDF: Bool = true, parentKey: String? = nil, skip: ZoteroSkipReason? = nil,
        entryCount: Int? = nil, nextSearchAt: Date? = nil, searchCount: Int = 0, refusals: Int = 0, refusedUntil: Date? = nil
    ) {
        self.title = title
        self.authors = authors
        self.year = year
        self.doi = doi
        self.arxivId = arxivId
        self.addedDOI = addedDOI
        self.isPDF = isPDF
        self.parentKey = parentKey
        self.skip = skip
        self.entryCount = entryCount
        self.nextSearchAt = nextSearchAt
        self.searchCount = searchCount
        self.refusals = refusals
        self.refusedUntil = refusedUntil
    }

    /// The DOI it is matched by: the paper's own, else one the listener added.
    public var effectiveDOI: String? { doi ?? addedDOI }
    public var hasIdentifier: Bool { effectiveDOI != nil || arxivId != nil }
}

/// Everything sent to one Zotero account.
public struct ZoteroLedgerAccount: Codable, Equatable, Sendable {
    public var notes: [String: ZoteroNoteRecord]
    public var papers: [String: ZoteroPaperRecord]
    /// The last pass that created or updated a note.
    public var lastSentAt: Date?
    /// The last pass that finished.
    public var lastCheckedAt: Date?
    /// The listener answered Send on the first-send question for this account.
    public var firstSendAnswered: Bool
    /// The DOIs and arXiv ids of My Library's entries, kept up to date with `since`.
    public var library: ZoteroLibraryIndex?

    public init(
        notes: [String: ZoteroNoteRecord] = [:], papers: [String: ZoteroPaperRecord] = [:], lastSentAt: Date? = nil,
        lastCheckedAt: Date? = nil, firstSendAnswered: Bool = false, library: ZoteroLibraryIndex? = nil
    ) {
        self.notes = notes
        self.papers = papers
        self.lastSentAt = lastSentAt
        self.lastCheckedAt = lastCheckedAt
        self.firstSendAnswered = firstSendAnswered
        self.library = library
    }

    /// Whether any note has ever reached this account (an adopted one included).
    public var hasEverSent: Bool { notes.values.contains { $0.noteKey != nil } }
}

public struct ZoteroSentLedger: Sendable {
    public let fileURL: URL
    public init(fileURL: URL) { self.fileURL = fileURL }

    /// `Application Support/SpokenMargins/ZoteroSentLedger.json`.
    public static func fileURL(applicationSupport: URL) -> URL {
        applicationSupport.appendingPathComponent("SpokenMargins/ZoteroSentLedger.json")
    }

    public enum LedgerError: Error, Equatable, Sendable {
        /// The file is there but can't be read as a ledger. Never treated as empty: that would send everything again.
        case unreadable
    }

    private struct File: Codable {
        var schemaVersion: Int = 1
        var accounts: [String: ZoteroLedgerAccount] = [:]
    }

    /// Read and rewritten whole, from a pass off the main actor and from the screens' actions.
    private static let lock = NSLock()

    private func load() throws -> File {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return File() }
        do {
            return try JSONDecoder().decode(File.self, from: Data(contentsOf: fileURL))
        } catch {
            throw LedgerError.unreadable
        }
    }

    private func write(_ file: File) throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(file).write(to: fileURL, options: .atomic)
    }

    /// The account's record; an empty one for an account never sent to. Throws `LedgerError.unreadable` for a file
    /// that is there but can't be read.
    public func account(userID: Int) throws -> ZoteroLedgerAccount {
        try Self.lock.withLock { try load().accounts[String(userID)] ?? ZoteroLedgerAccount() }
    }

    /// Changes one account and writes the file atomically. Nothing is written when `body` throws.
    @discardableResult
    public func update<Result>(userID: Int, _ body: (inout ZoteroLedgerAccount) throws -> Result) throws -> Result {
        try Self.lock.withLock {
            var file = try load()
            var account = file.accounts[String(userID)] ?? ZoteroLedgerAccount()
            let result = try body(&account)
            file.accounts[String(userID)] = account
            try write(file)
            return result
        }
    }

    /// The listener answered Send on the first-send question.
    public func recordFirstSendAnswered(userID: Int) throws {
        try update(userID: userID) { $0.firstSendAnswered = true }
    }

    /// A DOI the listener typed on Skipped for a PDF that had none. Returns false, writing nothing, when it isn't a DOI
    /// (`ZoteroPaperReader.normalizedDOI`). The paper is searched on the next pass.
    @discardableResult
    public func addDOI(_ raw: String, itemId: String, userID: Int) throws -> Bool {
        guard let doi = ZoteroPaperReader.normalizedDOI(raw) else { return false }
        return try update(userID: userID) { account in
            guard var paper = account.papers[itemId] else { return false }
            paper.addedDOI = doi
            paper.skip = nil
            paper.parentKey = nil
            paper.nextSearchAt = nil
            paper.searchCount = 0
            account.papers[itemId] = paper
            return true
        }
    }
}
