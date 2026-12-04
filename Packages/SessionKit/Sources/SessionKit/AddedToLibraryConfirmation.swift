import Foundation

/// #784: what the listener reads after adding something to the Library, and whether it offers Play now.
///
/// Imports never replace what's playing. So Play now appears only when Now Playing is empty, and even
/// then nothing starts until the listener taps it; share handoffs never autoplay.
public struct AddedToLibraryConfirmation: Equatable, Sendable {
    public let message: String
    public let offersPlayNow: Bool

    public init(title: String, nowPlayingIsEmpty: Bool) {
        if nowPlayingIsEmpty {
            message = "Added \(title) to Library."
            offersPlayNow = true
        } else {
            message = "Added \(title) to Library without changing Now Playing."
            offersPlayNow = false
        }
    }

    /// #828: several Safari shares imported together get one message and no Play now: the listener
    /// picks what to play from the Library.
    public static func message(addedCount count: Int, nowPlayingIsEmpty: Bool) -> String {
        let added = "Added \(count) to Library"
        return nowPlayingIsEmpty ? "\(added)." : "\(added) without changing Now Playing."
    }

    /// What the banner says for an imported file that was a draft, the same text again, or asked about (#5523). Nil for
    /// `.added`, which keeps the usual "Added … to Library." These never add "without changing Now Playing": the outcome
    /// matters more, and the mini-player shows what is playing. Nothing ever starts by itself.
    public static func message(
        for outcome: ImportOutcome, title: String, now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current
    ) -> String? {
        switch outcome {
        case .added:
            return nil
        case .newDraft(let number, _):
            return "Added draft \(number) of \(title). Draft \(max(1, number - 1)) is kept."
        case .alreadyHere:
            return "\(title) is already in your Library, word for word."
        case .asked(_, let otherAddedAt):
            guard let otherAddedAt else { return "Added \(title). Same title as one already in your Library." }
            return "Added \(title). Same title as one from \(dayWords(otherAddedAt, now: now, calendar: calendar, locale: locale))."
        }
    }

    /// The banner's button for an outcome: Keep separate for a new draft, Open for the other two, none for `.added`.
    public enum OutcomeAction: Equatable, Sendable {
        case keepSeparate
        case open
    }

    public static func action(for outcome: ImportOutcome) -> OutcomeAction? {
        switch outcome {
        case .added: return nil
        case .newDraft: return .keepSeparate
        case .alreadyHere, .asked: return .open
        }
    }

    /// The SF Symbol the banner shows for an outcome, or nil for the usual one.
    public static func symbol(for outcome: ImportOutcome) -> String? {
        switch outcome {
        case .added: return nil
        case .newDraft: return "doc.on.doc"
        case .alreadyHere: return "equal.circle"
        case .asked: return "doc.text"
        }
    }

    /// "today", "yesterday", or the day and short month in the listener's locale ("28 Nov").
    public static func dayWords(_ date: Date, now: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return "yesterday"
        }
        var style = Date.FormatStyle().day().month(.abbreviated)
        style.locale = locale
        style.calendar = calendar
        style.timeZone = calendar.timeZone
        return date.formatted(style)
    }

    /// A batch of files picked together (#5523): "Imported 3 source files. 1 already in your Library." with the failures
    /// after it. Nil when every file was already here and none failed: the caller then shows the already-here banner for
    /// the first one, never "No source files were imported."
    public static func filesImportedMessage(imported: Int, alreadyHere: Int, failed: Int) -> String? {
        guard imported > 0 || failed > 0 else { return nil }
        var parts: [String] = []
        if imported > 0 || alreadyHere == 0 {
            parts.append("Imported \(imported) source file\(imported == 1 ? "" : "s").")
        }
        if alreadyHere > 0 { parts.append("\(alreadyHere) already in your Library.") }
        if failed > 0 { parts.append("\(failed) failed.") }
        return parts.joined(separator: " ")
    }

    /// VoiceOver names the item with the action.
    public static func playNowAccessibilityLabel(title: String) -> String {
        "Play now, \(title)"
    }

    /// Now Playing is empty when no session is open, or the open one has finished or been abandoned.
    /// A session that is playing, paused or recording holds it.
    public static func nowPlayingIsEmpty(sessionId: String?, phase: SessionPhase) -> Bool {
        guard sessionId != nil else { return true }
        return phase == .finished || phase == .abandoned
    }
}
