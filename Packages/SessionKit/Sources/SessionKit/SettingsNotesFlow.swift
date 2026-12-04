import Foundation

/// The picture at the top of Settings (#5609): the folders files come **in** from, the app, and the folders Margins
/// go **out** to, each side labeled. The owner's phone showed "Where your Margins go: My notes" with no folder, beside
/// an import folder that nothing labeled as one, so a listener could not tell which way anything went.
public struct SettingsNotesFlow: Equatable, Sendable {
    public struct Folder: Equatable, Sendable {
        public let name: String
        /// Where the folder lives ("Obsidian › Vault"), when known.
        public let location: String?

        public init(name: String, location: String? = nil) {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            self.name = trimmed.isEmpty ? "Folder" : trimmed
            let place = location?.trimmingCharacters(in: .whitespacesAndNewlines)
            // A location that only repeats the name ("Clippings" under "Clippings") says nothing; the Test Desk saw it.
            let repeatsName = place?.compare(self.name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
            self.location = (place?.isEmpty ?? true) || repeatsName ? nil : place
        }
    }

    public static let inLabel = "Files come in from"
    public static let outLabel = "Margins go out to"
    public static let noInFolder = "No folder yet"
    public static let noOutFolder = "No folder yet"

    public let incoming: [Folder]
    public let outgoing: [Folder]
    public let failedImports: Int
    /// The listener-facing reason of each failed share, as the Import Inbox shows it.
    public let failureReasons: [String]

    public init(incoming: [Folder], outgoing: [Folder], failedImports: Int = 0, failureReasons: [String] = []) {
        self.incoming = incoming
        self.outgoing = outgoing
        self.failedImports = max(0, failedImports)
        self.failureReasons = failureReasons
    }

    /// "Clippings", "Clippings +1", or "No folder yet".
    public var inTitle: String { Self.title(incoming, empty: Self.noInFolder) }
    public var outTitle: String { Self.title(outgoing, empty: Self.noOutFolder) }
    /// The first folder's location, or nil.
    public var inDetail: String? { incoming.first?.location }
    public var outDetail: String? { outgoing.first?.location }

    /// "7 shares couldn't be added", or nil when nothing failed.
    public var problemLine: String? {
        guard failedImports > 0 else { return nil }
        return failedImports == 1 ? "1 share couldn't be added" : "\(failedImports) shares couldn't be added"
    }

    /// Why the shares failed, so the card says it without a tap (`ImportInboxReason.headline`).
    public var problemReason: String? { ImportInboxReason.headline(failureReasons) }

    /// One sentence for VoiceOver: what comes in, what goes out, and what failed.
    public var accessibilityLabel: String {
        var parts: [String] = []
        parts.append(incoming.isEmpty ? "No folder brings files in" : "Files come in from \(Self.spoken(incoming))")
        parts.append(outgoing.isEmpty ? "Margins aren't saved to a folder yet" : "Margins go out to \(Self.spoken(outgoing))")
        if let problemLine { parts.append(problemLine + (problemReason.map { ": " + $0 } ?? "")) }
        return parts.map { $0.hasSuffix(".") ? $0 : $0 + "." }.joined(separator: " ")
    }

    private static func title(_ folders: [Folder], empty: String) -> String {
        guard let first = folders.first else { return empty }
        return folders.count == 1 ? first.name : "\(first.name) +\(folders.count - 1)"
    }

    private static func spoken(_ folders: [Folder]) -> String {
        let names = folders.map(\.name)
        switch names.count {
        case 1: return names[0]
        case 2: return "\(names[0]) and \(names[1])"
        default: return names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1]
        }
    }
}
