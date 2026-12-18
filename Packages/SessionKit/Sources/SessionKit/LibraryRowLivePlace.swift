import Foundation

extension LibraryItemRow {
    /// Writes the playing session's place over the one the last Library read saved, when the listener goes back to
    /// the Library from the player. The percent comes from the session. So does the place in a recorded file: it is
    /// the playhead now, not an old saved place, so the row keeps saying how much is left ("9 min") instead of
    /// switching to the percent until the next read and back again (#6276). With no live place for a recorded file,
    /// the old place is dropped and the row shows the percent, never "N min left" from a stale place (#4062).
    /// A text item's time left comes from its characters and the percent, so its media time is left alone.
    public mutating func takeLivePlace(progressPercent: Int, mediaTimeMs: Int?) {
        hasContinuationSession = true
        continuationProgressPercent = progressPercent
        guard textCharacterCount == nil else { return }
        continuationMediaTimeMs = mediaTimeMs.map { max(0, $0) }
    }
}

extension Array where Element == LibraryItemRow {
    /// Gives the playing item's row the session's place, wherever the Library's rows come from: the rows already shown
    /// when a swipe back first draws the Library under the player, the rows `openHome` lands on, and the rows a Library
    /// read builds from the store (#6276). The store's place is saved now and then, so it can be behind the playhead; a
    /// read that put it back over the live place made the row read "11 min", then "12 min". With one rule at every
    /// source the row says the same under the swipe, at landing and after the read.
    ///
    /// - Parameter itemId: the session's item; nil, or an item with no row, changes nothing.
    /// - Returns: true when the row changed, so a caller can leave a published list alone when nothing did.
    @discardableResult
    public mutating func takeLivePlace(ofItem itemId: String?, progressPercent: Int, mediaTimeMs: Int?) -> Bool {
        guard let itemId, let index = firstIndex(where: { $0.id == itemId }) else { return false }
        var row = self[index]
        row.takeLivePlace(progressPercent: progressPercent, mediaTimeMs: mediaTimeMs)
        guard row != self[index] else { return false }
        self[index] = row
        return true
    }
}
