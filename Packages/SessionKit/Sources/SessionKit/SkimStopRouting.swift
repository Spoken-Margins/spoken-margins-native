import Foundation

/// How a Skim press chooses between the stop list (chapters and Margins, #458) and today's scene summary, and what a
/// press means while a Margin moment is already running (#460).
///
/// Pure: the app passes the playhead, the stop list and the summary plan's destination, and carries out the answer.
/// Nothing here holds playback state; the running Margin moment (`MarginMomentSequence`) is the only memory, so a
/// second press during a lead-in is "play it now" without Skim keeping a flag of its own.
public enum SkimStopRouting {
    /// What one press does.
    public enum Choice: Equatable, Sendable {
        /// Today's behavior: play the scene summary, then seek to the scene.
        case summary
        /// Go to this stop: seek straight to a chapter, or start a Margin's lead-in.
        case stop(SkimStops.Target)
        /// Nowhere to go from here.
        case unavailable

        /// The place the control's title and the Live Activity show: a chapter's start, or the Margin itself. The
        /// summary's own destination when it handles the press.
        public func destination(summaryDestination: Int?) -> Int? {
            switch self {
            case .summary: return summaryDestination
            case .stop(let target): return target.stop.position
            case .unavailable: return nil
            }
        }
    }

    /// - Parameters:
    ///   - stop: the next (or previous) chapter or Margin from `SkimStops`, nil when there is none.
    ///   - summaryDestination: where the scene summary's Skim would land from here, nil when it has no plan. In the
    ///     same unit as the stops.
    ///
    /// A Margin that comes before the summary's landing wins, so Skim never plays past a Margin; a chapter yields to
    /// the summary, which already ends at a scene start, so nothing that works today disappears (#460, Done when 6).
    public static func choose(direction: SkimDirection, stop: SkimStops.Target?, summaryDestination: Int?) -> Choice {
        guard let stop else { return summaryDestination == nil ? .unavailable : .summary }
        guard let summaryDestination else { return .stop(stop) }
        guard stop.stop.kind == .margin else { return .summary }
        // Where the listener lands: the lead-in start for a first press, the Margin itself for a second.
        let lands = stop.startPosition
        switch direction {
        case .forward: return lands <= summaryDestination ? .stop(stop) : .summary
        case .backward: return lands >= summaryDestination ? .stop(stop) : .summary
        }
    }

    /// A Margin moment that is already running, from the conductor's phase and where the source is.
    public enum MomentState: Equatable, Sendable {
        case none
        /// The source plays up to the Margin.
        case leadIn
        /// The Margin's voice has the floor.
        case voice
        /// A lead-in the listener has moved away from (a scrub or a chapter jump): it is over, not waiting on a press.
        case staleLeadIn

        /// - Parameter positionMs: the source's place in the moment's own clock (`MarginMomentSequence` counts media
        ///   milliseconds, or narration milliseconds for read-aloud text), nil when not known.
        public init(_ moment: MarginMomentSequence?, positionMs: Int?) {
            guard let moment else { self = .none; return }
            switch moment.phase {
            case .leadIn:
                // The seek to the lead-in's start can land a little short of it.
                let waiting = positionMs.map { $0 >= moment.startMediaTimeMs - Self.seekToleranceMs && $0 <= moment.target.mediaTimeMs } ?? true
                self = waiting ? .leadIn : .staleLeadIn
            case .playingMargin: self = .voice
            case .listening: self = .none
            }
        }

        static let seekToleranceMs = 2_000
    }

    /// How to start a Margin stop from where the listener is (#460).
    public enum StartAction: Equatable, Sendable {
        /// The playhead is before the Margin's lead-in: seek to the lead-in and let it run.
        case leadIn
        /// The playhead is already inside the lead-in window (the Margin is less than a lead-in ahead, or the stop
        /// before it is closer than that): play the Margin now. A forward press never seeks backwards, and never
        /// replays the Margin before it.
        case playNow
    }

    public static func startAction(playhead: Int, target: SkimStops.Target) -> StartAction {
        playhead >= target.startPosition && playhead < target.stop.position ? .playNow : .leadIn
    }

    /// What a press does about a running moment before it looks for a stop.
    public enum MomentPress: Equatable, Sendable {
        /// No moment is waiting on this press: look for the next stop.
        case navigate
        /// A second press during the lead-in: play the Margin now.
        case playMarginNow
        /// Forward during a Margin's voice: end the voice, and the source carries on.
        case skipVoice
        /// Back during a lead-in or a voice: end the moment, then go to the previous stop.
        case endMomentThenNavigate
    }

    public static func press(direction: SkimDirection, moment: MomentState) -> MomentPress {
        switch (direction, moment) {
        case (_, .none): return .navigate
        case (_, .staleLeadIn): return .endMomentThenNavigate
        case (.forward, .leadIn): return .playMarginNow
        case (.forward, .voice): return .skipVoice
        case (.backward, _): return .endMomentThenNavigate
        }
    }

    // MARK: Building the list

    /// The stops of one item: its chapters (text by character, media by millisecond) and the Margins that can play
    /// inline. `sharedMargins` is only Margins with a voice to play; `silentSharedMargins` is a friend's Margins that
    /// are never spoken (`!SharedMarginAudio.canOffer`), which Skim goes to and plays on from (#4934). `silentOwnMargins` is the
    /// listener's own written Margins, silent stops of the same kind (#4938); only those `SilentMarginWords.ownWrittenGoesTo`
    /// keeps are stops. `prefersMarginStops` is set while the item has a live stop layer with placed stops (#5475): Skim then
    /// goes stop to stop and skips chapters while a Margin stop is left in that direction.
    public static func stops(
        textChapters: [Chapter],
        mediaChapters: [MediaTimelineChapter],
        ownMargins: [Interjection],
        sharedMargins: [ImportedCommentaryInterjection],
        silentSharedMargins: [ImportedCommentaryInterjection] = [],
        silentOwnMargins: [Interjection] = [],
        unit: SkimStops.PositionUnit,
        sharedClock: SharedMarginClock? = nil,
        prefersMarginStops: Bool = false
    ) -> SkimStops {
        let chapters: [SkimStop]
        switch unit {
        case .milliseconds: chapters = mediaChapters.map(SkimStop.chapter)
        case .characters: chapters = textChapters.map(SkimStop.chapter)
        }
        let margins = ownMargins.compactMap { SkimStop.margin($0, unit: unit) }
            // Skim stops where the phone will sound: a recording, or a written Margin that will be read aloud. A written
            // Margin the sender or the listener turned reading off for is a silent stop (#4934; it was passed, 2026-11-05, #3427).
            + sharedMargins.filter(SharedMarginAudio.canOffer).compactMap { SkimStop.margin($0, unit: unit, clock: sharedClock) }
        let silent = silentStops(silentSharedMargins, besides: chapters + margins, unit: unit, clock: sharedClock)
        // Worked out after a friend's, so on a tie the friend's stop is kept and the listener's own note is dropped (#4938, Default 7).
        let ownWritten = ownWrittenStops(silentOwnMargins, besides: chapters + margins + silent, unit: unit)
        return SkimStops(chapters: chapters, margins: margins + silent + ownWritten, unit: unit, prefersMarginStops: prefersMarginStops)
    }

    /// How close a silent stop may sit to another stop (a millisecond item) before it is dropped: no press should land
    /// where the listener already is. In characters only the same character counts (#4934, Default taken 12).
    public static let silentStopTieMs = 1_000

    /// The silent stops that survive the ties: one within `silentStopTieMs` (or at the same character) of any other stop is
    /// dropped, and of two silent stops that close, the first in order stays. A silent Margin that
    /// `SharedMarginAudio.canOffer` would offer is never one: it has a voice, so it belongs in `sharedMargins`.
    /// The listener's own written stops that survive the ties (#4938): a note within `silentStopTieMs` (or at the same character)
    /// of a chapter, a voiced Margin or a friend's kept silent stop is dropped; that stop reaches the place. Two of the listener's
    /// own notes close together are both stops: nothing is folded here, the landing gathers them (`SilentMarginLanding`).
    private static func ownWrittenStops(
        _ margins: [Interjection], besides others: [SkimStop], unit: SkimStops.PositionUnit
    ) -> [SkimStop] {
        let tolerance = tieTolerance(unit)
        return margins.filter(SilentMarginWords.ownWrittenGoesTo)
            .compactMap { SkimStop.silentMargin($0, unit: unit) }
            .filter { note in !others.contains { $0.id != note.id && abs($0.position - note.position) <= tolerance } }
    }

    private static func tieTolerance(_ unit: SkimStops.PositionUnit) -> Int {
        switch unit {
        case .milliseconds: return silentStopTieMs
        case .characters: return 0
        }
    }

    private static func silentStops(
        _ margins: [ImportedCommentaryInterjection], besides others: [SkimStop], unit: SkimStops.PositionUnit,
        clock: SharedMarginClock?
    ) -> [SkimStop] {
        let tolerance = tieTolerance(unit)
        var kept: [SkimStop] = []
        let candidates = margins.filter { !SharedMarginAudio.canOffer($0) }
            .compactMap { SkimStop.silentMargin($0, unit: unit, clock: clock) }
            .sorted { lhs, rhs in lhs.position != rhs.position ? lhs.position < rhs.position : lhs.order < rhs.order }
        for candidate in candidates {
            let tied = (others + kept).contains { $0.id != candidate.id && abs($0.position - candidate.position) <= tolerance }
            if !tied { kept.append(candidate) }
        }
        return kept
    }
}
