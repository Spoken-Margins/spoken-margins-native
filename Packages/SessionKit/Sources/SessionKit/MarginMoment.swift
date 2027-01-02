import Foundation

/// Whether forward playback reached a position between two progress ticks.
/// Shared by imported (shared) Margins and "Play this moment", so both agree on what "reached" means.
public enum PlaybackAnchorCrossing {
    /// True when playback moved forward from `before` to `after` and passed `anchor` on the way.
    /// When `maxForwardMs` is set, a larger move is treated as a seek or skip and crosses nothing.
    public static func isCrossed(anchor: Int, before: Int?, after: Int?, maxForwardMs: Int? = nil) -> Bool {
        guard let before, let after, after > before else { return false }
        if let maxForwardMs, after - before > maxForwardMs { return false }
        return before <= anchor && anchor <= after
    }
}

/// A spoken Margin at its media position, for inline playback.
public struct MarginMomentAnchor: Sendable, Equatable {
    public let marginId: String
    public let mediaTimeMs: Int
    /// Whose Margin it is, for the card that names it ("Cole"). Nil for the listener's own.
    public let label: String?
    /// Its position is a best guess (another copy of the episode), and the card says so.
    public let isApproximate: Bool
    /// What a reply answers, for the card: "Reply to your Margin at 12:34" (#3221). Nil for any other Margin.
    public let caption: String?
    /// The listener's own Margin, played in a review as the parent of a friend's reply (#3221).
    public let isYours: Bool
    /// A friend's written Margin, read aloud by the iPhone's voice; the pinned card says "wrote this", not "speaking" (#3365).
    public let isReadAloud: Bool
    /// How much of the episode the sender chose to play before this Margin (#4171), already clamped to what a reader
    /// accepts. Nil when the sender chose nothing, and the moment's own length applies (`MarginMomentSequence.leadInMs(for:)`).
    public let leadInMs: Int?

    public init(
        marginId: String, mediaTimeMs: Int, label: String? = nil, isApproximate: Bool = false,
        caption: String? = nil, isYours: Bool = false, isReadAloud: Bool = false, leadInMs: Int? = nil
    ) {
        self.marginId = marginId
        self.mediaTimeMs = mediaTimeMs
        self.label = label
        self.isApproximate = isApproximate
        self.caption = caption
        self.isYours = isYours
        self.isReadAloud = isReadAloud
        self.leadInMs = leadInMs.map(SenderLeadIn.clamped)
    }
}

/// "Play this moment" (#159): start a lead-in before the chosen Margin, play that Margin inline when
/// playback reaches it, then keep listening and play the listener's other Margins on the item as they come up.
///
/// "Review new Margins" (#474) runs the same machine over an ordered list of shared Margins: a short lead-in, the
/// Margin, then the episode plays on from where the Margin was (between Margins the listener's Next Margin button hops to
/// the next lead-in; nothing hops by itself, and "Skip this Margin" while a voice sounds only ends the voice). At the end the episode keeps playing from the last Margin, unless the
/// listener's own place was beyond it, and then the source goes back there.
///
/// This is the whole state machine. The app supplies progress ticks and plays the voices.
public struct MarginMomentSequence: Sendable, Equatable {
    public static let defaultLeadInMs = ListeningMoment.rule(for: .playThisMoment).leadInMs
    public static let reviewLeadInMs = ListeningMoment.rule(for: .reviewNewMargins).leadInMs
    /// Progress ticks arrive every 0.5 s, so even 3× playback advances well under this. A bigger forward move
    /// is a seek or skip, and skipping over a Margin shouldn't play it.
    public static let maxTickAdvanceMs = 4_000
    /// How far short of a run-up's start the playhead may be and still count as inside it (`startEarlierPlan`).
    public static let runUpSeekSlackMs = 1_000
    /// The same limit for this moment's clock; a text clock reads in characters, so its limit differs (see `MarginMomentClock`).
    public let tickAdvanceLimitMs: Int

    public enum Phase: Sendable, Equatable {
        case leadIn
        case playingMargin(String)
        case listening
    }

    /// What a review does besides play Margins in order.
    public struct Review: Sendable, Equatable {
        /// How many Margins it started with.
        public let count: Int
        /// Where the listener left off. The source goes back here after the last Margin, or when they stop.
        public let returnToMediaTimeMs: Int?
        /// Play on from there (the listener tapped Continue) rather than waiting for a Play.
        public let resumesAtEnd: Bool
        public let leadInMs: Int
        /// A catch-up run (#4785): the last Margin's natural end pauses the source where it is, never takes it back to the
        /// listener's place and never plays on. The return place then serves only Stop and a relaunch.
        public var endsPaused: Bool = false
    }

    /// What the source does once a Margin's voice is done. It never hops ahead on its own: the listener plays on from
    /// where the Margin was, and a button takes them to the next Margin's lead-in (owner, 2026-11-06).
    public enum Advance: Sendable, Equatable {
        /// Carry on playing from here. The next Margin, if there is one, plays when the episode reaches it.
        case continueSource
        /// The next Margin sits at the place the source stopped. Play it now, with the source still paused.
        case playNow(MarginMomentAnchor)
        /// The last Margin has played. `returnToMediaTimeMs` is set only when the listener's own place is beyond that
        /// Margin (a catch-up on Margins behind them): go back there, and play on if `resumes`. Nil means they were
        /// not past it, so the source plays on from here.
        case reviewDone(returnToMediaTimeMs: Int?, resumes: Bool)
    }

    public let itemId: String
    /// The chosen Margin; in a review, the one playing now or next.
    public private(set) var target: MarginMomentAnchor
    /// Where the source starts for the current run-up. `restartLonger` moves it earlier (#4171).
    public private(set) var startMediaTimeMs: Int
    public let review: Review?
    /// The length a Margin without its own gets: the moment's or the review's. Zero marks a listening with no lead-in
    /// at all (`CantPlayListening`), which no sender's length changes.
    private let momentLeadInMs: Int
    public private(set) var phase: Phase = .leadIn
    /// Margins not yet played, in playback order.
    public private(set) var unplayed: [MarginMomentAnchor]
    /// The Margin whose voice has the floor, with its place in the source (#866: Add Margin records there).
    public private(set) var playing: MarginMomentAnchor?
    /// Run-ups the listener lengthened with "Start a minute earlier" (#4171), by Margin. They win over the sender's length
    /// and the moment's, and are not clamped to what a packet may carry: each press adds a minute.
    private var lengthenedLeadInMs: [String: Int] = [:]
    /// A Margin of this review had the floor before a restart put it back among the unplayed, so Stop still treats the
    /// review as one the listener has heard something of (`hasReachedAMargin`).
    private var reachedBeforeRestart = false
    /// The source has played to its end under this review (`sourceEnded`), so no playback will reach a Margin again.
    private var sourceHasEnded = false

    /// `otherMargins` are the item's spoken Margins when the moment starts. Margins recorded later aren't
    /// included, so a new Margin never replays right after it's saved.
    public init(
        itemId: String,
        target: MarginMomentAnchor,
        otherMargins: [MarginMomentAnchor],
        leadInMs: Int = MarginMomentSequence.defaultLeadInMs,
        tickAdvanceLimitMs: Int = MarginMomentSequence.maxTickAdvanceMs
    ) {
        self.itemId = itemId
        self.target = target
        self.tickAdvanceLimitMs = tickAdvanceLimitMs
        review = nil
        momentLeadInMs = leadInMs
        let start = Self.leadInStartMediaTimeMs(forTarget: target, leadInMs: leadInMs)
        startMediaTimeMs = start
        let others = otherMargins.filter { $0.marginId != target.marginId && $0.mediaTimeMs >= start }
        unplayed = Self.inPlaybackOrder([target] + others)
    }

    /// The listener heard one of their own Margins from its detail and the source is coming back where it was (#1538).
    /// There is no lead-in and nothing to seek to: the item keeps playing from `position`, and its spoken Margins
    /// after that play as playback reaches them. `playedMargin` is the one just heard, so it never plays again.
    public init(
        itemId: String,
        resumingAtMediaTimeMs position: Int,
        playedMargin: MarginMomentAnchor,
        otherMargins: [MarginMomentAnchor],
        tickAdvanceLimitMs: Int = MarginMomentSequence.maxTickAdvanceMs
    ) {
        self.itemId = itemId
        self.tickAdvanceLimitMs = tickAdvanceLimitMs
        target = playedMargin
        review = nil
        momentLeadInMs = Self.defaultLeadInMs
        startMediaTimeMs = position
        phase = .listening
        unplayed = Self.inPlaybackOrder(otherMargins.filter { $0.marginId != playedMargin.marginId && $0.mediaTimeMs > position })
    }

    /// The run-up before `anchor`: the sender's own length when the packet carried one, else `moment`, the length the
    /// moment or review plays with (#4171). A moment with no lead-in (`moment` is 0) keeps none.
    public static func effectiveLeadInMs(of anchor: MarginMomentAnchor, momentLeadInMs moment: Int) -> Int {
        guard moment > 0 else { return moment }
        return anchor.leadInMs ?? moment
    }

    /// The run-up before `anchor` in this moment or review.
    public func leadInMs(for anchor: MarginMomentAnchor) -> Int {
        if momentLeadInMs > 0, let lengthened = lengthenedLeadInMs[anchor.marginId] { return lengthened }
        return Self.effectiveLeadInMs(of: anchor, momentLeadInMs: momentLeadInMs)
    }

    /// Where this review's run-up before its target starts, counting a run-up the listener lengthened with "Start a minute
    /// earlier" (#4171), for the Next Margin press (`NextMarginPress.Context.momentLeadIn`). Nil for a plain moment, which has
    /// no press, and for a listening with no lead-in at all (`CantPlayListening`), which keeps the press's own rule.
    public var targetRunUpStartMediaTimeMs: Int? {
        guard review != nil, momentLeadInMs > 0 else { return nil }
        return max(0, target.mediaTimeMs - leadInMs(for: target))
    }

    /// Where the lead-in before `target` starts, by the single lead-in rule (#807). The target's own length (the
    /// sender's, #4171) wins over `leadInMs`, the moment's.
    public static func leadInStartMediaTimeMs(forTarget target: MarginMomentAnchor, leadInMs: Int = defaultLeadInMs) -> Int {
        ListeningMoment(
            use: .playThisMoment,
            margin: ListeningMoment.Margin(id: target.marginId, position: target.mediaTimeMs),
            source: .media(),
            leadInMs: effectiveLeadInMs(of: target, momentLeadInMs: leadInMs)
        ).sourceStartPosition
    }

    private static func inPlaybackOrder(_ margins: [MarginMomentAnchor]) -> [MarginMomentAnchor] {
        margins.sorted { lhs, rhs in
            lhs.mediaTimeMs == rhs.mediaTimeMs ? lhs.marginId < rhs.marginId : lhs.mediaTimeMs < rhs.mediaTimeMs
        }
    }

    /// A review of `margins`, already in the order they play (`SharedMarginReview`). Nil when there are none.
    public init?(
        itemId: String,
        reviewing margins: [MarginMomentAnchor],
        returnToMediaTimeMs: Int? = nil,
        resumesAtEnd: Bool = false,
        leadInMs: Int = MarginMomentSequence.reviewLeadInMs,
        tickAdvanceLimitMs: Int = MarginMomentSequence.maxTickAdvanceMs,
        endsPaused: Bool = false
    ) {
        self.tickAdvanceLimitMs = tickAdvanceLimitMs
        var seen = Set<String>()
        let ordered = margins.filter { seen.insert($0.marginId).inserted }
        guard let first = ordered.first else { return nil }
        self.itemId = itemId
        target = first
        momentLeadInMs = leadInMs
        startMediaTimeMs = ListeningMoment(
            use: .reviewNewMargins,
            margin: ListeningMoment.Margin(id: first.marginId, position: first.mediaTimeMs),
            source: .media(),
            leadInMs: Self.effectiveLeadInMs(of: first, momentLeadInMs: leadInMs)
        ).sourceStartPosition
        unplayed = ordered
        review = Review(
            count: ordered.count, returnToMediaTimeMs: returnToMediaTimeMs, resumesAtEnd: resumesAtEnd, leadInMs: leadInMs,
            endsPaused: endsPaused)
    }

    public var isReview: Bool { review != nil }

    /// A Margin of this review has had the floor, so the source is no longer at the spot the review first took it to.
    public var hasReachedAMargin: Bool { review.map { reachedBeforeRestart || unplayed.count < $0.count } ?? false }

    /// Where the source goes when the listener stops the review, nil to leave it where it is. A review stopped before
    /// any Margin played undoes its hop, back to the listener's place. After that the listener has heard something and
    /// stays put, unless their own place is ahead of where the source stands (they were pulled back to catch up).
    public func placeToReturnToWhenStopped(sourceAtMediaTimeMs sourceAt: Int?) -> Int? {
        guard let place = review?.returnToMediaTimeMs else { return nil }
        guard hasReachedAMargin, let sourceAt else { return place }
        return place > sourceAt ? place : nil
    }

    /// A review that hasn't played its last Margin. The source is somewhere in the middle of it, so a review that ends
    /// now (another item, a Timeline jump, Stop) owes the listener the way back to `Review.returnToMediaTimeMs`. One that
    /// played its last Margin has already gone back.
    public var isUnfinishedReview: Bool { review != nil && phase != .listening }

    /// Which Margin of the review is playing or next, from 1, for "2 of 3". Nil outside a review.
    public var reviewNumber: Int? {
        guard let review else { return nil }
        return min(review.count, review.count - unplayed.count + (isPlayingMargin ? 0 : 1))
    }

    public var isPlayingMargin: Bool {
        if case .playingMargin = phase { return true }
        return false
    }

    /// Time left before the chosen Margin plays, while it is still ahead. Drives the "coming up" cue.
    public func msUntilTarget(currentMediaTimeMs: Int?) -> Int? {
        guard phase == .leadIn, let current = currentMediaTimeMs, current <= target.mediaTimeMs else { return nil }
        return target.mediaTimeMs - current
    }

    /// Whether a list row for `marginId` may say "Playing" with the source at `position` (#6154): its voice has the floor,
    /// or it is the target and the source is inside its own run-up, so the lead-in the listener hears is that Margin's.
    /// A target still far ahead is not playing. A review keeps its next Margin as `target` from the moment the one before
    /// it ends, so on Build 39 a friend's Margin at 12:00 said "Playing" from 1:36 on, and the row hid its jump button.
    public func showsPlaying(marginId: String, atPosition position: Int?) -> Bool {
        if case .playingMargin(let playingId) = phase { return playingId == marginId }
        guard phase == .leadIn, target.marginId == marginId, unplayed.contains(target), let position else { return false }
        let runUpStart = max(0, target.mediaTimeMs - leadInMs(for: target))
        // The seek to the run-up's start can land a little early, and a tick can carry the source a little past the
        // Margin before the voice takes the floor: the same slack the crossing rule allows.
        return position >= runUpStart - Self.maxTickAdvanceMs && position <= target.mediaTimeMs + Self.maxTickAdvanceMs
    }

    /// The coming-up card's source-time countdown, rounded up to avoid promising an early arrival.
    /// Before the first progress reading, show the planned lead-in rather than hiding the cue.
    public func targetCountdown(currentMediaTimeMs: Int?) -> String? {
        guard let ms = msUntilTarget(currentMediaTimeMs: currentMediaTimeMs ?? startMediaTimeMs) else { return nil }
        let seconds = ms / 1_000 + (ms % 1_000 == 0 ? 0 : 1)
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    /// Call on each progress tick while the source plays. Returns the Margin to play now, if playback just
    /// reached one. Margins crossed in the same tick are consumed; the first plays.
    public mutating func progressed(from before: Int?, to after: Int?) -> MarginMomentAnchor? {
        guard !isPlayingMargin else { return nil }
        // A review arms one Margin at a time, so two at the same place both play instead of one swallowing the other.
        if review != nil {
            guard phase == .leadIn, let next = unplayed.first,
                  PlaybackAnchorCrossing.isCrossed(
                      anchor: next.mediaTimeMs, before: before, after: after, maxForwardMs: Self.maxTickAdvanceMs
                  ) else { return nil }
            return play(next)
        }
        let crossed = unplayed.filter {
            PlaybackAnchorCrossing.isCrossed(
                anchor: $0.mediaTimeMs, before: before, after: after, maxForwardMs: tickAdvanceLimitMs
            )
        }
        guard let first = crossed.first else { return nil }
        let crossedIDs = Set(crossed.map(\.marginId))
        unplayed.removeAll { crossedIDs.contains($0.marginId) }
        phase = .playingMargin(first.marginId)
        playing = first
        return first
    }

    /// What a review does with the source's own end.
    public enum SourceEnd: Sendable, Equatable {
        /// Nothing left to play here: the end is an ordinary end of the source.
        case notTaken
        /// A Margin's voice is already sounding; the rest follow it.
        case voiceHasTheFloor
        /// Play this Margin now. It is the floor's from here.
        case playNow(MarginMomentAnchor)
    }

    /// The source played to its end at `end` (#7170). A Margin placed there or past it (a friend's copy was longer, or
    /// the reply was made after finishing) is never crossed by playback, so a review plays what is left now, each after
    /// the one before. `from` is the last place playback was seen, nil after the listener moved the source: Margins the
    /// listener skipped over stay unplayed (#1646).
    public mutating func sourceEnded(atMediaTimeMs end: Int, playedFrom from: Int?) -> SourceEnd {
        guard let review, review.leadInMs > 0 else { return .notTaken }
        if isPlayingMargin {
            sourceHasEnded = true
            return .voiceHasTheFloor
        }
        let reachable = from.map { min($0, end) } ?? end - tickAdvanceLimitMs
        let due = unplayed.filter { $0.mediaTimeMs >= reachable }
        guard phase == .leadIn, let next = due.first else { return .notTaken }
        sourceHasEnded = true
        unplayed = due
        target = next
        return .playNow(play(next))
    }

    /// The listener moved the source after it ended: it can reach the Margins still to come by playing again.
    public mutating func sourceMoved() {
        sourceHasEnded = false
    }

    /// "Play it now" during the lead-in: skip the rest of the lead-in and play the chosen Margin.
    public mutating func jumpToTarget() -> MarginMomentAnchor? {
        guard phase == .leadIn, unplayed.contains(target) else { return nil }
        // In a review the earlier Margins are already heard, and the later ones still come.
        unplayed.removeAll { (review == nil && $0.mediaTimeMs < target.mediaTimeMs) || $0 == target }
        phase = .playingMargin(target.marginId)
        playing = target
        return target
    }

    /// The Margin's voice ended, was skipped, or couldn't play. The source continues, unless a review says
    /// where it goes next. `sourceAtMediaTimeMs` is where the source stopped for the voice.
    @discardableResult
    public mutating func marginFinished(sourceAtMediaTimeMs sourceAt: Int? = nil) -> Advance {
        guard isPlayingMargin else { return .continueSource }
        let finished = playing
        playing = nil
        guard let review else {
            phase = unplayed.contains(target) ? .leadIn : .listening
            return .continueSource
        }
        let stoppedAt = sourceAt ?? finished?.mediaTimeMs ?? 0
        guard let next = unplayed.first else {
            phase = .listening
            // A catch-up run stops right after the last reply (#4785): nothing plays on, and the source stays at the reply.
            if review.endsPaused { return .reviewDone(returnToMediaTimeMs: nil, resumes: false) }
            // Back to the listener's own place only when it lies beyond this Margin. A listener who had not got that far
            // (the episode just opened, the Margin ahead) carries on from the Margin, never back to the start.
            if let place = review.returnToMediaTimeMs, place > stoppedAt {
                return .reviewDone(returnToMediaTimeMs: place, resumes: review.resumesAtEnd)
            }
            // The episode plays on from the Margin. A can't-play listening (no lead-in, `CantPlayListening.leadInMs`) has an
            // episode that cannot play, so it keeps its own `resumesAtEnd` (false) and never asks it to.
            return .reviewDone(returnToMediaTimeMs: nil, resumes: review.leadInMs == 0 ? review.resumesAtEnd : true)
        }
        target = next
        if sourceHasEnded || next.mediaTimeMs <= stoppedAt { return .playNow(play(next)) }
        phase = .leadIn
        return .continueSource
    }

    /// "Start a minute earlier" (#4171), if it is on offer now: the plan for the Margin that is playing, or for the target
    /// while its run-up plays. Nil when there is nothing earlier to start from, for a listening with no lead-in at all,
    /// and in a review between Margins, where the playhead is not yet inside the target's run-up (the hop button is
    /// showing and a restart would move the listener forward). `currentMediaTimeMs` nil is before the first reading.
    public func startEarlierPlan(currentMediaTimeMs: Int?) -> StartEarlier.Plan? {
        guard momentLeadInMs > 0 else { return nil }
        let margin: MarginMomentAnchor
        switch phase {
        case .playingMargin:
            guard let playing else { return nil }
            margin = playing
        case .leadIn:
            margin = target
            let runUp = leadInMs(for: margin)
            if let current = currentMediaTimeMs {
                // A second of slack at the start: a seek to the run-up's start can land just short of it.
                guard current >= margin.mediaTimeMs - runUp - Self.runUpSeekSlackMs, current <= margin.mediaTimeMs else { return nil }
            } else if hasReachedAMargin {
                return nil
            }
        case .listening:
            return nil
        }
        return StartEarlier.plan(for: margin, runUpMs: leadInMs(for: margin))
    }

    /// Plays `marginId` again with a run-up of `leadInMs`: the chosen Margin is `target` and `unplayed` again, the Margins
    /// after it that had not played stay, and a review keeps its count, its return place and what it has heard. The
    /// caller ends a playing voice without advancing the review and seeks to the returned start. Nil when `marginId` is
    /// neither the Margin playing nor the target in its run-up.
    @discardableResult
    public mutating func restartLonger(marginId: String, leadInMs lengthened: Int) -> Int? {
        guard momentLeadInMs > 0 else { return nil }
        let margin: MarginMomentAnchor
        if case .playingMargin = phase, let playing, playing.marginId == marginId {
            margin = playing
            if review != nil { reachedBeforeRestart = true }
        } else if phase == .leadIn, target.marginId == marginId {
            margin = target
        } else {
            return nil
        }
        lengthenedLeadInMs[marginId] = max(0, lengthened)
        // A review plays its Margins in its own order. A plain moment plays by time, and the longer run-up must not play a
        // Margin that sits before this one, so only those after it stay.
        let later = unplayed.filter { $0.marginId != marginId && (review != nil || $0.mediaTimeMs > margin.mediaTimeMs) }
        unplayed = review != nil ? [margin] + later : Self.inPlaybackOrder([margin] + later)
        playing = nil
        sourceHasEnded = false // the longer run-up plays the source again
        target = margin
        phase = .leadIn
        startMediaTimeMs = max(0, margin.mediaTimeMs - max(0, lengthened))
        return startMediaTimeMs
    }

    private mutating func play(_ margin: MarginMomentAnchor) -> MarginMomentAnchor {
        unplayed.removeAll { $0.marginId == margin.marginId }
        phase = .playingMargin(margin.marginId)
        playing = margin
        return margin
    }
}

extension Interjection {
    /// A spoken Margin on the item with a saved voice, wherever it is anchored: a media time, or only a text place
    /// (a Margin made while an article was read aloud on the device has no media time, #1577).
    public var isSpokenItemMargin: Bool {
        status == "active" && captureKind != .written && targetType == .item && audioPath != nil
    }

    /// A spoken Margin on the item with a media time and a saved voice, which a Margin moment plays inline. A moved
    /// Margin with no saved place has no media time of its own, whatever its anchor holds (#4233).
    public var isInlineSpokenMargin: Bool {
        isSpokenItemMargin && hasPlace && anchor.mediaTimeMs != nil
    }
}

extension CompactControlCommand {
    /// The command changes where the source stands (a skip, a scrub, a chapter jump). Lock Screen, headphone, Watch and
    /// CarPlay commands arrive through the compact controls rather than the app's own skip and seek methods, so the
    /// app tells a running Margin moment about each of these (#1656): the next reading is a new place, not playback
    /// reaching a Margin it jumped over. Listed without a default so a new command has to choose.
    public var movesPlaybackPosition: Bool {
        switch self {
        case .skipBack, .skipForward, .skimBackward, .skimForward, .seekToMediaTime, .jumpToChapter: true
        case .play, .pause, .togglePlayPause, .setPlaybackRate, .beginInterjection, .finishInterjection,
             .cancelInterjection, .generateInterjectionSummary, .submitFollowup: false
        }
    }
}
