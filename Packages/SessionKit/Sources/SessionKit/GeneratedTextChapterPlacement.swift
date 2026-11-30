import Foundation

/// Where each chapter of an article's map starts in the article's prepared narration (#5524).
///
/// A prepared article plays as one audio file whose timeline segments point back into `Item.text`. The map's chapters
/// are character positions, so each one is given the time of a segment. The old rule took the last segment starting at
/// or before the chapter's first character. That is right only when the chapter's opening words are in the file at
/// their own place. When they are not, it gives the chapter the time of something earlier, often the start of the
/// chapter before:
/// - the file leaves out the notes chapter's copies of the notes (`PreparedAudioCoordinator.assemblyChunks`), so a
///   chapter whose heading a note definition ran into (a heading straight after the last note, with no blank line)
///   has no segment of its own and was given the notes heading's time. Its row jumped to the top of "Footnotes", and
///   playback through it kept saying "Footnotes", while the next chapter's row worked (#5524);
/// - a chapter that starts in a gap between two segments (whitespace or skipped text) was given the end of the chapter
///   before.
///
/// So a chapter now starts at the segment that holds its first character, or else at the first segment that starts
/// after it: the first words heard from that chapter. Only when nothing of it is heard (a chapter after the last
/// segment) does it keep the old rule.
public enum GeneratedTextChapterPlacement {
    /// `timeline` with its chapters taken from `map`, each placed by `segment(forChapterStart:in:)`. The timeline comes
    /// back unchanged when there is no map, no chapter or no segment.
    public static func timeline(_ timeline: TranscriptTimeline, using map: ListeningMap?) -> TranscriptTimeline {
        guard let map, !map.chapters.isEmpty, !timeline.segments.isEmpty else { return timeline }
        let chapters = map.chapters.compactMap { chapter -> MediaTimelineChapter? in
            guard let segment = segment(forChapterStart: chapter.startChar, in: timeline.segments) else { return nil }
            return MediaTimelineChapter(id: chapter.id, title: chapter.title, startMs: segment.startMs, transcriptSegmentId: segment.id)
        }
        guard !chapters.isEmpty else { return timeline }
        return TranscriptTimeline(segments: timeline.segments, chapters: chapters, durationMs: timeline.durationMs)
    }

    /// The segment a chapter starting at `start` (a character of `Item.text`) begins at. `segments` are in file order.
    /// A footnote's aside reads words that are not at its position, so its empty range never holds a chapter start.
    static func segment(forChapterStart start: Int, in segments: [MediaTimelineSegment]) -> MediaTimelineSegment? {
        func range(_ segment: MediaTimelineSegment) -> Range<Int>? {
            guard let lower = segment.startChar, let upper = segment.endChar, lower < upper else { return nil }
            return lower..<upper
        }
        if let holding = segments.first(where: { range($0)?.contains(start) == true }) { return holding }
        if let after = segments.first(where: { (range($0)?.lowerBound ?? -1) >= start }) { return after }
        return segments.last(where: { ($0.startChar ?? 0) <= start }) ?? segments.first
    }

    /// A saved prepared-narration timeline whose chapters the rule above places differently, placed again; nil when it
    /// already agrees, or when it isn't one. Timelines saved before #5524 carry the old places, and the engine plays
    /// from the saved timeline, so it puts this right when it reads one. Only a timeline whose chapters all came from
    /// the map (the same ids) is touched: nothing else of it changes, and its format stays what older builds read.
    public static func repaired(_ stored: SourceTranscriptTimeline, item: Item, map: ListeningMap?) -> SourceTranscriptTimeline? {
        guard item.media?.sourceType == .generatedTTSPrerendered, let map, !map.chapters.isEmpty,
              !stored.timeline.chapters.isEmpty else { return nil }
        let mapIDs = Set(map.chapters.map(\.id))
        guard stored.timeline.chapters.allSatisfy({ mapIDs.contains($0.id) }) else { return nil }
        let placed = timeline(stored.timeline, using: map)
        guard placed.chapters != stored.timeline.chapters else { return nil }
        var repaired = stored
        repaired.timeline = placed
        return repaired
    }
}
