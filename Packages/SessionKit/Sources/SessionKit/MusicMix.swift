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

/// The items the listener turned Mix on for (#6326). Mix is the listener's choice about each item, kept by item id in one
/// place and read by the item the player shows, so choosing it on one item never changes what another item shows: a tap
/// made before the item starts, while another item plays, or on a finished item that is then replayed, lands on that
/// item and is applied when it starts. Starting an item keeps only that item's choice (none for an item that wasn't
/// chosen), so Mix never carries over to the next item (the owner's rule, 2026-09-04, restated 2026-12-08).
public struct PerItemMixChoice: Equatable, Sendable {
    public private(set) var itemIds: Set<String> = []

    public init() {}

    public func applies(to itemId: String?) -> Bool { itemId.map(itemIds.contains) ?? false }

    public mutating func choose(itemId: String) { itemIds.insert(itemId) }

    public mutating func withdraw(itemId: String) { itemIds.remove(itemId) }

    /// An item started: only its own choice survives. `nil` drops them all.
    public mutating func keepOnly(_ itemId: String?) {
        itemIds = itemId.map { itemIds.contains($0) ? [$0] : [] } ?? []
    }

    public mutating func clear() { itemIds = [] }
}

/// How a play start treats other apps' audio (#4677, #6018, #6326). Runs before the audio starts for an item, and when
/// the listener presses Play after any pause. It does not run on the resume after a Margin is recorded or a Margin's
/// voice plays: that restores the mode the item had.
///
/// A play start never turns mixing on by itself: the owner's rule is a positive control by the listener, per item
/// (2026-09-04, restated 2026-12-08). It mixes only an item the listener tapped Mix for (`PerItemMixChoice`); every
/// other item starts alone. This is the one place a start decides; the Mix tap only records the choice.
/// `scripts/tests/test_no_automatic_mixing.py` fails if anything else turns mixing on.
public enum MusicMixDecision: Equatable, Sendable {
    /// The diagnostics event for a play start's decision.
    public static let eventKind = "music.mix"

    /// Play alone: exclusive, with Now Playing and the remote commands.
    case alone
    /// Mix: the listener tapped Mix for this item.
    case mixed
    /// Leave the mode as it is: a Margin is recording (exclusive by rule), a friend's Margin is playing (its own guard
    /// keeps the mode until Return to Source), or this is Play on an item that is already mixing.
    case unchanged

    public static func decide(
        isNewItem: Bool,
        alreadyMixing: Bool,
        listenerChoseMixForThisItem: Bool,
        isRecording: Bool,
        isFriendMarginPlaying: Bool
    ) -> MusicMixDecision {
        if isRecording || isFriendMarginPlaying { return .unchanged }
        if listenerChoseMixForThisItem { return .mixed }
        if !isNewItem, alreadyMixing { return .unchanged }
        return .alone
    }

    /// The `music.mix` diagnostics value.
    public var diagnostic: String {
        switch self {
        case .alone: "alone"
        case .mixed: "mixed"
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

/// Whether the shown item is the one holding the live session (#6326). Lowering other apps changes the live audio, so
/// Lower Background Audio is offered only then; the Mix choice itself is kept per item (`PerItemMixChoice`) and needs no
/// session.
public enum MixControlAvailability {
    public static func isOnTheShownItem(sessionId: String?, sessionItemId: String?, shownItemId: String) -> Bool {
        sessionId != nil && sessionItemId == shownItemId
    }
}
