import Foundation

/// Safari's own "Can't Open Page" error page, not an article (#5639). Sharing a link Safari couldn't load (a host that
/// doesn't exist, no connection) still runs the share preprocessor, on the error page Safari drew in place of the
/// site. That page's address is a `data:text/html` URL and its text is Safari's message, and it was imported as an
/// article titled "Can't Open Page" with `data:text/html` as its source.
///
/// A captured page is Safari's error page when its address isn't a web page at all (`data:` or `blob:`),
/// or when its title is Safari's "Can't Open Page" and its text is Safari's "Safari can't open the page" message.
/// The import refuses it with `reason`, so the share lands in Import Inbox with a sentence that says what happened,
/// and Retry there tries it again. Only readable pages are judged, as in `MissingPageCheck`.
public enum BrowserErrorPageCheck {
    /// The Import Inbox reason. Plain enough for `ImportInboxReason.plain` to show it as it is.
    public static let reason = "Safari couldn't open this page, so it showed its own error page instead of an article. Check the link, then share it again once the page loads in Safari."

    /// Thrown by the import when the handoff is Safari's error page. Its description is the Import Inbox reason.
    public struct ErrorPage: Error, LocalizedError, Equatable, Sendable {
        public init() {}
        public var errorDescription: String? { BrowserErrorPageCheck.reason }
    }

    /// Address schemes that never name a web page a listener could have meant to share. `about:` is left out: the share
    /// extension writes `about:blank` for a page whose results carried no address at all, and that page's text is real.
    static let nonPageSchemes: Set<String> = ["data", "blob"]

    /// Throws `ErrorPage` when a captured web page is Safari's error page. A shared file, a selection or a PDF is never
    /// judged.
    public static func check(_ handoff: BrowserTextHandoff) throws {
        guard handoff.captureMode == .readablePage else { return }
        if isErrorPage(title: handoff.source.title, text: handoff.text, url: handoff.source.url) { throw ErrorPage() }
    }

    public static func isErrorPage(title: String, text: String, url: String) -> Bool {
        addressIsNotAPage(url) || safariSaysItCantOpen(title: title, text: text)
    }

    /// `data:text/html,…` or `blob:…`, in any case and with spaces around it.
    static func addressIsNotAPage(_ url: String) -> Bool {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let colon = trimmed.firstIndex(of: ":") else { return false }
        let scheme = trimmed[..<colon].lowercased()
        return nonPageSchemes.contains(scheme)
    }

    private static let titles: Set<String> = ["cant open page", "cannot open page", "can not open page"]
    private static let messages = ["safari cant open the page", "safari cannot open the page", "safari can not open the page"]

    /// Safari's title and its message together, on a short page. Either alone is an article that quotes one.
    static func safariSaysItCantOpen(title: String, text: String) -> Bool {
        guard titles.contains(MissingPageCheck.normalized(title)) else { return false }
        let body = MissingPageCheck.normalized(String(text.prefix(2_000)))
        guard body.split(separator: " ").count <= 120 else { return false }
        return messages.contains { body.contains($0) }
    }
}
