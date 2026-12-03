import Foundation

/// Whether the Library offers to add a link the listener has copied (#1379).
///
/// The Library may look at the clipboard only through calls that never read it (the change count, and
/// iOS's pattern check for "this looks like a web link"), so the app never appears to read what was
/// copied. This type holds only what those calls return and which copy the listener has already dealt
/// with. A copy is "dealt with" once the listener dismisses the offer, adds the link from it, or opens
/// the Add sheet. The next copy has a new change count and is offered afresh.
///
/// Only links are offered (owner, 2026-10-17, #1379). Other text gets no card; the listener adds it with
/// + then Paste.
public struct ClipboardLinkOffer: Equatable, Sendable {
    /// The change count of the last clipboard check, or nil before the first check.
    public private(set) var changeCount: Int?
    /// Whether the last check found a probable web link.
    public private(set) var holdsProbableLink = false
    /// The change count of the copy the listener last dealt with.
    public private(set) var handledChangeCount: Int?

    /// How long the card stays untouched before it hides itself and settles that copy (#2696).
    public static let autoDismissDelay: TimeInterval = 6

    /// How long the card waits before it hides itself, or nil when it stays until the listener answers. With VoiceOver
    /// or Switch Control running, finding the card and activating Paste takes longer than any fixed timer allows, so it
    /// stays, as the sibling banners do (#1927, #3720). A listener touching the card or on it with focus holds the
    /// timer for everyone else (`FeedbackBannerPolicy.timerIsHeld`).
    public static func autoDismissDelay(assistiveTechnologyRunning: Bool) -> TimeInterval? {
        assistiveTechnologyRunning ? nil : autoDismissDelay
    }

    /// Whether the timer may hide the card. It never does while an import runs or an error shows.
    public static func mayAutoDismiss(isAdding: Bool, isResolvingSourceLink: Bool, showsError: Bool) -> Bool {
        !(isAdding || isResolvingSourceLink || showsError)
    }

    public init(handledChangeCount: Int? = nil) {
        self.handledChangeCount = handledChangeCount
    }

    /// True while an unhandled copy that looks like a web link is on the clipboard.
    public var isOffered: Bool {
        guard holdsProbableLink, let changeCount else { return false }
        return changeCount != handledChangeCount
    }

    /// What iOS's content-free pattern checks report about the clipboard. None of these read the copied
    /// text or raise the "Allow Paste" alert, and none says how long the text is.
    public struct Signals: Equatable, Sendable {
        public var probableWebURL: Bool
        public var hasURLs: Bool
        public var hasStrings: Bool
        public var itemCount: Int
        /// The clipboard carries a URL type (`public.url`), as an address bar or a share sheet's Copy puts there.
        public var hasURLType: Bool
        /// The clipboard carries rich text (HTML, RTF, web archive, Notes types), as a passage selected on a page or in Notes does.
        public var hasRichText: Bool

        public init(probableWebURL: Bool, hasURLs: Bool, hasStrings: Bool, itemCount: Int,
                    hasURLType: Bool = false, hasRichText: Bool = false) {
            self.hasURLType = hasURLType
            self.hasRichText = hasRichText
            self.probableWebURL = probableWebURL
            self.hasURLs = hasURLs
            self.hasStrings = hasStrings
            self.itemCount = itemCount
        }

        /// Pasteboard type identifiers that mean "formatted text", not a link. Reading type names is metadata only.
        public static let richTextTypes: Set<String> = [
            "public.html", "public.rtf", "public.rtfd", "com.apple.flat-rtfd", "com.apple.webarchive",
            "com.apple.notes.richtext", "com.apple.uikit.attributedstring",
        ]

        public init(probableWebURL: Bool, hasURLs: Bool, hasStrings: Bool, itemCount: Int, types: [String]) {
            self.init(probableWebURL: probableWebURL, hasURLs: hasURLs, hasStrings: hasStrings, itemCount: itemCount,
                      hasURLType: types.contains("public.url"),
                      hasRichText: types.contains { Self.richTextTypes.contains($0) })
        }

        /// A likely link is one single clipboard item that iOS matches to a web link and that is a URL or a string.
        /// Several items are never offered. Formatted text with no URL type (a passage selected on a page) is not a
        /// link, however long or short; a URL type always is one, even beside HTML.
        public var looksLikeLink: Bool {
            probableWebURL && itemCount == 1 && (hasURLs || hasStrings) && (hasURLType || !hasRichText)
        }
    }

    /// Records a clipboard check from the content-free signals.
    public mutating func observe(changeCount: Int, signals: Signals) {
        observe(changeCount: changeCount, holdsProbableLink: signals.looksLikeLink)
    }

    /// Where a Paste that reads a reply from the listener's AI was tapped (#5472, Design 2c). The Library card takes a
    /// list or a single link; the Your AI screen's "Paste your AI's reply" row takes lists only. Neither ever adds text.
    public enum Surface: String, Sendable {
        case card
        case yourAI
        /// The Rules screen's Paste reply (#4050). It takes a rules reply only.
        case rules
    }

    /// What a Paste tap got from the clipboard, decided in one place so the card, Your AI and Paste & go can't disagree
    /// (#5472, Design 2c). Every result has something to show: a list or link to add, or the message for why nothing
    /// was added (#2835). The order:
    ///
    /// 1. The link list marker: `.linkList`, read off the main actor by the arrival.
    /// 2. The prompt the app gave the listener: `.assistantPrompt`, never added.
    /// 3. No marker, but `"entries"`: `.maybeUnmarkedList`, also read off the main actor (`readReply`). Checked before
    ///    links, because a short unmarked block with one link would otherwise be taken as that link.
    /// 4. One web or share link: `.link` on the card; on Your AI, `.notALink` (it takes lists only).
    /// 5. Anything else: `.notALink`. 6. Empty: `.nothingPasted`.
    ///
    /// - Parameter afterParse: true when `readReply` found no list in the text, so steps 1 to 3 are skipped.
    public static func pasteResult(for content: String?, surface: Surface = .card, afterParse: Bool = false) -> PasteResult {
        let text = content ?? ""
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .nothingPasted }
        if afterParse, surface == .rules { return .notALink }
        // Rules takes nothing else, so its reader names every refusal there (the review file, a cut-off block).
        if !afterParse, surface == .rules { return .aiRules(text) }
        if !afterParse {
            switch LinkListArrivalPlan.classifyPaste(text) {
            case .aiRules: return .aiRules(text)
            case .assistantPrompt: return .assistantPrompt
            case .mightBeLinkList: return .linkList(text)
            case .mightBeUnmarkedList: return .maybeUnmarkedList(text)
            case .notALinkList: break
            }
        }
        switch PasteIntake.classify(content) {
        case .shareLink(let url), .intake(.link(let url)): // a friend's link is added too (#3782)
            return surface == .card ? .link(url) : .notALink
        case .intake:
            return .notALink
        }
    }

    /// What a reply holds once read off the main actor: a list for the arrival, a link for the card, or why nothing is
    /// added. Pure; call it in a detached task (a reply can be up to `LinkListFile.maxFileBytes`).
    public enum ReplyReading: Equatable, Sendable {
        case list(LinkListFile)
        case link(URL)
        case refused(String)
    }

    public static func readReply(_ text: String, surface: Surface) -> ReplyReading {
        switch LinkListText.readPaste(text) {
        case .linkList(let list): return .list(list)
        case .rejected(let message): return .refused(message)
        case .notALinkList:
            // The marker only in prose, or `"entries"` that isn't a list: the text goes on from step 4, never added as text.
            let result = pasteResult(for: text, surface: surface, afterParse: true)
            if case .link(let url) = result { return .link(url) }
            return .refused(result.message(on: surface) ?? YourAIWords.notAList)
        }
    }

    public enum PasteResult: Equatable, Sendable {
        case link(URL)
        /// The text holds the link list marker: read it as a reply from the listener's AI.
        case linkList(String)
        /// No marker, but it names `"entries"`: `readReply` decides off the main actor.
        case maybeUnmarkedList(String)
        /// The text names the rules format (#4050): `AIRulesReply.read` decides off the main actor.
        case aiRules(String)
        /// The prompt itself, which holds an example list and is never added.
        case assistantPrompt
        /// The Paste control returned no readable text: the copy changed or held something unreadable.
        case nothingPasted
        case notALink

        /// The card's words, as before #5472.
        public var message: String? { message(on: .card) }

        public func message(on surface: Surface) -> String? {
            switch self {
            case .link, .linkList, .maybeUnmarkedList, .aiRules: nil
            case .assistantPrompt: LinkListArrivalPlan.assistantPromptMessage
            case .nothingPasted:
                switch surface {
                case .card: "Couldn't read the copied link. Copy it again, then tap Paste."
                case .yourAI: YourAIWords.nothingCopied
                case .rules: AIRulesWords.nothingCopied
                }
            case .notALink:
                switch surface {
                case .card: "That copy is text, not a link. Use + then Paste to add text."
                case .yourAI: YourAIWords.notAList
                case .rules: AIRulesWords.noRules
                }
            }
        }
    }

    /// The link's site for the card's one line: the host without a leading "www.", or the whole address if it has none.
    public static func displayHost(of url: URL) -> String {
        guard let host = url.host?.lowercased(), !host.isEmpty else { return url.absoluteString }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// Records a clipboard check, on appearing, returning to the app, or a clipboard change.
    public mutating func observe(changeCount: Int, holdsProbableLink: Bool) {
        self.changeCount = changeCount
        self.holdsProbableLink = holdsProbableLink
    }

    /// The listener dismissed the offer, added the link from it, or opened the Add sheet, which has its own Paste.
    public mutating func markHandled() {
        guard let changeCount else { return }
        handledChangeCount = changeCount
    }
}
