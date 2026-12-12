import Foundation

/// #5602: the first-Margin prompt comes at the first natural pause inside what the listener picked, not as audio
/// starts. Text: the first paragraph break, once the playhead reaches the next paragraph. Audio: the first chapter or
/// scene start after the opening, when it comes within five minutes; otherwise after a minute of listening. Either
/// way, when the item ends before any of those, the prompt is due at the end.
public enum FirstMarginPromptMoment {
    /// A chapter later than this is too far to wait for: the minute rule applies instead.
    public static let chapterLimitMs = 5 * 60 * 1000
    /// How much of an episode with no early chapter is heard before the prompt.
    public static let listenedFallbackMs = 60 * 1000

    public enum Position: Equatable, Sendable {
        /// Text read aloud: where the playhead stands, in characters, and the item's first paragraph break
        /// (`firstParagraphBreak(in:)`), nil when it has none.
        case text(start: Int?, firstBreak: Int?)
        /// A recording: where the playhead stands and where the item's chapters (or Listening Map scenes) start.
        case media(positionMs: Int?, chapterStartsMs: [Int])
    }

    public static func isDue(_ position: Position, isFinished: Bool) -> Bool {
        if isFinished { return true }
        switch position {
        case .text(let start, let firstBreak):
            guard let start, let firstBreak else { return false }
            return start >= firstBreak
        case .media(let positionMs, let chapterStartsMs):
            guard let positionMs else { return false }
            let threshold = chapterStartsMs.filter { $0 > 0 }.min().flatMap { $0 <= chapterLimitMs ? $0 : nil }
                ?? listenedFallbackMs
            return positionMs >= threshold
        }
    }

    /// Where the second paragraph starts, in characters (as `SessionSnapshot.currentTextStart` counts them), or nil for
    /// a text of one paragraph. A paragraph that doesn't end like a sentence, such as a title line, doesn't count as
    /// the first paragraph: the break after it would come before the listener has heard anything of the content.
    public static func firstParagraphBreak(in text: String) -> Int? {
        let characters = Array(text)
        var paragraph = ""
        var index = 0
        while index < characters.count {
            let character = characters[index]
            if character.isNewline {
                if endsLikeASentence(paragraph) {
                    var next = index + 1
                    while next < characters.count, characters[next].isWhitespace { next += 1 }
                    return next < characters.count ? next : nil
                }
                paragraph = ""
            } else {
                paragraph.append(character)
            }
            index += 1
        }
        return nil
    }

    private static func endsLikeASentence(_ paragraph: String) -> Bool {
        var trimmed = paragraph.trimmingCharacters(in: .whitespaces)
        // A closing quote or bracket after the full stop still ends the sentence.
        while let last = trimmed.last, "\"'”’)]»".contains(last) { trimmed.removeLast() }
        guard let last = trimmed.last else { return false }
        return ".!?…:".contains(last)
    }
}

/// #5694: where Now draws the first-Margin prompt. In a text scene (an article, a PDF, the tour, a spoken note's words)
/// reading follow scrolls the page to the playing sentence, so a card inside the page is carried out of view the
/// moment it appears. There the card is pinned above the page, outside what follow scrolls. Audio has no text to
/// follow, so its card stays in the page, under what is playing, as before.
public enum FirstMarginPromptPlacement: Equatable, Sendable {
    /// Inside the scrolling page, under what is playing.
    case inPage
    /// Above the scrolling page, so following the text never moves it.
    case pinnedAbovePage

    public static func choose(for layout: SpokenNoteNowPassage.NowLayout) -> FirstMarginPromptPlacement {
        switch layout {
        case .text, .noteWords: return .pinnedAbovePage
        case .audio, .noteNoWords, .noteLoading: return .inPage
        }
    }
}
