import Foundation

/// The answers behind the Shortcuts actions "Is Spoken Margins Playing?", "Is a Live Session Running?" and "Is a Call
/// On?" (#6388), so a listener's own Shortcut (a screenshot automation, Back Tap, the Action button) goes on only while
/// Spoken Margins is busy. Pure rules with no AppIntents, so each is tested on the host; the actions only read the app's
/// state and hand it here. Nothing here starts, pauses or resumes anything.
public enum ShortcutStatusQuery {
    /// True when an item is open in the player and its sound is playing, and nothing else. Paused for any reason,
    /// finished, failed, a Margin being recorded over it and an empty player are false; a live session alone is not
    /// "playing". A pause the system made (Siri, a call, unplugged headphones) is false too, even while an automatic
    /// resume may follow: the engine's "paused by the system" flag can outlive the interruption when iOS never asks to
    /// resume, and a listener's Shortcut must not read a long-paused item as playing (review on #6388). The cost: a
    /// Shortcut run by voice may find the item already paused by Siri, so the action's description says to use it from
    /// an automation, Back Tap or the Action button.
    ///
    /// The status alone is not enough: it records what was asked for, and stays "playing" or "starting" while the player
    /// itself waits or has stopped, so the owner's Shortcut said yes to silence (2026-12-22). The player's own state
    /// (`SessionEngine.currentPlaybackTransportState()`) has to say playing too. With no state to read, only a settled
    /// "playing" counts, never a start.
    public static func isPlaying(_ reading: PlayingReading) -> Bool {
        guard mayBePlaying(reading) else { return false }
        guard let transport = reading.transport else { return reading.status == .playing }
        return transport == .playing
    }

    /// One look at the app's status and the player behind it.
    public struct PlayingReading: Equatable, Sendable {
        public var status: PlaybackStatus
        public var hasSession: Bool
        public var transport: PlaybackTransportState?

        public init(status: PlaybackStatus, hasSession: Bool, transport: PlaybackTransportState?) {
            self.status = status
            self.hasSession = hasSession
            self.transport = transport
        }
    }

    /// The most looks one answer takes. With the action's 200 ms between them that is about two seconds.
    public static let playingReadings = 11

    /// The answer the action gives: yes once two looks in a row find the player playing. One look is wrong both ways.
    /// Between sentences the narration's player waits for a moment while the listener is still listening, and an app
    /// iOS has just woken may not have been told yet that another app stopped its audio. A paused, finished or empty
    /// player is no at once.
    public static func isPlaying(
        isolation: isolated (any Actor)? = #isolation,
        read: () -> PlayingReading,
        wait: () async throws -> Void
    ) async rethrows -> Bool {
        var playedLastTime = false
        for look in 1...playingReadings {
            let reading = read()
            guard mayBePlaying(reading) else { return false }
            let plays = isPlaying(reading)
            if plays, playedLastTime { return true }
            playedLastTime = plays
            if look < playingReadings { try await wait() }
        }
        return false
    }

    private static func mayBePlaying(_ reading: PlayingReading) -> Bool {
        reading.hasSession && reading.status.isPlaybackActive
    }

    /// True when a named live session is running: the one Add Margin and Add Voice Margin would file into
    /// (`SiriMarginRoute`, `LiveSessionFileWorker.runningSession()`). An ended, saved or quick session is false.
    public static func isLiveSessionRunning(_ running: LiveSession?) -> Bool {
        running.map(LiveSessionWatchSessions.isRunningNamed) ?? false
    }
}
