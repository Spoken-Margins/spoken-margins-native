import Foundation

/// #4677: Play over music. One remembered switch replaces Settings' "Show Mix". It lets the player offer "Play over
/// your music?" whenever an item is paused on Now Playing while another app's music plays; mixing itself starts only
/// when the listener taps Play over music for that item (the owner's rule since 2026-09-04, restated 2026-12-08: "mixing
/// only happens when there is a positive control done by the user per item"). Every new item starts alone, with the
/// Lock Screen controls; the listener's choice holds for the item they made it on, across its pauses (#6018).
///
/// Stored in `UserDefaults` only. `showsMixWithOtherAudioOption` keeps its name, so a listener who had "Show Mix" on
/// has Play over music on, and the previous build still reads it and shows its Mix option.
public enum MusicMixPreferences {
    /// Play over music. Absent means off.
    public static let keepsMusicPlayingKey = "showsMixWithOtherAudioOption"
    /// The voice level while playing over music, 0...1. Absent means 1.
    public static let voiceLevelKey = "mixedPlaybackVolume"
    /// The tile choice: true is *Music lowered*. Absent means *Music full*, the default (Default 4 of the Design).
    public static let lowersMusicKey = "mixedLowersBackgroundAudio"
    /// Set once the "Play over your music?" line has drawn. It never shows again.
    public static let hintSeenKey = "mixMusicHintSeenV1"

    public static func keepsMusicPlaying(_ defaults: UserDefaults) -> Bool { defaults.bool(forKey: keepsMusicPlayingKey) }

    public static func lowersMusic(_ defaults: UserDefaults) -> Bool { defaults.bool(forKey: lowersMusicKey) }

    public static func hintSeen(_ defaults: UserDefaults) -> Bool { defaults.bool(forKey: hintSeenKey) }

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
/// restated 2026-12-08). #5762 mixed every play start while music played once the switch was on, and added a watch that
/// switched to mixing 15 s after an interruption; on the owner's phone (build 39, `35abf02`) the item came back over the
/// Claude app reading aloud, and mixing took the Lock Screen and Control Center controls away. Now a new item starts
/// alone, Play on an item the listener chose to mix keeps it mixed, and only `Gate1AppModel.playOverMusic` (their tap)
/// starts mixing. `scripts/tests/test_no_automatic_mixing.py` fails if anything else turns mixing on.
public enum MusicMixDecision: Equatable, Sendable {
    /// The diagnostics event for a play start's decision.
    public static let eventKind = "music.mix"

    /// Play alone: exclusive, with Now Playing and the remote commands.
    case alone
    /// Mixing with the music, lowering it when the listener chose *Music lowered*. Only the listener's tap on Play over
    /// music records this; `decide` never returns it.
    case overMusic(lowers: Bool)
    /// Leave the mode as it is: a Margin is recording (exclusive by rule), a friend's Margin is playing (its own guard
    /// keeps the mode until Return to Source), the listener's Play over music tap is starting the item, or they
    /// pressed Play on the item they chose to mix.
    case unchanged

    /// `listenerJustChoseMixing`: this start runs inside the listener's Play over music tap, which has set mixing.
    public static func decide(
        isNewItem: Bool,
        alreadyMixing: Bool,
        listenerJustChoseMixing: Bool,
        isRecording: Bool,
        isFriendMarginPlaying: Bool
    ) -> MusicMixDecision {
        if isRecording || isFriendMarginPlaying { return .unchanged }
        if listenerJustChoseMixing { return .unchanged }
        if !isNewItem, alreadyMixing { return .unchanged }
        return .alone
    }

    /// The `music.mix` diagnostics value.
    public var diagnostic: String {
        switch self {
        case .alone: "alone"
        case .overMusic(let lowers): lowers ? "over_music_lowered" : "over_music"
        case .unchanged: "unchanged"
        }
    }
}

/// When "Play over your music?" shows on Now Playing (#4677, #6018): the item is paused on Now Playing while another
/// app's music plays, either because the listener opened it with music on or because they started music while it
/// played. With Play over music off it shows once ever, as the way to find it; with it on it shows at every such pause,
/// because it is the per-item control that starts mixing. Never during the guided start.
public enum MusicMixHintPolicy {
    public struct Conditions: Equatable, Sendable {
        public var nowPaneOnScreen: Bool
        public var itemIsPlaying: Bool
        public var musicIsPlaying: Bool
        public var keepsMusicPlaying: Bool
        public var hintSeen: Bool
        public var isRecording: Bool
        public var firstRunGatePasses: Bool

        public init(
            nowPaneOnScreen: Bool,
            itemIsPlaying: Bool,
            musicIsPlaying: Bool,
            keepsMusicPlaying: Bool,
            hintSeen: Bool,
            isRecording: Bool,
            firstRunGatePasses: Bool
        ) {
            self.nowPaneOnScreen = nowPaneOnScreen
            self.itemIsPlaying = itemIsPlaying
            self.musicIsPlaying = musicIsPlaying
            self.keepsMusicPlaying = keepsMusicPlaying
            self.hintSeen = hintSeen
            self.isRecording = isRecording
            self.firstRunGatePasses = firstRunGatePasses
        }
    }

    public static func shows(_ conditions: Conditions) -> Bool {
        conditions.nowPaneOnScreen
            && !conditions.itemIsPlaying
            && conditions.musicIsPlaying
            && (conditions.keepsMusicPlaying || !conditions.hintSeen)
            && !conditions.isRecording
            && conditions.firstRunGatePasses
    }

    /// The guided start is not on Now Playing, and it is either done, or never stored on an install that has launched
    /// before (an install from before the guide). A fresh install's first launch never passes.
    public static func firstRunGatePasses(guide: FirstRunGuide, hasEarlierLaunch: Bool) -> Bool {
        guard !guide.showsOnNowPlaying else { return false }
        switch guide.step {
        case .done: return true
        case nil: return hasEarlierLaunch
        case .pick, .listen, .margin: return false
        }
    }
}
