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
    /// A quote link's notes (#6505): hollow evergreen diamonds centred on the track, never among `marks`.
    public let linkNotes: [PlaybackBarLayout.LinkNote]
    /// The stretch a quote link's card is listening to ("Finding these words…"), in `length`'s unit: a soft evergreen band.
    public let band: Band?

    /// A stretch of the bar, in its own unit.
    public struct Band: Sendable, Equatable {
        public let start: Double
        public let end: Double

        public init(start: Double, end: Double) {
            self.start = start
            self.end = end
        }

        /// Its start and end as fractions of a bar of `length`, clamped to the bar; nil when nothing of it is on the bar.
        public func fractions(of length: Double) -> (start: Double, end: Double)? {
            guard length.isFinite, length > 0, start.isFinite, end.isFinite else { return nil }
            let from = min(max(start / length, 0), 1), to = min(max(end / length, 0), 1)
            return to > from ? (from, to) : nil
        }
    }

    public init(
        length: Double, chapterStarts: [Double], marks: [PlaybackBarLayout.Mark], stopTicks: [Double] = [],
        linkNotes: [PlaybackBarLayout.LinkNote] = [], band: Band? = nil
    ) {
        self.length = length
        self.chapterStarts = chapterStarts
        self.marks = marks
        self.stopTicks = stopTicks
        self.linkNotes = linkNotes
        self.band = band
    }

    /// Where a podcast's chapters start, by the rule the rest of the app uses: the media chapters when there are any,
    /// else the generated Listening Map's scenes. Chapters that only mirror the transcript's own segments are left out,
    /// as in the Timeline, and a chapter that is also a source chapter still counts: it is on the bar either way.
    public static func chapterStartsMs(mediaChapters: [MediaTimelineChapter], scenes: [MediaTimelineChapter]) -> [Int] {
        let real = mediaChapters.filter { !$0.id.hasPrefix("ch-transcript-") && !$0.id.contains("-ch-transcript-") }
        return (real.isEmpty ? scenes : real).map(\.startMs).sorted()
    }

    /// A podcast bar. `chapterStartsMs` are the chapters the Timeline lists. Nil when the duration isn't known yet.
    /// `shared` must not hold a quote link's kept notes: they come as `linkNotes` (`QuoteLinkNotes.partition`), drawn
    /// as link notes, with `hearing`, the stretch a quote link's card is listening to (#6505).
    /// `stopLayerIds` names the item's stop sets (#5475), so an end mark in one (#6468) draws nothing: it is where the
    /// good part ends, not a place to go to. A friend's Margin whose id happens to start with "end-" still draws.
    public static func media(
        durationMs: Int,
        chapterStartsMs: [Int],
        own: [Interjection],
        shared: [ImportedCommentaryInterjection],
        linkNotes: [QuoteLinkNotes.Note] = [],
        hearing: QuoteSearchPlan.Window? = nil,
        stopLayerIds: Set<String> = []
    ) -> PlaybackBarContent? {
        guard durationMs > 0 else { return nil }
        let seconds = Double(durationMs) / 1_000
        return PlaybackBarContent(
            length: seconds,
            chapterStarts: chapterStartsMs.map { Double($0) / 1_000 },
            marks: own.compactMap { PlaybackBarLayout.Mark.media($0, durationSeconds: seconds) }
                + shared.filter { !($0.isEndStop && stopLayerIds.contains($0.layerId)) }
                    .compactMap { PlaybackBarLayout.Mark.media($0, durationSeconds: seconds) },
            linkNotes: QuoteLinkNotes.barMarks(linkNotes),
            band: QuoteLinkNotes.band(window: hearing, durationMs: durationMs)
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
