import Foundation

extension HearItLand {
    /// The Margin moment hear it land plays (#4713): the one lead-in row for it (`ListeningMoment.Use.hearItLand`), and
    /// **no other Margins**. With none, the sequence is `.listening` with nothing unplayed once the voice ends, so the
    /// card goes (`Gate1AppModel.startMarginMoment`'s onChange) instead of keeping an "up next" slot that would hide a
    /// friend's answer-saved card.
    public static func sequence(
        itemId: String,
        target: MarginMomentAnchor,
        tickAdvanceLimitMs: Int = MarginMomentSequence.maxTickAdvanceMs
    ) -> MarginMomentSequence {
        MarginMomentSequence(
            itemId: itemId,
            target: target,
            otherMargins: [],
            leadInMs: ListeningMoment.rule(for: .hearItLand).leadInMs,
            tickAdvanceLimitMs: tickAdvanceLimitMs
        )
    }
}

/// What hear it land leaves for the cards to read: which Margin's playback is running, when it ended (the friend's
/// answer-saved window counts from there), and a written Margin's saved card. A value type so the rules are host-tested;
/// the app keeps one in `HearItLandState`, not on `Gate1AppModel`.
public struct HearItLandAftermath: Equatable, Sendable {
    /// A playback that has not reported its end this long after it began is abandoned (left for another item, a
    /// recording, a route loss). A later end of that same Margin, by "Play this moment", must not reopen the card.
    public static let playbackSpan: TimeInterval = 120

    public struct Written: Equatable, Sendable {
        public let itemId: String
        public let atMs: Int?
        public let savedAt: Date
    }

    private var playingIdentity: String?
    private var playingStartedAt: Date?
    /// When the last hear-it-land playback ended. The answer-saved card's window counts from here.
    public private(set) var playbackEndedAt: Date?
    public private(set) var written: Written?
    /// The first-run "Where should your Margins go?" closed with the Margins kept in the app (#5554). Same shape as a
    /// written save: the item it was on, the place the card names, and when its window started.
    public private(set) var kept: Written?

    public init() {}

    /// The playback of the Margin `identity` starts now.
    public mutating func began(identity: String, at now: Date) {
        playingIdentity = identity
        playingStartedAt = now
        playbackEndedAt = nil
    }

    /// The card's `Run` for a moment about `identity`: `.hearItLand` only while that Margin's own playback runs, and only
    /// within `playbackSpan` of its start (a playback left behind never reopens the line).
    public func run(forMomentTarget identity: String, now: Date) -> PinnedMarginCard.Run {
        guard playingIdentity == identity, let started = playingStartedAt, now.timeIntervalSince(started) <= Self.playbackSpan else {
            return .moment
        }
        return .hearItLand
    }

    /// A moment's voice stopped, at its end or skipped. Counts only for the Margin this run began, once. Returns whether
    /// it was this run's playback, so the caller tells the speech ask once.
    @discardableResult
    public mutating func voiceEnded(identity: String, at now: Date) -> Bool {
        guard playingIdentity == identity, let started = playingStartedAt else { return false }
        playingIdentity = nil
        playingStartedAt = nil
        if now.timeIntervalSince(started) <= Self.playbackSpan { playbackEndedAt = now }
        return true
    }

    /// The moment ended without its voice ending (another item, a recording, leaving playback). Forgets the playback so a
    /// later "Play this moment" of that Margin shows the ordinary line. Returns whether one was running.
    @discardableResult
    public mutating func cancelled() -> Bool {
        defer { playingIdentity = nil; playingStartedAt = nil }
        return playingIdentity != nil
    }

    /// Whether a hear-it-land playback is running (began, and neither its voice nor a cancel has ended it).
    public var isPlaying: Bool { playingIdentity != nil }

    /// A new playback is about to replace the running one (a second save during the lead-in). The first is forgotten
    /// quietly: it returns nothing, so it never tells the speech ask that "the playback ended". Only the playback that
    /// takes its place does, once, when its voice ends. Call it before ending the first's moment, whose cancel would
    /// otherwise report it.
    public mutating func replaced() {
        playingIdentity = nil
        playingStartedAt = nil
    }

    /// A written first Margin was saved at `atMs` of `itemId`.
    public mutating func wrote(itemId: String, atMs: Int?, at now: Date) {
        written = Written(itemId: itemId, atMs: atMs, savedAt: now)
        kept = nil // a newer save's card names its own place, not the kept news of an earlier one
    }

    /// The card for a written first Margin on `itemId`, for `PinnedMarginCard.answerSavedWindow` after the save. Nil
    /// on another item and once the window is over.
    public func writtenCard(now: Date, itemId: String?) -> PinnedMarginCard? {
        guard let written, written.itemId == itemId else { return nil }
        let age = now.timeIntervalSince(written.savedAt)
        guard age >= 0, age < PinnedMarginCard.answerSavedWindow else { return nil }
        return PinnedMarginCard(subject: .yours, stage: .savedHere(atMs: written.atMs))
    }

    /// The first-run question closed with the Margins kept in the app, on `itemId` (#5554 Design, Screen 4). `atMs` is the
    /// written card's place when that card is up, so the headline never changes under the listener. A second call
    /// restarts the window instead of stacking.
    public mutating func keptInApp(itemId: String, atMs: Int?, at now: Date) {
        kept = Written(itemId: itemId, atMs: atMs, savedAt: now)
    }

    /// The kept news went to a banner instead (the card wasn't on screen): the card must not also show it.
    public mutating func forgetKept() { kept = nil }

    /// The saved-card spot on `itemId`: the kept card first, inside its own window, then the written card.
    public func savedCard(now: Date, itemId: String?) -> PinnedMarginCard? {
        if let kept, kept.itemId == itemId {
            let age = now.timeIntervalSince(kept.savedAt)
            if age >= 0, age < PinnedMarginCard.answerSavedWindow {
                return PinnedMarginCard(subject: .yours, stage: .savedHere(atMs: kept.atMs, note: .keptInApp))
            }
        }
        return writtenCard(now: now, itemId: itemId)
    }
}
