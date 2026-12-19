import Foundation

/// The assistive settings that decide how long what the app shows stays for this listener (#1927, #6577).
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

    /// Whether a banner with a button, and the timed cards (the deleted-item Undo, the clipboard card, the tone-only
    /// Margin card), stay until the listener closes them: VoiceOver or Switch Control is running, as before (#1927).
    public var staysUntilClosed: Bool {
        voiceOver || switchControl
    }

    /// Whether banners and notes that go away on their own get twice their usual time. Also true for the screen or a
    /// selection read aloud on request (Speak Screen needs a two-finger swipe, then the reading has to get to the
    /// banner) and for a pointer moved by AssistiveTouch. Those three report the setting being on, not in use, and
    /// many sighted listeners leave them on, so they lengthen timers but never make anything stay (#6577). Guided
    /// Access is left out: it locks the phone to one app and says nothing about how the listener reads.
    public var needsLongerTimers: Bool {
        staysUntilClosed || speakScreen || speakSelection || assistiveTouch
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
