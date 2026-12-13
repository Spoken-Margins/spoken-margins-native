import Foundation

/// A test-simulator week for the "Your week" card (#5630): an article with three of the listener's own written Margins
/// made one and two days ago, added beside the Margins tab fixture's podcast (`MarginsTabUITestSeed`, made today). The
/// week then holds Margins on three days from two sources, so the card shows and the week's Share, Export and Margins
/// pane have two different sources to act on. The article has two chapters, for the notebook opened from the Margins
/// tab. Written Margins need no recordings. Only a Debug UI-test launch writes it (`UITestingHooks.seedsListenBackWeek`).
public enum ListenBackUITestSeed {
    public static let articleItemId = "ui-test-listen-back-article"
    public static let articleSessionId = "session-ui-test-listen-back-article"
    public static let articleTitle = "The Middlegarchs"

    static let paragraphs = [
        "The middle of the market is where most firms live.",
        "Economists call them the middlegarchs: too big to be small, too small to lobby.",
        "Chapter two asks who they hire and why.",
        "Most of them hire from their own town, and keep people for decades.",
        "That loyalty is a cost and a moat at once.",
    ]

    public static var articleText: String { paragraphs.joined(separator: "\n") }

    public static func article(now: Date) -> Item {
        Item(id: articleItemId, title: articleTitle, mediaType: "text", text: articleText,
             externalReference: "https://example.com/middlegarchs", status: "ready", createdAt: now.addingTimeInterval(-3 * 86_400))
    }

    /// Two chapters: the first two paragraphs, then the rest.
    public static func map() -> ListeningMap {
        let second = paragraphs[0].count + 1 + paragraphs[1].count + 1
        return ListeningMap(id: "map-\(articleItemId)", itemId: articleItemId, overview: "", chapters: [
            Chapter(id: "ch-1", title: "Who the middlegarchs are", startChar: 0, endChar: second, percent: 0),
            Chapter(id: "ch-2", title: "Who they hire", startChar: second, endChar: articleText.count, percent: 40),
        ])
    }

    public static func session(now: Date) -> Session {
        let made = now.addingTimeInterval(-2 * 86_400)
        return Session(
            id: articleSessionId, itemId: articleItemId, createdAt: made, updatedAt: now.addingTimeInterval(-86_400),
            completedAt: nil, status: "in_progress", phase: .itemPlayback, currentTargetType: .itemTextTTS,
            currentTargetId: articleItemId, position: Position(charOffset: 0, mediaTimeMs: nil, chapterId: nil),
            completionPercent: 40, playbackRate: 1)
    }

    /// Three written Margins: two days ago on paragraphs 2 and 3, and yesterday on paragraph 5.
    public static func margins(now: Date) -> [Interjection] {
        let notes: [(id: String, paragraph: Int, daysAgo: Double, words: String)] = [
            ("lb-ui-1", 1, 2, "Middlegarchs is the word I was missing for these firms."),
            ("lb-ui-2", 2, 1.9, "Ask Sam whether his firm hires locally."),
            ("lb-ui-3", 4, 1, "Loyalty as a moat: compare with the union episode."),
        ]
        let text = articleText
        return notes.map { note in
            let start = paragraphs[..<note.paragraph].reduce(0) { $0 + $1.count + 1 }
            let end = start + paragraphs[note.paragraph].count
            let before = String(text.prefix(start).suffix(80))
            let after = String(text.dropFirst(end).prefix(80))
            let anchor = Anchor(anchorType: .text, startChar: start, endChar: end, anchorBefore: before, anchorAfter: after)
            return Interjection(
                id: note.id, itemId: articleItemId, sessionId: articleSessionId, targetType: .item, targetId: articleItemId,
                createdAt: now.addingTimeInterval(-note.daysAgo * 86_400), roughPercent: start * 100 / max(1, text.count),
                anchor: anchor, audioPath: nil, audioStatus: "discarded", transcriptionStatus: "transcribed",
                transcript: note.words, cleanedTranscript: nil, displayText: note.words, status: "active",
                captureKind: .written)
        }
    }
}
