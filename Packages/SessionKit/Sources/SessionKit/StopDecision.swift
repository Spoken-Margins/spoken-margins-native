import Foundation

/// Reading and checking an assistant's decision (#6345). The stored type is in SharingModels.swift, beside the record
/// that holds it, so the shipped-build compatibility check watches it.
extension StopDecision {
    public static let maxOptions = 4
    public static let maxOptionCharacters = 40
    public static let maxIdCharacters = 40

    /// Whether a passed decision still stands open: nobody named what happens if the listener says nothing.
    public var hasDefault: Bool { defaultOption != nil }

    /// Reads a stop's `decision` object. `number` is the stop's 1-based place among the entry's kept stops, the id used
    /// when the assistant gave none (or one this format doesn't take); `taken` are the ids already used in the entry, so a
    /// repeated id falls back too. Ids that differ only in case are one id. A fallback an earlier stop already named takes
    /// `-2`, `-3`… until it is free, so no two questions share an id. Nil when `raw` is not an object.
    static func read(_ raw: Any?, number: Int, taken: Set<String>) -> StopDecision? {
        guard let fields = raw as? [String: Any] else { return nil }
        let used = Set(taken.map { $0.lowercased() })
        var id = (fields["id"] as? String).flatMap(cleanId) ?? numberId(fields["id"]) ?? ""
        if id.isEmpty || used.contains(id.lowercased()) {
            id = String(number)
            var suffix = 2
            while used.contains(id.lowercased()) {
                id = "\(number)-\(suffix)"
                suffix += 1
            }
        }
        var options: [String] = []
        for rawOption in (fields["options"] as? [Any]) ?? [] {
            // A choice over the limit is left out, never cut: a cut one goes back as words the assistant never offered.
            guard let option = (rawOption as? String).flatMap({ clean($0, max: .max) }), option.count <= maxOptionCharacters,
                  !options.contains(where: { key($0) == key(option) }) else { continue }
            guard options.count < maxOptions else { break }
            options.append(option)
        }
        if options.count < 2 { options = [] }
        // The default is one of the choices kept, or there is none (Design "Format"): with no choices, or with the named one
        // left out, a passed question stays open rather than going back as settled.
        let wanted = (fields["default"] as? String).map(key)
        let defaultOption = options.first { key($0) == wanted }
        return StopDecision(id: id, options: options, defaultOption: defaultOption)
    }

    /// A whole-number id (`"id": 7`). A JSON `true` or `false` is no id: on Darwin it is an NSNumber that `as? Int` reads
    /// as 1 or 0.
    static func numberId(_ raw: Any?) -> String? {
        guard let raw else { return nil }
        #if canImport(ObjectiveC)
        if CFGetTypeID(raw as CFTypeRef) == CFBooleanGetTypeID() { return nil }
        #else
        if raw is Bool { return nil }
        #endif
        return (raw as? Int).map(String.init)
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

extension StopDecision {
    /// A point an AI picks for the listener to check (#6854): exactly Agree, Disagree and Question, and no default.
    /// Such a stop is an ordinary decision whose tapped answer is also a mark.
    public var isPointCheck: Bool {
        defaultOption == nil && options.count == MarkStance.allCases.count
            && Set(options.map(Self.key)) == Set(MarkStance.allCases.map { Self.key($0.title) })
    }

    /// The stance a choice on a point stands for, or nil when this is no point or the words are not a choice.
    public func pointStance(_ words: String) -> MarkStance? {
        guard isPointCheck, let choice = choice(matching: words) else { return nil }
        return MarkStance.allCases.first { Self.key($0.title) == Self.key(choice) }
    }
}
