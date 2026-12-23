import AppIntents

/// What the listener thinks, when a Shortcut says so in one step (#6854).
enum MarkShortcutStance: String, AppEnum {
    case plain, agree, disagree, question

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Stance"
    static let caseDisplayRepresentations: [MarkShortcutStance: DisplayRepresentation] = [
        .plain: "Just mark it", .agree: "Agree", .disagree: "Disagree", .question: "Question",
    ]
}

/// "Mark This Place", for the Action Button, Back Tap and Shortcuts (#6854). It marks what the app is playing and
/// never opens the app or changes the sound. A LiveActivityIntent so it runs in the app's own process.
struct MarkThisPlaceIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Mark This Place"
    static let description = IntentDescription("Marks the moment playing in Spoken Margins without pausing it.")
    static let openAppWhenRun = false
    static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    @Parameter(title: "Stance", default: .plain)
    var stance: MarkShortcutStance

    func perform() async throws -> some IntentResult {
        let base = Gate2CompactApplicationCommand.markFromShortcut
        let command = stance == .plain ? base : "\(base).\(stance.rawValue)"
        guard Gate2CompactCommandQueue.enqueue(command: command, chapterId: nil) else {
            throw MarkThisPlaceError.unavailable
        }
        return .result()
    }
}

private enum MarkThisPlaceError: Error, CustomLocalizedStringResourceConvertible {
    case unavailable

    var localizedStringResource: LocalizedStringResource { "Spoken Margins couldn't save the mark." }
}
