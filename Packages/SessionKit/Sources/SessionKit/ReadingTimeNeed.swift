import Foundation

/// The assistive settings that decide whether this listener needs more time to read what the app shows (#1927, #6577).
/// The app reads them from UIAccessibility and passes them in as plain values, so the decision is host-tested here
/// and builds on Linux.
public struct AssistiveReadingSettings: Equatable, Sendable {
    public var voiceOver: Bool
    public var switchControl: Bool
    public var speakScreen: Bool
    public var speakSelection: Bool
    public var assistiveTouch: Bool

    public init(
        voiceOver: Bool = false,
        switchControl: Bool = false,
        speakScreen: Bool = false,
        speakSelection: Bool = false,
        assistiveTouch: Bool = false
    ) {
        self.voiceOver = voiceOver
        self.switchControl = switchControl
        self.speakScreen = speakScreen
        self.speakSelection = speakSelection
        self.assistiveTouch = assistiveTouch
    }

    /// Whether a banner or timed card should give this listener more time, the way it does for VoiceOver.
    ///
    /// Each setting here means the listener reaches what is on screen slowly or by ear: a screen reader, a switch,
    /// the screen or a selection read aloud on request (Speak Screen needs a two-finger swipe, then the reading has
    /// to get to the banner), or a pointer moved by AssistiveTouch. Guided Access is left out: it locks the phone to
    /// one app and says nothing about how the listener reads.
    public var needsMoreTimeToRead: Bool {
        voiceOver || switchControl || speakScreen || speakSelection || assistiveTouch
    }
}

/// How long a note that goes away on its own stays on screen (#6577). A listener who needs more time to read gets
/// twice the usual time, as a banner without a button does (`FeedbackBannerPolicy`). For notes with no close button,
/// which must not stay forever.
public enum ReadingTime {
    public static func seconds(usual: Double, needsMoreTimeToRead: Bool) -> Double {
        needsMoreTimeToRead ? usual * 2 : usual
    }
}
