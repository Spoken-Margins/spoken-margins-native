import Foundation
import SessionKit

/// Paste & go (#145): one tap adds whatever the clipboard holds, and an article the app can't read
/// offers Safari, whose share sheet hands the rendered page back to the share extension.
extension Gate1AppModel {
    enum PasteAndGoOutcome: Equatable {
        /// A link went to the source-link import; its progress shows in `sourceLinkImportState`.
        case resolvingLink
        case addedText
        /// A friend's share link opened as a tapped one does (#3782); its progress and failure show as a tapped link's do.
        case openingShareLink
        /// The text holds a link list from the listener's own AI (#4683). It is read and added by a task; Paste & go's bar
        /// watches its read in `linkListArrival.read` and closes the sheet when the list has arrived.
        case readingLinkList
        /// Nothing was created; the message says why.
        case notAdded(String)
    }

    /// Routes pasted content: a link through the podcast-first link import with its article fallback,
    /// text through the text import, and anything else to an inline message. Starts playback only for a link and
    /// only when `startSession` says so; the Library's copied-link card (#2944) and Paste & go never do.
    @discardableResult
    func pasteAndGo(_ content: String?, html: String? = nil, startSession: Bool = false) -> PasteAndGoOutcome {
        // A reply from the listener's own AI holds a link list (#4683). The marker is checked first, so a friend's share
        // link inside a brief doesn't hijack it; text without the marker never takes this path.
        if let content {
            switch LinkListArrivalPlan.classifyPaste(content) {
            case .notALinkList:
                break
            case .aiRules:
                // A reply from the listener's AI with its rules block (#4050): never added as text, read for Rules.
                guard !linkListArrivalIsBusy else { return .notAdded(Self.collectionImportBusyMessage) }
                beginAIRulesReply(content, surface: .pasteAndGo)
                return .readingLinkList
            case .assistantPrompt:
                // The prompt the app gave the listener holds an example list; it must never be added as a brief.
                return .notAdded(LinkListArrivalPlan.assistantPromptMessage)
            case .mightBeLinkList, .mightBeUnmarkedList:
                // An unmarked JSON list is refused off the main actor rather than read aloud as text (#5472); other
                // text that names "entries" comes back to the route below.
                guard !linkListArrivalIsBusy else { return .notAdded(Self.collectionImportBusyMessage) }
                beginPastedLinkList(content, html: html, startSession: startSession)
                return .readingLinkList
            }
        }
        return pasteAndGoWithoutLinkList(content, html: html, startSession: startSession)
    }

    /// Paste & go as it was before link lists: a link, a friend's share link or text.
    func pasteAndGoWithoutLinkList(_ content: String?, html: String? = nil, startSession: Bool = false) -> PasteAndGoOutcome {
        switch PasteIntake.classify(content) {
        case .shareLink(let url):
            openShareLink(url)
            return .openingShareLink
        case .intake(.link(let url)):
            sourceLinkURL = url.absoluteString
            guard beginSourceLinkImportFromForm(startSession: startSession) else {
                return .notAdded(isResolvingSourceLink
                    ? "Still adding the last link. Try again in a moment."
                    : sourceLinkImportMessage ?? "This link could not be added.")
            }
            return .resolvingLink
        case .intake(.text(let title, let body)):
            // Leave whatever the listener was typing on the Text route as it was.
            let draft = (title: importTitle, text: importText)
            defer { (importTitle, importText) = draft }
            importTitle = title
            importText = Self.pastedSourceText(plainText: body, html: html)
            lastError = nil
            importTextItem(startListening: false)
            if let lastError { return .notAdded(lastError) }
            return .addedText
        case .intake(.unusable(let reason)):
            return .notAdded(reason.message)
        }
    }

    /// The Link field's article fallback (#144, #223) for a page with no audio. When the page can't be read,
    /// offers Safari and returns nil, so the caller still shows the resolver's own "no audio" result.
    func readLinkAsArticleOrOfferSafari(_ url: URL, after result: LinkResolutionResult, startSession: Bool) async -> BrowserTextHandoff? {
        do {
            return try await LinkArticleFallback.article(for: url, after: result, startSession: startSession, using: listenerReadablePageExtractor) {
                diagnostics["lastSourceLinkArticleFallback"] = $0
            }
        } catch {
            offerSafariIfUnreadable(url, error: (error as? LinkArticleFallbackError)?.extractorError ?? error)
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
        if PasteIntake.webLink(in: typed) == offer.url || URL(string: typed) == offer.url { sourceLinkURL = "" }
        sourceLinkSafariOffer = nil
        sourceLinkImportMessage = "Source added."
        sourceLinkImportState = "success"
        diagnostics["lastSafariOfferShareBack"] = "settled:\(addedItemCount)"
    }

    /// Offers Safari when an https page refused the app or couldn't be read as an article. Offline and
    /// timeout failures don't get the offer: Safari wouldn't do better, and the retry banner covers them.
    func offerSafariIfUnreadable(_ url: URL, error: Error) {
        // A collection import reports the link as not added instead; an offer left behind would name one link of many (#3769).
        guard libraryCollections.importCapture == nil else { return }
        guard url.scheme?.lowercased() == "https", let reason = Self.safariOfferReason(for: error) else { return }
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
