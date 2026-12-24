import Foundation

/// What a headphone double-press does while nothing is recording (#2031). Stored as a raw string in
/// UserDefaults under `storageKey`, never in the database, so older builds are unaffected. Add a Margin is
/// opt-in (owner, 2026-10-30, #2957): a missing or unreadable value means skip forward, and only a stored
/// `addMargin` turns it on. With the microphone open the headset is in call mode and a press is its mute. A press
/// ends a recording (owner, 2026-11-07, #3650): a double press that arrives as next track ends it here, and a press
/// that arrives as an input mute change ends it through `HeadphoneMuteGestureDetector`. Whether iOS delivers either is
/// unverified until a device log shows it, so Settings still names the other ways to end one.
public enum HeadphoneDoublePressAction: String, CaseIterable, Equatable, Sendable {
    case addMargin
    case skipForward
    /// A silent mark (#6854). A build that predates it reads this value as skip forward.
    case markPlace

    public static let storageKey = "headphoneDoublePressAction"
    public static let `default`: HeadphoneDoublePressAction = .skipForward

    public init(storedValue: String?) {
        self = storedValue.flatMap(HeadphoneDoublePressAction.init(rawValue:)) ?? .default
    }

    /// The setting as an on/off switch, for "Without the screen" (#5877): on adds a Margin, off skips forward. It is
    /// the same stored value Settings' picker writes, shown as one control in a second place.
    public init(addsMargin: Bool) {
        self = addsMargin ? .addMargin : .skipForward
    }

    public var addsMargin: Bool { self == .addMargin }

    /// Whether the double-press is ours, so the next-track command has to stay enabled.
    public var takesNextTrack: Bool { self != .skipForward }
}

/// Which remote signal arrived. A headphone double-press is the system "next track" command; the Lock
/// Screen and on-screen skip arrow are "skip forward". `CompactControlCommand` is persisted in snapshots
/// that shipped builds read, so the distinction is carried here and in the command origin instead.
public enum HeadphoneRemoteSignal: Equatable, Sendable {
    case nextTrack
    case skipForward
    case other

    /// Appended to the origin of a command that came from the next-track remote command.
    public static let nextTrackOriginSuffix = "_next_track"

    public init(origin: String) {
        self = origin.hasSuffix(Self.nextTrackOriginSuffix) ? .nextTrack : .skipForward
    }
}

public enum HeadphoneDoublePressDecision: Equatable, Sendable {
    /// Start a Margin the way the on-screen Add a Margin does.
    case startMargin
    /// End and save the Margin that is recording.
    case endMargin
    /// Mark the place and leave the sound alone.
    case markPlace
    case skipForward
    /// Not ours: handle the command as before.
    case passThrough
}

public enum HeadphoneDoublePressPolicy {
    public static func decide(
        signal: HeadphoneRemoteSignal,
        setting: HeadphoneDoublePressAction,
        isRecording: Bool
    ) -> HeadphoneDoublePressDecision {
        switch signal {
        case .other:
            return .passThrough
        case .skipForward:
            return isRecording ? .endMargin : .skipForward
        case .nextTrack:
            if isRecording { return .endMargin }
            switch setting {
            case .addMargin: return .startMargin
            case .skipForward: return .skipForward
            case .markPlace: return .markPlace
            }
        }
    }
}
