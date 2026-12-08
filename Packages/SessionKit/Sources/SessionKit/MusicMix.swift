import Foundation

/// #4677: Play over music. One remembered switch replaces Settings' "Show Mix", the per-item Mix toggle and the
/// per-item reset. Once a listener turns it on, every play start while another app's music plays keeps that music
/// going, lowered or not as they chose; with no music playing, the item plays alone and keeps the Lock Screen
/// controls. iOS requires none of the old per-episode reset: that was the app's own 2026-09-04 rule
/// (`docs/archive/release-lanes.md:157-159`), which this changes for listeners who opt in.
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

/// How a play start should treat other apps' audio (#4677). Runs before the audio starts for a new item, and when the
/// listener presses Play after any pause. It does not run on the resume after a Margin is recorded or a Margin's voice
/// plays: that restores the mode the item had.
///
/// Mixing starts only from a play start like these, never by itself after an interruption (#6018). #5762 added a
/// watch that, 15 s after another app's audio paused the item, switched to mixing and resumed if that audio still
/// played. iOS can't tell music from speech, so on the owner's phone (build 39, `35abf02`) the item came back over
/// the Claude app reading aloud, twice in one day, and mixing took the Lock Screen and Control Center controls away.
/// `scripts/tests/test_no_automatic_mixing.py` fails if any path other than a play start turns mixing on.
public enum MusicMixDecision: Equatable, Sendable {
    /// The diagnostics event for a play start's decision.
    public static let eventKind = "music.mix"

    /// Play alone: exclusive, with Now Playing and the remote commands.
    case alone
    /// Mix with the music that is playing, lowering it when the listener chose *Music lowered*.
    case overMusic(lowers: Bool)
    /// Leave the mode as it is: a Margin is recording (exclusive by rule) or a friend's Margin is playing (its own
    /// guard keeps the mode until Return to Source).
    case unchanged

    public static func decide(
        keepsMusicPlaying: Bool,
        lowersMusic: Bool,
        otherAudio: InterruptionBackgroundHold.OtherAudio,
        isRecording: Bool,
        isFriendMarginPlaying: Bool
    ) -> MusicMixDecision {
        if isRecording || isFriendMarginPlaying { return .unchanged }
        guard keepsMusicPlaying, otherAudio.isMusic else { return .alone }
        return .overMusic(lowers: lowersMusic)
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

/// When "Play over your music?" shows on Now Playing (#4677): once ever, at a collision. The item is paused on Now
/// Playing while another app's music plays, either because the listener opened it with music on or because they
/// started music while it played. Never during the guided start.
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
            && !conditions.keepsMusicPlaying
            && !conditions.hintSeen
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
