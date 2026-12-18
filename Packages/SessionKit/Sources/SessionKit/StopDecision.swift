import Foundation

/// A decision an assistant asks the listener on one of its stops (#6345, Design "Format and the assistant's prompt"):
/// the stop's `note` is the question, and this says the assistant's own id for it, the choices, and the one that stands
/// if the listener says nothing.
///
/// ```json
/// { "quote": "We can ship Friday with the old screenshots, or hold a week",
///   "note": "Ship Friday, or wait a week for new screenshots?",
///   "decision": { "id": "ship-date", "options": ["Ship Friday", "Wait a week"], "default": "Ship Friday" } }
/// ```
///
/// An older build reads such a stop as a plain stop (its note only), because `link-list.v1` readers ignore keys they
/// don't know. Stored on the stop's record (`ImportedCommentaryInterjection.decision`, local JSON only; older builds
/// ignore the key). The listener's answer is their own Margin whose `replyTo` names the stop (`Interjection.answersStop`).
public struct StopDecision: Codable, Equatable, Hashable, Sendable {
    /// The assistant's id for the question, which every answer goes back under.
    public var id: String
    /// The choices, in the assistant's order: none (an open question, answered in words) or 2 to `maxOptions`.
    public var options: [String]
    /// The choice that stands if the listener says nothing, or nil when there is no safe default.
    public var defaultOption: String?
    /// When the listener first reached it: its card showed, it was read aloud, Skim landed on it, or it was answered.
    /// Local only. Nil while not reached.
    public var reachedAt: Date?

    private enum CodingKeys: String, CodingKey {
        case id, options, reachedAt
        case defaultOption = "default"
    }

    public init(id: String, options: [String] = [], defaultOption: String? = nil, reachedAt: Date? = nil) {
        self.id = id
        self.options = options
        self.defaultOption = defaultOption
        self.reachedAt = reachedAt
    }

    public static let maxOptions = 4
    public static let maxOptionCharacters = 40
    public static let maxIdCharacters = 40
    /// A default with no choices to name it: at most this many characters.
    public static let maxFreeDefaultCharacters = 80

    /// Whether a passed decision still stands open: nobody named what happens if the listener says nothing.
    public var hasDefault: Bool { defaultOption != nil }

    /// Reads a stop's `decision` object. `number` is the stop's 1-based place among the entry's kept stops, the id used
    /// when the assistant gave none (or one this format doesn't take); `taken` are the ids already used in the entry, so a
    /// repeated id falls back too. Nil when `raw` is not an object.
    static func read(_ raw: Any?, number: Int, taken: Set<String>) -> StopDecision? {
        guard let fields = raw as? [String: Any] else { return nil }
        var id = (fields["id"] as? String).flatMap(cleanId) ?? (fields["id"] as? Int).map(String.init) ?? ""
        if id.isEmpty || taken.contains(id) { id = String(number) }
        var options: [String] = []
        for rawOption in (fields["options"] as? [Any]) ?? [] {
            guard let option = (rawOption as? String).flatMap({ clean($0, max: maxOptionCharacters) }),
                  !options.contains(where: { key($0) == key(option) }) else { continue }
            guard options.count < maxOptions else { break }
            options.append(option)
        }
        if options.count < 2 { options = [] }
        var defaultOption: String?
        if let rawDefault = fields["default"] as? String {
            if options.isEmpty {
                defaultOption = clean(rawDefault, max: maxFreeDefaultCharacters)
            } else {
                let wanted = key(rawDefault)
                defaultOption = options.first { key($0) == wanted }
            }
        }
        return StopDecision(id: id, options: options, defaultOption: defaultOption)
    }

    /// Letters, digits, `-`, `_` and `.`, at most `maxIdCharacters`. Nil for anything else.
    static func cleanId(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= maxIdCharacters,
              trimmed.unicodeScalars.allSatisfy({ allowedIdScalars.contains($0) }) else { return nil }
        return trimmed
    }

    private static let allowedIdScalars: CharacterSet = {
        var set = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        set.insert(charactersIn: "-_.")
        return set
    }()

    /// One line, trimmed, NFC, cut at a word to `max` with "…". Nil when empty.
    static func clean(_ text: String, max: Int) -> String? {
        let flat = text.precomposedStringWithCanonicalMapping.split(whereSeparator: \.isNewline).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !flat.isEmpty else { return nil }
        guard flat.count > max else { return flat }
        let room = String(flat.prefix(max - 1))
        let cut = room.lastIndex(where: \.isWhitespace).map { String(room[..<$0]) } ?? room
        return cut.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)) + "…"
    }

    /// How two choices compare: case, accents and outer punctuation folded.
    static func key(_ text: String) -> String {
        text.precomposedStringWithCanonicalMapping
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
    }

    /// Whether `words` are exactly one of the choices: a written answer made by tapping it (or typed the same).
    public func choice(matching words: String) -> String? {
        let wanted = Self.key(words)
        guard !wanted.isEmpty else { return nil }
        return options.first { Self.key($0) == wanted }
    }
}
