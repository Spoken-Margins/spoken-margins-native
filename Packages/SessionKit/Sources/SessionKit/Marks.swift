import Foundation

// Silent marks (#6854): one tap saves a place while the source plays; the listener may say Agree, Disagree or
// Question then or later, and say what they meant later still.
//
// A mark is an `Interjection` with `captureKind == .written`, no words, a `mark` record and the status
// `Interjection.markStatus`. Every reader of Margins asks for `status == "active"`, so an unanswered mark is in none
// of them (Your week, counts, pills, share, export, packets) without any of them saying so. Answering it sets the
// status to "active" on the same record, and from then on it is an ordinary Margin. A build that predates marks
// decodes the row, ignores `mark`, and shows nothing for the unknown status.

extension Interjection {
    /// The status of a mark nobody has answered. Not "active", on purpose: see the note at the top of `Marks.swift`.
    public static let markStatus = "mark"

    public var isUnansweredMark: Bool { status == Self.markStatus }

    /// A disagreement or question tapped on an AI's point with nothing said yet: already the listener's Margin, and
    /// still asked about in "What did you mean?".
    public var isPointAwaitingWords: Bool {
        isOpenPoint && (mark?.stance == .disagree || mark?.stance == .question)
    }

    /// A tapped point with nothing said yet, whatever its stance: words can still be added to it.
    public var isOpenPoint: Bool { status == "active" && answersStop != nil && mark != nil && mark?.answeredAt == nil }

    /// When this became a Margin, for "this week": the answer for a mark, else when it was made.
    public var countedAt: Date { mark?.answeredAt ?? createdAt }
}

/// The passage a mark keeps: the last four full lines before the tap and the line being spoken. The listener reacts
/// late, so one line would often be the wrong one; four hold the right one in 95% of cases or more (#6854).
public enum MarkPassage {
    public static let fullLinesKept = 4
    public static let fullLineWords = 5
    /// How long after a line ends the tap usually comes, until the listener's corrections say otherwise.
    public static let defaultDelayMs = 1_000

    public static func isFullLine(_ text: String) -> Bool {
        text.split(whereSeparator: \.isWhitespace).count >= fullLineWords
    }

    public static func lines(in segments: [MediaTimelineSegment], tappedAtMs: Int) -> [MarkLine] {
        let ordered = segments
            .filter { !SourceTranscriptParsing.isUntimedBlock(segmentId: $0.id) }
            .filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.startMs <= tappedAtMs }
            .sorted { $0.startMs == $1.startMs ? $0.endMs < $1.endMs : $0.startMs < $1.startMs }
        let spoken = ordered.last { $0.endMs > tappedAtMs }
        let finished = ordered.filter { $0.endMs <= tappedAtMs && isFullLine($0.text) }.suffix(fullLinesKept)
        return (Array(finished) + [spoken].compactMap { $0 }).map {
            MarkLine(text: $0.text.trimmingCharacters(in: .whitespacesAndNewlines), startMs: $0.startMs, endMs: $0.endMs)
        }
    }

    /// The best guess at the line meant: the last full line that had ended `delayMs` before the tap.
    public static func guess(_ lines: [MarkLine], tappedAtMs: Int, delayMs: Int = defaultDelayMs) -> Int? {
        guard !lines.isEmpty else { return nil }
        let ended = lines.lastIndex { line in
            guard let endMs = line.endMs else { return false }
            return endMs <= tappedAtMs - delayMs && isFullLine(line.text)
        }
        return ended ?? 0
    }

    /// The passage of an item read from its own text: up to four full sentences before the one being read, and it.
    /// The guess is the sentence being read once it is a third of the way through, else the one before it.
    public static func lines(inText text: String, at offset: Int) -> (lines: [MarkLine], guess: Int?) {
        let window = PlaybackLivePassage.window(text: text, offset: offset, sentencesBefore: 12, sentencesAfter: 0)
        guard let current = window.currentIndex else { return ([], nil) }
        let spoken = window.sentences[current]
        let before = window.sentences[..<current].filter { isFullLine($0.text) }.suffix(fullLinesKept)
        let kept = Array(before) + [spoken]
        let lines = kept.map { MarkLine(text: $0.text, startChar: $0.start) }
        let intoSpoken = offset - spoken.start >= max(1, (spoken.end - spoken.start) / 3)
        return (lines, intoSpoken || lines.count == 1 ? lines.count - 1 : lines.count - 2)
    }

    /// The line the listener's own answer is about, or nil unless one line clearly fits: it shares at least two words
    /// of four letters or more with the answer, and more than any other line does.
    public static func line(matching answer: String, in lines: [MarkLine]) -> Int? {
        func words(_ text: String) -> Set<String> {
            Set(text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
                .split { !$0.isLetter && !$0.isNumber }.filter { $0.count >= 4 }.map(String.init))
        }
        let said = words(answer)
        let scores = lines.map { words($0.text).intersection(said).count }
        guard let best = scores.max(), best >= 2, scores.filter({ $0 == best }).count == 1 else { return nil }
        return scores.firstIndex(of: best)
    }

    /// The delay the listener's own corrections show: the middle of the last twenty.
    public static func learnedDelayMs(from corrections: [Int]) -> Int {
        let recent = corrections.suffix(20).sorted()
        guard !recent.isEmpty else { return defaultDelayMs }
        return min(10_000, max(0, recent[recent.count / 2]))
    }
}

/// Which marks "What did you mean?" asks about, and when.
public enum MarkRound {
    public static let size = 5
    public static let maxAge: TimeInterval = 28 * 24 * 3_600
    public static let gap: TimeInterval = 7 * 24 * 3_600

    /// Every mark still worth asking about, in the order to ask: disagreements and questions, then agreements, then
    /// plain marks, newest first within each.
    public static func waiting(_ marks: [Interjection], now: Date) -> [Interjection] {
        func rank(_ mark: Interjection) -> Int {
            switch mark.mark?.stance {
            case .disagree, .question: 0
            case .agree: 1
            case nil: 2
            }
        }
        return marks
            .filter { ($0.isUnansweredMark || $0.isPointAwaitingWords) && $0.mark?.leftAt == nil && now.timeIntervalSince($0.createdAt) <= maxAge }
            .sorted {
                if rank($0) != rank($1) { return rank($0) < rank($1) }
                return $0.createdAt == $1.createdAt ? $0.id < $1.id : $0.createdAt > $1.createdAt
            }
    }

    /// The points of `answers` (the listener's own Margins that answer a stop) still to ask about. The newest answer to a
    /// stop is the one that counts: saying more, or tapping Agree instead, ends the question.
    public static func pointsAwaitingWords(_ answers: [Interjection]) -> [Interjection] {
        let byStop = Dictionary(grouping: answers.filter { $0.status == "active" && $0.answersStop != nil }) {
            "\($0.itemId)\u{1F}\($0.answersStop!.parentPackageDigest)\u{1F}\($0.answersStop!.parentPackageScopedId)"
        }
        return byStop.values.compactMap { $0.max { $0.createdAt < $1.createdAt } }
            .filter(\.isPointAwaitingWords)
            .sorted { $0.createdAt < $1.createdAt }
    }

    /// The round to offer now: at most five, and none for a week after the last one was finished.
    /// `pending` is a round left with "Later": what is still waiting of it is offered again, and nothing else.
    public static func offered(_ marks: [Interjection], now: Date, lastFinished: Date?, pending: [String] = []) -> [Interjection] {
        let waiting = waiting(marks, now: now)
        // Before the week's gap: "Keep going" starts a round after one was finished, and it can be left for later too.
        let rest = waiting.filter { pending.contains($0.id) }
        if !rest.isEmpty { return rest }
        if let lastFinished, now.timeIntervalSince(lastFinished) < gap { return [] }
        return Array(waiting.prefix(size))
    }
}
