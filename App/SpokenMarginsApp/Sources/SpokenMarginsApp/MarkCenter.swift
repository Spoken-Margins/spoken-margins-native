import SessionKit
import SwiftUI

/// What the screens show about silent marks (#6854). Kept off `Gate1AppModel` so a mark redraws only its own views.
@MainActor
final class MarkCenter: ObservableObject {
    private static let finishedKey = "marks.round.finishedAt"
    private static let correctionsKey = "marks.delayCorrections"
    private static let pendingKey = "marks.round.pending"

    /// The mark just made with the player on screen: the strip offering Agree, Disagree and Question.
    @Published var strip: Interjection?
    var lastMade: Interjection?
    /// Marks the listener deleted, by `MarginIdentity`: Nearby Margins drops their rows at once (#7114).
    var deleted: Set<String> = []
    /// The strip's form, once chosen: the next card to arrive doesn't swap the buttons under a finger (#6961, #6478).
    @Published var heldStripForm: HeldStripForm?

    struct HeldStripForm: Equatable {
        /// The mark and the layout it was chosen for; another mark, a turned phone or another pane chooses again.
        let key: String
        let form: MarkStripForm
    }
    /// Every mark nobody has answered, oldest first.
    @Published private(set) var unanswered: [Interjection] = []
    @Published private(set) var titles: [String: String] = [:]
    /// Disagreements and questions tapped on an AI's points with nothing said yet: Margins already, so in no mark list.
    @Published private(set) var points: [Interjection] = []
    /// What "What did you mean?" may ask about.
    var askable: [Interjection] { unanswered + points }
    /// The AI's points being checked, when they are.
    @Published var pointCheck: PointCheck?
    /// False until the first read, so an empty list is not taken to mean no marks.
    @Published private(set) var loaded = false
    /// Something was playing when the questions paused it: it starts again when they close.
    var resumeAfterQuestions = false
    /// The questions on screen, when they are.
    @Published var round: Round?

    struct Round: Identifiable {
        let id = UUID()
        var marks: [Interjection]
        /// False when one mark was opened from a list, which does not count as this week's round.
        var countsAsRound: Bool
        /// Which screen presents it: the player covers the Margins tab, so only one of them may.
        var fromPlayer: Bool
    }

    struct PointCheck: Identifiable {
        let id = UUID()
        let layer: ImportedCommentaryLayer
        let records: [ImportedCommentaryInterjection]
        let itemId: String
        let durationMs: Int?
    }

    var defaults: UserDefaults = .standard

    var delayMs: Int { MarkPassage.learnedDelayMs(from: defaults.array(forKey: Self.correctionsKey) as? [Int] ?? []) }

    func noteCorrection(_ delayMs: Int) {
        let kept = (defaults.array(forKey: Self.correctionsKey) as? [Int] ?? []) + [delayMs]
        defaults.set(Array(kept.suffix(20)), forKey: Self.correctionsKey)
    }

    var lastRoundFinished: Date? { defaults.object(forKey: Self.finishedKey) as? Date }

    func startedRound(_ marks: [Interjection]) {
        defaults.set(marks.map(\.id), forKey: Self.pendingKey)
    }

    func finishedRound() {
        defaults.removeObject(forKey: Self.pendingKey)
        defaults.set(Date(), forKey: Self.finishedKey)
    }

    func publish(_ marks: [Interjection], points: [Interjection], titles: [String: String]) {
        if self.points != points { self.points = points }
        if unanswered != marks { unanswered = marks }
        if self.titles != titles { self.titles = titles }
        if !loaded { loaded = true }
        if let strip, let now = marks.first(where: { $0.id == strip.id }), now != strip { self.strip = now }
    }

    var offeredRound: [Interjection] {
        MarkRound.offered(askable, now: Date(), lastFinished: lastRoundFinished,
                          pending: defaults.stringArray(forKey: Self.pendingKey) ?? [])
    }
}

enum MarkText {
    static func time(_ ms: Int) -> String {
        let seconds = max(0, ms / 1_000)
        let h = seconds / 3_600, m = seconds % 3_600 / 60, s = seconds % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    /// "41:07" for audio, "35%" for text.
    static func place(_ mark: Interjection) -> String {
        mark.anchor.mediaTimeMs.map(time) ?? "\(mark.roughPercent)%"
    }

    /// The same place as it is said aloud: "41 minutes, 7 seconds" for audio, "35%" for text.
    static func spokenPlace(_ mark: Interjection) -> String {
        guard let ms = mark.anchor.mediaTimeMs else { return place(mark) }
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .full
        formatter.allowedUnits = ms >= 3_600_000 ? [.hour, .minute, .second] : ms >= 60_000 ? [.minute, .second] : [.second]
        return formatter.string(from: TimeInterval(max(0, ms) / 1_000)) ?? place(mark)
    }

    static func glyph(_ stance: MarkStance?) -> String {
        switch stance {
        case .agree: "hand.thumbsup"
        case .disagree: "hand.thumbsdown"
        case .question: "questionmark"
        case nil: "bookmark"
        }
    }

    /// A mark's line in a list, when it has no passage yet or never will.
    static func line(_ mark: Interjection) -> String {
        if let text = mark.mark?.markedText { return "“\(text)”" }
        return mark.anchorContextStatus == .unavailable ? "No words for this one." : "The words aren't in yet."
    }

    static func name(_ stance: MarkStance?) -> String { stance?.title ?? "Marked" }

    static func question(_ stance: MarkStance?) -> String {
        switch stance {
        case .agree: "Why does it matter?"
        case .disagree: "What don't you agree with?"
        case .question: "What's your question?"
        case nil: "What caught you?"
        }
    }

    static func claim(_ stance: MarkStance?) -> String {
        switch stance {
        case .agree: "You agreed"
        case .disagree: "You disagreed"
        case .question: "You had a question"
        case nil: "You marked this"
        }
    }
}

/// What the Lock Screen card shows about the mark made from it (#6854). Read where the card's state is built.
@MainActor
enum MarkLockScreenCard {
    /// The mark whose Agree, Disagree and Question are on the card. It has no timer.
    static var mark: Interjection? {
        didSet { UserDefaults.standard.set(mark.map { [$0.id, $0.sessionId] }, forKey: key) }
    }
    /// The same mark's id and session, for a choice tapped after the system ended the app.
    static var saved: (id: String, sessionId: String)? {
        guard let both = UserDefaults.standard.stringArray(forKey: key), both.count == 2 else { return nil }
        return (both[0], both[1])
    }
    private static let key = "marks.lockScreen.mark"
    /// The stance just chosen, or that the save failed, shown for a moment where the state word is.
    static var word: String?
    static func picks(sessionId: String?) -> Bool { mark != nil && mark?.sessionId == sessionId }
}
