import Foundation

/// The answers behind the Shortcuts actions "Is Spoken Margins Playing?", "Is a Live Session Running?" and "Is a Call
/// On?" (#6388), so a listener's own Shortcut (a screenshot automation, Back Tap, the Action button) goes on only while
/// Spoken Margins is busy. Pure rules with no AppIntents, so each is tested on the host; the actions only read the app's
/// state and hand it here. Nothing here starts, pauses or resumes anything.
public enum ShortcutStatusQuery {
    /// True when an item is open in the player and playing (or starting to), and nothing else. Paused for any reason,
    /// finished, failed, a Margin being recorded over it and an empty player are false; a live session alone is not
    /// "playing". A pause the system made (Siri, a call, unplugged headphones) is false too, even while an automatic
    /// resume may follow: the engine's "paused by the system" flag can outlive the interruption when iOS never asks to
    /// resume, and a listener's Shortcut must not read a long-paused item as playing (review on #6388). The cost: a
    /// Shortcut run by voice may find the item already paused by Siri, so the action's description says to use it from
    /// an automation, Back Tap or the Action button.
    public static func isPlaying(status: PlaybackStatus, hasSession: Bool) -> Bool {
        hasSession && status.isPlaybackActive
    }

    /// True when a named live session is running: the one Add Margin and Add Voice Margin would file into
    /// (`SiriMarginRoute`, `LiveSessionFileWorker.runningSession()`). An ended, saved or quick session is false.
    public static func isLiveSessionRunning(_ running: LiveSession?) -> Bool {
        running.map(LiveSessionWatchSessions.isRunningNamed) ?? false
    }
}
