import Foundation
import SessionKit

extension SQLiteSessionStore {
    /// An item's notebook headings for the reading view opened from the Margins tab (#5630): a read only, never the
    /// item-detail load (which writes). Nil when the item is gone.
    public func notebookHeadings(itemId: String) throws -> ItemNotebookHeadings? {
        guard let item = try? loadItem(id: itemId) else { return nil }
        return ItemNotebookHeadings.of(item, mediaChapters: (try? loadTranscriptTimelineChapters(itemId: itemId)) ?? [])
    }
}
