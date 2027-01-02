import Foundation
import SessionKit

/// The Library reads an older notes folder's page needs (#5551). Each walks every session, so callers run it off the
/// main thread.
public enum OlderNoteMargins {
    /// Every Margin a note can hold, by the key the old writer journalled its note under
    /// (`OlderNotesRenamer.noteDigest(sessionID:marginID:)`), with its item's title: the rename's lookup.
    public static func load(store: SQLiteSessionStore) throws -> [String: OlderNotesRenamer.Margin] {
        var margins: [String: OlderNotesRenamer.Margin] = [:]
        for item in try GrownNotesComposer.items(store: store) {
            for margin in item.margins {
                margins[OlderNotesRenamer.noteDigest(sessionID: margin.sessionId, marginID: margin.id)] =
                    OlderNotesRenamer.Margin(title: item.title, margin: margin)
            }
        }
        return margins
    }

    /// The Margins an older per-source folder never wrote (see `OlderFolderSwitch.earlierMargins`).
    public static func earlierMargins(
        store: SQLiteSessionStore, journalDigests: Set<String>, itemNotesSince: Date?
    ) throws -> [String] {
        let items = try GrownNotesComposer.items(store: store)
        var completedAt: [String: Date] = [:]
        for item in items { completedAt[item.id] = try store.loadItem(id: item.id).sourceCompletedAt }
        return OlderFolderSwitch.earlierMargins(
            items: items, completedAt: completedAt, itemNotesSince: itemNotesSince, journalDigests: journalDigests
        )
    }

    /// The Margin the switch card names its files after.
    public struct Example: Equatable, Sendable {
        public var item: GrownItem
        public var margin: GrownMargin
        /// The digest its old note was journalled under, when this folder holds one: the "Now" name comes from it.
        public var oldNoteDigest: String?
    }

    /// The newest Margin (by creation) with words that this folder's old journal holds a note for; for a per-source
    /// folder, the newest such Margin on an item whose note the journal holds. With none, the newest Margin with words
    /// in the Library, and no old note. Nil when the Library has no Margin with words.
    public static func example(
        store: SQLiteSessionStore, journalDigests: Set<String>, perSource: Bool
    ) throws -> Example? {
        var newestHeld: (createdAt: Date, itemID: String, marginID: String, digest: String)?
        var newestAny: (createdAt: Date, itemID: String, marginID: String)?
        for session in try store.loadSessions() {
            try Task.checkCancellation()
            for margin in try store.loadInterjections(sessionId: session.id) where margin.status == "active" {
                let words = (margin.cleanedTranscript ?? margin.transcript)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard !words.isEmpty else { continue }
                let created = margin.createdAt
                if newestAny.map({ created > $0.createdAt }) ?? true { newestAny = (created, session.itemId, margin.sessionScopedId) }
                let digest = perSource
                    ? ListeningEdition.digest(ItemMarginNote.noteID(itemId: session.itemId))
                    : OlderNotesRenamer.noteDigest(sessionID: session.id, marginID: margin.id)
                guard journalDigests.contains(digest) else { continue }
                if newestHeld.map({ created > $0.createdAt }) ?? true { newestHeld = (created, session.itemId, margin.sessionScopedId, digest) }
            }
        }
        let pick = newestHeld.map { ($0.itemID, $0.marginID, Optional($0.digest)) } ?? newestAny.map { ($0.itemID, $0.marginID, String?.none) }
        guard let (itemID, marginID, digest) = pick,
              let item = try GrownNotesComposer.items(store: store, onlyItemID: itemID).first,
              let margin = item.margins.first(where: { $0.key == marginID })
        else { return nil }
        return Example(item: item, margin: margin, oldNoteDigest: digest)
    }
}
