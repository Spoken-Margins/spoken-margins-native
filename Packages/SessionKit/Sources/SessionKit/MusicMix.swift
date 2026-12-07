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
public enum MusicMixDecision: Equatable, Sendable {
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

/// Whether a paused item may come back over the music by itself (#4677). The same conditions are read when the
/// takeover watch starts and again when its window ends, because any of them can change in the 15 seconds between
/// (the audit on #5762: a call answered, the listener opening the app on Now Playing, a written Margin opened).
public enum MusicTakeoverGate {
    public struct Conditions: Equatable, Sendable {
        /// The Play over music switch.
        public var keepsMusicPlaying: Bool
        /// The item already mixes: nothing to take over.
        public var alreadyMixing: Bool
        public var isFriendMarginPlaying: Bool
        public var isPaused: Bool
        /// The listener tapped "Stop the music" on this item.
        public var stoppedHere: Bool
        /// The app is in front on Now Playing: the listener is watching, and Play there plays over the music.
        public var nowPlayingInFront: Bool
        /// A written Margin is open, or the item's resume is deferred to it (#4831).
        public var writtenMarginOpen: Bool
        /// A phone, FaceTime or VoIP call is going on. Its audio reads as "other audio playing" just as music does,
        /// so the item would talk over the call.
        public var isOnACall: Bool

        public init(
            keepsMusicPlaying: Bool, alreadyMixing: Bool, isFriendMarginPlaying: Bool, isPaused: Bool,
            stoppedHere: Bool, nowPlayingInFront: Bool, writtenMarginOpen: Bool, isOnACall: Bool
        ) {
            self.keepsMusicPlaying = keepsMusicPlaying
            self.alreadyMixing = alreadyMixing
            self.isFriendMarginPlaying = isFriendMarginPlaying
            self.isPaused = isPaused
            self.stoppedHere = stoppedHere
            self.nowPlayingInFront = nowPlayingInFront
            self.writtenMarginOpen = writtenMarginOpen
            self.isOnACall = isOnACall
        }
    }

    /// The first condition that stops a takeover, for the diagnostic event, or nil when the item may come back.
    public static func refusal(_ c: Conditions) -> String? {
        if !c.keepsMusicPlaying { return "switch_off" }
        if c.alreadyMixing { return "already_mixing" }
        if c.isFriendMarginPlaying { return "friend_margin" }
        if !c.isPaused { return "not_paused" }
        if c.stoppedHere { return "stopped_here" }
        if c.isOnACall { return "on_a_call" }
        if c.writtenMarginOpen { return "written_margin" }
        if c.nowPlayingInFront { return "now_playing_in_front" }
        return nil
    }

    public static func mayTakeOver(_ c: Conditions) -> Bool { refusal(c) == nil }
}

/// Music started while an item played alone, with Play over music on (#4677). iOS paused the item when the music
/// took the session. The watch looks at the other audio every `pollInterval` from the interruption's `.began`; if
/// music is still playing once `window` has passed (the background hold's own announcement window), the item comes
/// back over the music. A sound that clears sooner (an AirPods announcement) leaves the usual resume to run, and the
/// listener's own Play, Pause or Stop, or iOS reporting the end, cancels the watch.
///
/// "Clear" counts only after music was seen once since `.began`, as in `InterruptionBackgroundHold` (#4412): a music
/// app often starts a moment after our pause.
@MainActor
public final class MusicTakeoverWatch {
    public typealias Schedule = InterruptionBackgroundHold.Schedule

    public enum Outcome: String, Sendable {
        /// Music was still playing at the window's end: the item came back over it.
        case tookOver = "took_over"
        /// The other audio cleared before the window's end.
        case cleared
        /// The window ran out with no music seen.
        case noMusic = "no_music"
        /// The listener acted or iOS reported the end.
        case cancelled
    }

    public static let eventKind = "music.mix"

    private let probe: @MainActor () -> InterruptionBackgroundHold.OtherAudio
    private let now: () -> Date
    private let schedule: Schedule
    private let pollInterval: TimeInterval
    private let window: TimeInterval
    private var generation = 0
    private var startedAt: Date?
    private var sawMusic = false
    private var takeOver: (@MainActor () -> Void)?
    private var finished: (@MainActor (Outcome) -> Void)?

    public private(set) var outcome: Outcome?
    public var isWatching: Bool { startedAt != nil }

    public init(
        probe: @escaping @MainActor () -> InterruptionBackgroundHold.OtherAudio,
        now: @escaping () -> Date = Date.init,
        schedule: @escaping Schedule = InterruptionBackgroundHold.mainQueueSchedule,
        pollInterval: TimeInterval = 0.5,
        window: TimeInterval = 15
    ) {
        self.probe = probe
        self.now = now
        self.schedule = schedule
        self.pollInterval = pollInterval
        self.window = window
    }

    /// The item was paused by an interruption while playing alone. `takeOver` runs once, if music is still playing at
    /// the window's end. `finished` reports every ending, for diagnostics. A second call restarts the watch.
    public func interruptionBegan(
        takeOver: @escaping @MainActor () -> Void,
        finished: (@MainActor (Outcome) -> Void)? = nil
    ) {
        generation += 1
        startedAt = now()
        sawMusic = false
        outcome = nil
        self.takeOver = takeOver
        self.finished = finished
        scheduleCheck(generation: generation)
    }

    /// The listener's own Play, Pause or Stop, a new item, or iOS reporting the end.
    public func cancel() {
        guard isWatching else { return }
        finish(.cancelled)
    }

    private func scheduleCheck(generation: Int) {
        schedule(pollInterval) { [weak self] in self?.check(generation: generation) }
    }

    private func check(generation: Int) {
        guard generation == self.generation, let startedAt else { return }
        let audio = probe()
        if audio.isMusic { sawMusic = true }
        if now().timeIntervalSince(startedAt) >= window {
            if audio.isMusic {
                let takeOver = self.takeOver
                finish(.tookOver)
                takeOver?()
            } else {
                finish(sawMusic ? .cleared : .noMusic)
            }
            return
        }
        if sawMusic, !audio.isMusic {
            finish(.cleared)
            return
        }
        scheduleCheck(generation: generation)
    }

    private func finish(_ ending: Outcome) {
        let finished = self.finished
        startedAt = nil
        takeOver = nil
        self.finished = nil
        outcome = ending
        finished?(ending)
    }
}
