import Foundation

/// Every line the Rules screen's AI round trip shows (#4050): the Talk card, the Send my listening sheet, the rule cards
/// from the listener's AI, Worth sending and the refusals. Written once here so the screens and the host tests can't
/// drift apart.
public enum AIRulesWords {
    // MARK: The Talk card

    public static let talkTitle = "Talk it over with your AI"
    public static let stripListening = "Your listening"
    public static let stripAI = "Your AI"
    public static let stripRules = "Rules here"
    public static let stripSpoken = "Your listening goes to your AI. Its rules come back here."
    public static let sendMyListening = "Send my listening"

    public static let waitingTitle = "Waiting for your AI’s rules"
    public static let waitingSubline = "Copy its reply, then paste it here."
    public static let pasteReply = "Paste reply"
    public static let sendAgain = "Send again"
    public static let reading = "Reading…"
    public static let readingSpoken = "Reading your AI’s rules"

    public static let talkAgain = "Talk it over again"

    // MARK: Refusals

    public static let nothingCopied = "Nothing was copied. Copy your AI’s reply, then tap Paste reply again."
    public static let noRules = "No rules in that copy. Ask your AI for “the rules block for Spoken Margins”, then paste again."
    public static let cutOff = "Those rules are cut off. Ask your AI to write the rules block again."
    public static let newerVersion = "These rules need a newer Spoken Margins. Update the app, then paste again."
    public static let tooMuch = "That’s too much to read. Copy only your AI’s last reply."
    public static let reviewFile = "That’s the file you sent. Copy your AI’s reply instead."

    // MARK: From your AI

    /// "From your AI · today at 9:41 AM".
    public static func groupHeader(receivedAt: Date, now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current) -> String {
        "From your AI · \(ListStatusWords.time(receivedAt, now: now, calendar: calendar, locale: locale))"
    }

    public static let turnOn = "Turn on"
    public static let noThanks = "No thanks"
    public static let ruleOnSpoken = "Rule on"

    /// "Would skip 3 of the last 30", "Would mark 1 of the last 12".
    public static func previewLine(action: ListeningRuleAction, matched: Int, window: Int) -> String {
        "\(action == .skip ? "Would skip" : "Would mark") \(matched) of the last \(window)"
    }

    public static func matchesNothing(window: Int) -> String { "Matches nothing in the last \(window) yet" }
    public static let noEpisodesYet = "No episodes to check yet"
    public static func more(_ count: Int) -> String { "· +\(count) more" }

    /// "1 couldn’t be used", "3 couldn’t be used".
    public static func leftOutTitle(count: Int) -> String { "\(count) couldn’t be used" }
    public static let noneUsableTitle = "None of these rules can be used"
    public static let dismiss = "Dismiss"

    public static let worthSendingHeader = "Worth sending to a friend"
    public static let done = "Done"
    /// A spoken Margin with no transcript: "Spoken Margin · 0:42", or "Spoken Margin" when its audio can't be read.
    public static func spokenMarginNoWords(durationMs: Int?) -> String {
        guard let durationMs, durationMs > 0 else { return "Spoken Margin" }
        // A recording under a second still reads as one, never 0:00.
        return "Spoken Margin · \(MarginReplyWords.clock(milliseconds: max(1_000, durationMs)))"
    }
    /// A Worth sending row's footnote: "Planet Money · 0:12:05".
    public static func worthSendingPlace(itemTitle: String, place: String) -> String { "\(itemTitle) · \(place)" }

    // MARK: Why a rule couldn't be used

    public enum LeftOutReason: Equatable, Sendable {
        case unknownAction
        case noWords
        case badWords(ListeningRuleWords.Problem)
        case showNotFollowed
        case noSuchCollection(String)
        case alreadyHave
        case tooBroad
        case bothShowAndCollection
        case full

        public var message: String {
            switch self {
            case .unknownAction: "Spoken Margins can’t do that yet."
            case .noWords: "It has no words to match."
            case .badWords(let problem): problem.message
            case .showNotFollowed: "It names a show you don’t follow."
            case .noSuchCollection(let name): "There’s no collection called “\(name)”."
            case .alreadyHave: "You already have this rule."
            case .tooBroad: "It would skip almost every episode. Set the show to Quiet instead."
            case .bothShowAndCollection: "It names both a show and a collection."
            case .full: "You can keep at most \(ListeningRuleWords.maxRules) rules."
            }
        }
    }

    // MARK: Send my listening

    public static let sheetTitle = "Send my listening"
    public static let view = "View"
    public static let fileScreenTitle = "Your listening file"
    public static let includeMarginWords = "Include what my Margins say"
    public static let footnote = "It goes only where you send it. Friends’ Margins never go."
    public static let send = "Send to my AI"
    public static let preparing = "Preparing…"
    public static let preparingSpoken = "Preparing your listening"
    public static let makeFailed = "Couldn’t make the file. Try again."
    /// Saving the waiting rules from a pasted reply failed.
    public static let couldNotKeep = "Couldn’t keep those rules. Paste again."
    public static let howToWrite = "How to write rules for Spoken Margins"

    /// "Last 30 days · Nov 3 – Dec 3".
    public static func eyebrow(from: Date, to: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
        "Last \(ListeningReviewFile.periodDays) days · \(shortDate(from, calendar: calendar, locale: locale)) – \(shortDate(to, calendar: calendar, locale: locale))"
    }

    /// "6 of 8 finished".
    public static func finished(_ finished: Int, of total: Int) -> String { "\(finished) of \(total) finished" }

    /// What VoiceOver reads for the file picture, as one element.
    public static func pictureSpoken(
        _ summary: ListeningReviewSummary, includesMarginWords: Bool, calendar: Calendar = .current, locale: Locale = .current
    ) -> String {
        var parts = ["Your listening, last \(ListeningReviewFile.periodDays) days, \(longDate(summary.from, calendar: calendar, locale: locale)) to \(longDate(summary.to, calendar: calendar, locale: locale)): \(summary.played) played, \(summary.shows) \(summary.shows == 1 ? "show" : "shows"), \(summary.margins) \(summary.margins == 1 ? "Margin" : "Margins")."]
        for show in summary.topShows {
            parts.append("\(show.title), \(finished(show.finished, of: show.total)).")
        }
        if summary.margins > 0 {
            parts.append(includesMarginWords ? "Margins’ words included." : "Margins’ words left out.")
        }
        parts.append("Includes how to write rules for Spoken Margins.")
        return parts.joined(separator: " ")
    }

    static func shortDate(_ date: Date, calendar: Calendar, locale: Locale) -> String {
        FollowingDateFormatters.shared.string(from: date, template: "MMMd", calendar: calendar, locale: locale)
    }

    static func longDate(_ date: Date, calendar: Calendar, locale: Locale) -> String {
        FollowingDateFormatters.shared.string(from: date, template: "MMMMd", calendar: calendar, locale: locale)
    }
}
