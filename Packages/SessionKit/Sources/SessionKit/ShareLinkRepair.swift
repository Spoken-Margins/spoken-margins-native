import Foundation

/// The sender's line for a share link whose friend's browser can't play the episode (#6109).
///
/// The background check (`ShareLinkPlayCheck`, #4454) only learns from the web page that the packet had no audio link
/// (`no-episode-audio`). The app knows why it left it out, from its own item, so the line names that cause. When the
/// cause is one a fresh read can take off (the show's feed asked directories not to list it, `AutomaticSourceAccess`,
/// #5340), it offers "Check the feed again", right there. Nothing here makes a request.
public enum ShareLinkRepair {
    /// Why the packet carried no audio link, from the app's own item.
    public enum Cause: Equatable, Sendable, CaseIterable {
        /// The episode's feed asked directories not to list it (`<itunes:block>Yes</itunes:block>`).
        case showHidesEpisode
        /// The episode came from the listener's private (credentialed) feed.
        case privateFeed
        /// The audio is a file on this phone, or an address that isn't HTTPS.
        case audioOnlyOnPhone
        /// None of the above is known: the audio link was refused for another reason.
        case noPublicAudio
    }

    /// The cause for an item the check said has no episode audio. A feed block wins over a private feed: it is the one
    /// a fresh read can take off.
    public static func cause<Fields: LibraryItemFields>(of item: Fields) -> Cause {
        switch AutomaticSourceAccess.restriction(of: item) {
        case .publisherBlocked: return .showHidesEpisode
        case .privateFeed: return .privateFeed
        case nil: break
        }
        // Only audio with no web address is on the phone. An `http` episode's audio is on the publisher's server; the
        // packet leaves it out because it needs https, so the friend's link has no public audio link (#6690 audit).
        let audio = item.media?.url?.trimmingCharacters(in: .whitespacesAndNewlines)
        let scheme = audio.flatMap { URLComponents(string: $0)?.scheme?.lowercased() }
        return scheme == "https" || scheme == "http" ? .noPublicAudio : .audioOnlyOnPhone
    }

    /// The line under the warning's heading, naming the cause in plain words.
    public static func causeLine(_ cause: Cause) -> String {
        switch cause {
        case .showHidesEpisode: "The show hides this episode from podcast apps."
        case .privateFeed: "It's from your private feed. Friends with Spoken Margins hear it in their own copy."
        case .audioOnlyOnPhone: "Its audio is only on this phone. Friends with Spoken Margins hear it in their own copy."
        case .noPublicAudio: "It has no public audio link. Friends with Spoken Margins hear it in their own copy."
        }
    }

    /// The line the screen draws and VoiceOver reads: the check's own line with its remedy replaced by the cause the app
    /// found on its item, or by what "Check the feed again" found. A fixed item's line says so plainly, with no warning.
    /// The screen and its announcement both read this, so VoiceOver never says a remedy the screen doesn't show (audit on
    /// #6649).
    public static func shown(
        _ line: ShareLinkPlayCheck.Line, cause: Cause?, result: Result?
    ) -> ShareLinkPlayCheck.Line {
        if let result {
            if result.isFixed {
                return ShareLinkPlayCheck.Line(kind: .checked, heading: Self.line(for: result), remedy: nil)
            }
            if result == .checking, let cause { return line.naming(cause: causeLine(cause)) }
            return line.naming(cause: Self.line(for: result))
        }
        guard let cause else { return line }
        return line.naming(cause: causeLine(cause))
    }

    /// Whether a problem line must wait for the item's cause before it is announced: only a missing-audio line, whose
    /// fallback remedy ("no public audio link") is wrong for a blocked or private episode.
    public static func announcementWaitsForCause(_ line: ShareLinkPlayCheck.Line) -> Bool {
        line.reason.map(isRepairable) == true
    }

    /// Whether the cause has a repair: only a feed block, which the publisher can take off.
    public static func offersFeedCheck(_ cause: Cause) -> Bool { cause == .showHidesEpisode }

    public static let checkTitle = "Check the feed again"
    public static let checkingTitle = "Checking the feed…"
    public static let checkSystemImage = "arrow.clockwise"
    public static let checkHint = "Reads the show's feed again"

    /// Only the missing-audio reason has a cause the app can name. The others (an article, a paid post, a refused or
    /// unplayable audio address, a broken or switched-off link) keep #4454's words.
    public static func isRepairable(_ reason: ShareLinkPlayCheck.Reason) -> Bool {
        reason == .noEpisodeAudio
    }

    // MARK: After the tap

    public enum Result: Equatable, Sendable {
        case checking
        /// The feed no longer hides the episode, and the item has no other restriction: the next link plays it.
        case feedCleared
        /// The block is off, but the episode is from a private feed, so its audio still stays on the phone.
        case clearedButPrivate
        case stillHidden
        /// The feed read didn't list this episode (it may have left, or sit past the entries a read keeps).
        case notInFeed
        /// The feed couldn't be reached; the button stays, to try again.
        case couldNotReach

        /// Whether the next link plays the episode.
        public var isFixed: Bool { self == .feedCleared }

        /// Whether "Check the feed again" shows now.
        public var offersCheckAgain: Bool { self == .couldNotReach }
    }

    /// The words for a result. A fixed one replaces the warning with one line; the rest keep the warning's heading and
    /// change the line under it.
    public static func line(for result: Result) -> String {
        switch result {
        case .checking: checkingTitle
        case .feedCleared: "Fixed: your next link plays the episode."
        case .clearedButPrivate: "The show lists it again, but it's from your private feed. Friends with Spoken Margins hear it in their own copy."
        case .stillHidden: "Still hidden by the show. Friends with Spoken Margins hear it in their own copy."
        case .notInFeed: "The feed doesn't list this episode now. Friends with Spoken Margins hear it in their own copy."
        case .couldNotReach: "Couldn't reach the feed. Try again."
        }
    }

    /// The result of a feed re-read for an item, judged after the block is applied, so "Fixed" is said only when the
    /// item has no restriction left.
    public static func result<Fields: LibraryItemFields>(cleared: Bool, stillBlocked: Bool, repaired: Fields) -> Result {
        if stillBlocked { return .stillHidden }
        guard cleared else { return .notInFeed }
        return AutomaticSourceAccess.restriction(of: repaired) == nil ? .feedCleared : .clearedButPrivate
    }
}
