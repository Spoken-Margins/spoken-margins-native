import Foundation

/// Mixing with other apps' audio (#1022, restored by #6326). Settings arms it with "Show “Mix with Other Audio”"; during
/// playback the listener turns Mix on for an item, may turn Lower Background Audio on, and sets the Spoken Margins level.
/// Mixing starts only from that per-item tap (the owner's rule since 2026-09-04, restated 2026-12-08: "mixing only
/// happens when there is a positive control done by the user per item"). Every new item starts alone, with the Lock
/// Screen controls.
///
/// Stored in `UserDefaults` only.
public enum MusicMixPreferences {
    /// "Show “Mix with Other Audio”" in Settings. Absent means off. The key is the one every build has used.
    public static let keepsMusicPlayingKey = "showsMixWithOtherAudioOption"
    /// The Spoken Margins level while mixing, 0...1. Absent means 1.
    public static let voiceLevelKey = "mixedPlaybackVolume"

    public static func keepsMusicPlaying(_ defaults: UserDefaults) -> Bool { defaults.bool(forKey: keepsMusicPlayingKey) }

    /// The stored voice level, clamped to 0...`maximum`; 1 when none is stored.
    public static func voiceLevel(_ defaults: UserDefaults, maximum: Double = 1) -> Double {
        guard defaults.object(forKey: voiceLevelKey) != nil else { return 1 }
        return max(0, min(maximum, defaults.double(forKey: voiceLevelKey)))
    }
}

extension InterruptionBackgroundHold.OtherAudio {
    /// Another app's music: audio playing that iOS also asks a secondary app to silence. Requiring the silence hint
    /// leaves out a Maps prompt and other mixable sounds, which play but never ask to be talked over. Never while
    /// another app records: playing over its microphone would put the item into its recording (#4412).
    public var isMusic: Bool { isPlaying && secondaryShouldBeSilenced && !otherAppHoldsMicrophone }
}

/// How a play start treats other apps' audio (#4677, #6018). Runs before the audio starts for a new item, and when the
/// listener presses Play after any pause. It does not run on the resume after a Margin is recorded or a Margin's voice
/// plays: that restores the mode the item had.
///
/// A play start never turns mixing on: the owner's rule is a positive control by the listener, per item (2026-09-04,
/// restated 2026-12-08). Now a new item starts alone, and Play on an item the listener chose to mix keeps it mixed. Only
/// `Gate1AppModel.setMixesWithOtherAudio` (their Mix tap) starts mixing.
/// `scripts/tests/test_no_automatic_mixing.py` fails if anything else turns mixing on.
public enum MusicMixDecision: Equatable, Sendable {
    /// The diagnostics event for a play start's decision.
    public static let eventKind = "music.mix"

    /// Play alone: exclusive, with Now Playing and the remote commands.
    case alone
    /// Leave the mode as it is: a Margin is recording (exclusive by rule), a friend's Margin is playing (its own guard
    /// keeps the mode until Return to Source), or they pressed Play on the item they chose to mix.
    case unchanged

    public static func decide(
        isNewItem: Bool,
        alreadyMixing: Bool,
        isRecording: Bool,
        isFriendMarginPlaying: Bool
    ) -> MusicMixDecision {
        if isRecording || isFriendMarginPlaying { return .unchanged }
        if !isNewItem, alreadyMixing { return .unchanged }
        return .alone
    }

    /// The `music.mix` diagnostics value.
    public var diagnostic: String {
        switch self {
        case .alone: "alone"
        case .unchanged: "unchanged"
        }
    }
}

/// Whether the app may take the audio route for an item that is only paused (#6326). Taking it with no mixing options
/// interrupts another app: the owner played Spotify, came back to Spoken Margins with an item paused, and Spotify
/// stopped and Spoken Margins' Now Playing card appeared. A paused item has nothing to play, so it leaves another app's
/// audio alone; the route is taken at the listener's Play, when the play start sets the mixing the listener chose.
public enum PausedItemRoutePolicy {
    public static func mayTakeRoute(itemIsPlaying: Bool, otherAudioIsPlaying: Bool) -> Bool {
        itemIsPlaying || !otherAudioIsPlaying
    }
}

/// Whether the player's Mix controls apply to the item on screen (#6326, the audit on acb0451). Mix belongs to one
/// item's session: a new item starts alone and a play start never mixes. So a Mix tap made before the shown item has a
/// session would be undone by the next Play, which stops the listener's music, and a tap made while another item holds
/// the session would change that item. Mix is offered only on the item that is loaded.
public enum MixControlAvailability {
    public static func isOnTheShownItem(sessionId: String?, sessionItemId: String?, shownItemId: String) -> Bool {
        sessionId != nil && sessionItemId == shownItemId
    }
}
