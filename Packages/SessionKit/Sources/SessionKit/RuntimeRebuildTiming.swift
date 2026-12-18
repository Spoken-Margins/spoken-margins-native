import Foundation

/// How the app moves its playback engine to a new runtime profile, and when.
///
/// A rebuild stops the current session and restores it paused, and it fails while a Margin is being recorded or
/// written. That is right when the listener changed a setting that needs a new engine (a voice, the runtime profile,
/// the Terms). It is wrong when nobody asked: Apple's on-device model becoming ready, or not ready, while the app was
/// away (#6384). That model is optional, so a change in it never interrupts listening or recording.
///
/// Such a change only moves the profile's `ai` capabilities (`limitedToOnDeviceAI`), and the engine reads its profile
/// on every command, so the running engine takes the new profile in place, whatever is playing. Only a profile that
/// differs in more than `ai` needs a new engine; for an availability change that happens when there is no engine
/// yet, and then the rebuild runs only when nothing is under way.
public enum RuntimeRebuildTiming {
    public enum Cause: Equatable, Sendable {
        /// The listener changed a setting that needs a new engine. The caller stops playback on purpose.
        case listenerChangedSetting
        /// Apple's on-device model became ready or stopped being ready on its own.
        case onDeviceModelAvailabilityChanged
    }

    /// What is under way right now. Each of these either plays, records, or holds the item paused to resume it later,
    /// and a rebuild would end it.
    public struct Activity: Equatable, Sendable {
        public var isPlaybackActive: Bool // the item is starting or playing
        public var isRecording: Bool // a spoken Margin is being recorded, or the microphone is being asked for
        public var hasOpenWrittenMargin: Bool // a written Margin is open
        public var isMarginVoicePlaying: Bool // a Margin's voice is loaded over the paused item, which resumes after it
        public var isSkimSummaryPlaying: Bool // a Skim summary plays over the paused item, which resumes after it
        public var hasPendingFriendMargin: Bool // a friend's Margin card waits to be heard at this place in the item

        public init(
            isPlaybackActive: Bool,
            isRecording: Bool,
            hasOpenWrittenMargin: Bool,
            isMarginVoicePlaying: Bool,
            isSkimSummaryPlaying: Bool,
            hasPendingFriendMargin: Bool
        ) {
            self.isPlaybackActive = isPlaybackActive
            self.isRecording = isRecording
            self.hasOpenWrittenMargin = hasOpenWrittenMargin
            self.isMarginVoicePlaying = isMarginVoicePlaying
            self.isSkimSummaryPlaying = isSkimSummaryPlaying
            self.hasPendingFriendMargin = hasPendingFriendMargin
        }

        public var isIdle: Bool {
            !isPlaybackActive && !isRecording && !hasOpenWrittenMargin && !isMarginVoicePlaying
                && !isSkimSummaryPlaying && !hasPendingFriendMargin
        }
    }

    public enum Decision: Equatable, Sendable {
        /// The running engine takes the new profile (`SessionEngine.adoptProfileChangingOnlyAI`); nothing stops.
        case adoptInPlace
        case rebuildNow
        /// Change nothing, not even the stored availability, so the next return to the app reads the change again.
        case waitUntilIdle
    }

    /// - Parameters:
    ///   - current: the running engine's profile, nil when there is no engine.
    ///   - replacement: the profile the change would give a new engine, nil when it can't be loaded.
    public static func decide(
        cause: Cause,
        activity: Activity,
        current: RuntimeCapabilityProfile?,
        replacement: RuntimeCapabilityProfile?
    ) -> Decision {
        switch cause {
        case .listenerChangedSetting:
            return .rebuildNow
        case .onDeviceModelAvailabilityChanged:
            if let current, let replacement, replacement.differsOnlyInAI(from: current) { return .adoptInPlace }
            return activity.isIdle ? .rebuildNow : .waitUntilIdle
        }
    }
}

extension RuntimeCapabilityProfile {
    /// True when this profile matches `other` in everything but its `ai` capabilities (the same profile or not).
    public func differsOnlyInAI(from other: RuntimeCapabilityProfile) -> Bool {
        guard id == other.id, displayName == other.displayName,
              Set(forbiddenCapabilities) == Set(other.forbiddenCapabilities) else { return false }
        var mine = capabilities, theirs = other.capabilities
        mine["ai"] = nil
        theirs["ai"] = nil
        return mine == theirs
    }
}
