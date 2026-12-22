import Foundation

/// How the Live Activity's Add a Margin starts a Margin (#6454).
///
/// Phone builds start it in place: the button runs an `AudioRecordingIntent` in the app, which is in the background
/// behind the Lock Screen (#3086). That start switches the audio session to `playAndRecord` without `.mixWithOthers`.
/// While the listener has chosen to mix this item over another app's audio, the session is a mixable one, and iOS
/// does not let a background app turn its mixable session into one that interrupts others (the owner's report on
/// TestFlight 38.11: a "double sound" and no Margin, while the in-app Add a Margin works). So while the item mixes,
/// the button opens the app and starts the Margin there, where the start already works.
///
/// Finishing stays in place: a Margin that records already holds a recording session, and stopping it needs no switch.
public enum LiveActivityMarginStartPolicy {
    /// True when the Live Activity's Add a Margin should open the app to start the Margin.
    /// - Parameters:
    ///   - mixesWithOtherAudio: the playing item mixes with other apps' audio, on the listener's own per-item choice.
    ///   - isRecording: a Margin records now, so the button finishes it.
    public static func opensAppToStart(mixesWithOtherAudio: Bool, isRecording: Bool) -> Bool {
        mixesWithOtherAudio && !isRecording
    }
}
