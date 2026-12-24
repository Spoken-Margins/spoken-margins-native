import Foundation

/// What a notes folder is doing, as Notes & Files and the folder's own page both show it (#5553). One value read by
/// both places, so the row's line and the page's status group can never disagree.
///
/// Precedence: a folder the app can't reach needs access first; then a failed pass needs attention; then a folder the
/// listener paused is paused; otherwise it is delivering.
public enum MarginOutputDestinationState: String, Equatable, Sendable, CaseIterable {
    case delivering
    case paused
    case needsAttention
    case needsAccess

    public init(needsAccess: Bool, isFailure: Bool, isEnabled: Bool) {
        if needsAccess { self = .needsAccess }
        else if isFailure { self = .needsAttention }
        else if !isEnabled { self = .paused }
        else { self = .delivering }
    }

    /// The page's status title.
    public var title: String {
        switch self {
        case .delivering: "Delivering"
        case .paused: "Paused"
        case .needsAttention: "Needs attention"
        case .needsAccess: "Needs folder access"
        }
    }

    /// A grown folder (#6356): a notes folder missing in Files needs attention, as a failed pass does.
    public init(needsAccess: Bool, isFailure: Bool, folderMissing: Bool, isEnabled: Bool) {
        self.init(needsAccess: needsAccess, isFailure: isFailure || folderMissing, isEnabled: isEnabled)
    }

    /// Whether the row and the page draw this state as a problem (ochre with a symbol, never colour alone).
    public var isProblem: Bool { self != .delivering }

    /// The page's two status buttons, the filled one first. A paused folder can always be started (a failed test
    /// note on a paused folder reads "Needs attention", and its second button is then Start Delivery, not a Pause
    /// that would do nothing); a lost folder that is paused can't be, until it is reselected.
    public func actions(isEnabled: Bool) -> [MarginOutputDestinationAction] {
        switch self {
        case .delivering: [.sendTestNote, .pause]
        case .needsAttention: [.tryAgain, isEnabled ? .pause : .startDelivery]
        case .paused: [.startDelivery, .sendTestNote]
        case .needsAccess: isEnabled ? [.reselectFolder, .pause] : [.reselectFolder]
        }
    }
}

/// One button in a notes folder page's status group (#5553).
public enum MarginOutputDestinationAction: String, Equatable, Sendable {
    case sendTestNote, pause, startDelivery, tryAgain, reselectFolder

    public var title: String {
        switch self {
        case .sendTestNote: "Send Test Note"
        case .pause: "Pause"
        case .startDelivery: "Start Delivery"
        case .tryAgain: "Try Again"
        case .reselectFolder: "Reselect Folder"
        }
    }

    /// Filled: what this state needs now. Pause and Send Test Note are never filled.
    public var isFilled: Bool { self == .startDelivery || self == .tryAgain || self == .reselectFolder }
}

/// The words of one notes-folder row on Notes & Files (#5553): the line under its name, and what VoiceOver reads.
///
/// The line names the Obsidian state on every row, so the word an Obsidian user scans for is on the path to the
/// switches. The normal case ("All Margins", "Delivering") and the folder's own name are left out.
public struct MarginOutputDestinationRowWords: Equatable, Sendable {
    /// The part drawn in ochre with its symbol, when the folder isn't delivering; nil while delivering.
    public let stateWord: String?
    /// The parts after the state word, drawn in the secondary colour.
    public let rest: [String]
    /// The VoiceOver label: the folder's name.
    public let label: String

    public static let separator = " · "
    /// The same for every state: where the row leads.
    public static let hint = "Opens delivery, Obsidian links and what each note holds."
    public static let identifier = "settings.marginOutput.destination"

    /// `notesFolder` and `shape` lead the parts on a grown folder's row (#6356): where its notes go ("Spoken Margins")
    /// and how they arrive ("A note per source"), nil when not chosen. Older rows pass neither and read as before.
    public init(
        name: String, state: MarginOutputDestinationState, failureMessage: String? = nil,
        scope: MarginOutputDestination.Scope, linksNotes: Bool, notesFolder: String? = nil, shape: String? = nil
    ) {
        label = name
        switch state {
        case .needsAccess:
            stateWord = state.title
            rest = []
        case .needsAttention:
            // The reason in place of the parts: it is what the listener needs to know.
            stateWord = failureMessage.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
                ?? state.title
            rest = []
        case .paused, .delivering:
            stateWord = state == .paused ? state.title : nil
            var parts: [String] = [notesFolder, shape].compactMap { part in
                part.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
            }
            if scope == .starred { parts.append("Starred only") }
            parts.append(linksNotes ? "Obsidian links on" : "Obsidian links off")
            rest = parts
        }
    }

    /// A folder set up through "Grow your notes" (#6356), in the same words as the older rows: its notes folder, its
    /// shape, then the Obsidian word. A notes folder that went missing in Files needs attention and says which folder
    /// ("Can't find Spoken Margins"); its page's card says what to do.
    public init(
        grownName name: String, state: MarginOutputDestinationState, failureMessage: String? = nil,
        notesFolder: String, shape: String?, linksNotes: Bool, folderMissing: Bool
    ) {
        let missing = folderMissing && state == .needsAttention
        self.init(
            name: name, state: state, failureMessage: missing ? OlderFolderCardWords.missingTitle(notesFolder) : failureMessage,
            scope: .all, linksNotes: linksNotes, notesFolder: notesFolder, shape: shape)
    }

    /// The line as drawn, parts joined by " · ".
    public var line: String { ([stateWord].compactMap { $0 } + rest).joined(separator: Self.separator) }

    /// The VoiceOver value: the line, with " · " read as ", ".
    public var value: String { ([stateWord].compactMap { $0 } + rest).joined(separator: ", ") }
}
