import Foundation

/// Read-only labels for the playback source, independent of transport and timer ownership.
public enum PlaybackSourceLabels {
    public static func chapterTitle(_ chapter: String?, sourceTitle: String) -> String {
        for title in [chapter, sourceTitle] {
            let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !trimmed.isEmpty { return trimmed }
        }
        return "Current source"
    }

    /// The Skim row's title when the item's own title already shows right above it, as at the top of the landscape
    /// split's column (#5490): the chapter's title, or nil for a chapterless item, whose row would only repeat the
    /// title above. Without the title above it, the row names the item as before (`chapterTitle`).
    public static func chapterRowTitle(_ chapter: String?, sourceTitle: String, sourceTitleShownAbove: Bool) -> String? {
        let trimmed = chapter?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if sourceTitleShownAbove {
            let source = sourceTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty || trimmed == source ? nil : trimmed
        }
        return chapterTitle(chapter, sourceTitle: sourceTitle)
    }

    /// Whether a second line naming the chapter would only say the title again (#7146). A chapterless item's "chapter"
    /// is the item's own title, so a surface that draws both lines leaves the second one out. Case, spacing and closing
    /// punctuation don't count: a chapter made from the first words of the text drops the full stop.
    public static func repeatsTitle(_ chapter: String?, title: String?) -> Bool {
        func read(_ line: String?) -> String {
            (line ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
                .trimmingCharacters(in: CharacterSet(charactersIn: ".!?;:, ")).lowercased()
        }
        let second = read(chapter)
        return !second.isEmpty && second == read(title)
    }

    /// The tag under Now Playing's title while a sleep timer runs. `noun` names the item for End of Item: "Sleep at
    /// episode end" (#5736).
    public static func sleepTag(state: SleepTimerState, remainingSeconds: Int?, noun: SourceNoun = .text) -> String? {
        switch state {
        case .inactive: return nil
        case .expiryDeferred: return "Sleep after recording"
        case .armed(let mode, _, _):
            if mode == .endOfChapter { return "Sleep at chapter end" }
            if mode == .endOfItem { return "Sleep at \(noun.inSentence) end" }
            guard let remainingSeconds else { return "Sleep timer on" }
            let seconds = max(0, remainingSeconds)
            let minutes = max(1, seconds / 60 + (seconds % 60 == 0 ? 0 : 1))
            return "Sleep \(minutes)m"
        }
    }

    public static func preparedAudio(fraction: Double?, isNativeAudio: Bool) -> String? {
        guard !isNativeAudio, let fraction, fraction.isFinite else { return nil }
        let percent = Int(max(0, min(1, fraction)) * 100)
        return "Prepared audio: \(percent)%"
    }
}
