import Foundation

/// The pages Settings can show (#5609). The top level is a short list of groups, each its own page, the way iOS
/// Settings is laid out; Voices and the Import Inbox sit one level further down, inside their group.
public enum SettingsPage: Hashable, Sendable, CaseIterable {
    case listening
    case notesAndFiles
    case connectedApps
    case storage
    case privacy
    case help
    case about
    case developer
    case voices
    case importInbox

    /// The group page a deeper page sits in, or nil for a group page.
    public var parent: SettingsPage? {
        switch self {
        case .voices: .listening
        case .importInbox: .notesAndFiles
        default: nil
        }
    }

    /// The pages from the Settings list down to this one: `[.listening, .voices]` for Voices.
    public var trail: [SettingsPage] {
        (parent.map { $0.trail } ?? []) + [self]
    }
}

/// Pure decisions for the Settings navigation path.
public enum SettingsNavigation {
    /// The path after a request to show `request`.
    ///
    /// No request keeps the current path. A request for the page that is already shown, at the end of its own trail,
    /// keeps it too, so a double tap on "See why" shows one page. Any other request replaces the path with the page's
    /// trail, so Back returns to the page's group and then to the Settings list.
    public static func path(current: [SettingsPage], request: SettingsPage?) -> [SettingsPage] {
        guard let request, current != request.trail else { return current }
        return request.trail
    }
}
