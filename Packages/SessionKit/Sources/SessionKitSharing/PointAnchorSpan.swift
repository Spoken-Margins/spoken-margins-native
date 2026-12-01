import Foundation
import SessionKit

/// The words a Margin anchored at a point of a text is shared and placed by (#5558).
///
/// A voice Margin made after the voice read to the end, or while a prepared narration's footnote aside or overview played,
/// has a zero-width anchor (start == end). It carried no quote, so the friend's copy could not place it, even a
/// byte-identical one. The sender now sends the sentence that starts at the point (at the very end, the last sentence),
/// as an ordinary quote with its offsets, and the friend's build places that sentence like any other anchor.
/// An older packet's zero-width anchor is placed the same way on the receiving side.
///
/// The span starts at the point whenever any words follow it, never earlier: the friend's copy plays a Margin when
/// playback crosses its start, so a span that began a sentence before the point would play the Margin before the
/// friend heard what it answers (audit on 0706e54). Only at the end of the text, with nothing left to start at, does
/// it take the sentence before the point.
public enum PointAnchorSpan {
    /// Letters and digits the span gathers before it stops adding earlier sentences, so a short sentence ("Yes.") is not
    /// a quote that lands anywhere.
    static let minimumLetters = 24
    private static let sentenceEnds: Set<Character> = [".", "?", "!", "…", "。", "！", "？"]

    /// The non-empty character range of `text` that stands for a point anchor at `offset`: from the first non-blank
    /// character at or after the point to the end of its sentence, with later sentences added while it has fewer than
    /// `minimumLetters` letters. When nothing but blanks follows the point, the sentence holding the character before
    /// it, with earlier sentences added while it is that short. Never longer than the exact-text cap, so the quote sent
    /// is exactly the range sent. Nil when the text has no letters.
    public static func span(in text: String, at offset: Int) -> Range<Int>? {
        let chars = Array(text)
        guard chars.contains(where: isLetterOrNumber) else { return nil }
        let point = max(0, min(offset, chars.count))
        var before = point
        while before > 0, chars[before - 1].isWhitespace { before -= 1 }
        let backward = !chars[point...].contains(where: isLetterOrNumber)
        var lower: Int
        var upper: Int
        if backward {
            lower = sentenceStart(in: chars, before: before)
            upper = sentenceEnd(in: chars, from: lower)
            while letterCount(chars[lower..<upper]) < minimumLetters {
                var end = lower
                while end > 0, chars[end - 1].isWhitespace { end -= 1 }
                guard end > 0 else { break }
                lower = sentenceStart(in: chars, before: end)
            }
        } else {
            lower = point
            while lower < chars.count, chars[lower].isWhitespace { lower += 1 }
            upper = sentenceEnd(in: chars, from: lower)
            while letterCount(chars[lower..<upper]) < minimumLetters, upper < chars.count {
                upper = sentenceEnd(in: chars, from: upper)
            }
        }
        (lower, upper) = trimmed(chars, lower, upper)
        let cap = BoundedAnchorContext.maximumExactTextCharacters
        if upper - lower > cap {
            // Keep the words nearest the point: the end of the sentence before it, or the start of the one after; cut at a
            // blank when there is one in reach.
            if backward {
                var cut = upper - cap
                while cut < upper, !chars[cut - 1].isWhitespace { cut += 1 }
                lower = cut < upper ? cut : upper - cap
            } else {
                var cut = lower + cap
                while cut > lower, !chars[cut].isWhitespace { cut -= 1 }
                upper = cut > lower ? cut : lower + cap
            }
            (lower, upper) = trimmed(chars, lower, upper)
        }
        return upper > lower ? lower..<upper : nil
    }

    /// The text of `range` in `text`, by character offsets.
    public static func slice(_ text: String, _ range: Range<Int>) -> String {
        let lower = text.index(text.startIndex, offsetBy: range.lowerBound)
        let upper = text.index(lower, offsetBy: range.count)
        return String(text[lower..<upper])
    }

    /// Where the sentence holding `chars[before - 1]` starts: just after the nearest earlier sentence end that is
    /// followed by a blank, or 0.
    private static func sentenceStart(in chars: [Character], before: Int) -> Int {
        var index = before - 2
        while index >= 0 {
            if sentenceEnds.contains(chars[index]), chars[index + 1].isWhitespace {
                var start = index + 1
                while start < before, chars[start].isWhitespace { start += 1 }
                return start
            }
            index -= 1
        }
        return 0
    }

    /// Just past the first sentence end at or after `from` that is followed by a blank or the end of the text, or the
    /// text's end.
    private static func sentenceEnd(in chars: [Character], from: Int) -> Int {
        var index = from
        while index < chars.count {
            if sentenceEnds.contains(chars[index]), index + 1 == chars.count || chars[index + 1].isWhitespace,
               chars[from...index].contains(where: isLetterOrNumber) {
                return index + 1
            }
            index += 1
        }
        return chars.count
    }

    private static func trimmed(_ chars: [Character], _ lower: Int, _ upper: Int) -> (Int, Int) {
        var (lower, upper) = (lower, upper)
        while upper > lower, chars[upper - 1].isWhitespace { upper -= 1 }
        while lower < upper, chars[lower].isWhitespace { lower += 1 }
        return (lower, upper)
    }

    private static func letterCount(_ chars: ArraySlice<Character>) -> Int { chars.filter(isLetterOrNumber).count }
    private static func isLetterOrNumber(_ character: Character) -> Bool { character.isLetter || character.isNumber }
}
