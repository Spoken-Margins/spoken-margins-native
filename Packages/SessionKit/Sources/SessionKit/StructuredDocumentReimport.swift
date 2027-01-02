import Foundation

/// The same PDF file added again is reopened, never added twice (#6970). Its stored document can still take what a
/// newer reading of those bytes only adds: the page regions of figure and table pictures (#4587).
public enum StructuredDocumentReimport {
    /// Stores `document` for the item when it differs from the stored one only in clip regions, so no word, segment,
    /// Margin or position moves. Returns true when the stored document is now `document`; false leaves it alone:
    /// none is stored, the words or their structure differ, the new reading lacks a float the old one had, or the
    /// item is `held` (on screen or in Now Playing) and the new document would be spoken differently.
    public static func adoptClipRegions(
        from document: StructuredDocument, itemId: String, held: Bool = false,
        repository: any (SessionRepository & StructuredDocumentRepository)
    ) throws -> Bool {
        guard let stored = try repository.loadStructuredDocument(itemId: itemId),
              stored.comparedOnReimport == document.comparedOnReimport,
              Set(stored.floats.map(\.id)).isSubset(of: document.floats.map(\.id)) else { return false }
        if held {
            let item = try repository.loadItem(id: itemId)
            guard PreparedSpeechText(item: item, document: stored) == PreparedSpeechText(item: item, document: document)
            else { return false }
        }
        try PreparedAudioEnqueue.saveStructuredDocument(document, itemId: itemId, repository: repository)
        return true
    }
}
