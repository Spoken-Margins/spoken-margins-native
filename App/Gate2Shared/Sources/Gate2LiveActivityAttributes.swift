import Foundation

/// Skim's destination as the playback screen and the Lock Screen both say it (#115).
public enum SkimDestinationLabel {
    /// "18:42", or "1:05:09" past an hour.
    public static func time(_ destinationMs: Int) -> String {
        let seconds = max(0, destinationMs / 1_000)
        return seconds >= 3600
            ? String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
            : String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    /// The playback screen's button title: "Skim to 18:42" / "Back to 12:05".
    public static func title(destinationMs: Int?, backward: Bool) -> String {
        guard let destinationMs else { return backward ? "Skim Back" : "Skim Forward" }
        return (backward ? "Back to " : "Skim to ") + time(destinationMs)
    }

    /// What VoiceOver reads for a Lock Screen Skim button.
    public static func accessibilityLabel(destinationMs: Int?, backward: Bool) -> String {
        guard let destinationMs else {
            return backward ? "Skim back" : "Skim forward"
        }
        return (backward ? "Skim back to " : "Skim forward to ") + time(destinationMs)
    }
}

/// What VoiceOver reads for the Live Activity's controls and state images (#1913). The widget asked
/// each button for a label and fell back to its command string, so VoiceOver said "skipBack".
public enum Gate2LiveActivityAccessibility {
    /// The commands the transport row draws as buttons, in the order they appear.
    public static let transportCommands = [
        "skimBackward", "skipBack", "togglePlayPause", "skipForward", "skimForward",
    ]

    /// One label per transport command. Skim's own label names its destination and is passed by the
    /// caller; the entries here are the fallback when it has no destination.
    public static let transportLabels: [String: String] = [
        "skimBackward": SkimDestinationLabel.accessibilityLabel(destinationMs: nil, backward: true),
        "skipBack": "Back 15 seconds",
        "togglePlayPause": "Play or pause",
        "skipForward": "Forward 15 seconds",
        "skimForward": SkimDestinationLabel.accessibilityLabel(destinationMs: nil, backward: false),
    ]

    /// The label for a transport button. A command with no entry reads as spaced words, never as
    /// the raw camelCase string.
    public static func label(forCommand command: String) -> String {
        transportLabels[command] ?? spacedWords(command)
    }

    /// The play/pause button names the action it will take, not the state.
    public static func playPauseLabel(isPlaying: Bool) -> String {
        isPlaying ? "Pause" : "Play"
    }

    public static let playSharedMargin = "Play shared Margin"
    public static let skipSharedMargin = "Skip shared Margin"
    public static let listenToSharedMargin = "Listen to shared Margin"
    public static let dismissSharedMargin = "Dismiss shared Margin"
    public static let sharedMarginIcon = "New shared Margin"

    /// "skipBack" becomes "skip back".
    static func spacedWords(_ camelCase: String) -> String {
        var words = ""
        for character in camelCase {
            if character.isUppercase, !words.isEmpty { words.append(" ") }
            words.append(contentsOf: String(character).lowercased())
        }
        return words
    }
}

/// Whether the microphone is really taking in sound while a spoken Margin records (#937). The Live
/// Activity says "REC" only for `capturing`.
public enum Gate2LiveActivityMicrophone: String, Codable, Hashable, Sendable {
    case capturing
    case starting
    case stopped
}

#if canImport(ActivityKit)
import ActivityKit

public enum Gate2LiveActivityNavigationKind: String, Codable, Hashable, Sendable {
    case sourceChapter = "source_chapter"
    case sharedMargin = "shared_margin"
}

public struct Gate2LiveActivityAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable, Sendable {
        public var title: String
        public var chapterTitle: String
        public var nextChapterTitle: String?
        public var nextChapterId: String?
        public var nextNavigationKind: Gate2LiveActivityNavigationKind?
        public var status: String
        public var phase: String
        public var progressPercent: Int
        public var isRecording: Bool
        /// Meaningful only while `isRecording`. Older payloads decode as `capturing`.
        public var microphone: Gate2LiveActivityMicrophone
        public var availableCommands: [String]
        public var sharedMarginSenderLabel: String?
        /// Where the Skim buttons land (#115); nil when that Skim isn't offered.
        public var skimForwardDestinationMs: Int?
        public var skimBackwardDestinationMs: Int?
        /// The mic opens the app to start a Margin instead of starting it on the Lock Screen: the item mixes with
        /// other apps' audio, and a background start can't take that session (#6454). Older payloads decode as false.
        public var marginStartOpensApp: Bool
        /// The bookmark under the microphone (#6854). The three mark fields decode as absent in older payloads.
        public var offersMark: Bool
        /// Agree, Disagree, Question and Close stand where the header is.
        public var picksMarkStance: Bool
        /// Shown for a moment where the state word is: the stance just chosen, or that the save failed.
        public var markWord: String?

        private enum CodingKeys: String, CodingKey {
            case title
            case chapterTitle
            case nextChapterTitle
            case nextChapterId
            case nextNavigationKind
            case status
            case phase
            case progressPercent
            case isRecording
            case microphone
            case availableCommands
            case sharedMarginSenderLabel
            case skimForwardDestinationMs
            case skimBackwardDestinationMs
            case marginStartOpensApp
            case offersMark
            case picksMarkStance
            case markWord
        }

        public init(
            title: String,
            chapterTitle: String,
            nextChapterTitle: String? = nil,
            nextChapterId: String? = nil,
            nextNavigationKind: Gate2LiveActivityNavigationKind? = nil,
            status: String,
            phase: String,
            progressPercent: Int,
            isRecording: Bool,
            microphone: Gate2LiveActivityMicrophone = .capturing,
            availableCommands: [String] = [],
            sharedMarginSenderLabel: String? = nil,
            skimForwardDestinationMs: Int? = nil,
            skimBackwardDestinationMs: Int? = nil,
            marginStartOpensApp: Bool = false,
            offersMark: Bool = false,
            picksMarkStance: Bool = false,
            markWord: String? = nil
        ) {
            self.title = title
            self.chapterTitle = chapterTitle
            self.nextChapterTitle = nextChapterTitle
            self.nextChapterId = nextChapterId
            self.nextNavigationKind = nextNavigationKind
            self.status = status
            self.phase = phase
            self.progressPercent = progressPercent
            self.isRecording = isRecording
            self.microphone = microphone
            self.availableCommands = availableCommands
            self.sharedMarginSenderLabel = sharedMarginSenderLabel
            self.skimForwardDestinationMs = skimForwardDestinationMs
            self.skimBackwardDestinationMs = skimBackwardDestinationMs
            self.marginStartOpensApp = marginStartOpensApp
            self.offersMark = offersMark
            self.picksMarkStance = picksMarkStance
            self.markWord = markWord
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            title = try container.decode(String.self, forKey: .title)
            chapterTitle = try container.decode(String.self, forKey: .chapterTitle)
            nextChapterTitle = try container.decodeIfPresent(String.self, forKey: .nextChapterTitle)
            nextChapterId = try container.decodeIfPresent(String.self, forKey: .nextChapterId)
            nextNavigationKind = try container.decodeIfPresent(Gate2LiveActivityNavigationKind.self, forKey: .nextNavigationKind)
            status = try container.decode(String.self, forKey: .status)
            phase = try container.decode(String.self, forKey: .phase)
            progressPercent = try container.decode(Int.self, forKey: .progressPercent)
            isRecording = try container.decode(Bool.self, forKey: .isRecording)
            microphone = try container.decodeIfPresent(Gate2LiveActivityMicrophone.self, forKey: .microphone) ?? .capturing
            availableCommands = try container.decodeIfPresent([String].self, forKey: .availableCommands) ?? []
            sharedMarginSenderLabel = try container.decodeIfPresent(String.self, forKey: .sharedMarginSenderLabel)
            skimForwardDestinationMs = try container.decodeIfPresent(Int.self, forKey: .skimForwardDestinationMs)
            skimBackwardDestinationMs = try container.decodeIfPresent(Int.self, forKey: .skimBackwardDestinationMs)
            marginStartOpensApp = try container.decodeIfPresent(Bool.self, forKey: .marginStartOpensApp) ?? false
            offersMark = try container.decodeIfPresent(Bool.self, forKey: .offersMark) ?? false
            picksMarkStance = try container.decodeIfPresent(Bool.self, forKey: .picksMarkStance) ?? false
            markWord = try container.decodeIfPresent(String.self, forKey: .markWord)
        }
    }

    public var sessionId: String

    public init(sessionId: String) {
        self.sessionId = sessionId
    }
}

public extension Gate2LiveActivityAttributes.ContentState {
    /// A start the engine has accepted but not yet confirmed: the stream is still opening or the
    /// voice is still rendering. The card says "Loading", not "Playing" (#943). The status strings
    /// are `PlaybackStatus` raw values.
    var isLoadingAudio: Bool { status == "starting" && !isRecording }

    /// Audio is confirmed to be running.
    var isAudioRunning: Bool { status == "playing" }
}
#endif
