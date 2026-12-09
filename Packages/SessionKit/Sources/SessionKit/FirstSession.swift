import Foundation

/// #5873: a new listener's first session is one path (first sound, first Margin, hearing it back), so the tools only a
/// familiar listener can use wait until they have what they need. This holds the rules; the app stores the facts.
///
/// Who it applies to: an install whose first launch on this build or later found the Library empty and had never run
/// before (`eligibleKey`, written once, in the heard-first-Margin migration's fresh-install branch). An install that
/// already ran, the owner's and every tester's included, never gets the flag, so it never enters the first session.
///
/// While eligible, the session is on until the first of: the listener's first Margin heard back; a launch after any
/// Margin of their own was saved; a launch on a later calendar day than the first launch. Once over it stays over
/// (`endedKey`), even if every Margin is later deleted.
public enum FirstSession {
    /// Set once on a new install (true); never written on an install that already ran.
    public static let eligibleKey = "firstSessionEligibleV1"
    /// The local calendar day of the first eligible launch, as `dayStamp` writes it.
    public static let firstLaunchDayKey = "firstSession.firstLaunchDayV1"
    /// Set when the session ended, so it never comes back.
    public static let endedKey = "firstSession.endedV1"

    /// The tools the first session holds back (#5873, Design "Reveal rules").
    public enum RevealedTool: String, CaseIterable, Sendable {
        /// The Margins tab's Export menu: all three items. Unlike the rest, this one reads the store on every install.
        case marginsExportMenu
        case quickFolder
        case liveSession
        case spokenNote
        case pasteText
        /// Listening options' "paste a response from another chatbot" panel.
        case conversationPanel
    }

    /// Whether a launch makes this install eligible: the store opened and was empty at launch (before the Welcome sample
    /// was seeded), and the install had never run before.
    public static func isEligible(libraryWasEmptyAtLaunch: Bool, hasRunBefore: Bool) -> Bool {
        libraryWasEmptyAtLaunch && !hasRunBefore
    }

    /// Whether the first session is on now.
    /// - Parameters:
    ///   - eligible: `eligibleKey` is set.
    ///   - ended: `endedKey` is set.
    ///   - heardFirstMargin: the `heardFirstMargin` onboarding step is stored.
    ///   - ownMarginSavedBeforeThisLaunch: this launch found a Margin of the listener's own in the store (friends'
    ///     Margins don't count).
    ///   - firstLaunchDay: the stored first-launch day; nil reads as today (it is written on the first launch).
    ///   - today: today's `dayStamp`.
    ///   - storeOpened: the store opened. If it didn't, nothing is held back.
    public static func isOn(
        eligible: Bool,
        ended: Bool = false,
        heardFirstMargin: Bool,
        ownMarginSavedBeforeThisLaunch: Bool,
        firstLaunchDay: String?,
        today: String,
        storeOpened: Bool
    ) -> Bool {
        guard eligible, !ended, storeOpened else { return false }
        if heardFirstMargin || ownMarginSavedBeforeThisLaunch { return false }
        return (firstLaunchDay ?? today) == today
    }

    /// Whether a held-back tool shows. The Export menu shows whenever an own Margin exists, on any install (there is
    /// nothing to export without one); the rest show once the session is over.
    public static func shows(_ tool: RevealedTool, isOn: Bool, ownMarginCount: Int) -> Bool {
        switch tool {
        case .marginsExportMenu:
            return ownMarginCount > 0
        case .quickFolder, .liveSession, .spokenNote, .pasteText, .conversationPanel:
            return !isOn
        }
    }

    /// The local calendar day of `date`, as "yyyy-MM-dd".
    public static func dayStamp(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}
