import Foundation

/// The playing item's Library row, brought up to the place playback has reached without reading the database (#6276).
///
/// Going back to Library from Now Playing shows the playing row at once, before the next Library read. That row's saved
/// place is from the last read and is older than playback, so it must not say "N min left" from it (#4062). It used to
/// drop the place and say "86%" until the read put "9 min" back half a second later, a flip the listener saw on every
/// swipe back. The live place is fresher than either, so an audio row now takes it and says the time left at once; the
/// read that follows says the same.
public enum LibraryRowLivePlace {
    /// - Parameters:
    ///   - progressPercent: the session's whole-percent progress through the source.
    ///   - mediaTimeMs: where playback is now, in the source's own media milliseconds; nil when unknown.
    public static func apply(to row: inout LibraryItemRow, progressPercent: Int, mediaTimeMs: Int?) {
        row.hasContinuationSession = true
        row.continuationProgressPercent = progressPercent
        // Only recorded audio counts time left from a media place: a text row reads its characters, and a time from a
        // voice reading a text item is not a place in that item.
        let isRecordedAudio = row.textCharacterCount == nil && row.mediaDurationMs != nil
        row.continuationMediaTimeMs = isRecordedAudio ? mediaTimeMs.map { max(0, $0) } : nil
    }
}
