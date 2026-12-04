import Foundation

/// Which of the listener's Margins on an earlier draft sit on a passage a later draft changed (#5523): "Revised in
/// draft 2". Read-only: it never moves or rewrites a Margin. Pure.
///
/// A Margin's passage is the sentence it was made on, `text[startChar..<endChar]` of its own draft, folded to letters
/// and digits (`TextFolding`). It counts as revised when that folded passage is not found in the later draft's folded
/// text. A passage under `minimumPassageLength` folded characters takes in the next sentence too, so a two-word
/// sentence isn't found by chance. Only the listener's own Margins on the text are checked; any other kind is never
/// marked.
public enum DraftRevision {
    public static let minimumPassageLength = 20

    /// The ids of `margins` whose passage in `earlierText` is not in `laterText`.
    public static func revisedMarginIds(margins: [Interjection], earlierText: String, laterText: String) -> Set<String> {
        let textMargins = margins.filter { $0.anchor.anchorType == .text && $0.hasPlace }
        guard !textMargins.isEmpty else { return [] }
        let characters = Array(earlierText)
        let later = " " + TextFolding.folded(laterText) + " "
        var revised: Set<String> = []
        for margin in textMargins {
            guard let passage = passage(of: margin.anchor, in: characters) else { continue }
            if !later.contains(" " + passage + " ") { revised.insert(margin.id) }
        }
        return revised
    }

    /// The folded sentence a text anchor was made on, widened to the next sentence when short. Nil when the anchor
    /// points outside the text or at nothing but punctuation.
    static func passage(of anchor: Anchor, in characters: [Character]) -> String? {
        let start = max(0, anchor.startChar)
        var end = min(characters.count, max(anchor.endChar, start))
        guard start < end else { return nil }
        var folded = TextFolding.folded(String(characters[start..<end]))
        while folded.count < minimumPassageLength, end < characters.count {
            end = SentenceEdge.nextEnd(in: characters, after: end)
            folded = TextFolding.folded(String(characters[start..<end]))
        }
        return folded.isEmpty ? nil : folded
    }
}

/// Where a sentence ends, the way the draft rules read it: after `.`, `!` or `?` followed by a space or the end, or at a
/// line break.
enum SentenceEdge {
    static func nextEnd(in characters: [Character], after offset: Int) -> Int {
        var index = max(0, offset)
        // Skip the space or line break the last sentence ended on.
        while index < characters.count, characters[index].isWhitespace { index += 1 }
        while index < characters.count {
            let character = characters[index]
            if character.isNewline { return index }
            if ".!?".contains(character) {
                let next = index + 1
                if next >= characters.count || characters[next].isWhitespace { return next }
            }
            index += 1
        }
        return characters.count
    }

    /// The first sentence of `text`, or all of it when it has one.
    static func firstSentence(of text: String, sentences: Int = 1) -> String {
        let characters = Array(text)
        var end = 0
        for _ in 0..<max(1, sentences) {
            guard end < characters.count else { break }
            end = nextEnd(in: characters, after: end)
        }
        return String(characters[0..<end])
    }
}
