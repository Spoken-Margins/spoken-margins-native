import Foundation

/// How long the app's top feedback banner stays, and what may replace it (#310).
///
/// Error banners used to dismiss themselves after 6 seconds, so a listener who looked at the phone
/// late never learned what went wrong. An error now stays until the listener closes it or a newer
/// event replaces it, and an error that offers Retry stays until the listener closes it or retries.
public enum FeedbackBannerPolicy {
    public enum Kind: Equatable, Sendable {
        case success
        case warning
        case error
    }

    /// Seconds before the banner dismisses itself, or nil when only the listener dismisses it.
    /// A confirmation that offers an action (Play now, #784) stays long enough to reach it.
    ///
    /// With VoiceOver or Switch Control running, finding and activating a banner takes longer than the
    /// fixed timers allow, and a warning can carry an instruction ("Tap Play to resume"). So a banner
    /// that offers an action stays until the listener dismisses it or a newer banner replaces it, and
    /// the others stay about twice as long (#1927).
    ///
    /// Speak Screen, Speak Selection and AssistiveTouch report the setting being on, not in use, and many sighted
    /// listeners leave them on, so they don't make a banner stay: every timed banner gets twice its usual time
    /// instead (`longerTimers`, `AssistiveReadingSettings.needsLongerTimers`, #6577).
    public static func autoDismissSeconds(
        for kind: Kind,
        offersAction: Bool = false,
        assistiveTechnologyRunning: Bool = false,
        longerTimers: Bool = false
    ) -> Double? {
        let usual: Double?
        switch kind {
        case .error:
            return nil
        case .success:
            if assistiveTechnologyRunning { return offersAction ? nil : 6 }
            usual = offersAction ? 8 : 3
        case .warning:
            if assistiveTechnologyRunning { return offersAction ? nil : 12 }
            usual = 6
        }
        return usual.map { ReadingTime.seconds(usual: $0, needsMoreTimeToRead: longerTimers) }
    }

    /// Whether the listener is on the banner, by touch or by VoiceOver or Switch Control focus. The
    /// timer waits while this is true and runs again when they move away (#1927).
    public static func timerIsHeld(touched: Bool, focused: Bool) -> Bool {
        touched || focused
    }

    /// Whether a new banner may take the place of the one on screen. Another error always may, so
    /// the newest failure is the one shown. A confirmation or warning may not cover an error that
    /// offers Retry: the listener hasn't acted on it yet.
    ///
    /// One exception (#3793): the news that a Margin was saved may cover a Retry about a voice
    /// Margin's transcript. That transcript's Retry stays on the Margin and its row, but a refused
    /// "saved" leaves the old "transcript failed" as the last word, which reads as if the new
    /// Margin were the one that failed.
    ///
    /// A second exception (#5418): the outcome of a Retry the listener has just tapped, on a Margins row or anywhere
    /// else, may cover any Retry. They acted, so the answer to that act is the news; a refused result left an older,
    /// unrelated "Retranscription failed." on screen and the retry looked as if it had done nothing.
    public static func mayReplace(
        currentKind: Kind,
        currentOffersRetry: Bool,
        with newKind: Kind,
        currentIsMarginTranscription: Bool = false,
        newSavesMargin: Bool = false,
        newAnswersRetryTap: Bool = false
    ) -> Bool {
        guard currentKind == .error, currentOffersRetry else { return true }
        if newKind == .error || newAnswersRetryTap { return true }
        return currentIsMarginTranscription && newSavesMargin
    }

    /// Whether a button may join the banner on screen after it was posted, in the same main-actor stretch, before it is
    /// drawn (#6406: a shared batch's Keep together, known only once the import has said what it added). Only a banner
    /// with no button and no Retry, saying what the report just recorded (`reported`: the status line for a confirmation
    /// or warning, the last error for a failure), takes one; an older banner that refused the report keeps its own.
    public static func mayTakeButton(
        kind: Kind, message: String, offersRetry: Bool, offersAction: Bool, reported: (status: String, error: String?)
    ) -> Bool {
        guard !offersRetry, !offersAction else { return false }
        return message == (kind == .error ? reported.error : reported.status)
    }
}

/// The last failure reported on each item, kept so it stays readable on the item after the banner
/// has gone (#310). It lives for the app run only: nothing is written to the Library.
public struct ItemFailureLog: Equatable, Sendable {
    public struct Entry: Equatable, Sendable {
        public let message: String
        public let occurredAt: Date

        public init(message: String, occurredAt: Date) {
            self.message = message
            self.occurredAt = occurredAt
        }
    }

    private var entries: [String: Entry] = [:]

    public init() {}

    /// Async work names its originating item. Only failures without an origin use the visible item.
    public mutating func record(_ message: String, itemId: String?, visibleItemId: String = "", at date: Date = Date()) {
        let itemId = itemId ?? visibleItemId
        guard !itemId.isEmpty else { return }
        entries[itemId] = Entry(message: message, occurredAt: date)
    }

    public func lastFailure(itemId: String) -> Entry? {
        entries[itemId]
    }

    public mutating func clear(itemId: String) {
        entries[itemId] = nil
    }
}
