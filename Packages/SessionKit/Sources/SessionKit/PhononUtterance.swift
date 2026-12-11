import Foundation

/// How Phonon is asked to speak a narration chunk so it stops at the end (#5598).
///
/// Phonon stops only when its model predicts the end of the utterance. Rendered on the Mac (xn-ptts 0.4.2, six
/// voices), a chunk whose last sentence is a single word, such as a list marker the chunker left at the end ("…
/// (2026-10-20, 2026-11-02). C.", "… build #5107. My pick. 2.") or a one-word reply ("No.", "Go."), made it miss
/// that end in 36 of 216 renders: it kept making voice-like noise up to its length cap, 3 to 8 s past the last
/// word, which the listener heard as a "ghost". The same text without the last word, or the last word on its own,
/// always ended cleanly in about 0.6 s of silence.
///
/// So a final one-word sentence is spoken on its own, and a render that still runs to the end of its buffer is
/// spoken again one sentence at a time.
public enum PhononUtterance {
    /// Silence put between two pieces of one chunk, on top of their trimmed pads (0.05 s + 0.12 s), so the seam
    /// sounds like Phonon's own pause between sentences (about 0.5 s on the Mac).
    public static let pieceGapSeconds = 0.33

    /// The longest final word spoken on its own, in letters and digits: every ending that ran away on the Mac
    /// ("B.", "2.", "iv.", "No.") fits, and a longer one is left to the run-away check rather than split by guess.
    public static let finalWordMaximumLength = 3

    /// The texts to synthesize, in order, for one chunk: the chunk itself, or the chunk and its short final one-word
    /// sentence apart. A final "word" of punctuation alone ("…") stays, since Phonon may say nothing for it, and so
    /// does a word after an abbreviation such as "U.S.", which is no sentence end. The first piece keeps the chunk's
    /// own spacing.
    public static func pieces(of text: String) -> [String] {
        let characters = Array(text)
        let ranges = sentenceRanges(of: characters)
        guard ranges.count > 1, let last = ranges.last else { return [text] }
        let word = characters[last]
        let letters = word.filter { $0.isLetter || $0.isNumber }.count
        guard !word.contains(where: \.isWhitespace), (1...finalWordMaximumLength).contains(letters),
              !endsOnAnAbbreviation(characters[ranges[ranges.count - 2]]) else { return [text] }
        let head = String(characters[ranges[0].lowerBound..<last.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        return [head, String(word)]
    }

    /// `text` split after each `.`, `!` or `?` (and any closing quote or bracket) that whitespace follows.
    public static func sentences(of text: String) -> [String] {
        let characters = Array(text)
        return sentenceRanges(of: characters).map { String(characters[$0]) }
    }

    /// True when the speech runs on to the last samples: Phonon ends every finished utterance in about 0.6 s of
    /// silence, and a render that missed its end is cut off by the length cap mid-sound.
    public static func ranAway(_ samples: [Float], sampleRate: Int) -> Bool {
        guard let range = SpeechSilenceTrim.speechRange(in: samples, sampleRate: sampleRate) else { return false }
        return range.upperBound >= samples.count
    }

    private static let closers: Set<Character> = ["\"", "'", "\u{201D}", "\u{2019}", ")", "]"]

    /// Each sentence's characters, without the whitespace around it.
    private static func sentenceRanges(of characters: [Character]) -> [Range<Int>] {
        var result: [Range<Int>] = []
        func append(_ range: Range<Int>) {
            var lower = range.lowerBound
            var upper = range.upperBound
            while lower < upper, characters[lower].isWhitespace { lower += 1 }
            while upper > lower, characters[upper - 1].isWhitespace { upper -= 1 }
            if lower < upper { result.append(lower..<upper) }
        }
        var start = 0
        var index = 0
        while index < characters.count {
            if ".!?".contains(characters[index]) {
                var end = index + 1
                while end < characters.count, closers.contains(characters[end]) { end += 1 }
                if end < characters.count, characters[end].isWhitespace {
                    append(start..<end)
                    start = end
                }
                index = end
            } else {
                index += 1
            }
        }
        append(start..<characters.count)
        return result
    }

    /// The sentence's last word is an abbreviation ("U.S.", "e.g."): a stop inside it with a letter after it.
    /// A number's point ("4.1.") is not one.
    private static func endsOnAnAbbreviation(_ sentence: ArraySlice<Character>) -> Bool {
        let word = Array(sentence.split(whereSeparator: \.isWhitespace).last ?? [])
        guard word.count > 1 else { return false }
        return zip(word, word.dropFirst()).dropLast().contains { $0 == "." && $1.isLetter }
    }
}
