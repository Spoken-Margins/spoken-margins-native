import Foundation

/// One tag or note link on a Margin (#6062), spelled as the vault had it when it was picked.
public struct VaultPick: Codable, Equatable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        case tag
        case note
    }

    public var kind: Kind
    /// Exactly what the note gets: `#reading/ai`, `[[Scaling laws]]` or `[[Folder/Stem|Alias]]`.
    public var text: String
    /// What the app shows: no `#`, no brackets.
    public var name: String
    /// The vaults that have it. It is written only into folders in one of them.
    public var vaultKeys: [String]

    public init(kind: Kind, text: String, name: String, vaultKeys: [String]) {
        self.kind = kind
        self.text = text
        self.name = name
        self.vaultKeys = vaultKeys
    }

    /// Two spellings that differ only in case are the same pick.
    public var id: String { kind.rawValue + ":" + text.lowercased() }
}

/// Every Margin's tags and links, and the phone's suggestions, by session-scoped Margin id.
/// Kept in `MarginVaultTags.json`: never in SQLite or a packet. It is backed up with the phone, unlike the saved vocabulary:
/// without it a restored phone would take the tags out of the listener's notes.
public struct MarginVaultTags: Codable, Equatable, Sendable {
    public enum Suggestion: String, Codable, Sendable {
        /// Offered and not answered.
        case open
        case taken
        /// The phone found none, or the listener said "Not these". Never asked again.
        case none
    }

    public struct Entry: Codable, Equatable, Sendable {
        public var picks: [VaultPick] = []
        public var suggestions: [VaultPick] = []
        /// Nil until the phone was asked about this Margin.
        public var state: Suggestion?

        public init() {}
    }

    public enum ChipState: Equatable, Sendable {
        case tagged([VaultPick])
        case suggested([VaultPick])
        case none
    }

    public var margins: [String: Entry] = [:]

    public init() {}

    public func chipState(_ marginID: String) -> ChipState {
        guard let entry = margins[marginID] else { return .none }
        if !entry.picks.isEmpty { return .tagged(entry.picks) }
        if entry.state == .open, !entry.suggestions.isEmpty { return .suggested(entry.suggestions) }
        return .none
    }

    public func picks(_ marginID: String) -> [VaultPick] { margins[marginID]?.picks ?? [] }

    public func neverAsked(_ marginID: String) -> Bool { margins[marginID]?.state == nil }

    public mutating func add(_ picks: [VaultPick], to marginID: String) {
        var entry = margins[marginID] ?? Entry()
        for pick in picks where !entry.picks.contains(where: { $0.id == pick.id }) { entry.picks.append(pick) }
        if entry.state == .open { entry.state = .taken }
        margins[marginID] = entry
    }

    public mutating func remove(_ pickID: String, from marginID: String) {
        margins[marginID]?.picks.removeAll { $0.id == pickID }
    }

    public mutating func notThese(_ marginID: String) {
        var entry = margins[marginID] ?? Entry()
        entry.state = Suggestion.none
        entry.suggestions = []
        margins[marginID] = entry
    }

    /// The phone's answer. One that comes back after the listener picked or was already answered changes nothing.
    public mutating func record(suggestions: [VaultPick], for marginID: String) {
        var entry = margins[marginID] ?? Entry()
        guard entry.state == nil else { return }
        entry.suggestions = suggestions
        entry.state = suggestions.isEmpty ? Suggestion.none : .open
        margins[marginID] = entry
    }

    public mutating func restore(_ entry: Entry?, for marginID: String) { margins[marginID] = entry }

    /// The picks the listener made most, for the candidates the model is given.
    public func mostPicked(limit: Int) -> [VaultPick] {
        var counts: [String: (pick: VaultPick, count: Int)] = [:]
        for entry in margins.values {
            for pick in entry.picks { counts[pick.id] = (pick, (counts[pick.id]?.count ?? 0) + 1) }
        }
        return counts.values.sorted { $0.count != $1.count ? $0.count > $1.count : $0.pick.id < $1.pick.id }
            .prefix(limit).map(\.pick)
    }

    /// Each Margin's tags line for a folder in the vault `folderKey`: its picks from that vault, in the order picked.
    public func lines(folderKey: String) -> [String: String] {
        var lines: [String: String] = [:]
        for (id, entry) in margins {
            let texts = entry.picks.filter { pick in
                pick.vaultKeys.contains { VaultVocabulary.related($0, folderKey) }
            }.map(\.text)
            if !texts.isEmpty { lines[id] = texts.joined(separator: " ") }
        }
        return lines
    }
}

/// `MarginVaultTags.json`, owned by one actor: the app's tag controls change it, and delivery reads it.
public actor MarginVaultTagsStore {
    private struct Contents: Codable {
        var version = 1
        var margins: [String: MarginVaultTags.Entry]
    }

    public let fileURL: URL
    private var cached: MarginVaultTags?

    public init(fileURL: URL) { self.fileURL = fileURL }

    public static func defaultFileURL() throws -> URL {
        try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("SpokenMargins/MarginVaultTags.json")
    }

    /// Throws when a file is there and can't be read: delivery then writes nothing, rather than take the tags out of
    /// the listener's notes, and nothing is saved over it.
    public func load() throws -> MarginVaultTags {
        if let cached { return cached }
        var loaded = MarginVaultTags()
        if FileManager.default.fileExists(atPath: fileURL.path) {
            loaded.margins = try JSONDecoder().decode(Contents.self, from: Data(contentsOf: fileURL)).margins
        }
        cached = loaded
        return loaded
    }

    @discardableResult
    public func update(_ change: @Sendable (inout MarginVaultTags) -> Void) throws -> MarginVaultTags {
        var next = try load()
        let before = next
        change(&next)
        guard next != before else { return next }
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(Contents(margins: next.margins)).write(to: fileURL, options: .atomic)
        cached = next
        return next
    }
}
