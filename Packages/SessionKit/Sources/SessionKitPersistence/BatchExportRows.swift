import Foundation
import SessionKit

/// One line of the Export Sessions list: a session, the title of its item, and how many active Margins it has.
public struct BatchSessionExportRow: Identifiable, Sendable {
    public let session: Session
    public let itemTitle: String
    public let interjectionCount: Int
    /// The session is on the listener's own spoken note (#4782), so Export Sessions offers the note's own text switch.
    public let isSpokenNote: Bool

    public var id: String { session.id }

    public init(session: Session, itemTitle: String, interjectionCount: Int, isSpokenNote: Bool = false) {
        self.session = session
        self.itemTitle = itemTitle
        self.interjectionCount = interjectionCount
        self.isSpokenNote = isSpokenNote
    }
}

extension SQLiteSessionStore {
    /// The rows of the Export Sessions list (#2507). Item summaries and a SQL count stand in for decoding every
    /// item's text and every session's Margins (#2506), but the three reads still take tens of milliseconds at
    /// Library size, so the screen runs this through `StoreReader`, off the main actor.
    /// A session whose item is gone has no row.
    public func loadBatchExportRows() throws -> [BatchSessionExportRow] {
        let itemsById = Dictionary(try listItemSummaries().map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let activeCounts = try activeInterjectionCountsBySession()
        return try loadSessions().compactMap { session in
            // The week's Listen Back episode is not a session of the listener's to export (#5630).
            guard let item = itemsById[session.itemId], !ListenBackItem.isHiddenFromListener(mediaType: item.mediaType) else { return nil }
            return BatchSessionExportRow(session: session, itemTitle: item.title,
                                         interjectionCount: activeCounts[session.id] ?? 0,
                                         isSpokenNote: SpokenNoteItem.isSpokenNote(mediaType: item.mediaType))
        }
    }
}
