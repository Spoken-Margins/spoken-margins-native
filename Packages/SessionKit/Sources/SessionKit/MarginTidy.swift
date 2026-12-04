import Foundation

/// A tidier version of a spoken Margin's transcript, and the check that keeps a rewrite honest (#4339).
///
/// `MarginTidy.fillerOnly` is the version every iPhone can offer with no model: it removes fillers, an immediately
/// repeated word and a spoken run-up at the very start, and puts the spacing and capital letters right. It never
/// removes "like", "actually", "just" or "right": they carry meaning too often. It only removes, so it is not run through
/// `MarginTidyGuard`, which is what a model's rewrite must pass before the author is shown it. Pure functions over strings:
/// no screen or store uses them yet.
public enum MarginTidy {
    /// `text` with the fillers, an immediately repeated word and a spoken run-up taken out; the same text when there
    /// is nothing to take out or nothing would be left.
    ///
    /// Words inside a quotation are left as they were said. Text in another language is left alone: a word from the
    /// common function words of German, Dutch, French, Spanish or Portuguese rules the text out, and "um" and "er", which
    /// are real words there ("he", "at"), only count as fillers when the text also has an English function word.
    public static func fillerOnly(_ text: String) -> String {
        var tokens = text.split(whereSeparator: \.isWhitespace).map(Token.init)
        // A lone punctuation mark ("um , the") belongs to the word before it.
        var merged: [Token] = []
        for token in tokens {
            if token.core.isEmpty, token.text.allSatisfy(\.isPunctuation), var last = merged.last, !last.core.isEmpty {
                last.trailing += token.leading
                merged[merged.count - 1] = last
            } else {
                merged.append(token)
            }
        }
        tokens = merged
        guard tokens.contains(where: { !$0.core.isEmpty }), !looksForeign(tokens) else { return text }
        // Nothing but fillers: there is nothing to say once they are gone, so the text is left as it was.
        guard tokens.contains(where: { !DeterministicInterjectionCleanup.unambiguousFillers.contains($0.core.lowercased())
            && !["um", "er"].contains($0.core.lowercased()) }) else { return text }
        let hasEnglishEvidence = hasEnglishFunctionWord(tokens)
        let protected = quotedIndices(tokens)
        var removed = Set<Int>()

        /// Takes out `range`; its sentence-ending marks move to `previous`, the word before it.
        func remove(_ range: ClosedRange<Int>, after previous: Int?) {
            if let previous {
                // A filler set off by commas on both sides takes the pair with it: "the result, um, was" -> "the result was".
                let lastRemoved = tokens[range.upperBound].trailing
                if lastRemoved.contains(where: { ",;:".contains($0) }), tokens[previous].trailing.contains(where: { ",;:".contains($0) }),
                   !tokens[previous].trailing.contains(where: { ".!?".contains($0) }) {
                    tokens[previous].trailing = tokens[previous].trailing.filter { !",;:".contains($0) }
                }
                let ending = String(tokens[range.upperBound].trailing.filter { ".!?".contains($0) })
                if !ending.isEmpty, !tokens[previous].trailing.contains(where: { ".!?".contains($0) }) {
                    tokens[previous].trailing = tokens[previous].trailing.filter { !",;:".contains($0) } + ending
                }
            }
            removed.formUnion(range)
        }

        // Fillers. "um" and "er" are words in other languages, so they need English around them.
        var previous: Int?
        for index in tokens.indices {
            let word = tokens[index].core.lowercased()
            let isFiller = DeterministicInterjectionCleanup.unambiguousFillers.contains(word)
                && (hasEnglishEvidence || !["um", "er"].contains(word)) && !protected.contains(index)
            if isFiller { remove(index...index, after: previous) } else { previous = index }
        }

        // An isolated "you know": set off by punctuation, or the ends of the text, on both sides. "You know?" is a question.
        let remaining = tokens.indices.filter { !removed.contains($0) }
        var stack: [Int] = []
        var position = 0
        while position < remaining.count {
            let you = remaining[position]
            if position + 1 < remaining.count {
                let know = remaining[position + 1]
                let opens = stack.isEmpty || tokens[stack[stack.count - 1]].trailing.contains(where: { ",.!?;:".contains($0) })
                let closes = position + 2 == remaining.count || tokens[know].trailing.contains(where: { ",.!;:".contains($0) })
                if tokens[you].core.lowercased() == "you", tokens[know].core.lowercased() == "know",
                   tokens[you].leading.isEmpty, tokens[know].leading.isEmpty, opens, closes,
                   !protected.contains(you), !protected.contains(know) {
                    remove(you...know, after: stack.last)
                    position += 2
                    continue
                }
            }
            stack.append(you)
            position += 1
        }

        // An immediately repeated word: nothing between the two but a space.
        let afterFillers = tokens.indices.filter { !removed.contains($0) }
        var last: Int?
        for index in afterFillers {
            if let first = last, tokens[first].trailing.isEmpty, tokens[index].leading.isEmpty,
               !protected.contains(first), !protected.contains(index),
               tokens[index].core.rangeOfCharacter(from: .letters) != nil,
               tokens[first].core.lowercased() == tokens[index].core.lowercased(),
               !["had", "that", "so"].contains(tokens[index].core.lowercased()),
               !isRepeatedName(tokens, first: first, second: index) {
                tokens[first].trailing = tokens[index].trailing
                removed.insert(index)
                continue
            }
            last = index
        }

        // A spoken run-up at the very start.
        let order = tokens.indices.filter { !removed.contains($0) }
        if order.count > 1, !protected.contains(order[0]) {
            let first = tokens[order[0]]
            let lowered = first.core.lowercased()
            let plainOrComma = first.leading.isEmpty && (first.trailing.isEmpty || first.trailing == ",")
            let second = tokens[order[1]]
            // "So" is a run-up only before a word that starts a new thought, or after a comma: "So true" and "So do I" are said content.
            func runUp(_ token: Token, followedBy next: Token?) -> Bool {
                token.trailing == "," || next.map { startsAThought.contains($0.core.lowercased()) } == true
            }
            if lowered == "so", plainOrComma, runUp(first, followedBy: second) {
                removed.insert(order[0])
            } else if ["okay", "ok"].contains(lowered), plainOrComma, order.count > 2, second.core.lowercased() == "so",
                      second.leading.isEmpty, second.trailing.isEmpty || second.trailing == ",",
                      runUp(second, followedBy: tokens[order[2]]) {
                removed.formUnion([order[0], order[1]])
            } else if lowered == "well", first.leading.isEmpty, first.trailing == "," {
                removed.insert(order[0])
            }
        }

        let kept = tokens.indices.filter { !removed.contains($0) }
        guard !removed.isEmpty, kept.contains(where: { !tokens[$0].core.isEmpty }) else { return text }
        // A word that now follows a removal at the start of the text, or after a sentence end, takes a capital letter.
        var pieces: [String] = []
        var gap = false
        var before: Int?
        for index in tokens.indices {
            if removed.contains(index) { gap = true; continue }
            var token = tokens[index]
            let startsSentence = before.map { endsSentence(tokens[$0]) } ?? true
            if gap, startsSentence { token.core = capitalizingFirstLetter(token.core) }
            gap = false
            before = index
            pieces.append(token.text)
        }
        var result = pieces.joined(separator: " ")
        // The comma that opened the text, or ends it, is left over from a removed word.
        while let first = result.first, ",;:".contains(first) { result.removeFirst() }
        while let end = result.last, ",;:".contains(end) { result.removeLast() }
        return result
    }

    // MARK: Tokens

    /// A whitespace-separated piece: punctuation in front, the word, punctuation behind.
    private struct Token {
        var leading: String
        var core: String
        var trailing: String
        var text: String { leading + core + trailing }

        init(_ piece: Substring) {
            let characters = Array(piece)
            let isWordCharacter: (Character) -> Bool = { $0.isLetter || $0.isNumber }
            var start = 0
            while start < characters.count, !isWordCharacter(characters[start]) { start += 1 }
            var end = characters.count
            while end > start, !isWordCharacter(characters[end - 1]) { end -= 1 }
            leading = String(characters[..<start])
            core = String(characters[start..<end])
            trailing = String(characters[end...])
            if core.isEmpty { leading = String(piece); trailing = "" }
        }
    }

    /// A full stop, question or exclamation mark ends a sentence; an ellipsis does not.
    private static func endsSentence(_ token: Token) -> Bool {
        guard let last = token.trailing.last(where: { !"\"'”’)]".contains($0) }), ".!?".contains(last) else { return false }
        return !token.trailing.contains("..") && !token.trailing.contains("…")
    }

    /// The tokens inside a quotation: from one that opens with a quote mark to one that closes with it.
    private static func quotedIndices(_ tokens: [Token]) -> Set<Int> {
        var inside = Set<Int>()
        var open = false
        for (index, token) in tokens.enumerated() {
            let opens = token.leading.contains(where: { "\"“‘".contains($0) })
            let closes = token.trailing.contains(where: { "\"”’".contains($0) })
            if opens { open = true }
            if open { inside.insert(index) }
            if closes { open = false }
        }
        return inside
    }

    /// "Bora Bora", "Duran Duran": two capitalised copies that are not the start of a sentence are a name, not a stutter.
    private static func isRepeatedName(_ tokens: [Token], first: Int, second: Int) -> Bool {
        guard tokens[first].core != "I", tokens[first].core.first?.isUppercase == true, tokens[second].core.first?.isUppercase == true else { return false }
        let previous = (0..<first).last { !tokens[$0].core.isEmpty }
        return previous.map { !endsSentence(tokens[$0]) } ?? false
    }

    /// Only a word with plain lower-case letters is capitalised: "iOS", "eBay" and "ß" are left as they are.
    private static func capitalizingFirstLetter(_ value: String) -> String {
        guard let first = value.first, first.isLowercase, value.dropFirst().allSatisfy({ !$0.isUppercase }) else { return value }
        let upper = first.uppercased()
        return upper.count == 1 ? upper + String(value.dropFirst()) : value
    }

    /// Words that open a new thought after "so": "so I think", "so the result".
    private static let startsAThought: Set<String> = [
        "the", "a", "an", "i", "we", "they", "you", "he", "she", "it", "this", "that", "there", "these", "those", "my", "our",
        "their", "his", "her", "what", "how", "when", "if", "in", "on", "at", "and", "but", "then", "as", "for", "basically",
        "anyway", "yeah", "yes", "okay", "ok", "first", "now", "um", "uh",
    ]

    /// Whether `text` reads as another language by the same test `fillerOnly` uses to leave it alone.
    static func isForeign(_ text: String) -> Bool {
        looksForeign(text.split(whereSeparator: \.isWhitespace).map(Token.init))
    }

    /// Whether `text` has an English function word.
    static func isEnglish(_ text: String) -> Bool {
        hasEnglishFunctionWord(text.split(whereSeparator: \.isWhitespace).map(Token.init))
    }

    /// Whether a common function word of another language rules the text out, or most of its letters are not Latin.
    private static func looksForeign(_ tokens: [Token]) -> Bool {
        let words = tokens.map { $0.core.lowercased() }
        if words.contains(where: { foreignFunctionWords.contains($0) }) { return true }
        let letters = tokens.flatMap { $0.core }.filter { $0.isLetter }
        guard !letters.isEmpty else { return false }
        let notLatin = letters.filter { !$0.isASCII && !"áàâäãåçéèêëíìîïñóòôöõúùûüýÿœæ".contains($0.lowercased()) }.count
        return Double(notLatin) / Double(letters.count) > 0.2
    }

    /// Whether there is at least one English function word ("a" alone does not count: it is a word in other languages).
    private static func hasEnglishFunctionWord(_ tokens: [Token]) -> Bool {
        tokens.contains { englishFunctionWords.contains($0.core.lowercased()) }
    }

    private static let englishFunctionWords: Set<String> = [
        "the", "an", "and", "of", "to", "in", "is", "was", "it", "that", "this", "i", "we", "not", "for", "on", "with", "as",
        "are", "be", "but", "have", "has", "they", "you", "so", "there", "what", "from", "by", "at", "or", "if", "my", "would",
        "can", "do", "just", "about", "he", "she", "his", "her", "were", "which", "when", "then", "because", "like", "think",
    ]

    /// Common function words that are not English words, from the languages most likely to be spoken into a Margin.
    private static let foreignFunctionWords: Set<String> = [
        "ist", "und", "der", "das", "nicht", "ich", "ein", "eine", "einen", "mit", "auf", "dass", "wir", "sie", "auch", "aber",
        "het", "een", "niet", "ik", "zijn", "dat", "je", "ook", "maar", "wat",
        "est", "une", "les", "des", "que", "qui", "dans", "pour", "avec", "c'était", "pas",
        "el", "los", "las", "una", "por", "muy", "pero", "esto", "está",
        "não", "uma", "são", "então", "isso", "é", "ele", "ela", "foi",
    ]
}

/// What a proposed tidy version must pass before its author is shown it (#4339). It catches a rewrite that lost or
/// invented meaning: a number, a name, a quotation or a negation gone, a text much shorter or longer than what was said,
/// or a long stretch lifted from the passage the Margin sits on. Pure: the filler-only tidy passes it by construction, and
/// a model's rewrite that fails it is dropped for the filler-only one.
public enum MarginTidyGuard {
    public enum Rejection: Equatable, Sendable {
        case emptyOriginal
        case emptyProposal
        case numberMissing(String)
        case nameMissing(String)
        case quotationMissing(String)
        case negationDropped
        /// The proposal speaks as a person the speaker never used: "I think" becoming "We think" (#5548, Apple's model on
        /// the eval's asr-name Margin, 2026-12-01).
        case personChanged(String)
        /// A capitalised word, not first in its sentence, that the speaker never said: a name the model brought in,
        /// usually from the passage ("the colonel" becoming "Colonel Varga").
        case nameAdded(String)
        /// The Margin was said in another language and the proposal is in English.
        case languageChanged
        case tooShort
        case tooLong
        case copiedFromPassage
    }

    /// Words of 40% to 110% of the original's, or, for a note of up to `shortNoteWords`, up to `shortNoteSlack` more.
    static let lengthRange = 0.4...1.1
    static let shortNoteSlack = 2
    /// The slack applies only to a note of at most this many spoken words; a longer one already has room in its 110%.
    static let shortNoteWords = 10
    /// A run this long that is in the passage and not in the original was lifted from the passage.
    static let copiedRunLength = 8

    public static func accepts(original: String, proposal: String, passage: String = "") -> Bool {
        rejection(original: original, proposal: proposal, passage: passage) == nil
    }

    /// The first rule the proposal breaks, or nil.
    public static func rejection(original: String, proposal: String, passage: String = "") -> Rejection? {
        let originalWords = words(original)
        let proposalWords = words(proposal)
        guard !originalWords.isEmpty else { return .emptyOriginal }
        guard !proposalWords.isEmpty else { return .emptyProposal }

        // Every number, by its value: "forty two", "forty-two" and "42" are the same number, and so are "two thousand"
        // and "2,000". "percent" may become "%". "one" after "the", "this", "no" and the like is a pronoun
        // ("the one by Chen"), not a count.
        let proposalValues = Set(numberPhrases(in: proposalWords).map(\.value))
        for phrase in numberPhrases(in: originalWords) where !proposalValues.contains(phrase.value) {
            return .numberMissing(phrase.text)
        }
        // A number inside a longer token ("1990s", "5-year", "COVID-19", "4:30", "3pm", "21st", "10x") keeps its digits.
        let proposalDigitRuns = Set(digitRuns(in: proposal))
        for word in originalWords where word.contains(where: \.isNumber) && numberValue(word) == nil {
            for run in digitRuns(in: word) where !proposalDigitRuns.contains(run) { return .numberMissing(word) }
        }
        // A number word inside a longer token ("one-third", "three-quarters") is kept as said, hyphen or space.
        let proposalLower = " " + proposalWords.map { $0.lowercased() }.joined(separator: " ") + " "
        for word in originalWords {
            let parts = word.lowercased().split(separator: "-").map(String.init)
            guard parts.count > 1, parts.contains(where: { numberWordValues[$0] != nil }),
                  !parts.allSatisfy({ numberWordValues[$0] != nil }) else { continue }
            if !proposalLower.contains(" " + parts.joined(separator: "-") + " "),
               !proposalLower.contains(" " + parts.joined(separator: " ") + " ") { return .numberMissing(word) }
        }
        let saysPercent: ([String]) -> Bool = { $0.contains { $0.lowercased() == "percent" } }
        if saysPercent(originalWords) || original.contains("%"), !saysPercent(proposalWords), !proposal.contains("%") {
            return .numberMissing("percent")
        }

        // Every capitalised word that is not the first of a sentence.
        // "Sarah's" and "Sarah" are the same name, and "Jean-Luc" is kept when either part is.
        // A name speech recognition misheard may come back spelled as the passage spells it ("Hendrix" -> "Hendricks", #5548).
        let proposalNames = Set(proposalWords.flatMap(nameStems))
        // Only a name the passage does not hold can be misheard, and only into one the speaker did not also say: "Sarah"
        // stays "Sarah" when the passage names her, and "Hendrix" does not merge into a "Hendricks" said beside it.
        let passageNames = capitalisedWords(in: passage)
        let passageLower = Set(words(passage).flatMap(nameStems).map { $0.lowercased() })
        let originalNameLower = Set(originalWords.flatMap(nameStems).map { $0.lowercased() })
        let proposalMidSentenceNames = Set(capitalisedMidSentenceWords(in: proposal).flatMap(nameStems))
        for name in capitalisedMidSentenceWords(in: original) where !nameStems(name).contains(where: proposalNames.contains) {
            let respelled = nameStems(name).contains { stem in
                !calendarWords.contains(stem.lowercased()) && !passageLower.contains(stem.lowercased()) && passageNames.contains { candidate in
                    proposalMidSentenceNames.contains(candidate) && !originalNameLower.contains(candidate.lowercased())
                        && soundsAlike(stem, candidate)
                }
            }
            if !respelled { return .nameMissing(name) }
        }

        // Every quoted span, verbatim.
        // (Any quote style will do for the proposal's marks; the words between them must be the same.)
        let proposalSpans = Set(quotedSpans(in: proposal))
        for span in quotedSpans(in: original) where !proposalSpans.contains(span) { return .quotationMissing(span) }

        // As many negations as were said, or more. A false start said twice ("it's not, it's not the whole story",
        // "no no no") counts once: tidying it away is the point.
        if negationCount(in: proposalWords) < negationCount(in: originalWords, collapsingRepeats: true) { return .negationDropped }

        // No first or second person the speaker never used. "I" may not become "we", and no "you" or "I" appears from
        // nowhere. One that goes away is not checked: removing a "you know" or a false start is what a tidy does.
        let originalPersons = Set(originalWords.compactMap(person))
        if let added = proposalWords.first(where: { person($0).map { !originalPersons.contains($0) } ?? false }) {
            return .personChanged(added)
        }

        // No name the speaker did not say.
        let originalLowerSet = Set(originalWords.flatMap { word in
            [word.lowercased()] + word.lowercased().split(separator: "-").map(String.init) + nameStems(word).map { $0.lowercased() }
        })
        // A title written short ("Dr" for "doctor") is not a new name.
        let spokenTitles = ["dr": "doctor", "mr": "mister", "mrs": "missus", "ms": "miz", "prof": "professor", "st": "saint"]
        for name in capitalisedMidSentenceWords(in: proposal) {
            let bare = name.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            if let spoken = spokenTitles[bare], originalLowerSet.contains(spoken) || originalLowerSet.contains(bare) { continue }
            let stems = nameStems(name).map { $0.lowercased() } + [name.lowercased()]
            if stems.contains(where: originalLowerSet.contains) { continue }
            // A name the passage spells that speech recognition wrote as ordinary words ("doctor oak for" -> "Dr. Okafor").
            if nameStems(name).allSatisfy({ stem in passageNames.contains(stem) && misheardAsWords(stem, originalWords) }) { continue }
            return .nameAdded(name)
        }

        // Said in another language, answered in English.
        if MarginTidy.isForeign(original), !MarginTidy.isForeign(proposal), MarginTidy.isEnglish(proposal) { return .languageChanged }

        let spokenOriginal = spokenWordCount(originalWords), spokenProposal = spokenWordCount(proposalWords)
        let ratio = Double(spokenProposal) / Double(spokenOriginal)
        if ratio < lengthRange.lowerBound { return .tooShort }
        // A short note may grow by a couple of words when a misheard phrase is fixed ("too tango" -> "two to tango") or a
        // word becomes a contraction ("there" -> "they're"), #5548.
        if ratio > lengthRange.upperBound, spokenOriginal > shortNoteWords || spokenProposal > spokenOriginal + shortNoteSlack {
            return .tooLong
        }

        // No stretch taken from the passage that the speaker did not say.
        if !passage.isEmpty {
            // What the speaker said, with and without the fillers a tidy takes out: removing "uh" joins words into new runs.
            let originalRuns = runs(normalized(originalWords)).union(runs(normalized(words(MarginTidy.fillerOnly(original)))))
            let passageRuns = runs(normalized(words(passage)))
            let normalizedProposal = normalized(proposalWords)
            if normalizedProposal.count >= copiedRunLength {
                for start in 0...(normalizedProposal.count - copiedRunLength) {
                    let run = normalizedProposal[start..<start + copiedRunLength].joined(separator: " ")
                    if passageRuns.contains(run), !originalRuns.contains(run) { return .copiedFromPassage }
                }
            }
        }
        return nil
    }

    // MARK: Pieces

    enum Person { case firstSingular, firstPlural, second }

    /// Which first or second person `word` speaks as, or nil. "Your" and "you're" are the same person, so a grammar fix
    /// between them is never a change of person.
    static func person(_ word: String) -> Person? {
        guard word != "US" else { return nil } // the country
        switch word.lowercased().replacingOccurrences(of: "’", with: "'") {
        // "im" and "ive" are how speech recognition sometimes writes "I'm" and "I've"; "let's" is "let us".
        case "i", "me", "my", "mine", "myself", "i'm", "i've", "i'd", "i'll", "im", "ive": return .firstSingular
        case "we", "us", "our", "ours", "ourselves", "we're", "we've", "we'd", "we'll", "let's": return .firstPlural
        case "you", "your", "yours", "yourself", "yourselves", "you're", "you've", "you'd", "you'll", "y'all", "ya", "yer": return .second
        default: return nil
        }
    }

    /// Every capitalised word of `text`, wherever it stands, without a possessive: a passage's names include the one that
    /// starts a sentence ("Hendricks and colleagues argued").
    private static func capitalisedWords(in text: String) -> Set<String> {
        Set(words(text).flatMap(nameStems).filter { $0.first?.isUppercase == true && $0.count >= minimumRespelledLength })
    }

    /// Months and days are capitalised in mid-sentence but are not names a listener could have misheard: "March" never
    /// becomes a passage's "Marsh" (#5548 review).
    static let calendarWords: Set<String> = [
        "january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november",
        "december", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
    ]

    /// Names shorter than this are never respelled: "Tom" and "Tim" are different people, not one misheard.
    static let minimumRespelledLength = 4

    /// Whether `heard` and `name` are one name spelled two ways: the same first letter, both at least
    /// `minimumRespelledLength` long, and once "ck", "x" and "ph" are written one way, at most one edit apart, or two for
    /// a name of seven letters or more ("Hendrix" and "Hendricks", "oak for" and "Okafor").
    static func soundsAlike(_ heard: String, _ name: String) -> Bool {
        let rawA = heard.lowercased().filter(\.isLetter), rawB = name.lowercased().filter(\.isLetter)
        guard rawA.count >= minimumRespelledLength, rawB.count >= minimumRespelledLength, rawA.first == rawB.first, rawA != rawB else { return false }
        let a = Array(spelledAsSaid(rawA)), b = Array(spelledAsSaid(rawB))
        return editDistance(a, b) <= (max(rawA.count, rawB.count) >= 7 ? 2 : 1)
    }

    /// Whether `name` is what two or three of the speaker's words in a row sound like: "oak for" for "Okafor". One word
    /// is never enough: "a grand total" must not become "a Grant total" because the passage names a Grant.
    private static func misheardAsWords(_ name: String, _ spoken: [String]) -> Bool {
        let parts = spoken.map { word -> String in nameStems(word).joined().lowercased().filter(\.isLetter) }
        for start in parts.indices {
            for length in 2...3 where start + length <= parts.count {
                let joined = parts[start..<start + length].joined()
                if soundsAlike(joined, name) { return true }
            }
        }
        return false
    }

    /// Letters that spell one sound written one way, so "Hendrix" and "Hendricks" compare as the same.
    private static func spelledAsSaid(_ word: String) -> String {
        word.replacingOccurrences(of: "ck", with: "k").replacingOccurrences(of: "x", with: "ks")
            .replacingOccurrences(of: "ph", with: "f")
    }

    /// Edits between `a` and `b`, a swap of two neighbouring letters counting as one ("oakfor" and "okafor").
    private static func editDistance(_ a: [Character], _ b: [Character]) -> Int {
        guard !a.isEmpty, !b.isEmpty else { return max(a.count, b.count) }
        var d = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in 0...a.count { d[i][0] = i }
        for j in 0...b.count { d[0][j] = j }
        for i in 1...a.count {
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                d[i][j] = min(d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + cost)
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] { d[i][j] = min(d[i][j], d[i - 2][j - 2] + 1) }
            }
        }
        return d[a.count][b.count]
    }

    /// The name without a possessive, and its hyphenated parts: "Sarah's" -> ["Sarah"], "Jean-Luc" -> ["Jean", "Luc"].
    static func nameStems(_ word: String) -> [String] {
        var base = word
        for suffix in ["'s", "'"] where base.hasSuffix(suffix) { base = String(base.dropLast(suffix.count)); break }
        return base.split(separator: "-").map(String.init).filter { !$0.isEmpty }
    }

    /// Words as spoken: a hyphenated word is its parts, a contraction is two ("can't", "we're"), so "it is" and "it's" weigh the same in the length check.
    private static func spokenWordCount(_ words: [String]) -> Int {
        words.reduce(0) { total, word in
            let lowered = word.lowercased()
            let contracted = ["n't", "'re", "'ve", "'ll", "'m", "'d"].contains { lowered.hasSuffix($0) }
            // "twenty-five" and "twenty five" weigh the same.
            return total + max(lowered.split(separator: "-").count, 1) + (contracted ? 1 : 0)
        }
    }

    /// Whitespace-separated words with the punctuation around them trimmed (inner apostrophes and hyphens stay;
    /// a curly apostrophe becomes a straight one).
    static func words(_ text: String) -> [String] {
        text.replacingOccurrences(of: "’", with: "'").split(whereSeparator: \.isWhitespace).map { piece in
            piece.trimmingCharacters(in: CharacterSet.alphanumerics.inverted.subtracting(CharacterSet(charactersIn: "'’")))
                .trimmingCharacters(in: CharacterSet(charactersIn: "'’"))
        }.filter { !$0.isEmpty }
    }

    /// Lowercased words without punctuation, for comparing runs.
    private static func normalized(_ words: [String]) -> [String] {
        words.map { $0.lowercased().filter { $0.isLetter || $0.isNumber } }.filter { !$0.isEmpty }
    }

    private static func runs(_ words: [String]) -> Set<String> {
        guard words.count >= copiedRunLength else { return [] }
        return Set((0...(words.count - copiedRunLength)).map { words[$0..<$0 + copiedRunLength].joined(separator: " ") })
    }

    /// Titles whose full stop does not end a sentence.
    private static let abbreviatedTitles: Set<String> = ["dr", "mr", "mrs", "ms", "prof", "st"]

    private static func capitalisedMidSentenceWords(in text: String) -> [String] {
        var names: [String] = [], startOfSentence = true
        for piece in text.split(whereSeparator: \.isWhitespace) {
            let word = words(String(piece)).first ?? ""
            if !word.isEmpty, !startOfSentence, word.first?.isUppercase == true, word != "I", !word.hasPrefix("I'"), !word.hasPrefix("I’") {
                names.append(word)
            }
            if !word.isEmpty { startOfSentence = false }
            if let last = piece.last(where: { !"\"'”’)]”".contains($0) }), ".!?".contains(last),
               !abbreviatedTitles.contains(word.lowercased()) { startOfSentence = true }
        }
        return names
    }

    private static func quotedSpans(in text: String) -> [String] {
        let patterns = ["\"([^\"]+)\"", "“([^”]+)”", "(?<![A-Za-z0-9])'([^']+)'(?![A-Za-z0-9])", "(?<![A-Za-z0-9])‘([^’]+)’(?![A-Za-z0-9])"]
        var spans: [String] = []
        for pattern in patterns {
            guard let expression = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(text.startIndex..., in: text)
            for match in expression.matches(in: text, range: range) where match.numberOfRanges > 1 {
                if let inner = Range(match.range(at: 1), in: text) { let span = normalizedSpan(String(text[inner])); if !span.isEmpty { spans.append(span) } }
            }
        }
        return spans
    }

    /// A quoted span compared by its words: punctuation at the ends ("no way,") and the apostrophe style do not matter.
    private static func normalizedSpan(_ span: String) -> String {
        span.replacingOccurrences(of: "’", with: "'")
            .trimmingCharacters(in: CharacterSet.alphanumerics.inverted.union(.whitespacesAndNewlines))
            .lowercased()
    }

    private static let negations: Set<String> = [
        "not", "no", "never", "nothing", "none", "neither", "nor", "without", "cannot", "nobody", "nowhere",
    ]

    /// Words before a "one" that make it a pronoun rather than a number.
    private static let pronounOneLeaders: Set<String> = ["the", "this", "that", "which", "each", "every", "any", "no", "another"]

    /// Every run of digits in `text`, with thousands commas removed ("3,400" is "3400").
    static func digitRuns(in text: String) -> [String] {
        var runs: [String] = [], current = ""
        let characters = Array(text)
        for (index, character) in characters.enumerated() {
            if character.isNumber { current.append(character); continue }
            if character == ",", !current.isEmpty, index + 1 < characters.count, characters[index + 1].isNumber { continue }
            if !current.isEmpty { runs.append(current); current = "" }
        }
        if !current.isEmpty { runs.append(current) }
        return runs
    }

    /// The value of a token that is wholly a number written in digits ("3,400", "9.5"), else nil.
    private static func numberValue(_ word: String) -> Double? {
        let lowered = word.lowercased()
        guard lowered.first?.isNumber == true else { return nil }
        return Double(lowered.replacingOccurrences(of: ",", with: ""))
    }

    /// Words after a "one" that make it a count even after "the" ("the one percent", "the one in five").
    private static let countAfterOne: Set<String> = ["percent", "in", "of", "out", "per"]

    /// The numbers said in `words`, each with its value and how it was written: digit runs ("3,400", "9.5") and runs of
    /// number words ("forty two", "twenty-five", "two hundred and five", "two thousand").
    static func numberPhrases(in words: [String]) -> [(text: String, value: Double)] {
        var result: [(text: String, value: Double)] = []
        var pieces: [String] = [], total = 0.0, current = 0.0, inPhrase = false
        func finish() {
            if inPhrase { result.append((pieces.joined(separator: " "), total + current)) }
            pieces = []; total = 0; current = 0; inPhrase = false
        }
        for (index, raw) in words.enumerated() {
            let lowered = raw.lowercased()
            if let value = numberValue(lowered) {
                finish()
                result.append((raw, value))
                continue
            }
            let parts = lowered.split(separator: "-").map(String.init)
            if parts.allSatisfy({ numberWordValues[$0] != nil }) {
                let next = index + 1 < words.count ? words[index + 1].lowercased() : ""
                if parts == ["one"], !inPhrase, index > 0, pronounOneLeaders.contains(words[index - 1].lowercased()),
                   numberWordValues[next] == nil, numberValue(next) == nil, !countAfterOne.contains(next) { continue }
                for part in parts {
                    let value = numberWordValues[part]!
                    if value == 100 {
                        current = max(current, 1) * 100
                    } else if value >= 1_000 {
                        total += max(current, 1) * value
                        current = 0
                    } else {
                        let tens = current.truncatingRemainder(dividingBy: 100)
                        let continues = current == 0 || tens == 0 || (tens >= 20 && tens.truncatingRemainder(dividingBy: 10) == 0 && value < 10)
                        if !continues || (current == 0 && total == 0 && inPhrase) { finish() }
                        current += value
                    }
                    pieces.append(part)
                    inPhrase = true
                }
                continue
            }
            if lowered == "and", inPhrase, index + 1 < words.count, numberWordValues[words[index + 1].lowercased()] != nil, current >= 100 { continue }
            finish()
        }
        finish()
        return result
    }

    private static let numberWordValues: [String: Double] = [
        "zero": 0, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10,
        "eleven": 11, "twelve": 12, "thirteen": 13, "fourteen": 14, "fifteen": 15, "sixteen": 16, "seventeen": 17, "eighteen": 18,
        "nineteen": 19, "twenty": 20, "thirty": 30, "forty": 40, "fifty": 50, "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90,
        "hundred": 100, "thousand": 1_000, "million": 1_000_000, "billion": 1_000_000_000,
    ]

    /// Negations in `words`. With `collapsingRepeats`, a negation counts once when it is part of a stretch said twice in a
    /// row (fillers aside): a false start ("I'm not, I'm not sure", "it's not, it's not") is said twice and meant once.
    /// "no no no" counts once too. A double negative ("not not true", "I'm not saying it's not") counts twice.
    private static func negationCount(in words: [String], collapsingRepeats: Bool) -> Int {
        guard collapsingRepeats else { return negationCount(in: words) }
        let spoken = words.map { $0.lowercased().replacingOccurrences(of: "’", with: "'") }
            .filter { !DeterministicInterjectionCleanup.unambiguousFillers.contains($0) }
        var count = 0, lastNegation: (word: String, index: Int)?
        for (index, word) in spoken.enumerated() where negations.contains(word) || word.hasSuffix("n't") {
            if let last = lastNegation, last.word == word, index - last.index <= 3,
               repeatsStretch(spoken, previous: last.index, current: index) {
                lastNegation = (word, index)
                continue
            }
            count += 1
            lastNegation = (word, index)
        }
        return count
    }

    /// Whether the words ending at `current` repeat the same number of words ending at `previous` ("it's not, it's not").
    /// Two negations side by side repeat only for "no" ("no no"): "not not" is a double negative.
    private static func repeatsStretch(_ spoken: [String], previous: Int, current: Int) -> Bool {
        let length = current - previous
        if length == 1 { return spoken[current] == "no" }
        guard previous - length + 1 >= 0 else { return false }
        return Array(spoken[(previous + 1)...current]) == Array(spoken[(previous - length + 1)...previous])
    }

    private static func negationCount(in words: [String]) -> Int {
        words.filter { word in
            let lowered = word.lowercased().replacingOccurrences(of: "’", with: "'")
            return negations.contains(lowered) || lowered.hasSuffix("n't")
        }.count
    }
}
