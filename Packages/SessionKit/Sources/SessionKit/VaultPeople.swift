import Foundation
#if canImport(NaturalLanguage)
import NaturalLanguage
#endif

/// A name found in a Margin's own words (#4727): a person or an organization. Places are not linked.
public struct VaultName: Hashable, Sendable {
    public enum Kind: String, Sendable { case person, organization }
    public var text: String
    public var kind: Kind
    public init(_ text: String, _ kind: Kind) { self.text = text; self.kind = kind }
}

/// Finds names in a Margin's words, in the order they appear.
public protocol VaultNameFinding: Sendable {
    func names(in text: String) -> [VaultName]
}

/// Apple's on-device name tagger (`NLTagger`, `.nameType` with `.joinNames`), keeping personal and organization names
/// only. Nothing leaves the device. Where the framework doesn't exist (the Linux host tests) it finds nothing.
public struct OnDeviceNameFinder: VaultNameFinding {
    public init() {}

    public func names(in text: String) -> [VaultName] {
        #if canImport(NaturalLanguage)
        let tagger = NLTagger(tagSchemes: [.nameType])
        tagger.string = text
        var found: [VaultName] = []
        tagger.enumerateTags(
            in: text.startIndex..<text.endIndex, unit: .word, scheme: .nameType,
            options: [.omitWhitespace, .omitPunctuation, .joinNames]
        ) { tag, range in
            switch tag {
            case .personalName?: found.append(VaultName(String(text[range]), .person))
            case .organizationName?: found.append(VaultName(String(text[range]), .organization))
            default: break
            }
            return true
        }
        return found
        #else
        return []
        #endif
    }
}

/// The people and organizations mentioned across a Library's Margins, with spellings merged (#4727).
///
/// Rules, from the prototype on the owner's own export:
/// - A name is kept only with at least two letters and a capital first letter; a possessive `’s` is dropped.
/// - People only: spellings one letter apart (two for names of ten letters or more, Levenshtein, ignoring case and
///   accents, both at least five letters) join the more-used spelling; a single first or last name joins the one full
///   name that has it, and stays apart when two full names have it.
/// - Organizations join only on an exact match, so "Paris" never joins "The Paris Review".
/// - A name's count is the number of Margins that mention any of its spellings.
public struct VaultPeople: Equatable, Sendable {
    public struct Entry: Equatable, Sendable {
        public var name: String
        public var kind: VaultName.Kind
        /// The other spellings, most used first.
        public var aliases: [String]
        public var marginCount: Int

        /// Which of two entries goes first, and wins when both point at one note (a name tagged as a person in some
        /// Margins and an organization in others, #5502): more Margins first, then the person, then by name. Never
        /// dictionary order.
        public static func precedes(_ a: Entry, _ b: Entry) -> Bool {
            if a.marginCount != b.marginCount { return a.marginCount > b.marginCount }
            if a.kind != b.kind { return a.kind == .person }
            return a.name < b.name
        }
    }

    public static let minimumMargins = 3

    public private(set) var entries: [Entry] = []
    /// `kind:matchKey(spelling)` → index into `entries`.
    private var lookup: [String: Int] = [:]

    public init() {}

    /// A name as the rules keep it, or nil.
    public static func cleaned(_ raw: String) -> String? {
        var name = raw.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        for suffix in ["’s", "'s", "’S", "'S"] where name.hasSuffix(suffix) { name = String(name.dropLast(suffix.count)) }
        name = VaultNoteNames.stem(name)
        guard let first = name.first, first.isUppercase, name.filter(\.isLetter).count >= 2 else { return nil }
        return name
    }

    /// `mentions` holds, for each Margin, the names found in its words.
    public static func build(mentions: [[VaultName]]) -> VaultPeople {
        struct Group { var kind: VaultName.Kind; var spellings: [String: Set<Int>]; var margins: Set<Int> }
        var groups: [String: Group] = [:]
        for (margin, names) in mentions.enumerated() {
            for raw in names {
                guard let name = cleaned(raw.text) else { continue }
                let key = raw.kind.rawValue + ":" + VaultNoteNames.matchKey(name)
                groups[key, default: Group(kind: raw.kind, spellings: [:], margins: [])].spellings[name, default: []].insert(margin)
                groups[key]!.margins.insert(margin)
            }
        }
        func display(_ group: Group) -> String {
            group.spellings.max { a, b in a.value.count != b.value.count ? a.value.count < b.value.count : a.key > b.key }!.key
        }
        // Most used first; the name breaks a tie so the result never depends on dictionary order.
        let ordered = groups.values.sorted { a, b in
            if a.margins.count != b.margins.count { return a.margins.count > b.margins.count }
            if display(a) != display(b) { return display(a) < display(b) }
            return a.kind == .person && b.kind != .person
        }
        var merged: [Group] = []
        for group in ordered {
            if group.kind == .person, let target = merged.firstIndex(where: { $0.kind == .person && closeSpelling(display($0), display(group)) }) {
                merged[target].spellings.merge(group.spellings) { $0.union($1) }
                merged[target].margins.formUnion(group.margins)
            } else {
                merged.append(group)
            }
        }
        // A single first or last name joins the one full name that has it.
        var singles: [Int] = []
        for (index, group) in merged.enumerated() where group.kind == .person && !display(group).contains(" ") { singles.append(index) }
        var absorbed: Set<Int> = []
        for single in singles {
            let key = VaultNoteNames.matchKey(display(merged[single]))
            let fulls = merged.indices.filter { index in
                guard index != single, !absorbed.contains(index), merged[index].kind == .person else { return false }
                let tokens = display(merged[index]).split(separator: " ").map { VaultNoteNames.matchKey(String($0)) }
                return tokens.count > 1 && (tokens.first == key || tokens.last == key)
            }
            guard fulls.count == 1 else { continue }
            merged[fulls[0]].spellings.merge(merged[single].spellings) { $0.union($1) }
            merged[fulls[0]].margins.formUnion(merged[single].margins)
            absorbed.insert(single)
        }
        var people = VaultPeople()
        let kept = merged.indices.filter { !absorbed.contains($0) }.map { merged[$0] }
        // A full name keeps its own spelling as the note's name, even when the short form is said more often.
        func canonical(_ group: Group) -> String {
            let full = group.spellings.filter { $0.key.contains(" ") }
            let pool = group.kind == .person && !full.isEmpty ? full : group.spellings
            return pool.max { a, b in a.value.count != b.value.count ? a.value.count < b.value.count : a.key > b.key }!.key
        }
        for group in kept.sorted(by: { a, b in
            Entry.precedes(
                Entry(name: canonical(a), kind: a.kind, aliases: [], marginCount: a.margins.count),
                Entry(name: canonical(b), kind: b.kind, aliases: [], marginCount: b.margins.count)
            )
        }) {
            let name = canonical(group)
            let aliases = group.spellings.filter { $0.key != name }
                .sorted { a, b in a.value.count != b.value.count ? a.value.count > b.value.count : a.key < b.key }.map(\.key)
            let index = people.entries.count
            people.entries.append(Entry(name: name, kind: group.kind, aliases: aliases, marginCount: group.margins.count))
            for spelling in group.spellings.keys { people.lookup[group.kind.rawValue + ":" + VaultNoteNames.matchKey(spelling)] = index }
        }
        return people
    }

    /// The merged entry a found name belongs to, if any.
    public func entry(for name: VaultName) -> Entry? {
        guard let cleaned = Self.cleaned(name.text), let index = lookup[name.kind.rawValue + ":" + VaultNoteNames.matchKey(cleaned)] else { return nil }
        return entries[index]
    }

    /// Names mentioned in at least `minimum` Margins: the ones that get a note when the listener asks for person notes.
    public func noteworthy(minimum: Int = minimumMargins) -> [Entry] {
        entries.filter { $0.marginCount >= minimum }
    }

    static func closeSpelling(_ a: String, _ b: String) -> Bool {
        let x = Array(VaultNoteNames.matchKey(a)), y = Array(VaultNoteNames.matchKey(b))
        guard x != y, min(x.count, y.count) >= 5 else { return false }
        let allowed = max(x.count, y.count) >= 10 ? 2 : 1
        guard abs(x.count - y.count) <= allowed else { return false }
        var previous = Array(0...y.count)
        for i in 1...x.count {
            var current = [i] + Array(repeating: 0, count: y.count)
            for j in 1...y.count {
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (x[i - 1] == y[j - 1] ? 0 : 1))
            }
            previous = current
        }
        return previous[y.count] <= allowed
    }
}
