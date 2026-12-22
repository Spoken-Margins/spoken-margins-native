import Foundation

/// The phone's side of "Done on the Watch plays the item again" (#6695). Pure, so the rules are tested on the host;
/// `PlayerRunController` keeps one and asks it whenever a Watch Margin's details or file arrive.
///
/// A hold is made only when the phone carried out a Watch pause on an item that was playing. A Watch Margin marked
/// `resumesItemId` (the listener tapped Done on a recording whose plan paused the phone) then plays that item again,
/// once, by whichever lane brings the news first, unless the listener moved anything since or the news is late.
public struct WatchMarginResumeHold: Equatable, Sendable {
    /// News of the Margin's end later than this (the phone's clock) resumes nothing: a start minutes later would surprise
    /// someone who has moved on. Long enough for a file to cross to a locked phone.
    public static let arrivalWindow: TimeInterval = 30
    /// The Watch pauses as its recording begins, so the hold must be this close to the Margin's start.
    public static let startSlack: TimeInterval = 10
    /// How far the paused item may sit from where the Watch paused it and still count as untouched.
    public static let positionSlackMs = 2_000
    /// A resume the player refused (it stayed paused) may be tried once more, by the other lane's copy.
    public static let maxAttempts = 2

    public var itemId: String
    /// Where the item stood once paused; nil for text read aloud, which has no media time.
    public var positionMs: Int?
    /// When the phone carried out the pause, by its clock.
    public var pausedAt: Date
    /// Resumes already tried for this hold.
    public var attempts: Int

    public init(itemId: String, positionMs: Int?, pausedAt: Date, attempts: Int = 0) {
        self.itemId = itemId
        self.positionMs = positionMs
        self.pausedAt = pausedAt
        self.attempts = attempts
    }

    /// The hold after the phone ran a Watch pause: only when the item was playing before it and is no longer playing
    /// after it (some pause paths, such as one under a Margin voice, settle the snapshot a moment later; the decision
    /// checks the item is paused when the Margin's news arrives). A pause that found the item already paused holds
    /// nothing, so Done never starts what the listener had stopped.
    public static func afterWatchPause(before: Player, after: Player, at now: Date) -> WatchMarginResumeHold? {
        guard before.isPlaying, let itemId = before.itemId, !itemId.isEmpty, after.itemId == itemId, !after.isPlaying else { return nil }
        return WatchMarginResumeHold(itemId: itemId, positionMs: after.positionMs ?? before.positionMs, pausedAt: now)
    }

    /// What the phone's player is doing, as the rules need it.
    public struct Player: Equatable, Sendable {
        public var itemId: String?
        public var isPlaying: Bool
        public var isPaused: Bool
        public var positionMs: Int?
        public var isRecording: Bool

        public init(itemId: String?, isPlaying: Bool, isPaused: Bool, positionMs: Int?, isRecording: Bool = false) {
            self.itemId = itemId
            self.isPlaying = isPlaying
            self.isPaused = isPaused
            self.positionMs = positionMs
            self.isRecording = isRecording
        }
    }

    public enum Outcome: String, Equatable, Sendable {
        case resume
        /// The Margin asks for nothing (Discard never gets here; the Watch paused nothing, or an older Watch).
        case notAsked = "not_asked"
        /// No hold: the phone never carried out a pause on a playing item, or already resumed for this one.
        case noHold = "no_hold"
        /// The hold is for another item, or was made at another time than this Margin's start.
        case notThisMargin = "not_this_margin"
        case otherItem = "other_item"
        /// Playing already, stopped, or failed: nothing to resume.
        case notPaused = "not_paused"
        /// Paused, but somewhere else: the listener skipped or sought.
        case moved
        case recording
        case late
        case attemptsUsed = "attempts_used"

        /// Whether this answer ends the hold. Only an answer about the hold's own Margin does: a late or repeated copy of
        /// an earlier Margin (or one that asks for nothing) leaves the hold for the Margin being recorded now, so its
        /// Done still resumes. An answer about this Margin ends it, so the other lane's copy can never start playback the
        /// listener has since started and stopped by hand. `.resume` is handled by the caller (kept if the player refused).
        public var spendsHold: Bool {
            switch self {
            case .notAsked, .noHold, .notThisMargin: false
            case .resume, .otherItem, .notPaused, .moved, .recording, .late, .attemptsUsed: true
            }
        }
    }

    /// Whether to play again now, for `margin` arriving at `now` (the phone's clock).
    public static func decide(hold: WatchMarginResumeHold?, margin: WatchMarginTransfer, player: Player, now: Date) -> Outcome {
        guard let asked = margin.resumesItemId else { return .notAsked }
        guard let hold else { return .noHold }
        guard hold.itemId == asked else { return .notThisMargin }
        if abs(hold.pausedAt.timeIntervalSince(margin.phoneStart)) > startSlack { return .notThisMargin }
        if now.timeIntervalSince(margin.phoneEnd) > arrivalWindow { return .late }
        guard hold.attempts < maxAttempts else { return .attemptsUsed }
        if player.isRecording { return .recording }
        guard player.itemId == hold.itemId else { return .otherItem }
        guard player.isPaused else { return .notPaused }
        if let held = hold.positionMs, let position = player.positionMs, abs(position - held) > positionSlackMs { return .moved }
        if (hold.positionMs == nil) != (player.positionMs == nil) { return .moved }
        return .resume
    }
}

extension WatchMarginResumeHold.Player {
    /// The player as a snapshot shows it.
    public init(snapshot: SessionSnapshot) {
        let itemId = snapshot.itemId?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.init(
            itemId: itemId?.isEmpty == false ? itemId : nil,
            isPlaying: snapshot.status.isPlaybackActive,
            isPaused: snapshot.status == .paused,
            positionMs: snapshot.currentMediaTimeMs,
            isRecording: snapshot.isRecording
        )
    }
}

extension WatchMarginTransfer {
    /// When recording started, on the phone's clock (the Watch's clock minus its measured offset; none counts as 0).
    public var phoneStart: Date { wallStart.addingTimeInterval(-(clock?.offset ?? 0)) }
    /// When recording ended, on the phone's clock.
    public var phoneEnd: Date { phoneStart.addingTimeInterval(Double(durationMs) / 1_000) }
}
