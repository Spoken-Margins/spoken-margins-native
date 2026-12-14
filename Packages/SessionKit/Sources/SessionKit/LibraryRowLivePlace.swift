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
