import Foundation
import SessionKit

/// A live session's saves, for a caller off the main actor (#2509, fix class `write-behind`). Saving a session
/// writes the text item (when there is no recording), the session that holds its Margins and one written or spoken
/// Margin each, a few dozen rows for a long meeting. The app runs this through `StoreReader.read` and publishes the
/// screen afterwards, so nothing on the main thread waits for the writes. They go through
/// `StoreReader.readInOrder(orderKey)`, which still runs when the screen that asked is dismissed (a saved session is
/// not dropped half way) and puts two saves in the order they were asked.
public enum LiveSessionWrites {
    public static let orderKey = "live-session-save"

    /// The session's Margins, each paired with the live Margin it came from (`LiveSessionRecord` keeps the pairs).
    public typealias Linked = [(liveId: String, saved: Interjection)]

    // A book write is all or nothing (#7236). Margins are deleted and re-created around the book's text, and a retry
    // can't tell a Margin its own half-done run deleted from one the listener deleted, so one transaction holds the
    // whole write. The book's record is a file beside the database, so the same transaction also keeps the record the
    // write produced (`saveBookRecordJournal`) until that file is written (`settleBookRecord`). A kill between the two
    // then can't leave a record that names Margins the write already deleted.

    /// Saves `item`, the text item a session without a recording becomes, and places the session's Margins on it. The
    /// item is saved first and stays if placing fails, as it did when this ran on the main thread.
    public static func saveTextItem(
        _ item: Item,
        placed: [LiveSessionAlignment.Placed],
        in store: SQLiteSessionStore
    ) throws -> Linked {
        try store.seed(item: item)
        return try LiveSessionMarginPlacer.placeLinked(placed, itemId: item.id, repository: store)
    }

    /// What appending a session to its outside book wrote (#1989).
    public struct BookAppend: Sendable {
        public var item: Item
        public var linked: Linked
        /// The book's record with this session's links, for the caller to save beside the database.
        public var record: LiveSessionRecord
    }

    /// Appends `session` to its outside book (#1989): creates the book from `newBook` when it isn't in the store yet,
    /// takes off an earlier copy of the same session (deleting its Margins), writes the book's text with the session's
    /// block at the end, and places the session's Margins on their lines. Earlier text and Margins never move.
    /// Starting a session on a finished book un-finishes it, so ending one does too.
    public static func appendToBook(
        _ session: LiveSession, bookItemId: String, newBook: Item?, record: LiveSessionRecord?,
        timeZone: TimeZone = .current, in store: SQLiteSessionStore
    ) throws -> BookAppend {
        try store.withSessionTransaction {
            let record = try currentBookRecord(itemId: bookItemId, loaded: record, in: store)
            // Only a book that is truly absent is created: a read error must throw, never overwrite the book's text with a
            // fresh empty one, and a deleted book stays deleted.
            var item: Item
            if let summary = try store.loadItemSummary(id: bookItemId) {
                guard summary.deletedAt == nil else { throw LiveSessionMarginPlacer.Failure.itemNotFound }
                item = try store.loadItem(id: bookItemId)
            } else if let newBook {
                item = newBook
            } else {
                throw LiveSessionMarginPlacer.Failure.itemNotFound
            }
            let plan = OutsideBookAppend.plan(
                bookItemId: item.id, bookTitle: item.title, bookText: item.text ?? "", record: record, session: session, timeZone: timeZone
            )
            // An earlier copy of this session (a second End, or End after a Resume): a saved Margin the listener changed
            // since (edited, starred, noted, shared or deleted) stays as it is and keeps its link; only untouched ones are
            // re-created from the live session.
            let kept = try changedSince(links: plan.replacedLinks, itemId: item.id, in: store)
            try deleteMargins(ids: plan.replacedSavedMarginIds.filter { !kept.values.contains($0) }, itemId: item.id, in: store)
            item.text = plan.text
            item.sourceCompletedAt = nil
            try store.seed(item: item)
            let linked = try LiveSessionMarginPlacer.placeLinked(plan.placed.filter { kept[$0.id] == nil }, itemId: item.id, repository: store)
            let links = Dictionary(linked.map { ($0.liveId, $0.saved.id) }, uniquingKeysWith: { first, _ in first })
                .merging(kept) { new, _ in new }
            let written = OutsideBookAppend.record(plan, links: links)
            try journal(written, itemId: item.id, in: store)
            return BookAppend(item: item, linked: linked, record: written)
        }
    }

    /// Resume of a session that End appended to its book (#1989): its block and its Margins come back off the book.
    /// Anything but the book's last session is left alone.
    public static func takeOffBook(
        sessionId: String, bookItemId: String, record: LiveSessionRecord?, in store: SQLiteSessionStore
    ) throws -> OutsideBookAppend.TakeOff {
        try store.withSessionTransaction {
            let record = try currentBookRecord(itemId: bookItemId, loaded: record, in: store)
            guard var item = try? store.loadItem(id: bookItemId) else {
                return OutsideBookAppend.TakeOff(text: "", record: record, removedSavedMarginIds: [], removedSession: nil)
            }
            let off = OutsideBookAppend.takeOff(sessionId: sessionId, bookText: item.text ?? "", record: record)
            guard off.removedSession != nil else { return off }
            // A Margin the listener changed since End is never deleted by a Resume: the block stays on the book, and the
            // next End replaces it, keeping that Margin (see `appendToBook`).
            guard try changedSince(links: off.removedLinks, itemId: item.id, in: store).isEmpty else {
                return OutsideBookAppend.TakeOff(text: item.text ?? "", record: record, removedSavedMarginIds: [], removedSession: nil)
            }
            try deleteMargins(ids: off.removedSavedMarginIds, itemId: item.id, in: store)
            item.text = off.text
            try store.seed(item: item)
            try journal(off.record, itemId: item.id, in: store)
            return off
        }
    }

    /// Writes the record file a finished book write still owes, then forgets it. Call it after every `appendToBook` and
    /// `takeOffBook`, and before anything else reads or changes a book's record. Nothing owed: nothing happens. A file
    /// that can't be written throws and stays owed.
    public static func settleBookRecord(itemId: String, directory: URL, in store: SQLiteSessionStore) throws {
        try store.withSessionTransaction {
            guard let owed = try store.loadBookRecordJournal(BookRecordJournal.self, itemId: itemId) else { return }
            if let data = owed.record {
                try LiveSessionRecord(data: data).save(in: directory)
            } else {
                LiveSessionRecord.remove(itemId: itemId, from: directory)
                guard LiveSessionRecord.load(itemId: itemId, from: directory) == nil else { return }
            }
            try store.deleteBookRecordJournal(itemId: itemId)
        }
    }

    /// Settles every book left owing its record file, by a kill or a failed save. Returns those books.
    public static func settleBookRecords(directory: URL, in store: SQLiteSessionStore) throws -> [String] {
        try store.bookRecordJournalItemIds().filter { itemId in
            (try? settleBookRecord(itemId: itemId, directory: directory, in: store)) != nil
        }
    }

    /// The record a finished write produced; nil `record` data when the book has no session left.
    struct BookRecordJournal: Codable {
        var itemId: String
        var record: Data?
    }

    private static func journal(_ record: LiveSessionRecord?, itemId: String, in store: SQLiteSessionStore) throws {
        try store.saveBookRecordJournal(BookRecordJournal(itemId: itemId, record: try record?.encoded()), itemId: itemId)
    }

    /// The book's record as the last finished write left it: the one still owed to the file, else `loaded` from the file.
    private static func currentBookRecord(
        itemId: String, loaded: LiveSessionRecord?, in store: SQLiteSessionStore
    ) throws -> LiveSessionRecord? {
        guard let owed = try store.loadBookRecordJournal(BookRecordJournal.self, itemId: itemId) else { return loaded }
        return try owed.record.map(LiveSessionRecord.init(data:))
    }

    /// The links whose saved Margin the listener has changed since it was placed: deleted, edited, starred, given a
    /// note, shared or tidied. Transcription filling in words is not a change. A link's saved id is looked up only in the
    /// item's live-session session, where the placer put it (#6435).
    static func changedSince(links: [String: String], itemId: String, in store: SQLiteSessionStore) throws -> [String: String] {
        guard !links.isEmpty else { return [:] }
        let byId = Dictionary(try placedMargins(itemId: itemId, in: store).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return links.filter { _, savedId in
            guard let margin = byId[savedId] else { return true } // gone for good: never re-created
            return listenerChanged(margin)
        }
    }

    static func listenerChanged(_ margin: Interjection) -> Bool {
        if margin.status != "active" { return true }
        if margin.isStarredForSharing == true || !(margin.privateSharingNote ?? "").isEmpty { return true }
        if !(margin.sharedAs ?? []).isEmpty || margin.tidyDecision != nil { return true }
        if let shown = margin.displayText, shown != margin.transcript, shown != margin.cleanedTranscript { return true }
        return false
    }

    /// Takes off the live session's own saved Margins. Ids are numbered per session, so a Margin in another session of
    /// the book that shares a bare id (`ij-001`) is never touched (#6435).
    private static func deleteMargins(ids: [String], itemId: String, in store: SQLiteSessionStore) throws {
        guard !ids.isEmpty else { return }
        let wanted = Set(ids)
        for margin in try placedMargins(itemId: itemId, in: store) where wanted.contains(margin.id) {
            try store.updateInterjection(id: margin.id, sessionId: margin.sessionId, itemId: itemId) { $0.status = "deleted" }
        }
    }

    /// The saved Margins the live-session placer wrote on `itemId`: the only ones a book record's links name.
    private static func placedMargins(itemId: String, in store: SQLiteSessionStore) throws -> [Interjection] {
        let sessionId = LiveSessionMarginPlacer.sessionId(itemId: itemId)
        return try store.loadInterjections(itemId: itemId).filter { $0.sessionId == sessionId }
    }

    /// The saved spoken Margins that still have no words (#4715): said while Speech Recognition was undecided, or before
    /// the session's own transcription reached them. The live session's sweep looks only at unsaved sessions, so once a
    /// session is saved these go to the app's ordinary Margin transcription, which files a hold on the waiting list
    /// (kept across a relaunch) and retries it on Allow.
    public static func spokenAwaitingWords(_ linked: Linked) -> [Interjection] {
        linked.map(\.saved).filter { margin in
            guard margin.audioPath != nil, margin.transcriptionStatus != "transcribed" else { return false }
            return (margin.transcript ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }
}
