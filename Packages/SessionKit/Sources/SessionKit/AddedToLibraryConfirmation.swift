import Foundation

/// #784: what the listener reads after adding something to the Library, and the one next step its banner offers.
///
/// Imports never replace what's playing. So Play now appears only when Now Playing is empty, and even
/// then nothing starts until the listener taps it; share handoffs never autoplay. While something is in Now Playing
/// the banner offers Play next instead, and a show's link offers Follow (#5876).
public struct AddedToLibraryConfirmation: Equatable, Sendable {
    public let message: String
    public let nextStep: NextStep

    public var offersPlayNow: Bool { nextStep == .playNow }

    /// The banner's one action after an add (#5876). The row's ▶, its menu (Play Next) and the item screen (Follow) carry
    /// the same choices, so the choice never lives only in the banner.
    public enum NextStep: Equatable, Sendable {
        case playNow
        /// Something is playing, paused or recording: the new item goes after it in the play queue.
        case playNext
        /// The copied link was a show's, not yet followed.
        case follow(ShowOffer)
        /// Only the free opening came in (#7148): the one action is how to get the rest.
        case getTheRest
    }

    public init(
        title: String, nowPlayingIsEmpty: Bool, show: ShowOffer? = nil, showIsFollowed: Bool = false,
        opening: Opening? = nil
    ) {
        if let opening {
            switch opening {
            case .added: (message, nextStep) = (FreeOpening.addedMessage, .getTheRest)
            case .stillCut: (message, nextStep) = (FreeOpening.stillMessage, .getTheRest)
            case .wholeArrived:
                (message, nextStep) = (FreeOpening.wholeArrivedMessage, nowPlayingIsEmpty ? .playNow : .playNext)
            }
            return
        }
        message = show.map { "Added the newest episode of \($0.title)." } ?? "Added \(title) to Library."
        nextStep = Self.nextStep(nowPlayingIsEmpty: nowPlayingIsEmpty, show: show, showIsFollowed: showIsFollowed)
    }

    /// What an add means for a cut article (#7148).
    public enum Opening: Equatable, Sendable {
        case added
        case stillCut
        case wholeArrived
    }

    /// Follow for a show's link the listener doesn't follow yet, even when nothing plays (the row's ▶ plays it); else
    /// Play now when Now Playing is empty, Play next when it holds something.
    public static func nextStep(nowPlayingIsEmpty: Bool, show: ShowOffer?, showIsFollowed: Bool) -> NextStep {
        if let show, !showIsFollowed { return .follow(show) }
        return nowPlayingIsEmpty ? .playNow : .playNext
    }

    /// #828: several Safari shares imported together get one message and no Play now: the listener
    /// picks what to play from the Library.
    /// Files that were the same text again are counted apart (#5523): "Added 1 to Library. 1 already in your Library."
    /// The mini-player shows what is playing, so the message no longer says "without changing Now Playing" (#5876);
    /// `nowPlayingIsEmpty` is kept for its callers.
    public static func message(addedCount count: Int, alreadyHere: Int = 0, nowPlayingIsEmpty: Bool = true) -> String {
        let message = "Added \(count) to Library."
        return alreadyHere > 0 ? "\(message) \(alreadyHere) already in your Library." : message
    }

    /// Which banner items imported together get (#5523), for the share sheet and Files alike.
    public enum BatchBanner: Equatable, Sendable {
        /// The outcome banner for the item at `index`: one item on its own, or several that were all the same text
        /// again, which show the first one's "already in your Library".
        case single(index: Int, outcome: ImportOutcome)
        /// One counted line: `added` new items (drafts and asked items count), `alreadyHere` reopened ones.
        case counted(added: Int, alreadyHere: Int)
    }

    public static func batchBanner(outcomes: [ImportOutcome], failed: Int = 0) -> BatchBanner {
        let alreadyHere = outcomes.filter { $0 == .alreadyHere }.count
        if failed == 0, outcomes.count == 1 { return .single(index: 0, outcome: outcomes[0]) }
        if failed == 0, !outcomes.isEmpty, alreadyHere == outcomes.count { return .single(index: 0, outcome: .alreadyHere) }
        return .counted(added: outcomes.count - alreadyHere, alreadyHere: alreadyHere)
    }

    /// What the banner says for an imported file that was a draft, the same text again, or asked about (#5523). Nil for
    /// `.added`, which keeps the usual "Added … to Library." Nothing ever starts by itself.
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
        case .askedSimilar(_, let otherTitle):
            guard !otherTitle.isEmpty else { return "Added \(title). It reads like a new draft of one in your Library." }
            return "Added \(title). It reads like a new draft of \(otherTitle)."
        }
    }

    /// The longest title a banner's sentence carries at ordinary text sizes (#7026).
    public static let bannerTitleLimit = 32

    /// A long title cut in its own middle ("Losing The Human… Arts"), so the sentence around it stays whole (#7026).
    public static func bannerTitle(_ title: String) -> String {
        guard title.count > bannerTitleLimit else { return title }
        let tail = (bannerTitleLimit - 1) / 3
        let head = bannerTitleLimit - 1 - tail
        return title.prefix(head).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
            + title.suffix(tail).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A sentence that names an item, a show or a collection, as the banner draws it whole at ordinary text sizes: a long
    /// name is cut in its own middle (#7061). A sentence whose builder already shortened the name comes back unchanged.
    public static func bannerSentence(_ sentence: String, naming title: String) -> String {
        title.isEmpty ? sentence : sentence.replacingOccurrences(of: title, with: bannerTitle(title))
    }

    /// `message(for:)` with each title cut by `bannerTitle`: what the banner draws whole, with no line limit, at ordinary
    /// text sizes (#7026). VoiceOver, the status line and accessibility sizes keep the full message.
    public static func bannerMessage(
        for outcome: ImportOutcome, title: String, now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current
    ) -> String? {
        var outcome = outcome
        if case .askedSimilar(let id, let otherTitle) = outcome {
            outcome = .askedSimilar(otherItemId: id, otherTitle: bannerTitle(otherTitle))
        }
        return message(for: outcome, title: bannerTitle(title), now: now, calendar: calendar, locale: locale)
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
        case .alreadyHere, .asked, .askedSimilar: return .open
        }
    }

    /// The SF Symbol the banner shows for an outcome, or nil for the usual one.
    public static func symbol(for outcome: ImportOutcome) -> String? {
        switch outcome {
        case .added: return nil
        case .newDraft: return "doc.on.doc"
        case .alreadyHere: return "equal.circle"
        case .asked, .askedSimilar: return "doc.text"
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
    /// after it. Never empty. A batch that was all already here gets the already-here banner for its first file instead
    /// (`batchBanner`), never "No source files were imported."
    public static func filesImportedMessage(imported: Int, alreadyHere: Int, failed: Int) -> String {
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

    public static func playNextAccessibilityLabel(title: String) -> String {
        "Play next, \(title)"
    }

    public static func followAccessibilityLabel(show: String) -> String {
        "Follow, \(show)"
    }

    /// Now Playing is empty when no session is open, or the open one has finished or been abandoned.
    /// A session that is playing, paused or recording holds it.
    public static func nowPlayingIsEmpty(sessionId: String?, phase: SessionPhase) -> Bool {
        guard sessionId != nil else { return true }
        return phase == .finished || phase == .abandoned
    }
}

/// A show the listener can follow from the banner after adding its newest episode by the show's link (#5876): the feed
/// to follow and the show's title. Computed from the request and its resolution (`ShowLinkRule`), never persisted.
public struct ShowOffer: Equatable, Sendable {
    public let feedURL: URL
    public let title: String

    public init(feedURL: URL, title: String) {
        self.feedURL = feedURL
        self.title = title
    }
}
