import Foundation

/// Words speech recognition misheard in a spoken Margin, put right before the on-device model sees it (#5548).
///
/// On Apple's model the 2026-12-01 tidy wording fixed misheard words 0 times in 6 (the Test Desk's `tidy-eval`, on
/// #5548): it left "Hendrix" and "doctor oak for" as heard, and turned "doesn't take too tango" into "too long". A small
/// model can't be relied on for these, so the two kinds that can be fixed with no guessing are fixed here, by rule, and
/// the model then tidies the corrected words:
///
/// 1. A set phrase heard as its well-known mishearing ("take too tango", "for all intensive purposes", "should of been").
///    Every entry is several words long and has only one reading, so it never fires on ordinary speech.
/// 2. A name the speaker said, spelled as the passage around the Margin spells it: a capitalised word in mid-sentence
///    that the passage doesn't hold and that is exactly one passage name spelled another way but said the same
///    ("Hendrix" -> "Hendricks"; never "March" -> "Marsh"), or two or three plain words after a spoken title that run
///    together into a passage name and end the name ("doctor oak for's" -> "doctor Okafor's"). A name is never brought in: only a word the speaker said is respelled, and only when one
///    passage name fits. An earlier, looser prompt pulled names from the article into Margins; this can't, because it
///    adds no word.
///
/// Grammar slips (your/you're, there/their) and misheard ordinary words ("input" for "opponent") need the sentence's
/// meaning, so they stay the model's job. Words inside a quotation are left as said. Pure and host-tested.
public enum MarginTidyRespelling {
    /// How much passage on each side is searched for names. Wider than the model's 500 characters: a name costs nothing to
    /// look up, and the one a listener mentions is often a paragraph away ("Dr. Okafor's group" in the eval's passage).
    public static let passageCharactersPerSide = 2_000

    /// `transcript` with its misheard set phrases and names put right, or `transcript` itself when there is nothing to fix.
    public static func apply(_ transcript: String, before: String = "", after: String = "") -> String {
        var tokens = transcript.split(whereSeparator: \.isWhitespace).map(Piece.init)
        guard !tokens.isEmpty else { return transcript }
        var changed = fixPhrases(&tokens)
        let context = BoundedAnchorContext.select(before: before, after: after, maximumCharactersPerSide: passageCharactersPerSide)
        let passage = [context.before, context.after].filter { !$0.isEmpty }.joined(separator: " ")
        if !passage.isEmpty, respellNames(&tokens, passage: passage) { changed = true }
        return changed ? tokens.map(\.text).joined(separator: " ") : transcript
    }

    // MARK: Set phrases

    /// Misheard set phrases, each with the words it should be. Lower case, apostrophes straight. A phrase that can also be
    /// meant as said is left out ("takes to tango naturally", "one in the same folder", "pass mustard", "tow the line").
    static let phrases: [(heard: [String], meant: [String])] = {
        var table: [(String, String)] = [
            ("take too tango", "take two to tango"), ("takes too tango", "takes two to tango"),
            ("for all intensive purposes", "for all intents and purposes"),
            ("case and point", "case in point"),
            ("nip it in the butt", "nip it in the bud"),
            ("deep seeded", "deep-seated"),
            ("a mute point", "a moot point"), ("the mute point", "the moot point"),
            ("peaked my interest", "piqued my interest"), ("peak my interest", "pique my interest"),
            ("peaks my interest", "piques my interest"),
            ("baited breath", "bated breath"),
            ("escape goat", "scapegoat"),
            ("doggy dog world", "dog-eat-dog world"),
            ("wreck havoc", "wreak havoc"),
            ("statue of limitations", "statute of limitations"),
            ("sneak peak", "sneak peek"),
            ("by in large", "by and large"),
            ("in lew of", "in lieu of"),
            ("on tender hooks", "on tenterhooks"),
            ("chalk full of", "chock-full of"),
            ("tongue and cheek", "tongue in cheek"),
            ("slight of hand", "sleight of hand"),
            ("beckon call", "beck and call"),
            ("low and behold", "lo and behold"),
        ]
        // "should of been": only before a past participle, so "would of course" is left alone.
        for modal in ["should", "could", "would", "must", "might"] {
            for participle in ["been", "had", "done", "gone", "seen", "known", "said", "thought", "made", "taken", "got", "gotten"] {
                table.append(("\(modal) of \(participle)", "\(modal) have \(participle)"))
            }
        }
        return table.map { (heard: $0.0.split(separator: " ").map(String.init), meant: $0.1.split(separator: " ").map(String.init)) }
    }()

    private static func fixPhrases(_ tokens: inout [Piece]) -> Bool {
        var changed = false
        var index = 0
        var protected = quoted(tokens)
        while index < tokens.count {
            var matched = false
            for entry in phrases where index + entry.heard.count <= tokens.count {
                let range = index..<(index + entry.heard.count)
                guard range.allSatisfy({ !protected.contains($0) }),
                      zip(range, entry.heard).allSatisfy({ tokens[$0.0].lowered == $0.1 }),
                      joinedPlainly(tokens, range) else { continue }
                var replacement = entry.meant.map { Piece(leading: "", core: $0, trailing: "") }
                replacement[0].leading = tokens[range.lowerBound].leading
                replacement[replacement.count - 1].trailing = tokens[range.upperBound - 1].trailing
                if tokens[range.lowerBound].core.first?.isUppercase == true {
                    replacement[0].core = replacement[0].core.prefix(1).uppercased() + replacement[0].core.dropFirst()
                }
                tokens.replaceSubrange(range, with: replacement)
                protected = quoted(tokens)
                index += replacement.count
                changed = true
                matched = true
                break
            }
            if !matched { index += 1 }
        }
        return changed
    }

    // MARK: Names

    /// Spoken titles a misheard name may follow ("doctor oak for").
    static let titles: Set<String> = ["doctor", "dr", "professor", "prof", "mister", "mr", "mrs", "ms", "missus"]

    private static func respellNames(_ tokens: inout [Piece], passage: String) -> Bool {
        let passageWords = MarginTidyGuard.words(passage)
        let passageLower = Set(passageWords.flatMap(MarginTidyGuard.nameStems).map { $0.lowercased() })
        let names = Set(passageWords.flatMap(MarginTidyGuard.nameStems)
            .filter { $0.first?.isUppercase == true && $0.count >= MarginTidyGuard.minimumRespelledLength && $0.allSatisfy(\.isLetter) })
        guard !names.isEmpty else { return false }
        let saidLower = Set(tokens.flatMap { MarginTidyGuard.nameStems($0.core) }.map { $0.lowercased() })
        /// The one passage name that `heard` sounds like and the speaker did not also say, or nil.
        func onlyName(soundingLike heard: String) -> String? {
            let fits = names.filter { !saidLower.contains($0.lowercased()) && MarginTidyGuard.soundsAlike(heard, $0) }
            return fits.count == 1 ? fits.first : nil
        }
        /// The one passage name that is `heard` spelled another way, or nil. Stricter than sounding alike: a real word
        /// one letter from a name ("March" and "Marsh", "Boston" and "Bostock") is a different word, not a mishearing.
        func onlyName(spelledLike heard: String) -> String? {
            let fits = names.filter { !saidLower.contains($0.lowercased()) && sameSpokenSpelling(heard, $0) }
            return fits.count == 1 ? fits.first : nil
        }

        var changed = false
        let protected = quoted(tokens)
        // A capitalised word in mid-sentence that the passage doesn't hold: "Hendrix" when the passage says "Hendricks".
        var startsSentence = true
        for index in tokens.indices {
            defer {
                if tokens[index].endsSentence, !titles.contains(tokens[index].lowered) { startsSentence = true }
                else if !tokens[index].core.isEmpty { startsSentence = false }
            }
            let piece = tokens[index]
            guard !startsSentence, !protected.contains(index), piece.core.first?.isUppercase == true,
                  piece.core != "I", !piece.core.hasPrefix("I'") else { continue }
            let stems = MarginTidyGuard.nameStems(piece.straightCore)
            guard stems.count == 1, let stem = stems.first, stem.allSatisfy(\.isLetter),
                  !MarginTidyGuard.calendarWords.contains(stem.lowercased()),
                  !passageLower.contains(stem.lowercased()), let name = onlyName(spelledLike: stem) else { continue }
            tokens[index].core = name + piece.core.dropFirst(stem.count)
            changed = true
        }

        // Two or three plain words after a spoken title that run together into a passage name: "doctor oak for's".
        var index = 0
        while index < tokens.count {
            defer { index += 1 }
            guard titles.contains(tokens[index].lowered), !protected.contains(index),
                  tokens[index].trailing.isEmpty || tokens[index].trailing == "." else { continue }
            for length in 2...3 where index + length < tokens.count {
                let range = (index + 1)...(index + length)
                // The run ends the name: a possessive, a punctuation mark or the end of the note follows it, so "the doctor
                // oak for the meeting" and "the doctor will soon call" are left alone.
                let last = tokens[range.upperBound]
                let endsName = last.straightCore.hasSuffix("'s") || !last.trailing.isEmpty || range.upperBound == tokens.count - 1
                guard endsName, range.allSatisfy({ !protected.contains($0) }), joinedPlainly(tokens, range.lowerBound..<range.upperBound + 1),
                      range.allSatisfy({ tokens[$0].isPlainLowercaseWord && !runStopWords.contains(tokens[$0].lowered) }) else { continue }
                let stems = range.map { MarginTidyGuard.nameStems(tokens[$0].straightCore).joined() }
                let heard = stems.joined()
                guard let name = onlyName(soundingLike: heard) else { continue }
                let possessive = last.core.dropFirst(MarginTidyGuard.nameStems(last.straightCore).joined().count)
                let merged = Piece(leading: tokens[range.lowerBound].leading, core: name + possessive, trailing: last.trailing)
                tokens.replaceSubrange(range, with: [merged])
                changed = true
                break
            }
        }
        return changed
    }

    /// Words that are never part of a name heard as words after a title: "the doctor will soon" is not "Wilson".
    static let runStopWords: Set<String> = [
        "will", "would", "can", "could", "should", "shall", "may", "might", "must", "is", "was", "are", "were", "be", "been",
        "has", "had", "have", "did", "does", "do", "said", "says", "told", "the", "a", "an", "to", "of", "in", "on", "at",
        "i", "you", "he", "she", "it", "we", "they", "me", "him", "her", "us", "them", "that", "this", "so", "soon", "then",
        "now", "just", "also", "too", "very", "who", "what", "which",
    ]

    /// Whether `a` and `b` are one name spelled two ways that are said the same: once "ck", "x", "ph", "q", a hard "c",
    /// a silent "h", doubled letters and a final "e" are written one way, the two are the same ("Hendrix" and
    /// "Hendricks", "Jonsson" and "Johnson", "Sara" and "Sarah"). Both at least four letters, and not the same word.
    static func sameSpokenSpelling(_ a: String, _ b: String) -> Bool {
        let rawA = a.lowercased().filter(\.isLetter), rawB = b.lowercased().filter(\.isLetter)
        guard rawA.count >= MarginTidyGuard.minimumRespelledLength, rawB.count >= MarginTidyGuard.minimumRespelledLength,
              rawA != rawB else { return false }
        return spoken(rawA) == spoken(rawB)
    }

    private static func spoken(_ word: String) -> String {
        var w = word.replacingOccurrences(of: "ck", with: "k").replacingOccurrences(of: "x", with: "ks")
            .replacingOccurrences(of: "ph", with: "f").replacingOccurrences(of: "q", with: "k")
        for vowel in ["a", "o", "u"] { w = w.replacingOccurrences(of: "c" + vowel, with: "k" + vowel) }
        // An "h" that follows no c, s, t, p or g is not said ("Johnson", "Sarah").
        var letters: [Character] = []
        for character in w {
            if character == "h", let previous = letters.last, !"cstpg".contains(previous) { continue }
            if character == "h", letters.isEmpty { letters.append(character); continue }
            if let previous = letters.last, previous == character { continue }
            letters.append(character)
        }
        if letters.count > 4, letters.last == "e" { letters.removeLast() }
        return String(letters)
    }

    // MARK: Pieces

    /// Nothing but a space between the words of `range`: no comma or full stop inside a phrase or a name.
    private static func joinedPlainly(_ tokens: [Piece], _ range: Range<Int>) -> Bool {
        range.dropLast().allSatisfy { tokens[$0].trailing.isEmpty } && range.dropFirst().allSatisfy { tokens[$0].leading.isEmpty }
    }

    /// The pieces inside a quotation, from one that opens with a quote mark to one that closes with it.
    private static func quoted(_ tokens: [Piece]) -> Set<Int> {
        var inside = Set<Int>()
        var open = false
        for (index, token) in tokens.enumerated() {
            if token.leading.contains(where: { "\"“‘".contains($0) }) { open = true }
            if open { inside.insert(index) }
            if token.trailing.contains(where: { "\"”’".contains($0) }) { open = false }
        }
        return inside
    }

    /// A whitespace-separated piece: punctuation in front, the word, punctuation behind.
    struct Piece {
        var leading: String
        var core: String
        var trailing: String
        var text: String { leading + core + trailing }
        var straightCore: String { core.replacingOccurrences(of: "’", with: "'") }
        var lowered: String { straightCore.lowercased() }
        var endsSentence: Bool { trailing.contains(where: { ".!?".contains($0) }) }
        /// A lower-case word of letters, a possessive allowed: not a number, a name or a contraction like "isn't".
        var isPlainLowercaseWord: Bool {
            guard !core.contains("-") else { return false }
            let stem = MarginTidyGuard.nameStems(straightCore).joined()
            return !stem.isEmpty && stem.allSatisfy { $0.isLetter && $0.isLowercase }
                && !["not", "no", "never", "and", "or", "but"].contains(stem)
        }

        init(leading: String, core: String, trailing: String) {
            self.leading = leading
            self.core = core
            self.trailing = trailing
        }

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
}
