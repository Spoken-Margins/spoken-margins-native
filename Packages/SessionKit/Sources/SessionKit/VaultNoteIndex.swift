import Foundation

/// The notes a listener already has in the folder linked notes go to (#4727), so a source, publisher or person that
/// already has a note is linked to instead of written twice ("link, don't duplicate").
///
/// Built from file names and each note's `aliases:` (or `alias:`) property. Files the app wrote are left out by name.
/// A note iCloud hasn't downloaded (`.Name.md.icloud`) counts as the listener's note `Name`, with no aliases, so a hub is
/// never written over it. Other hidden files and hidden folders (`.obsidian`, `.trash`) are skipped and symbolic links
/// aren't followed. A big vault is bounded: at
/// most `maxFiles` notes, in path order, and only the first `maxPropertyBytes` of each are read for aliases.
public struct VaultNoteIndex: Equatable, Sendable {
    public static let maxFiles = 20_000
    public static let maxPropertyBytes = 4_096

    /// Every note's name (no `.md`) the listener has, in path order.
    public private(set) var stems: [String] = []
    /// `VaultNoteNames.matchKey` of a name or an alias → the note's name.
    private var byKey: [String: String] = [:]

    public init() {}

    /// An index of notes given directly: a name and its aliases. For tests and callers that already listed the folder.
    public init(notes: [(stem: String, aliases: [String])]) {
        for note in notes { add(stem: note.stem, aliases: note.aliases) }
    }

    public var isEmpty: Bool { stems.isEmpty }

    /// The listener's note a name points at, by name first, then by alias.
    public func stem(matching name: String) -> String? {
        byKey[VaultNoteNames.matchKey(name)]
    }

    private mutating func add(stem: String, aliases: [String]) {
        stems.append(stem)
        let key = VaultNoteNames.matchKey(stem)
        // A name beats an alias another note claims; the first note in path order wins a tie.
        if byKey[key] == nil || aliasKeys.contains(key) { byKey[key] = stem; aliasKeys.remove(key) }
        for alias in aliases {
            let aliasKey = VaultNoteNames.matchKey(alias)
            if !aliasKey.isEmpty, byKey[aliasKey] == nil { byKey[aliasKey] = stem; aliasKeys.insert(aliasKey) }
        }
    }
    private var aliasKeys: Set<String> = []

    /// Lists `folder` and its subfolders. `excluding` holds file names (with `.md`, at the folder's top level) the app
    /// wrote. A folder that can't be read gives an empty index, so linking falls back to writing the app's own notes.
    public static func scan(folder: URL, excluding: Set<String>) -> VaultNoteIndex {
        let fileManager = FileManager.default
        guard let enumerator = fileManager.enumerator(
            at: folder, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: [.skipsPackageDescendants]
        ) else { return VaultNoteIndex() }
        let excludedKeys = Set(excluding.map(VaultNoteNames.fileKey))
        let rootDepth = folder.standardizedFileURL.pathComponents.count
        var found: [(path: String, url: URL, name: String, topLevel: Bool, placeholder: Bool)] = []
        for case let url as URL in enumerator {
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            var name = url.lastPathComponent
            var placeholder = false
            if name.hasPrefix(".") {
                // `.Name.md.icloud`: the listener's `Name.md`, not downloaded. Every other hidden entry is skipped,
                // and a hidden folder with all it holds.
                guard values?.isRegularFile == true, name.lowercased().hasSuffix(".md.icloud"), name.count > ".x.md.icloud".count else {
                    if values?.isRegularFile != true { enumerator.skipDescendants() }
                    continue
                }
                name = String(name.dropFirst().dropLast(".icloud".count))
                placeholder = true
            }
            guard (name as NSString).pathExtension.lowercased() == "md" else { continue }
            guard values?.isSymbolicLink != true, values?.isRegularFile != false else { continue }
            let depth = url.standardizedFileURL.pathComponents.count
            let path = url.deletingLastPathComponent().standardizedFileURL.appendingPathComponent(name).path
            found.append((path, url, name, depth == rootDepth + 1, placeholder))
        }
        found.sort { $0.path < $1.path }
        var index = VaultNoteIndex()
        for entry in found.prefix(maxFiles) {
            let name = entry.name
            if entry.topLevel, excludedKeys.contains(VaultNoteNames.fileKey(name)) { continue }
            if entry.placeholder { index.add(stem: String(name.dropLast(3)), aliases: []); continue }
            let head = leadingText(of: entry.url)
            // The app's own linked note from a lost journal (a reinstall, another device): not the listener's.
            if head.components(separatedBy: .newlines).prefix(40).contains(where: { $0.hasPrefix("spoken_margins_note: ") }) { continue }
            index.add(stem: String(name.dropLast(3)), aliases: aliases(inNote: head))
        }
        return index
    }

    static func leadingText(of file: URL) -> String {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return "" }
        defer { try? handle.close() }
        let data = (try? handle.read(upToCount: maxPropertyBytes)) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    /// The `aliases:` / `alias:` values of a note's leading YAML block: inline (`[a, "b"]`), a block list (`- a`) or one value.
    public static func aliases(inNote text: String) -> [String] {
        var lines = text.components(separatedBy: .newlines)
        if lines.first?.hasPrefix("\u{FEFF}") == true { lines[0].removeFirst() }
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---" else { return [] }
        var result: [String] = []
        var inList = false
        for line in lines.dropFirst() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed == "---" || trimmed == "..." { break }
            if inList {
                if trimmed.hasPrefix("- ") { result.append(unquote(String(trimmed.dropFirst(2)))); continue }
                if trimmed.isEmpty { continue }
                inList = false
            }
            let lower = trimmed.lowercased()
            guard !line.hasPrefix(" "), lower.hasPrefix("aliases:") || lower.hasPrefix("alias:") else { continue }
            let value = trimmed[trimmed.index(after: trimmed.firstIndex(of: ":")!)...].trimmingCharacters(in: .whitespaces)
            if value.isEmpty { inList = true; continue }
            if value.hasPrefix("["), value.hasSuffix("]") {
                result += splitInlineList(String(value.dropFirst().dropLast())).map(unquote)
            } else {
                result.append(unquote(value))
            }
        }
        return result.filter { !$0.isEmpty }
    }

    /// `a, "b, c", 'd'` → `a`, `"b, c"`, `'d'`: commas inside quotes stay in the value.
    static func splitInlineList(_ text: String) -> [String] {
        var parts: [String] = []
        var current = ""
        var quote: Character?
        for character in text {
            if let open = quote {
                if character == open { quote = nil }
                current.append(character)
            } else if character == "\"" || character == "'" {
                quote = character
                current.append(character)
            } else if character == "," {
                parts.append(current); current = ""
            } else {
                current.append(character)
            }
        }
        parts.append(current)
        return parts
    }

    private static func unquote(_ value: String) -> String {
        var trimmed = value.trimmingCharacters(in: .whitespaces)
        if trimmed.count >= 2, let first = trimmed.first, first == trimmed.last, first == "\"" || first == "'" {
            trimmed = String(trimmed.dropFirst().dropLast())
        }
        if trimmed.hasPrefix("[["), trimmed.hasSuffix("]]") { trimmed = String(trimmed.dropFirst(2).dropLast(2)) }
        return trimmed.trimmingCharacters(in: .whitespaces)
    }
}
