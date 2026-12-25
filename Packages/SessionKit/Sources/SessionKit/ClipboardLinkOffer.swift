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
    /// True from the card's Paste until its import has a result (#4777, #5876): the card stays, showing its progress,
    /// through a clipboard change, the timer and the Add sheet opening.
    public private(set) var isBusy = false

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

    /// True while an unhandled copy that looks like a web link is on the clipboard, or while the card's import runs.
    public var isOffered: Bool {
        if isBusy { return true }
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
        /// The Add sheet's paste-or-type bar (#5876): everything the card takes, and copied text too.
        case bar
    }

    /// How the text reached the bar (#5876): copied text pasted with Paste becomes an item; words typed into the field
    /// that aren't a link are refused, never added as an item called "hello".
    public enum PasteOrigin: Sendable {
        case pasted
        case typed

        /// Text in the field that nobody typed into a one-line link field: it holds a line break or runs past
        /// `pastedLength` characters. It was pasted there with a long-press, after which the bar shows Add instead of
        /// Paste, so it is added as copied text rather than refused with "copy them, then tap Paste".
        public static func looksPastedIntoField(_ text: String) -> Bool {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.contains(where: \.isNewline) || trimmed.count > pastedLength
        }

        public static let pastedLength = 120
    }

    /// What a Paste tap got from the clipboard, decided in one place so the card, Your AI and the Add sheet's bar can't
    /// disagree (#5472, Design 2c; #5876: one door, one table). Every result has something to show: a list or link to add, or the message for why nothing
    /// was added (#2835). The order:
    ///
    /// 1. The link list marker: `.linkList`, read off the main actor by the arrival.
    /// 2. The prompt the app gave the listener: `.assistantPrompt`, never added.
    /// 3. No marker, but `"entries"`: `.maybeUnmarkedList`, also read off the main actor (`readReply`). Checked before
    ///    links, because a short unmarked block with one link would otherwise be taken as that link.
    /// 4. One web or share link: `.link` on the card and the bar (a book club invite is `.clubInvite`); on Your AI,
    ///    `.notALink` (it takes lists only).
    /// 5. Copied text: on the bar, `.text` when pasted (or long-pressed into the field, `looksPastedIntoField`) and
    ///    `.notALink` when typed; elsewhere `.notALink`.
    /// 6. A link the app can't open: `.unusable` on the bar, `.notALink` on the card. 7. Empty: `.nothingPasted`.
    ///
    /// - Parameter afterParse: true when `readReply` found no list in the text, so steps 1 to 3 are skipped.
    public static func pasteResult(
        for content: String?, surface: Surface = .card, origin: PasteOrigin = .pasted, afterParse: Bool = false
    ) -> PasteResult {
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
        let takesLinks = surface == .card || surface == .bar
        switch PasteIntake.classify(content) {
        case .shareLink(let url), .quoteLink(let url): // a friend's link (#3782) and a quote link (#6922) open
            return takesLinks ? .link(url) : .notALink
        case .intake(.link(let url)):
            guard takesLinks else { return .notALink }
            // A club invite's `/c/` link sits on the share hosts: it is joined, never read as a web page (#1799).
            return ClubIncomingLink.parse(url) == .notAClubLink ? .link(url) : .clubInvite(url)
        case .intake(.text(let title, let body)):
            let pasted = origin == .pasted || PasteOrigin.looksPastedIntoField(text)
            return surface == .bar && pasted ? .text(title: title, body: body) : .notALink
        case .intake(.unusable(let reason)):
            return surface == .bar ? .unusable(reason.message) : .notALink
        }
    }

    /// What a reply holds once read off the main actor: a list for the arrival, a link for the card, or why nothing is
    /// added. Pure; call it in a detached task (a reply can be up to `LinkListFile.maxFileBytes`).
    public enum ReplyReading: Equatable, Sendable {
        case list(LinkListFile)
        case link(URL)
        /// On the bar only (#5876): pasted text that named `"entries"` but is no list, added as a text item as before.
        case text(title: String, body: String)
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
            if case .text(let title, let body) = result { return .text(title: title, body: body) }
            return .refused(result.message(on: surface) ?? YourAIWords.notAList)
        }
    }

    public enum PasteResult: Equatable, Sendable {
        case link(URL)
        /// A book club invite (#1799): the app joins it as a tapped invite opens.
        case clubInvite(URL)
        /// Copied text pasted into the Add sheet's bar (#5876): added as a text item.
        case text(title: String, body: String)
        /// The bar's paste or typed link names a scheme the app can't open; the message says so.
        case unusable(String)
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
            case .link, .clubInvite, .text, .linkList, .maybeUnmarkedList, .aiRules: nil
            case .unusable(let message): message
            case .assistantPrompt: LinkListArrivalPlan.assistantPromptMessage
            case .nothingPasted:
                switch surface {
                case .card: "Couldn't read the copied link. Copy it again, then tap Paste."
                case .bar: ClipboardIntakeUnusableReason.empty.message
                case .yourAI: YourAIWords.nothingCopied
                case .rules: AIRulesWords.nothingCopied
                }
            case .notALink:
                switch surface {
                case .card: "That copy is text, not a link. Use + then Paste to add text."
                case .bar: ClipboardLinkOffer.typedWordsMessage
                case .yourAI: YourAIWords.notAList
                case .rules: AIRulesWords.noRules
                }
            }
        }
    }

    /// The bar's refusal for typed words that aren't a link (#5876). Copied text is added with Paste instead.
    public static let typedWordsMessage = "That's not a link. To add words, copy them, then tap Paste."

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
    /// Nothing is settled while the card's import runs: the card keeps showing its progress until `endBusy()`.
    public mutating func markHandled() {
        guard !isBusy, let changeCount else { return }
        handledChangeCount = changeCount
    }

    /// The card's Paste started an import.
    public mutating func beginBusy() {
        isBusy = true
    }

    /// The card's import has a result (added, sent to review, or failed). The caller settles the copy with
    /// `markHandled()` after this when the card should leave.
    public mutating func endBusy() {
        isBusy = false
    }
}
