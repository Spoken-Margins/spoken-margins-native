import Foundation

/// A vault's own tags and note names (#6062), read on the phone so a Margin can carry them exactly as the vault spells
/// them. It holds names, aliases and tags only, never a note's words, and nothing here touches the network.
public enum VaultVocabulary {
    public static let maxFiles = VaultNoteIndex.maxFiles
    /// Only the first 16 KB of each note are read for tags and aliases.
    public static let maxBytes = 16_384

    /// What one note gave: its modification date (so a later read skips unchanged notes), tags without `#`, and aliases.
    public struct FileRecord: Codable, Equatable, Sendable {
        public var m: Double
        public var t: [String]
        public var a: [String]

        public init(m: Double, t: [String] = [], a: [String] = []) {
            self.m = m
            self.t = t
            self.a = a
        }
    }

    public struct Vault: Codable, Equatable, Sendable {
        public var name: String
        /// A read-only bookmark for a vault the listener chose themselves; nil when a notes folder's own access reads it.
        public var bookmark: Data?
        /// When the last full read finished; nil while one is unfinished.
        public var readAt: Date?
        /// Set when only a folder of a vault could be read: the whole vault's name.
        public var partOf: String?
        /// By path inside the vault, with `.md`.
        public var files: [String: FileRecord]

        public init(
            name: String, bookmark: Data? = nil, readAt: Date? = nil, partOf: String? = nil,
            files: [String: FileRecord] = [:]
        ) {
            self.partOf = partOf
            self.name = name
            self.bookmark = bookmark
            self.readAt = readAt
            self.files = files
        }
    }

    /// A vault's key is the path of the folder read.
    public static func key(for folder: URL) -> String {
        folder.standardizedFileURL.resolvingSymlinksInPath().path
    }

    /// Whether two keys name the same vault: one is the other, or a folder inside it.
    public static func related(_ a: String, _ b: String) -> Bool {
        let a = withoutContainerIDs(a), b = withoutContainerIDs(b)
        return a == b || a.hasPrefix(b + "/") || b.hasPrefix(a + "/")
    }

    /// iOS can give an app's container a new id (a reinstall, a restore): the same vault must keep its Margins' tags.
    static func withoutContainerIDs(_ path: String) -> String {
        path.replacingOccurrences(
            of: "/(Application|AppGroup)/[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}/",
            with: "/$1/*/", options: .regularExpression)
    }

    // MARK: - Reading

    /// Reads every note under `root`: names first (for the count), then the text of the notes that changed since
    /// `previous`. Hidden files and folders and symbolic links are skipped, a note iCloud hasn't downloaded counts by
    /// name and is never downloaded, and the app's own notes are left out. `shouldStop` ends the read between notes;
    /// what was read so far is returned with `finished` false, and the next read carries on from it. `soFar` gets the
    /// notes read up to then, at widening steps, so a long first read can already be picked from.
    public static func scan(
        root: URL, previous: [String: FileRecord] = [:], shouldStop: () -> Bool = { false },
        progress: (_ read: Int, _ total: Int) -> Void = { _, _ in },
        soFar: (_ files: [String: FileRecord]) -> Void = { _ in }
    ) -> (files: [String: FileRecord], finished: Bool) {
        guard let enumerator = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey],
            options: [.skipsPackageDescendants]
        ) else { return (previous, false) }
        let rootDepth = root.standardizedFileURL.pathComponents.count
        var found: [(path: String, url: URL, modified: Double, placeholder: Bool)] = []
        for case let url as URL in enumerator {
            if shouldStop() { return (previous, false) }
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey])
            var name = url.lastPathComponent
            var placeholder = false
            if name.hasPrefix(".") {
                guard values?.isRegularFile == true, name.lowercased().hasSuffix(".md.icloud"), name.count > ".md.icloud".count else {
                    if values?.isRegularFile != true { enumerator.skipDescendants() }
                    continue
                }
                name = String(name.dropFirst().dropLast(".icloud".count))
                placeholder = true
            }
            guard (name as NSString).pathExtension.lowercased() == "md" else { continue }
            guard values?.isSymbolicLink != true, values?.isRegularFile != false else { continue }
            let folders = url.standardizedFileURL.pathComponents.dropFirst(rootDepth).dropLast()
            let path = (folders + [name]).joined(separator: "/")
            let modified = placeholder ? 0 : (values?.contentModificationDate?.timeIntervalSince1970 ?? 0)
            found.append((path, url, modified, placeholder))
        }
        found.sort { $0.path < $1.path }
        found = Array(found.prefix(maxFiles))
        var files: [String: FileRecord] = [:]
        var nextHandover = 25
        for (index, note) in found.enumerated() {
            if shouldStop() {
                for rest in found[index...] where files[rest.path] == nil { files[rest.path] = previous[rest.path] }
                return (files, false)
            }
            if let old = previous[note.path], old.m == note.modified, !note.placeholder {
                files[note.path] = old
            } else if note.placeholder {
                files[note.path] = FileRecord(m: 0)
            } else if let record = record(of: note.url, modified: note.modified) {
                files[note.path] = record
            }
            progress(index + 1, found.count)
            if index + 1 == nextHandover {
                soFar(files)
                nextHandover += min(nextHandover, 1_000)
            }
        }
        return (files, true)
    }

    /// Nil for the app's own notes.
    static func record(of file: URL, modified: Double) -> FileRecord? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return FileRecord(m: 0) }
        defer { try? handle.close() }
        let data = (try? handle.read(upToCount: maxBytes)) ?? Data()
        var text = String(decoding: data, as: UTF8.self)
        if data.count >= maxBytes, let cut = text.lastIndex(where: \.isWhitespace) {
            text = String(text[..<cut]) // a tag cut in half is no tag
        }
        if text.components(separatedBy: .newlines).prefix(40).contains(where: { $0.hasPrefix("spoken_margins_note: ") }) {
            return nil
        }
        return FileRecord(m: modified, t: tags(inNote: text), a: VaultNoteIndex.aliases(inNote: text))
    }

    // MARK: - Tags

    /// A note's tags, without `#`: its `tags:` (or `tag:`) property and the `#tags` in its text outside code. Each once.
    public static func tags(inNote text: String) -> [String] {
        var lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        if lines.first?.hasPrefix("\u{FEFF}") == true { lines[0].removeFirst() }
        var found: [String] = []
        var seen: Set<String> = []
        func add(_ raw: String) {
            var tag = raw.trimmingCharacters(in: CharacterSet(charactersIn: " \t\"'"))
            if tag.hasPrefix("#") { tag.removeFirst() }
            while tag.hasSuffix("/") { tag.removeLast() }
            guard isTag(tag), seen.insert(tag).inserted else { return }
            found.append(tag)
        }
        var body = lines[...]
        if lines.first?.trimmingCharacters(in: .whitespaces) == "---",
           let end = lines.dropFirst().firstIndex(where: { ["---", "..."].contains($0.trimmingCharacters(in: .whitespaces)) }) {
            var inList = false
            for line in lines[1..<end] {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if inList {
                    if trimmed.hasPrefix("- ") { add(String(trimmed.dropFirst(2))); continue }
                    if trimmed.isEmpty { continue }
                    inList = false
                }
                let lower = trimmed.lowercased()
                guard !line.hasPrefix(" "), lower.hasPrefix("tags:") || lower.hasPrefix("tag:"),
                      let colon = trimmed.firstIndex(of: ":") else { continue }
                var value = trimmed[trimmed.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                if value.isEmpty { inList = true; continue }
                if value.hasPrefix("["), value.hasSuffix("]") { value = String(value.dropFirst().dropLast()) }
                for part in value.split(whereSeparator: { $0 == "," || $0 == " " }) { add(String(part)) }
            }
            body = lines[(end + 1)...]
        }
        var fence: String?
        for line in body {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let open = fence {
                if trimmed.hasPrefix(open) { fence = nil }
                continue
            }
            if trimmed.hasPrefix("```") { fence = "```"; continue }
            if trimmed.hasPrefix("~~~") { fence = "~~~"; continue }
            var inCode = false
            var previous: Character = " "
            var index = line.startIndex
            while index < line.endIndex {
                let character = line[index]
                if character == "`" {
                    inCode.toggle()
                } else if character == "#", !inCode, previous.isWhitespace {
                    var end = line.index(after: index)
                    while end < line.endIndex, isTagCharacter(line[end]) { end = line.index(after: end) }
                    add(String(line[line.index(after: index)..<end]))
                }
                previous = character
                index = line.index(after: index)
            }
        }
        return found
    }

    private static func isTagCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber || "_-/".contains(character)
            || character.unicodeScalars.first?.properties.isEmojiPresentation == true
    }

    /// As Obsidian: letters, numbers, `_`, `-`, `/`, and not digits alone.
    static func isTag(_ tag: String) -> Bool {
        !tag.isEmpty && !tag.hasPrefix("/") && tag.allSatisfy(isTagCharacter) && !tag.allSatisfy(\.isNumber)
    }
}

/// Every vault's tags and notes, ready to list and search. Built from the saved reads.
public struct VaultVocabularyIndex: Equatable, Sendable {
    public struct Tag: Equatable, Sendable {
        /// The spelling most notes use, without `#`.
        public var name: String
        public var count: Int
        public var vaultKeys: [String]
    }

    public struct Note: Equatable, Sendable {
        public var stem: String
        /// The folder inside the vault, "" at its top.
        public var folder: String
        public var aliases: [String]
        public var vaultKey: String
        /// What goes between `[[` and `]]`: the stem, or the shortest path that is unique when the stem isn't.
        public var target: String
    }

    public var tags: [Tag] = []
    public var notes: [Note] = []
    public var vaultNames: [String: String] = [:]

    public init() {}

    public init(vaults: [String: VaultVocabulary.Vault]) {
        var spellings: [String: [String: Int]] = [:]
        var counts: [String: Int] = [:]
        var tagKeys: [String: Set<String>] = [:]
        for (key, vault) in vaults.sorted(by: { $0.key < $1.key }) {
            vaultNames[key] = vault.name
            var byStem: [String: [String]] = [:]
            for path in vault.files.keys.sorted() {
                let noExtension = String(path.dropLast(3))
                byStem[VaultNoteNames.matchKey((noExtension as NSString).lastPathComponent), default: []].append(noExtension)
            }
            for path in vault.files.keys.sorted() {
                guard let record = vault.files[path] else { continue }
                var inThisNote: Set<String> = []
                for tag in record.t {
                    let folded = tag.lowercased()
                    spellings[folded, default: [:]][tag, default: 0] += 1
                    tagKeys[folded, default: []].insert(key)
                    if inThisNote.insert(folded).inserted { counts[folded, default: 0] += 1 }
                }
                let noExtension = String(path.dropLast(3))
                let parts = noExtension.components(separatedBy: "/")
                let stem = parts.last ?? noExtension
                // A name a link can't hold would give a broken `[[…]]`: it isn't offered.
                guard stem.rangeOfCharacter(from: CharacterSet(charactersIn: "[]#^|")) == nil else { continue }
                let same = byStem[VaultNoteNames.matchKey(stem)] ?? []
                notes.append(Note(
                    stem: stem, folder: parts.dropLast().joined(separator: "/"), aliases: record.a, vaultKey: key,
                    target: Self.shortestTarget(parts: parts, among: same)
                ))
            }
        }
        tags = spellings.map { folded, forms in
            let best = forms.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }[0].key
            return Tag(name: best, count: counts[folded] ?? 0, vaultKeys: (tagKeys[folded] ?? []).sorted())
        }.sorted { $0.count != $1.count ? $0.count > $1.count : $0.name.lowercased() < $1.name.lowercased() }
        notes.sort { $0.stem.localizedStandardCompare($1.stem) == .orderedAscending }
    }

    static func shortestTarget(parts: [String], among same: [String]) -> String {
        guard same.count > 1 else { return parts.last ?? "" }
        for length in 2...max(2, parts.count) {
            let suffix = parts.suffix(length).joined(separator: "/")
            let key = "/" + VaultNoteNames.matchKey(suffix)
            if same.filter({ ("/" + VaultNoteNames.matchKey($0)).hasSuffix(key) }).count == 1 { return suffix }
        }
        return parts.joined(separator: "/")
    }

    /// One row of the picker, and what picking it stores.
    public struct Choice: Equatable, Sendable, Identifiable {
        public var pick: VaultPick
        /// "38 notes", a folder, or "alias of Note".
        public var detail: String
        public var id: String { pick.id }
    }

    public func choice(_ tag: Tag) -> Choice {
        Choice(
            pick: VaultPick(kind: .tag, text: "#" + tag.name, name: tag.name, vaultKeys: tag.vaultKeys),
            detail: (tag.count == 1 ? "1 note" : "\(tag.count) notes") + vaultSuffix(tag.vaultKeys)
        )
    }

    public func choice(_ note: Note, alias: String? = nil) -> Choice {
        let text = "[[" + note.target + (alias.map { "|" + $0 } ?? "") + "]]"
        let detail = alias != nil ? "alias of " + note.stem : note.folder.components(separatedBy: "/").joined(separator: ", ")
        return Choice(
            pick: VaultPick(kind: .note, text: text, name: alias ?? note.stem, vaultKeys: [note.vaultKey]),
            detail: detail + vaultSuffix([note.vaultKey])
        )
    }

    private func vaultSuffix(_ keys: [String]) -> String {
        guard vaultNames.count > 1 else { return "" }
        return " · " + keys.compactMap { vaultNames[$0] }.joined(separator: ", ")
    }

    /// Tags, note names and aliases that match, names starting with the words first.
    public func search(_ query: String, limit: Int = 60) -> [Choice] {
        let key = VaultNoteNames.matchKey(query.trimmingCharacters(in: CharacterSet(charactersIn: "#[] \n\t")))
        guard !key.isEmpty else { return [] }
        var first: [() -> Choice] = []
        var later: [() -> Choice] = []
        func consider(_ name: String, _ make: @escaping () -> Choice) {
            let matched = VaultNoteNames.matchKey(name)
            if matched.hasPrefix(key) { first.append(make) } else if matched.contains(key) { later.append(make) }
        }
        for tag in tags { consider(tag.name) { choice(tag) } }
        for note in notes {
            consider(note.stem) { choice(note) }
            for alias in note.aliases where alias.rangeOfCharacter(from: CharacterSet(charactersIn: "[]|")) == nil {
                consider(alias) { choice(note, alias: alias) }
            }
        }
        var seen: Set<String> = []
        var result: [Choice] = []
        for make in first + later {
            let next = make()
            if seen.insert(next.id).inserted { result.append(next) }
            if result.count == limit { break }
        }
        return result
    }
}

/// `VaultVocabulary.json` in Application Support, owned by one actor. Not in SQLite, a packet or iCloud backup.
public actor VaultVocabularyStore {
    private struct Contents: Codable {
        var version = 1
        var vaults: [String: VaultVocabulary.Vault] = [:]
    }

    public let fileURL: URL
    private var cached: Contents?

    public init(fileURL: URL) { self.fileURL = fileURL }

    public static func defaultFileURL() throws -> URL {
        try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("SpokenMargins/VaultVocabulary.json")
    }

    private func contents() -> Contents {
        if let cached { return cached }
        // A file that can't be read is only a saved copy of the vault: it is read again.
        let loaded = (try? JSONDecoder().decode(Contents.self, from: Data(contentsOf: fileURL))) ?? Contents()
        cached = loaded
        return loaded
    }

    public func vaults() -> [String: VaultVocabulary.Vault] { contents().vaults }

    public func set(_ vault: VaultVocabulary.Vault, key: String) throws {
        var next = contents()
        // A vault chosen for a folder inside it replaces what that folder alone gave.
        for other in next.vaults.keys where other != key && other.hasPrefix(key + "/") { next.vaults[other] = nil }
        next.vaults[key] = vault
        try save(next)
    }

    /// Drops the reads of only part of a vault that no folder made this time (a folder removed or moved), so the
    /// "Only … is read" warning goes with them.
    public func dropPartial(except keys: Set<String>) throws {
        var next = contents()
        let stale = next.vaults.filter { $0.value.partOf != nil && !keys.contains($0.key) }.map(\.key)
        guard !stale.isEmpty else { return }
        for key in stale { next.vaults[key] = nil }
        try save(next)
    }

    /// The last vault folder was removed: the saved vocabulary goes with it.
    public func deleteAll() throws {
        cached = Contents()
        if FileManager.default.fileExists(atPath: fileURL.path) { try FileManager.default.removeItem(at: fileURL) }
    }

    private func save(_ next: Contents) throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(next).write(to: fileURL, options: .atomic)
        BackupExclusion.exclude(fileURL)
        cached = next
    }
}

/// Keeps a file that is only about this phone's vaults out of iCloud backup.
enum BackupExclusion {
    static func exclude(_ url: URL) {
        #if canImport(Darwin)
        var target = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? target.setResourceValues(values)
        #endif
    }
}
