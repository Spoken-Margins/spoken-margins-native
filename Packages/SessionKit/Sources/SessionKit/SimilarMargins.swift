import Foundation

/// Margins about the same thing on different items (#6353): "Goes with your Margin on Hard Fork". Runs on the phone with
/// no model: two Margins go together when they share enough content words (a plural, a past tense and an "-ing" count as
/// the same word). Only Margins on different items are joined, since one item's Margins already play together. Pure, so
/// `scripts/week_grouping_trial.py` sizes the same rule on a real export by counts alone (its fixture is
/// `Tests/SessionKitCoreTests/Fixtures/similar-margins-table.json`, read by both).
public enum SimilarMargins {
    public struct Entry: Equatable, Sendable {
        public var marginId: String
        public var itemId: String
        public var words: String

        public init(marginId: String, itemId: String, words: String) {
            self.marginId = marginId
            self.itemId = itemId
            self.words = words
        }
    }

    /// Content words two Margins must share at least.
    public static let minimumShared = 2
    /// Shared words over the shorter Margin's content words.
    public static let minimumOverlap = 0.3
    /// A group holds at most this many Margins, so one broad word can't chain the whole week together.
    public static let maximumSize = 4

    /// The groups, each in the order its Margins were given, in the order of each group's first Margin. Margins that go
    /// with nothing are left out. Greedy from the first Margin: a Margin joins the earliest open group whose first Margin
    /// it goes with, so a group never drifts away from where it started.
    public static func groups(_ entries: [Entry]) -> [[String]] {
        let words = entries.map { contentWords($0.words) }
        var groups: [[Int]] = []
        var placed = Set<Int>()
        for (index, entry) in entries.enumerated() where !placed.contains(index) {
            var group = [index]
            for other in entries.indices where other > index && !placed.contains(other) && group.count < maximumSize {
                guard entries[other].itemId != entry.itemId,
                      !group.contains(where: { entries[$0].itemId == entries[other].itemId }),
                      goTogether(words[index], words[other]) else { continue }
                group.append(other)
            }
            if group.count > 1 {
                groups.append(group)
                placed.formUnion(group)
            }
        }
        return groups.map { $0.map { entries[$0].marginId } }
    }

    /// Whether two Margins' content words make them about the same thing.
    public static func goTogether(_ a: Set<String>, _ b: Set<String>) -> Bool {
        let shared = a.intersection(b).count
        guard shared >= minimumShared, let shorter = [a.count, b.count].min(), shorter > 0 else { return false }
        return Double(shared) / Double(shorter) >= minimumOverlap
    }

    /// Lowercased, accents folded, words of four letters or more that aren't common words, each cut to a stem.
    public static func contentWords(_ text: String) -> Set<String> {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        var words = Set<String>()
        var current = ""
        func endWord() {
            defer { current = "" }
            guard current.count >= 4, !stopWords.contains(current) else { return }
            let stemmed = stem(current)
            if stemmed.count >= 3, !stopWords.contains(stemmed) { words.insert(stemmed) }
        }
        for scalar in folded.unicodeScalars {
            if CharacterSet.letters.contains(scalar) || CharacterSet.decimalDigits.contains(scalar) {
                current.unicodeScalars.append(scalar)
            } else if scalar != "'" && scalar != "\u{2019}" {
                endWord()
            }
        }
        endWord()
        return words
    }

    static func stem(_ word: String) -> String {
        var word = word
        for suffix in ["ies", "ing", "ed", "es", "s"] where word.hasSuffix(suffix) && word.count - suffix.count >= 3 {
            word.removeLast(suffix.count)
            if suffix == "ies" { word += "y" }
            break
        }
        // "managed"/"manage", "priced"/"price": a trailing e is dropped too.
        if word.hasSuffix("e"), word.count > 3 { word.removeLast() }
        return word
    }

    /// Common English words that say nothing about what a Margin is about, and the words people say to start one.
    static let stopWords: Set<String> = [
        "about", "above", "actually", "after", "again", "against", "also", "always", "another", "anything", "around",
        "because", "been", "cant", "didnt", "doesnt", "dont", "isnt", "wasnt", "wont", "thats", "before", "being", "below", "between", "both", "cause", "could", "didn", "does", "doesn",
        "doing", "done", "down", "during", "each", "even", "ever", "every", "from", "going", "gonna", "good", "great",
        "have", "having", "here", "into", "just", "know", "like", "little", "look", "lots", "make", "maybe", "margin",
        "mean", "more", "most", "much", "must", "need", "never", "nothing", "only", "other", "over", "part", "point",
        "pretty", "probably", "quite", "really", "right", "said", "same", "says", "should", "since", "some", "something",
        "still", "stuff", "such", "sure", "take", "than", "that", "their", "them", "then", "there", "these", "they",
        "thing", "things", "think", "this", "those", "though", "thought", "through", "time", "today", "very", "want",
        "wasn", "well", "were", "what", "when", "where", "which", "while", "will", "with", "without", "would", "yeah",
        "your", "yours",
    ]
}
