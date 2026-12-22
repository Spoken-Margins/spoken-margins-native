import Foundation

/// What the playback bar draws for one source: its length, where its chapters start and where its Margins sit (#428).
///
/// A podcast bar is measured in seconds and a text bar in characters, the units of the scrubber's own range, so the
/// view can feed the scrubber's value straight to `PlaybackBarLayout`. Margins sit where the Timeline lists them.
public struct PlaybackBarContent: Sendable, Equatable {
    public let length: Double
    public let chapterStarts: [Double]
    public let marks: [PlaybackBarLayout.Mark]
    /// Where the placed stops of a live stop set are (#5475), in `length`'s unit: plum ticks across the track, never diamonds.
    public let stopTicks: [Double]

    public init(length: Double, chapterStarts: [Double], marks: [PlaybackBarLayout.Mark], stopTicks: [Double] = []) {
        self.length = length
        self.chapterStarts = chapterStarts
        self.marks = marks
        self.stopTicks = stopTicks
    }

    /// Where a podcast's chapters start, by the rule the rest of the app uses: the media chapters when there are any,
    /// else the generated Listening Map's scenes. Chapters that only mirror the transcript's own segments are left out,
    /// as in the Timeline, and a chapter that is also a source chapter still counts: it is on the bar either way.
    public static func chapterStartsMs(mediaChapters: [MediaTimelineChapter], scenes: [MediaTimelineChapter]) -> [Int] {
        let real = mediaChapters.filter { !$0.id.hasPrefix("ch-transcript-") && !$0.id.contains("-ch-transcript-") }
        return (real.isEmpty ? scenes : real).map(\.startMs).sorted()
    }

    /// A podcast bar. `chapterStartsMs` are the chapters the Timeline lists. Nil when the duration isn't known yet.
    /// `stopLayerIds` names the item's stop sets (#5475), so an end mark in one (#6468) draws nothing: it is where the
    /// good part ends, not a place to go to. A friend's Margin whose id happens to start with "end-" still draws.
    public static func media(
        durationMs: Int,
        chapterStartsMs: [Int],
        own: [Interjection],
        shared: [ImportedCommentaryInterjection],
        stopLayerIds: Set<String> = []
    ) -> PlaybackBarContent? {
        guard durationMs > 0 else { return nil }
        let seconds = Double(durationMs) / 1_000
        return PlaybackBarContent(
            length: seconds,
            chapterStarts: chapterStartsMs.map { Double($0) / 1_000 },
            marks: own.compactMap { PlaybackBarLayout.Mark.media($0, durationSeconds: seconds) }
                + shared.filter { !($0.isEndStop && stopLayerIds.contains($0.layerId)) }
                    .compactMap { PlaybackBarLayout.Mark.media($0, durationSeconds: seconds) }
        )
    }

    /// A text bar. Nil for a source with no text. `stops` are the stops of the item's live stop sets (#5475): each placed
    /// one is a tick, and none is a diamond. An end mark (#6468) is not a stop to go to, so it has no tick: the card's
    /// words carry it.
    public static func text(
        length: Int,
        chapterStartChars: [Int],
        own: [Interjection],
        shared: [ImportedCommentaryInterjection],
        stops: [ImportedCommentaryInterjection] = []
    ) -> PlaybackBarContent? {
        guard length > 0 else { return nil }
        return PlaybackBarContent(
            length: Double(length),
            chapterStarts: chapterStartChars.map(Double.init),
            marks: own.compactMap { PlaybackBarLayout.Mark.text($0) }
                + shared.compactMap { PlaybackBarLayout.Mark.text($0, textLength: length) },
            stopTicks: stops.compactMap { stop in
                guard !stop.isEndStop, SharedMarginPlacementStatus.isPlaced(stop.resolution), let start = stop.resolution.localStartChar,
                      start >= 0, start <= length else { return nil }
                return Double(start)
            }.sorted()
        )
    }
}
