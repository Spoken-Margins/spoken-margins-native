import Foundation

/// Names for linked notes in a vault (#4727): readable file names that also work inside an Obsidian `[[link]]`.
///
/// A name never carries a digest. It loses the characters a path, FAT/exFAT/SMB folders or an Obsidian link refuse
/// (`/ \ : ? * " < > |` and `[ ] # ^`), line breaks and controls, and is cut to 180 UTF-8 bytes like an item note's
/// title (`ItemMarginNote.sanitizedFileNameComponent`). The same cleaned text is the link target, so a link always names
/// the file that was written.
public enum VaultNoteNames {
    /// The longest part, in characters, of a Margin note's name taken from the source title or the Margin's words.
    public static let maxPartCharacters = 60

    /// A file-safe, link-safe name stem (no `.md`), or "" when nothing readable is left.
    public static func stem(_ value: String) -> String {
        let linkBreaking = CharacterSet(charactersIn: "[]#^|")
        let cleaned = value.precomposedStringWithCanonicalMapping.components(separatedBy: linkBreaking).joined(separator: " ")
        return ItemMarginNote.sanitizedFileNameComponent(cleaned)
    }

    /// The key two names clash on in one folder: APFS and Obsidian treat names that differ only by case or Unicode
    /// normalization as the same note.
    public static func fileKey(_ value: String) -> String {
        value.precomposedStringWithCanonicalMapping.lowercased()
    }

    /// The key a name matches a note the listener already has on: also ignores accents and runs of whitespace, so
    /// "Zizek" finds "Žižek.md" and "Ezra  Klein" finds "Ezra Klein.md".
    public static func matchKey(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .precomposedStringWithCanonicalMapping
            .split(whereSeparator: \Character.isWhitespace).joined(separator: " ")
    }

    /// `value` cut to at most `limit` characters at a word end. A first word longer than the limit is cut hard.
    public static func cut(_ value: String, limit: Int = maxPartCharacters) -> String {
        let words = value.split(whereSeparator: \Character.isWhitespace)
        var out = ""
        for word in words {
            let next = out.isEmpty ? String(word) : out + " " + word
            if next.count > limit {
                if out.isEmpty { out = String(word.prefix(limit)) }
                break
            }
            out = next
        }
        return out
    }

    static let trailingPunctuation = CharacterSet(charactersIn: ".,;:!?…-–—").union(.whitespacesAndNewlines)

    /// A Margin's title: its first words (cut at a word end, without trailing punctuation), or where it sits when it
    /// has no usable words yet. `fromWords` says which, so a note named by its place can be renamed once its words arrive.
    public static func marginTitle(
        text: String?, hasPlace: Bool, mediaTimeMs: Int?, roughPercent: Int
    ) -> (title: String, fromWords: Bool) {
        let words = stem(cut(text ?? "")).trimmingCharacters(in: trailingPunctuation)
        if words.unicodeScalars.contains(where: { CharacterSet.alphanumerics.contains($0) || $0.properties.isEmoji && $0.value > 0x7F }) {
            return (words, true)
        }
        return (placeTitle(hasPlace: hasPlace, mediaTimeMs: mediaTimeMs, roughPercent: roughPercent), false)
    }

    /// "Margin at 12m04s", "Margin at 1h02m05s", "Margin at 40%" or "Margin, no place saved". No colon: a file name can't hold one.
    public static func placeTitle(hasPlace: Bool, mediaTimeMs: Int?, roughPercent: Int) -> String {
        guard hasPlace else { return "Margin, no place saved" }
        guard let ms = mediaTimeMs else { return "Margin at \(roughPercent)%" }
        let total = max(0, ms) / 1000
        let hours = total / 3600, minutes = (total % 3600) / 60, seconds = total % 60
        return hours > 0
            ? String(format: "Margin at %dh%02dm%02ds", hours, minutes, seconds)
            : String(format: "Margin at %dm%02ds", minutes, seconds)
    }

    /// `<source name, cut> – <Margin title>`.
    public static func marginStem(sourceStem: String, marginTitle: String) -> String {
        let source = cut(sourceStem)
        return stem(source.isEmpty ? marginTitle : source + " – " + marginTitle)
    }

    /// Who publishes an item: the show for a podcast, else the site name the app shows (`sourceTitle`, or the web
    /// address's site without "www."). Never the author, a raw address or an internal `note://` / `file://` reference.
    /// Nil when nothing readable is left.
    public static func publisher(showTitle: String?, sourceTitle: String?, externalReference: String?) -> String? {
        for candidate in [showTitle, sourceTitle, externalReference] {
            guard let name = LibraryRowWording.readableName(candidate) else { continue }
            let cleaned = stem(name)
            if !cleaned.isEmpty { return cleaned }
        }
        return nil
    }

    /// The 8-hex block id that marks one Margin's paragraph, so a link can point at it: `^m-1a2b3c4d`.
    public static func blockID(marginID: String) -> String {
        "m-" + ListeningEdition.digest(marginID).prefix(8)
    }

    /// A wikilink to a note stem, as `[[stem]]`.
    public static func link(_ stem: String) -> String { "[[" + stem + "]]" }
}

/// The names of the hub notes (sources, publishers, people) for one pass over the whole Library (#4727).
///
/// Names are decided Library-wide, never per pass, so a pass that covers a few sessions links to the same names a
/// full pass does. A name the writer already used for a note is kept (`pinned`), so a later clash or a renamed title
/// never moves a note its Margins already link to. A note the listener already has in the folder (`existing`) is
/// linked to instead of writing a second one. A source (item) note is always the app's own: two items can share a title
/// ("Introduction" on two shows), and a listener's note found by title alone can't carry the item's publisher link, so
/// matching by title would merge sources and cut them off from their publishers.
public struct VaultHubNames: Equatable, Sendable {
    public struct Source: Equatable, Sendable {
        public var id: String
        public var title: String
        public var publisher: String?
        public var createdAt: Date?
        public init(id: String, title: String, publisher: String?, createdAt: Date?) {
            self.id = id; self.title = title; self.publisher = publisher; self.createdAt = createdAt
        }
    }

    public struct Hub: Equatable, Sendable {
        /// The writer's id for the note: `item:<id>`, `link:publisher:<key>` or `link:person:<key>`.
        public var noteID: String
        public var stem: String
        /// False when the link points at a note the listener already has, which the app never writes.
        public var writes: Bool
    }

    public var items: [String: Hub] = [:]
    /// By the publisher's `VaultNoteNames.matchKey`.
    public var publishers: [String: Hub] = [:]
    /// By the person's canonical `VaultNoteNames.matchKey`.
    public var people: [String: Hub] = [:]

    public static func itemNoteID(_ itemId: String) -> String { ItemMarginNote.noteID(itemId: itemId) }
    public static func publisherNoteID(_ name: String) -> String { "link:publisher:" + VaultNoteNames.matchKey(name) }
    public static func personNoteID(_ name: String) -> String { "link:person:" + VaultNoteNames.matchKey(name) }

    /// Whether a writer note id belongs to a hub that isn't counted as a Margin in the status line.
    public static func isLinkHub(_ noteID: String) -> Bool { noteID.hasPrefix("link:") }

    /// - Parameters:
    ///   - items: every item that has a Margin; any order.
    ///   - people: the people and organizations that get a link (a note created for them, or one the listener has by
    ///     name or alias); any order.
    ///   - existing: notes the listener already has in the folder.
    ///   - pinned: the name (with `.md`) the writer used for a note id, if any.
    ///   - reserved: every name the writer has used for any note, so a new hub never takes a Margin note's name.
    ///   - itemNotesHoldMargins: "one note per source". Item names never point at an existing note in either shape.
    ///   - own: the name the writer gave a note in any style; a note may keep it.
    public static func allocate(
        items: [Source], people: [VaultPeople.Entry], existing: VaultNoteIndex,
        pinned: (String) -> String?, reserved: Set<String>, itemNotesHoldMargins: Bool,
        own: (String) -> String? = { _ in nil }
    ) -> VaultHubNames {
        var names = VaultHubNames()
        var taken = Set(reserved.map { VaultNoteNames.fileKey(stripMD($0)) })
        for name in existing.stems { taken.insert(VaultNoteNames.fileKey(name)) }

        func claim(_ noteID: String, preferred: [String], linksExisting: [String]) -> Hub? {
            if let pin = pinned(noteID) { return Hub(noteID: noteID, stem: stripMD(pin), writes: true) }
            // A found name a link can't hold (`#`, `^`, `[`, `]`, `|`) would give a broken `[[…]]`: the app writes its own.
            if let found = linksExisting.lazy.compactMap({ existing.stem(matching: $0) }).first,
               found.rangeOfCharacter(from: CharacterSet(charactersIn: "[]#^|")) == nil {
                return Hub(noteID: noteID, stem: found, writes: false)
            }
            // A note's own current name (a plain note's, about to become linked) is free to it.
            let ownKey = own(noteID).map { VaultNoteNames.fileKey(stripMD($0)) }
            for candidate in preferred where !candidate.isEmpty
                && (!taken.contains(VaultNoteNames.fileKey(candidate)) || VaultNoteNames.fileKey(candidate) == ownKey) {
                taken.insert(VaultNoteNames.fileKey(candidate))
                return Hub(noteID: noteID, stem: candidate, writes: true)
            }
            return nil
        }
        func numbered(_ base: String) -> [String] { [base] + (2...200).map { "\(base) \($0)" } }

        // Publishers first, then people, then items oldest first: the order decides who keeps the plain name.
        var publisherNames: [String: String] = [:]
        for item in items {
            if let publisher = item.publisher, publisherNames[VaultNoteNames.matchKey(publisher)] == nil {
                publisherNames[VaultNoteNames.matchKey(publisher)] = publisher
            }
        }
        for key in publisherNames.keys.sorted() {
            let name = publisherNames[key]!
            if let hub = claim(publisherNoteID(name), preferred: numbered(name), linksExisting: [name]) { names.publishers[key] = hub }
        }
        // Entries that share a note (one name tagged as a person and as an organization) are represented by the one
        // `Entry.precedes` puts first, the same one the composer writes the note from (#5502); then by name.
        var winners: [String: VaultPeople.Entry] = [:]
        for person in people.sorted(by: VaultPeople.Entry.precedes) {
            let key = VaultNoteNames.matchKey(VaultNoteNames.stem(person.name))
            if winners[key] == nil { winners[key] = person }
        }
        for person in winners.values.sorted(by: { $0.name != $1.name ? $0.name < $1.name : VaultPeople.Entry.precedes($0, $1) }) {
            let name = VaultNoteNames.stem(person.name)
            let key = VaultNoteNames.matchKey(name)
            guard !name.isEmpty, names.people[key] == nil else { continue }
            // A person named like a publisher links to the publisher's note.
            if let publisher = names.publishers[key] { names.people[key] = Hub(noteID: publisher.noteID, stem: publisher.stem, writes: false); continue }
            if let hub = claim(personNoteID(name), preferred: numbered(name), linksExisting: [name] + person.aliases) { names.people[key] = hub }
        }
        let ordered = items.sorted { ($0.createdAt ?? .distantPast, $0.id) < ($1.createdAt ?? .distantPast, $1.id) }
        for item in ordered {
            let base = VaultNoteNames.stem(item.title).isEmpty ? "Untitled" : VaultNoteNames.stem(item.title)
            var preferred = [base]
            if let publisher = item.publisher, VaultNoteNames.fileKey(publisher) != VaultNoteNames.fileKey(base) {
                preferred.append(VaultNoteNames.stem("\(base) (\(publisher))"))
            }
            preferred += numbered("\(base) (source)")
            let hub = claim(itemNoteID(item.id), preferred: preferred, linksExisting: [])
            if let hub { names.items[item.id] = hub }
        }
        return names
    }

    static func stripMD(_ name: String) -> String { name.hasSuffix(".md") ? String(name.dropLast(3)) : name }
}
