/// The Settings rows whose explanation sits behind an ⓘ (#5339). Each row shows its control and, for four of them,
/// a short privacy line; the full explanation shows under the row only after the listener taps ⓘ.
public enum SettingsInfoTopic: String, CaseIterable, Sendable {
    case shareDiagnostics
    case shareBeta
    case appVoice
    case mixWithOtherAudio
    case footnotes
    case headphoneDoublePress
    case marginEndPhrase
    case episodeMapPreparation
    case notesFolder
    case listeningSignals

    /// The row's name for VoiceOver: ⓘ reads "More about <rowName>".
    public var rowName: String {
        switch self {
        case .shareDiagnostics: "Share Diagnostics"
        case .shareBeta: "Share beta instructions"
        case .appVoice: "App Voice"
        case .mixWithOtherAudio: "Mix with Other Audio"
        case .footnotes: "Footnotes"
        case .headphoneDoublePress: "Headphone double-press"
        case .marginEndPhrase: "End a Margin by saying \u{201C}stop margin\u{201D}"
        case .episodeMapPreparation: "Prepare Chapters and Scenes Ahead"
        case .notesFolder: "Notes Folder"
        case .listeningSignals: "Export Listening Signals"
        }
    }

    /// What happens to the listener's data, kept in view before they act. Each is a clause of the row's own
    /// explanation, or its plain form, so it makes no new claim.
    public static let privacyLines: [SettingsInfoTopic: String] = [
        .shareDiagnostics: "Stays on this iPhone unless you share it. No Margin text, recordings or audio.",
        .shareBeta: "Nothing from your Library goes with it.",
        .marginEndPhrase: "Heard on this iPhone only.",
        .listeningSignals: "Stays on this device unless you export it.",
    ]

    /// The row's short privacy line, or nil when it has none.
    public var privacyLine: String? { Self.privacyLines[self] }
}

/// Which Settings explanations are open. All are hidden at first; nothing is stored, so a relaunch hides them again.
public struct SettingsInfoDisclosure: Equatable, Sendable {
    private var shown: Set<SettingsInfoTopic> = []

    public init() {}

    public func isShown(_ topic: SettingsInfoTopic) -> Bool { shown.contains(topic) }

    /// Shows the topic's explanation if it is hidden, and hides it if it is shown. Other topics are untouched.
    public mutating func toggle(_ topic: SettingsInfoTopic) {
        if shown.contains(topic) { shown.remove(topic) } else { shown.insert(topic) }
    }
}
