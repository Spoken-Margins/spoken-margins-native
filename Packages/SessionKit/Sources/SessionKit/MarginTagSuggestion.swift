import Foundation

/// What the on-phone model is asked about a Margin's tags and links (#6062). The model only picks numbers from a short
/// list taken from the vault, so it can never invent a tag or a note.
public enum MarginTagSuggestion {
    public static let maxMatches = 30
    public static let maxMostPicked = 10
    public static let maxSuggestions = 3
    public static let maxWordsCharacters = 600
    public static let asksPerPass = 20
    public static let maximumResponseTokens = 24

    public static let instructions = "You label a short note with tags and note names from the writer's own collection. "
        + "Answer with up to 3 numbers from the list, separated by commas, or 0 when none clearly fits."

    /// Up to 30 tags and notes whose words overlap the Margin's words or the item's title, plus the 10 picked most.
    public static func candidates(
        words: String, itemTitle: String, index: VaultVocabularyIndex, mostPicked: [VaultPick]
    ) -> [VaultPick] {
        let spoken = tokens(words + " " + itemTitle)
        var scored: [(score: Int, order: Int, pick: VaultPick)] = []
        var order = 0
        func consider(_ name: String, _ make: () -> VaultPick) {
            let score = tokens(name).intersection(spoken).count
            order += 1
            if score > 0 { scored.append((score, order, make())) }
        }
        for tag in index.tags { consider(tag.name) { index.choice(tag).pick } }
        for note in index.notes { consider(note.stem) { index.choice(note).pick } }
        var result = scored.sorted { $0.score != $1.score ? $0.score > $1.score : $0.order < $1.order }
            .prefix(maxMatches).map(\.pick)
        for pick in mostPicked.prefix(maxMostPicked) where !result.contains(where: { $0.id == pick.id }) {
            result.append(pick)
        }
        return result
    }

    /// Words of three letters or more, so "the" matters no more than it has to.
    static func tokens(_ text: String) -> Set<String> {
        let common: Set<String> = ["the", "and", "for", "that", "this", "with", "was", "are", "you", "not", "but", "from"]
        return Set(VaultNoteNames.matchKey(text).components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 3 && !common.contains($0) })
    }

    public static func prompt(itemTitle: String, words: String, candidates: [VaultPick]) -> String {
        let list = candidates.enumerated().map { index, pick in
            "\(index + 1). \(pick.kind == .tag ? "tag" : "note"): \(pick.name)"
        }.joined(separator: "\n")
        return "Source: \(itemTitle)\nNote: \(words.prefix(maxWordsCharacters))\n\nList:\n\(list)\n\nNumbers:"
    }

    /// Anything that isn't a number in the list is dropped.
    public static func parse(_ reply: String, candidates: [VaultPick]) -> [VaultPick] {
        var result: [VaultPick] = []
        for part in reply.components(separatedBy: CharacterSet.decimalDigits.inverted) {
            guard let number = Int(part), candidates.indices.contains(number - 1) else { continue }
            let pick = candidates[number - 1]
            if !result.contains(where: { $0.id == pick.id }) { result.append(pick) }
            if result.count == maxSuggestions { break }
        }
        return result
    }
}
