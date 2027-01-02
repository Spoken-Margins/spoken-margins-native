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

/// The listener's Mix choice, kept per item and tied to one play session of that item (#6326). The listener's tap makes
/// it; a tap before the item's session starts waits (`armed`) and applies to that item's next session only. Once a session
/// plays mixed the choice belongs to that session (`session`): it survives pause and resume, and ends when that session
/// ends or any other session starts, so a replay is a new session and starts alone, and Mix never carries over to the next
/// item or the next time (the owner's rule, 2026-09-04, restated 2026-12-08). Other items' waiting taps are not touched by
/// a start or a resume of another item.
public struct PerItemMixChoice: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        /// Tapped before the item has a session: the item's next session starts mixed.
        case armed
        /// That session is starting and its id isn't known yet. `staleSessionId` is the session that was open before it,
        /// which must not be taken for the new one.
        case starting(staleSessionId: String?)
        /// Mixing in this play session.
        case session(String)
    }

    public private(set) var phases: [String: Phase] = [:]

    public init() {}

    /// Mix shows on for this item.
    public func applies(to itemId: String?) -> Bool { itemId.map { phases[$0] != nil } ?? false }

    /// Whether a play start for this item mixes: a new session mixes only on a tap made for it, never on the choice of an
    /// earlier session; Play on the open session keeps what that session chose.
    public func choosesMix(for itemId: String?, isNewSession: Bool) -> Bool {
        guard let itemId, let phase = phases[itemId] else { return false }
        switch phase {
        case .armed, .starting: return true
        case .session: return !isNewSession
        }
    }

    /// The listener's tap on an item that has no live session: it applies to the item's next session.
    public mutating func arm(itemId: String) {
        if phases[itemId] == nil { phases[itemId] = .armed }
    }

    /// The listener's tap on the item whose session is open and now mixing.
    public mutating func bindToLive(itemId: String, sessionId: String) { phases[itemId] = .session(sessionId) }

    public mutating func withdraw(itemId: String) { phases[itemId] = nil }

    public mutating func clear() { phases = [:] }

    /// A new session is starting for `itemId`. Every earlier session's choice ends. A tap waiting for this item becomes
    /// this session's choice when it mixes, and is dropped when mixing couldn't be applied.
    public mutating func began(itemId: String?, mixing: Bool, openSessionId: String?) {
        for (key, phase) in phases {
            switch phase {
            case .session: phases[key] = nil
            case .starting: if key != itemId { phases[key] = nil } // a start that another item's start replaced
            case .armed: break
            }
        }
        guard let itemId, let phase = phases[itemId] else { return }
        switch phase {
        case .armed: phases[itemId] = mixing ? .starting(staleSessionId: openSessionId) : nil
        case .starting: if !mixing { phases[itemId] = nil }
        case .session: phases[itemId] = nil
        }
    }

    /// Play on the open session of `itemId`: a waiting tap for it joins this session, and the item's choice stays with it
    /// when mixing is applied. No other item's choice changes.
    public mutating func resumed(itemId: String?, mixing: Bool, openSessionId: String?) {
        guard let itemId, let phase = phases[itemId] else { return }
        guard mixing else { phases[itemId] = nil; return }
        switch phase {
        case .armed, .starting: phases[itemId] = openSessionId.map(Phase.session) ?? .starting(staleSessionId: nil)
        case .session: break
        }
    }

    /// The open session changed. A starting item's new session takes its choice; a session that is no longer open ends its.
    public mutating func sessionChanged(openItemId: String?, openSessionId: String?) {
        for (key, phase) in phases {
            switch phase {
            case .starting(let stale):
                if key == openItemId, let openSessionId, openSessionId != stale { phases[key] = .session(openSessionId) }
            case .session(let id):
                if id != openSessionId { phases[key] = nil }
            case .armed:
                break
            }
        }
    }
}

/// How a play start treats other apps' audio (#4677, #6018, #6326). Runs before the audio starts for an item, and when
/// the listener presses Play after any pause. It does not run on the resume after a Margin is recorded or a Margin's
/// voice plays: that restores the mode the item had.
///
/// A play start never turns mixing on by itself: the owner's rule is a positive control by the listener, per item
/// (2026-09-04, restated 2026-12-08). It mixes only a session the listener tapped Mix for (`PerItemMixChoice`); every
/// other session starts alone. This is the one place a start decides; the Mix tap only records the choice.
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

/// Whether the app may take the audio route for an item that is only paused (#6326, #7225). Taking it with no mixing
/// options interrupts another app: the owner played Spotify, came back to Spoken Margins with an item paused, and
/// Spotify stopped and Spoken Margins' Now Playing card appeared. Nothing sounding at that instant is not enough: an app
/// that has just interrupted us (dictation, a player starting) may not be sounding yet, and asking for the session
/// back as the item paused could block its first press. So only a paused item that has not played since the app
/// launched takes it, with the app not in the background. The listener's Play takes it for every item, when the play
/// start sets the mixing they chose.
public enum PausedItemRoutePolicy {
    public static func mayTakeRoute(
        itemIsPlaying: Bool, itemHasPlayed: Bool, appIsInBackground: Bool, otherAudioIsPlaying: Bool
    ) -> Bool {
        itemIsPlaying || (!itemHasPlayed && !appIsInBackground && !otherAudioIsPlaying)
    }
}

/// The items seen playing since the app launched, so a pause is told apart from a restored paused item (#7225).
public struct PlayedItemHistory: Equatable, Sendable {
    private var playedItemIds: Set<String> = []

    public init() {}

    /// Whether the item has played, counting what it is doing now.
    public mutating func hasPlayed(itemId: String?, isPlaying: Bool) -> Bool {
        guard let itemId else { return isPlaying }
        if isPlaying { playedItemIds.insert(itemId) }
        return playedItemIds.contains(itemId)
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
