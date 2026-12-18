import Foundation

/// When the app may rebuild its playback engine for a new runtime profile.
///
/// A rebuild stops the current session and restores it paused, and it fails while a Margin is being recorded or
/// written. That is right when the listener changed a setting that needs a new engine (a voice, the runtime profile,
/// the Terms). It is wrong when nobody asked: Apple's on-device model becoming ready, or not ready, while the app was
/// away. That model is optional, so a change in it never interrupts listening or recording; the rebuild waits until
/// nothing is playing or recording, and the caller asks again later.
public enum RuntimeRebuildTiming {
    public enum Cause: Equatable, Sendable {
        /// The listener changed a setting that needs a new engine. The caller stops playback on purpose.
        case listenerChangedSetting
        /// Apple's on-device model became ready or stopped being ready on its own.
        case onDeviceModelAvailabilityChanged
    }

    /// What is under way right now.
    public struct Activity: Equatable, Sendable {
        public var isPlaybackActive: Bool // the item is starting or playing
        public var isRecording: Bool // a spoken Margin is being recorded
        public var hasOpenWrittenMargin: Bool // a written Margin is open
        public var isMarginVoicePlaying: Bool // a Margin's voice plays over the paused item, which resumes after it

        public init(isPlaybackActive: Bool, isRecording: Bool, hasOpenWrittenMargin: Bool, isMarginVoicePlaying: Bool) {
            self.isPlaybackActive = isPlaybackActive
            self.isRecording = isRecording
            self.hasOpenWrittenMargin = hasOpenWrittenMargin
            self.isMarginVoicePlaying = isMarginVoicePlaying
        }

        public var isIdle: Bool {
            !isPlaybackActive && !isRecording && !hasOpenWrittenMargin && !isMarginVoicePlaying
        }
    }

    public enum Decision: Equatable, Sendable {
        case rebuildNow
        /// Leave the engine as it is; the caller records nothing new and asks again on its next check.
        case waitUntilIdle
    }

    public static func decide(cause: Cause, activity: Activity) -> Decision {
        switch cause {
        case .listenerChangedSetting:
            return .rebuildNow
        case .onDeviceModelAvailabilityChanged:
            return activity.isIdle ? .rebuildNow : .waitUntilIdle
        }
    }
}
