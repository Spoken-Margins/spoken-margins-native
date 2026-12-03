import Foundation

/// Which "where are you?" fields the live session screens show for each kind (#4678 Design, sections 2 and 4). The
/// screens draw them; the rules are here so every kind is host-tested in one table.
public struct LiveSessionSetupFields: Equatable, Sendable {
    /// The source's clock ("Meeting clock, like 2:00", "Time in the book").
    public enum Clock: Equatable, Sendable {
        case shown
        /// Behind "Joined late? Set the meeting clock": a meeting's clock is usually unknown, and blank means unknown (#3241).
        case behindTap
        case hidden
    }

    /// The page, chapter or percent field.
    public enum Place: Equatable, Sendable {
        case shown
        case hidden
    }

    public var clock: Clock
    public var place: Place

    public init(clock: Clock, place: Place) {
        self.clock = clock
        self.place = place
    }

    /// The setup screen, before Start Session. A meeting has no page, and its clock is one tap away.
    public static func setup(for kind: ElsewhereKind) -> LiveSessionSetupFields {
        switch kind {
        case .meeting: LiveSessionSetupFields(clock: .behindTap, place: .hidden)
        case .paper: LiveSessionSetupFields(clock: .hidden, place: .shown)
        case .audiobook, .other: LiveSessionSetupFields(clock: .shown, place: .shown)
        }
    }

    /// The End Session sheet. A meeting keeps its clock and loses the page field; the rest are as before.
    public static func end(for kind: ElsewhereKind) -> LiveSessionSetupFields {
        switch kind {
        case .meeting: LiveSessionSetupFields(clock: .shown, place: .hidden)
        case .paper: LiveSessionSetupFields(clock: .hidden, place: .shown)
        case .audiobook, .other: LiveSessionSetupFields(clock: .shown, place: .shown)
        }
    }

    /// The Session pane's place field. A meeting shows it only when the session already has a place (one started under
    /// another kind, or by an earlier build), so data a listener typed stays editable.
    public static func sessionPaneShowsPlace(kind: ElsewhereKind, startWhere: String?) -> Bool {
        guard kind == .meeting else { return true }
        return !(startWhere ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The heading over the Session pane's clock field: "Meeting clock" for a meeting, else today's question.
    public static func sessionPaneClockHeading(kind: ElsewhereKind) -> String {
        kind == .meeting ? "Meeting clock" : "Where are you now?"
    }
}

extension ElsewhereKind {
    /// The short label for a segment of the kind picker: "Other" for `.other`, which as a title stays "Something else"
    /// (#4678 Design, Default 13).
    public var pickerLabel: String {
        self == .other ? "Other" : label
    }
}

/// What the ended card's line-up picture shows of the listener's own Margins (#4678 Design, section 5): their earliest
/// Margin with words, and how many there are. Never made-up words.
public enum LiveSessionLineUpPreview {
    public struct Chip: Equatable, Sendable {
        public var text: String
        public var isSpoken: Bool

        public init(text: String, isSpoken: Bool) {
            self.text = text
            self.isSpoken = isSpoken
        }
    }

    /// The words on the chip: the earliest Margin by `markedAt` whose trimmed text isn't empty. With none (a spoken
    /// Margin not yet transcribed, a blank mark), "Your Margin", spoken or written as the earliest Margin is. Nil with no
    /// Margins, when the picture isn't shown.
    public static func chip(for margins: [LiveSessionMargin]) -> Chip? {
        let ordered = margins.sorted { $0.markedAt < $1.markedAt }
        guard let earliest = ordered.first else { return nil }
        for margin in ordered {
            let words = margin.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !words.isEmpty { return Chip(text: words, isSpoken: margin.isSpoken) }
        }
        return Chip(text: "Your Margin", isSpoken: earliest.isSpoken)
    }

    /// "0 Margins", "1 Margin", "2 Margins".
    public static func countLabel(_ count: Int) -> String {
        count == 1 ? "1 Margin" : "\(count) Margins"
    }
}

/// The 30-second practice the meetings door offers (#4678 Design, section 3): a real session that counts down, ends by
/// itself, and is deleted. The flag lives only in the screen's memory, so a practice left by a kill reads as a normal
/// session titled "Practice".
public enum LiveSessionPractice {
    public static let title = "Practice"
    public static let durationMs = 30_000

    /// Whole seconds left, rounded up so the clock reads 0:30 at the start and 0:00 only at the end.
    public static func secondsLeft(elapsedMs: Int) -> Int {
        let left = max(0, durationMs - max(0, elapsedMs))
        return (left + 999) / 1_000
    }

    /// How much of the practice has gone, 0 to 1, for the ring that fills clockwise.
    public static func progress(elapsedMs: Int) -> Double {
        min(1, max(0, Double(elapsedMs) / Double(durationMs)))
    }

    /// "0:18".
    public static func clock(elapsedMs: Int) -> String {
        let seconds = secondsLeft(elapsedMs: elapsedMs)
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    /// "Practice, 18 seconds left".
    public static func accessibility(elapsedMs: Int) -> String {
        let seconds = secondsLeft(elapsedMs: elapsedMs)
        return "Practice, \(seconds) \(seconds == 1 ? "second" : "seconds") left"
    }

    /// The practice ends itself once its time is up, but never under a spoken Margin still recording: it ends as soon
    /// as that Margin is filed.
    public static func shouldEnd(elapsedMs: Int, isRecording: Bool) -> Bool {
        elapsedMs >= durationMs && !isRecording
    }
}
