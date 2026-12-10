import Foundation

/// How Phonon is asked to speak a narration chunk so it stops at the end (#5598).
///
/// Phonon stops only when its model predicts the end of the utterance. Rendered on the Mac (xn-ptts 0.4.2, six
/// voices), a chunk whose last sentence is a single word, such as a list marker the chunker left at the end ("…
/// (2026-10-20, 2026-11-02). C.", "… build #5107. My pick. 2.") or a one-word reply ("No.", "Go."), made it miss
/// that end in 30 of 162 renders: it kept making voice-like noise up to its length cap, 3 to 8 s past the last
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
    /// sentence apart. An abbreviation such as "U.S." before that word is no sentence end, so nothing is split there.
    public static func pieces(of text: String) -> [String] {
        let parts = sentences(of: text)
        guard parts.count > 1, let last = parts.last, !last.contains(where: \.isWhitespace),
              last.filter({ $0.isLetter || $0.isNumber }).count <= finalWordMaximumLength,
              let previousWord = parts[parts.count - 2].split(whereSeparator: \.isWhitespace).last,
              !previousWord.trimmingCharacters(in: CharacterSet(charactersIn: ".!?\"'”’)]")).contains(".") else { return [text] }
        return [parts.dropLast().joined(separator: " "), last]
    }

    /// `text` split after each `.`, `!` or `?` (and any closing quote or bracket) that whitespace follows.
    public static func sentences(of text: String) -> [String] {
        let characters = Array(text)
        var result: [String] = []
        var start = 0
        var index = 0
        while index < characters.count {
            if ".!?".contains(characters[index]) {
                var end = index + 1
                while end < characters.count, "\"'”’)]".contains(characters[end]) { end += 1 }
                if end < characters.count, characters[end].isWhitespace {
                    append(characters[start..<end], to: &result)
                    start = end
                }
                index = end
            } else {
                index += 1
            }
        }
        append(characters[start...], to: &result)
        return result
    }

    /// True when the speech runs on to the last samples: Phonon ends every finished utterance in about 0.6 s of
    /// silence, and a render that missed its end is cut off by the length cap mid-sound.
    public static func ranAway(_ samples: [Float], sampleRate: Int) -> Bool {
        guard let range = SpeechSilenceTrim.speechRange(in: samples, sampleRate: sampleRate) else { return false }
        return range.upperBound >= samples.count
    }

    private static func append(_ slice: ArraySlice<Character>, to result: inout [String]) {
        let sentence = String(slice).trimmingCharacters(in: .whitespacesAndNewlines)
        if !sentence.isEmpty { result.append(sentence) }
    }
}
