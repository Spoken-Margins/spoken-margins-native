import Foundation

/// The time-placed chapters a media target's chapter controls go by (#6278): the chapter row's count, Next chapter and
/// Skim's chapter stops.
///
/// An article that plays its publisher's recording is a media target, but the item has no media chapters of its own:
/// its chapters are placed in the recording only inside the engine (`SessionEngine.publisherRecordingChapters`). The
/// controls used to read only the item's own lists, so the arrows vanished the moment the voice switched to the
/// recording, while the Timeline still listed the same chapters. The voice playing must never decide whether they show.
public enum PlayingMediaChapters {
    /// The chapters placed in the publisher's recording when it plays, else the item's own media chapters. The
    /// recording's times win over the item's: an article whose prepared narration has a saved timeline keeps those
    /// times for that narration, which are not the recording's.
    public static func chapters(
        itemMediaChapters: [MediaTimelineChapter], recordingChapters: [MediaTimelineChapter]
    ) -> [MediaTimelineChapter] {
        recordingChapters.isEmpty ? itemMediaChapters : recordingChapters
    }

    /// `chapters`, else the Listening Map's scenes: the list Next chapter and Skim go through on a media target.
    public static func chaptersOrScenes(
        itemMediaChapters: [MediaTimelineChapter], recordingChapters: [MediaTimelineChapter], scenes: [MediaTimelineChapter]
    ) -> [MediaTimelineChapter] {
        let chapters = chapters(itemMediaChapters: itemMediaChapters, recordingChapters: recordingChapters)
        return chapters.isEmpty ? scenes : chapters
    }
}
