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
        try deleteMargins(ids: plan.replacedSavedMarginIds, itemId: item.id, in: store)
        item.text = plan.text
        item.sourceCompletedAt = nil
        try store.seed(item: item)
        let linked = try LiveSessionMarginPlacer.placeLinked(plan.placed, itemId: item.id, repository: store)
        let links = Dictionary(linked.map { ($0.liveId, $0.saved.id) }, uniquingKeysWith: { first, _ in first })
        return BookAppend(item: item, linked: linked, record: OutsideBookAppend.record(plan, links: links))
    }

    /// Resume of a session that End appended to its book (#1989): its block and its Margins come back off the book.
    /// Anything but the book's last session is left alone.
    public static func takeOffBook(
        sessionId: String, bookItemId: String, record: LiveSessionRecord?, in store: SQLiteSessionStore
    ) throws -> OutsideBookAppend.TakeOff {
        guard var item = try? store.loadItem(id: bookItemId) else {
            return OutsideBookAppend.TakeOff(text: "", record: record, removedSavedMarginIds: [], removedSession: nil)
        }
        let off = OutsideBookAppend.takeOff(sessionId: sessionId, bookText: item.text ?? "", record: record)
        guard off.removedSession != nil else { return off }
        try deleteMargins(ids: off.removedSavedMarginIds, itemId: item.id, in: store)
        item.text = off.text
        try store.seed(item: item)
        return off
    }

    private static func deleteMargins(ids: [String], itemId: String, in store: SQLiteSessionStore) throws {
        guard !ids.isEmpty else { return }
        let wanted = Set(ids)
        for margin in try store.loadInterjections(itemId: itemId) where wanted.contains(margin.id) {
            try store.updateInterjection(id: margin.id, sessionId: margin.sessionId, itemId: itemId) { $0.status = "deleted" }
        }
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
