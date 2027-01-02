import Foundation
import SessionKit

/// One door for a copied link (#5876): the Add sheet's paste-or-type bar and the Library's copied-link card both decide
/// through `ClipboardLinkOffer.pasteResult`, and both only add (never play or follow by themselves); the banner after the
/// add offers the next step. An article the app can't read offers Safari, whose share sheet hands the rendered page back
/// to the share extension.
extension Gate1AppModel {
    enum PasteAndGoOutcome: Equatable {
        /// A link went to the source-link import; its progress shows in `sourceLinkImportState`.
        case resolvingLink
        case addedText
        /// A friend's share link opened as a tapped one does (#3782); its progress and failure show as a tapped link's do.
        case openingShareLink
        /// A quote link opened as a tapped one does (#6922).
        case openingQuoteLink
        /// A book club invite opened Join (or the club), as a tapped invite does (#1799). Nothing is sent before Join.
        case openingClubInvite
        /// The text holds a link list from the listener's own AI (#4683). It is read and added by a task; the surface
        /// watches its read in `linkListArrival.read`.
        case readingLinkList
        /// Nothing was created; the message says why.
        case notAdded(String)
    }

    static let stillAddingMessage = "Still adding the last link. Try again in a moment."

    /// The Add sheet's bar (#5876): Paste (`origin: .pasted`), or Add and Go on what was typed into the field
    /// (`origin: .typed`). Pasted text becomes an item; typed words that aren't a link are refused. Starts playback only
    /// for a link and only when `startSession` says so; the bar never does.
    @discardableResult
    func pasteAndGo(
        _ content: String?, html: String? = nil, origin: ClipboardLinkOffer.PasteOrigin = .pasted, startSession: Bool = false
    ) -> PasteAndGoOutcome {
        pasteThroughTable(content, surface: .bar, origin: origin, html: html, startSession: startSession)
    }

    /// The bar's Add button and the keyboard's Go: what the listener typed (or pasted by long-press) into the field.
    @discardableResult
    func addTypedSourceLink() -> PasteAndGoOutcome {
        pasteAndGo(sourceLinkURL, origin: .typed)
    }

    /// Every paste surface's one route (#5472, #5876): the card, Your AI, Rules and the bar. A list goes to the arrival, a
    /// link to the source-link import (a friend's share link to its review), a club invite to Join, pasted text (bar only)
    /// to the text import, and anything else to the surface's message.
    func pasteThroughTable(
        _ content: String?, surface: ClipboardLinkOffer.Surface, origin: ClipboardLinkOffer.PasteOrigin = .pasted,
        html: String? = nil, startSession: Bool = false, showsOwnArrival: Bool = false
    ) -> PasteAndGoOutcome {
        let result = ClipboardLinkOffer.pasteResult(for: content, surface: surface, origin: origin)
        switch result {
        case .linkList(let text), .maybeUnmarkedList(let text):
            // An unmarked JSON list is refused off the main actor rather than read aloud as text (#5472).
            guard !linkListArrivalIsBusy else { return .notAdded(Self.collectionImportBusyMessage) }
            beginAIReply(text, surface: surface, html: html, startSession: startSession, showsOwnArrival: showsOwnArrival)
            return .readingLinkList
        case .aiRules(let text):
            // A reply from the listener's AI with its rules block (#4050): never added as text, read for Rules.
            guard !linkListArrivalIsBusy else { return .notAdded(Self.collectionImportBusyMessage) }
            beginAIRulesReply(text, surface: LinkListPasteRead.Surface(surface))
            return .readingLinkList
        case .link(let url):
            return pasteAndGoWithoutLinkList(url.absoluteString, html: html, startSession: startSession)
        case .clubInvite(let url):
            return openPastedClubInvite(url, startSession: startSession)
        case .text(let title, let body):
            return addPastedText(title: title, body: body, html: html)
        case .unusable, .assistantPrompt, .notALink, .nothingPasted:
            return .notAdded(result.message(on: surface) ?? YourAIWords.notAList)
        }
    }

    /// A link, a friend's share link or text, once the table has ruled out a list.
    func pasteAndGoWithoutLinkList(_ content: String?, html: String? = nil, startSession: Bool = false) -> PasteAndGoOutcome {
        switch PasteIntake.classify(content) {
        case .shareLink(let url):
            openShareLink(url)
            return .openingShareLink
        case .quoteLink(let url):
            openQuoteLink(url)
            return .openingQuoteLink
        case .intake(.link(let url)):
            sourceLinkURL = url.absoluteString
            guard beginSourceLinkImportFromForm(startSession: startSession) else {
                return .notAdded(isResolvingSourceLink
                    ? Self.stillAddingMessage
                    : sourceLinkImportMessage ?? "This link could not be added.")
            }
            return .resolvingLink
        case .intake(.text(let title, let body)):
            return addPastedText(title: title, body: body, html: html)
        case .intake(.unusable(let reason)):
            return .notAdded(reason.message)
        }
    }

    /// Copied text, added as a text item named the way Paste & go named it, with the headings its HTML copy kept.
    func addPastedText(title: String, body: String, html: String?) -> PasteAndGoOutcome {
        // Leave the text import's own draft fields as they were.
        let draft = (title: importTitle, text: importText)
        defer { (importTitle, importText) = draft }
        importTitle = title
        importText = Self.pastedSourceText(plainText: body, html: html)
        lastError = nil
        importTextItem(startListening: false)
        if let lastError { return .notAdded(lastError) }
        return .addedText
    }

    /// A club invite's `/c/` link is joined, never read as a web page (#1799). A build without clubs takes it as a link.
    private func openPastedClubInvite(_ url: URL, startSession: Bool) -> PasteAndGoOutcome {
        guard clubs.open(url) else { return pasteAndGoWithoutLinkList(url.absoluteString, startSession: startSession) }
        return .openingClubInvite
    }

    /// The Link field's article fallback (#144, #223) for a page with no audio. When the page can't be read,
    /// offers Safari and returns nil, so the caller still shows the resolver's own "no audio" result.
    func readLinkAsArticleOrOfferSafari(_ url: URL, sharedAs shared: String, after result: LinkResolutionResult, startSession: Bool) async -> BrowserTextHandoff? {
        do {
            return try await LinkArticleFallback.article(for: url, after: result, startSession: startSession, using: listenerReadablePageExtractor) {
                diagnostics["lastSourceLinkArticleFallback"] = $0
            }
        } catch {
            offerSafariIfUnreadable(url, sharedAs: shared, error: (error as? LinkArticleFallbackError)?.extractorError ?? error)
            return nil
        }
    }

    /// A share that added something while the Open in Safari offer is still up answers it (#5892): the import counts as
    /// done, so the Add sheet (and the first-run pick) close on "success" and the Library's Added banner is seen, instead
    /// of the old "couldn't read this page" covering it. The link field is cleared only when it still holds that link.
    func settleSafariOfferAfterShare(addedItemCount: Int) {
        guard let offer = sourceLinkSafariOffer, OpenInSafariOffer.isAnsweredByShare(
            importState: sourceLinkImportState, offerShown: true, sharedItemsAdded: addedItemCount
        ) else { return }
        let typed = sourceLinkURL.trimmingCharacters(in: .whitespacesAndNewlines)
        // A link typed as http was opened, and may be offered, as https (#6533).
        let secure = SecureWebLink(typed)?.url
        if PasteIntake.webLink(in: typed) == offer.url || URL(string: typed) == offer.url || secure == offer.url {
            sourceLinkURL = ""
        }
        sourceLinkSafariOffer = nil
        sourceLinkImportMessage = "Source added."
        sourceLinkImportState = "success"
        diagnostics["lastSafariOfferShareBack"] = "settled:\(addedItemCount)"
    }

    /// Offers Safari when an https page refused the app or couldn't be read as an article. Offline and
    /// timeout failures don't get the offer: Safari wouldn't do better, and the retry banner covers them.
    func offerSafariIfUnreadable(_ url: URL, sharedAs shared: String? = nil, error: Error) {
        // A collection import reports the link as not added instead; an offer left behind would name one link of many (#3769).
        guard libraryCollections.importCapture == nil else { return }
        guard url.scheme?.lowercased() == "https" else { return }
        // A site that can't be opened over https (#6533): Safari opens the address as it was given.
        if let offer = PendingHandoffRetryPolicy.notSecureOffer(for: error, sharedAs: shared ?? url.absoluteString) {
            sourceLinkSafariOffer = offer
            return
        }
        // A feed or an audio file that can't be opened securely gets no offer: Safari can't hand one back.
        guard !PendingHandoffRetryPolicy.isNotSecure(error), let reason = Self.safariOfferReason(for: error) else { return }
        sourceLinkSafariOffer = OpenInSafariOffer(url: url, reason: reason)
    }

    nonisolated static func safariOfferReason(for error: Error) -> String? {
        switch error {
        case ReadablePageExtractionError.httpStatus(let status):
            return OpenInSafariOffer.reason(forHTTPStatus: status)
        case ReadablePageExtractionError.oversizedHTML:
            return "the page is larger than the 1 MB the app reads itself."
        case ReadablePageExtractionError.tooManyRedirects:
            return "the page redirected too many times."
        case ReadablePageExtractionError.pageLeftHTTPS:
            return "the page moved to an address that isn't secure."
        case ReadablePageExtractionError.handedToAnotherApp:
            return "the site tried to open the page in another app instead of showing it here."
        case ReadablePageExtractionError.browserCheck:
            return "the site showed a browser check instead of the page."
        case ReadablePageExtractionError.signInRequired:
            return "the site asked for a sign-in."
        case ReadablePageExtractionError.invalidResult:
            return "no article text was found. It may need JavaScript or a sign-in."
        case ReadablePageExtractionError.invalidURL, ReadablePageExtractionError.missingExtractor:
            return nil
        case let urlError as URLError where urlError.code == .badServerResponse:
            return "the site refused the request or sent an error page."
        default:
            return nil
        }
    }

    /// Restores heading levels that a plain-text paste loses, from the HTML copy of the same selection.
    nonisolated static func pastedSourceText(plainText: String, html: String?) -> String {
        guard let html, let regex = try? NSRegularExpression(pattern: #"(?is)<h([1-6])\b[^>]*>(.*?)</h\1\s*>"#) else { return plainText }
        var headings: [String: Int] = [:]
        for match in regex.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
            guard let levelRange = Range(match.range(at: 1), in: html),
                  let titleRange = Range(match.range(at: 2), in: html),
                  let level = Int(html[levelRange]) else { continue }
            var title = String(html[titleRange]).replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
            for (entity, value) in [("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&nbsp;", " ")] {
                title = title.replacingOccurrences(of: entity, with: value)
            }
            headings[title.trimmingCharacters(in: .whitespacesAndNewlines)] = level
        }
        return plainText.components(separatedBy: .newlines).map { line in
            guard let level = headings[line.trimmingCharacters(in: .whitespaces)] else { return line }
            return String(repeating: "#", count: level) + " " + line
        }.joined(separator: "\n")
    }
}
