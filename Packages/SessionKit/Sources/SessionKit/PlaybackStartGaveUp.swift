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
///
/// The on-device voice can also give up after it started: its player stops making sound, nothing can read on in its
/// place, and it pauses itself for a tap (#5926). The engine then reads `.paused` with `lastFailure` =
/// `playback_stalled:…` (`SessionEngine.markStalledPause`), and the same slots, banner and Retry say so in their
/// own words. Play is the retry: it plays from the place the voice stopped.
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

    /// The prefix the engine gives the voice's own stall pause (`SessionEngine.markStalledPause`, #5926).
    public static let stallPrefix = "playback_stalled:"

    /// The prefixes the engine gives a playback it stopped because nothing was sounding, and one whose player failed
    /// after it started (#7196). Neither may start with `failurePrefix`, which makes a friend's Margins play (#3392).
    public static let waitedOutPrefix = "playback_waited_out:"
    public static let failedPrefix = "playback_failed:"

    /// The key of the banner's Retry, so a start that later plays can take the offer away.
    public static let retryKey = "playback.startGaveUp"

    /// The player's last start ended without sound and it has not moved since. For a start, only `.failed` counts: anything
    /// that later pauses the failed player (a review giving its place back, a recording) leaves the failure string kept
    /// but is something else happening, so the words don't claim it. A new attempt is `.starting` and shows
    /// "Preparing voice…" instead.
    /// The voice's stall pause (#5926) counts too: `.paused` with its own reason, which the engine keeps only while that
    /// pause lasts.
    public static func isGivenUp(_ start: Start) -> Bool {
        isStartGivenUp(start) || isStalled(start) || isStoppedMidPlay(start)
    }

    /// A wait that ran out, or a player that failed, stopped playback (#7196). It counts only while paused for it.
    public static func isStoppedMidPlay(_ start: Start) -> Bool {
        guard start.itemId != nil else { return false }
        return start.status == .paused
            && (start.lastFailure?.hasPrefix(failedPrefix) == true || start.lastFailure?.hasPrefix(waitedOutPrefix) == true)
    }

    /// The start ended at the engine's cap without sound.
    static func isStartGivenUp(_ start: Start) -> Bool {
        guard start.itemId != nil else { return false }
        return start.status == .failed && start.lastFailure?.hasPrefix(failurePrefix) == true
    }

    /// The voice stopped making sound after it started and paused itself for a tap (#5926).
    public static func isStalled(_ start: Start) -> Bool {
        guard start.itemId != nil else { return false }
        return start.status == .paused && start.lastFailure?.hasPrefix(stallPrefix) == true
    }

    /// The voice's stall event arrived after a progress tick had already shown the client's pause: the pause still needs
    /// the stall's reason, or the listener gets no word. Any reason but the stall's own is a leftover from something
    /// unrelated (a failed transcription, an unreachable provider), which `lastFailure` keeps through later play, so it
    /// doesn't make this pause something else (audit of 15ee310).
    public static func stallPauseNeedsReason(_ start: Start) -> Bool {
        start.status == .paused && start.lastFailure?.hasPrefix(stallPrefix) != true
    }

    /// This change is the moment a start was given up: the same item was starting and now isn't, with the failure, or
    /// the voice's stall pause has just been reconciled. Only `SessionEngine.markStalledPause` writes the stall's
    /// reason, so its arrival is the moment, whether the snapshot was still playing or a progress tick had already shown
    /// the client's pause. The banner is shown once, here, not on every later snapshot.
    public static func justGaveUp(from old: Start, to new: Start) -> Bool {
        guard old.itemId == new.itemId else { return false }
        if old.status == .starting, isStartGivenUp(new) { return true }
        if old.status.isPlaybackActive, isStoppedMidPlay(new) { return true }
        return !isStalled(old) && isStalled(new)
    }

    /// The short line in place of the title on the Now pane and the percentage on the mini player. Play is the retry
    /// there, so the line says so.
    public static func statusLine(isMedia: Bool) -> String {
        isMedia ? "Audio didn't load. Tap Play to try again." : "Voice didn't start. Tap Play to try again."
    }

    /// The mini player's shorter form: its slot sits beside the transport.
    public static func shortLine(isMedia: Bool) -> String {
        isMedia ? "Audio didn't load" : "Voice didn't start"
    }

    /// The banner's words; the banner carries a Retry button.
    public static func bannerMessage(isMedia: Bool) -> String {
        isMedia ? "The audio didn't load, so nothing is playing." : "The voice didn't start, so nothing is playing."
    }

    /// The banner's words for this give-up: the start's, or the voice's stall pause's (#5926).
    public static func bannerMessage(_ start: Start, isMedia: Bool, offline: Bool = false) -> String {
        if isStoppedMidPlay(start), isMedia {
            return offline ? "There's no signal, so playback stopped." : "The audio stopped, so nothing is playing."
        }
        return isStalled(start) || isStoppedMidPlay(start) ? stallBannerMessage : bannerMessage(isMedia: isMedia)
    }

    /// The Now pane's line after the voice's stall pause (#5926). Only the on-device voice pauses itself this way, so
    /// there is no podcast form.
    public static let stallStatusLine = "Voice stopped making sound. Tap Play to try again."
    /// The mini player's shorter form.
    public static let stallShortLine = "Voice stopped"
    /// The banner's words; Retry plays from the place the voice stopped.
    public static let stallBannerMessage = "The voice stopped making sound, so playback paused."

    /// What the Now pane's title slot and the mini player's percentage slot show while playback is not under way: the
    /// waiting words while a start is silent, the give-up line after one ended without sound, otherwise nil (the
    /// title or the percentage).
    /// `short` is the mini player's form. `anotherVoiceHasTransport`: a Margin's voice, a recording or a skim bridge has
    /// Play over the failed item, so the give-up words would contradict what is sounding and stand down; a silent start
    /// keeps its waiting words regardless (audit of 8485465).
    public static func slotText(
        _ start: Start, isMedia: Bool, short: Bool = false, anotherVoiceHasTransport: Bool = false,
        wait: PlaybackWaitPhase? = nil, offline: Bool = false
    ) -> String? {
        if start.status == .starting { return PlaybackStartWatch.waitingText(isMedia: isMedia) }
        if start.status == .playing, wait == .shown, !anotherVoiceHasTransport {
            return midPlayWaitingText(isMedia: isMedia, short: short, offline: offline)
        }
        guard isGivenUp(start, anotherVoiceHasTransport: anotherVoiceHasTransport) else { return nil }
        if isStoppedMidPlay(start), isMedia { return short ? "Audio stopped" : "Audio stopped. Tap Play to try again." }
        if isStalled(start) || isStoppedMidPlay(start) { return short ? stallShortLine : stallStatusLine }
        return short ? shortLine(isMedia: isMedia) : statusLine(isMedia: isMedia)
    }

    /// The words while audio that had started is silent (#7196).
    static func midPlayWaitingText(isMedia: Bool, short: Bool, offline: Bool) -> String {
        guard isMedia else { return PlaybackStartWatch.waitingText(isMedia: false) }
        if offline { return short ? "No signal" : "No signal. Waiting…" }
        return short ? "Waiting…" : "Waiting for audio…"
    }

    /// Given up, and nothing else has Play: what the slots show and what the banner's Retry acts on.
    public static func isGivenUp(_ start: Start, anotherVoiceHasTransport: Bool) -> Bool {
        !anotherVoiceHasTransport && isGivenUp(start)
    }
}

public extension SessionSnapshot {
    /// Paused because a wait ran out or the player failed (#7196). Such a pause is never a finish, even at a place
    /// that reads 100%.
    var stoppedByWaitOrFailure: Bool {
        PlaybackStartGaveUp.isStoppedMidPlay(.init(itemId: itemId, status: status, lastFailure: lastFailure))
    }
}
