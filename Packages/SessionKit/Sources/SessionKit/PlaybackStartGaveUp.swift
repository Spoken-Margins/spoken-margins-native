import Foundation

/// A start the engine gave up on, told to the listener in words (#5905).
///
/// When a voice never renders its first audio (a busy phone, a stuck model) or a podcast never loads, the engine ends the
/// start at its cap with `lastFailure = "playback_start_failed:…"` and status `.failed`. Before this, nothing turned
/// that into anything a listener could see: "Preparing voice…" simply went back to the title and the button to Play, as
/// if the tap had been ignored. This type decides, from the snapshot alone, when that has happened and what the words
/// are, so the Now pane, the mini player and the banner say the same thing and a host test can check them.
///
/// A start that is only slow keeps "Preparing voice…": nothing here applies while the status is `.starting`.
public enum PlaybackStartGaveUp {
    /// The part of a player snapshot that says how a start went.
    public struct Start: Equatable, Sendable {
        public let itemId: String?
        public let status: PlaybackStatus
        public let lastFailure: String?

        public init(itemId: String?, status: PlaybackStatus, lastFailure: String?) {
            self.itemId = itemId
            self.status = status
            self.lastFailure = lastFailure
        }
    }

    /// The prefix the engine gives a start it ended without sound (`SessionEngine.publishPlaybackStart` and its sync).
    static let failurePrefix = "playback_start_failed:"

    /// The key of the banner's Retry, so a start that later plays can take the offer away.
    public static let retryKey = "playback.startGaveUp"

    /// The player's last start ended without sound and no start has confirmed since. The engine keeps the failure until a
    /// start confirms (`forgetStartFailure`), and a later pause of the failed player leaves it `.paused` with the
    /// failure kept (the same reading as `CantPlayListening.isStartFailure`), so the words stay until the listener
    /// tries again. A new attempt is `.starting` and shows "Preparing voice…" instead.
    public static func isGivenUp(_ start: Start) -> Bool {
        guard start.itemId != nil else { return false }
        return (start.status == .failed || start.status == .paused) && start.lastFailure?.hasPrefix(failurePrefix) == true
    }

    /// This change is the moment a start was given up: the same item was starting and now isn't, with the failure. The
    /// banner is shown once, here, not on every later snapshot of the failed player.
    public static func justGaveUp(from old: Start, to new: Start) -> Bool {
        old.status == .starting && old.itemId == new.itemId && new.status == .failed && isGivenUp(new)
    }

    /// The short line in place of the title on the Now pane and the percentage on the mini player. Play is the retry
    /// there, so the line says so.
    public static func statusLine(isMedia: Bool) -> String {
        isMedia ? "Audio didn't load. Tap Play to try again." : "Voice didn't start. Tap Play to try again."
    }

    /// The mini player's shorter form: its slot sits beside the transport and is not truncated at accessibility sizes.
    public static func shortLine(isMedia: Bool) -> String {
        isMedia ? "Audio didn't load" : "Voice didn't start"
    }

    /// The banner's words; the banner carries a Retry button.
    public static func bannerMessage(isMedia: Bool) -> String {
        isMedia ? "The audio didn't load, so nothing is playing." : "The voice didn't start, so nothing is playing."
    }

    /// The on-device voice's last resort for a player that makes no progress: it lets go of the player, keeps the place,
    /// and the control shows Play (`SupertonicSpeechPlaybackClient.pauseForTap`). It reports this kind; until #5905 that
    /// pause, too, was silent, so the banner below goes with it.
    public static let voiceStallPausedKind = "supertonic.stall_paused"

    /// The banner for that pause; it carries the same Retry as a given-up start (Play from the same place).
    public static let voiceStallPausedMessage = "The voice stopped making sound, so it paused."

    /// What the Now pane's title slot and the mini player's percentage slot show while playback is not under way: the
    /// waiting words while a start is silent, the give-up line after one ended without sound, otherwise nil (the
    /// title or the percentage).
    /// `short` is the mini player's form.
    public static func slotText(_ start: Start, isMedia: Bool, short: Bool = false) -> String? {
        if start.status == .starting { return PlaybackStartWatch.waitingText(isMedia: isMedia) }
        guard isGivenUp(start) else { return nil }
        return short ? shortLine(isMedia: isMedia) : statusLine(isMedia: isMedia)
    }
}
