import Foundation

/// A page that is the site's "not found" page, not an article (#5644). A missing Wikipedia or GitHub page shared from
/// Safari arrives as ordinary page text (Safari's share sheet never sees the HTTP status), and was imported as an
/// article made of the error page. A page the app fetches itself fails on its HTTP status instead
/// (`AppOwnedReadablePageExtractor`); its words come from `reason(forHTTPStatus:)`.
///
/// The text check is narrow on purpose: a whole title that says "not found" on a short page, or a site's own
/// missing-page sentence on that site. A real article that says "not found" in its body, or a long page whose
/// title happens to be "Not Found", still imports.
public enum MissingPageCheck {
    /// The Import Inbox reason for a page whose own text says it is missing. Contains "not found", so
    /// `ImportInboxReason.diagnosticKind` files it as `not_found`.
    public static let reason = "\(reasonPrefix) the site showed its missing-page message instead of an article."
    static let reasonPrefix = "Page not found:"

    /// Pages longer than this are never judged missing (a site's 404 page is short; Wikipedia's,
    /// with its list of sister projects, is about 300 words).
    static let titleRuleWordLimit = 600

    /// The Import Inbox reason for a fetched page that answered 404 or 410, or nil for any other status.
    public static func reason(forHTTPStatus status: Int) -> String? {
        switch status {
        case 404: "\(reasonPrefix) the site answered HTTP 404."
        case 410: "\(reasonPrefix) the site says it's no longer there (HTTP 410)."
        default: nil
        }
    }

    /// Whether an error's text is one of these reasons, so a wrapper (`LinkArticleFallbackError`) passes it on as it is.
    public static func isMissingPageReason(_ text: String) -> Bool { text.hasPrefix(reasonPrefix) }

    /// Thrown by the import when the handoff is a missing page. Its description is the Import Inbox reason.
    public struct MissingPage: Error, LocalizedError, Equatable, Sendable {
        public init() {}
        public var errorDescription: String? { MissingPageCheck.reason }
    }

    /// Throws `MissingPage` when a captured web page is a "not found" page. Only readable pages are judged; a shared
    /// file, a selection or a PDF never is.
    public static func check(_ handoff: BrowserTextHandoff) throws {
        guard handoff.captureMode == .readablePage else { return }
        if isMissingPage(title: handoff.source.title, text: handoff.text, url: handoff.source.url) { throw MissingPage() }
    }

    public static func isMissingPage(title: String, text: String, url: String) -> Bool {
        // Only short pages: a long page that quotes a missing-page sentence or is titled "Not Found" is an article.
        guard wordCount(text) <= titleRuleWordLimit else { return false }
        return siteSaysMissing(text: text, url: url) || titleSaysMissing(title)
    }

    // MARK: - Title

    /// The title, or any one part of it between " · ", " | ", " - ", " – " or " — " (the site's name is usually one
    /// part), is a not-found phrase: "404", "Page not found", "Error 404 - Not Found", "File not found · GitHub".
    static func titleSaysMissing(_ title: String) -> Bool {
        let whole = normalized(title)
        if isNotFoundPhrase(whole) { return true }
        let separators = [" · ", " | ", " - ", " – ", " — ", " :: ", " » "]
        var parts = [precomposedLowercase(title)]
        for separator in separators { parts = parts.flatMap { $0.components(separatedBy: separator) } }
        guard parts.count > 1 else { return false }
        return parts.contains { isNotFoundPhrase(normalized($0)) }
    }

    private static let leadingFiller: Set<String> = ["oops", "whoops", "sorry", "error", "the"]
    private static let notFoundRemainders: Set<String> = [
        "not found", "page not found", "file not found", "document not found", "article not found", "content not found",
        "page cannot be found", "page could not be found", "page can not be found", "page cant be found",
        "page does not exist", "page doesnt exist", "this page does not exist", "this page doesnt exist",
        "page no longer exists", "this page no longer exists", "page missing", "nothing found",
        "that page cant be found", "that page cannot be found", "that page could not be found",
        "page you requested could not be found", "page you requested cannot be found", "page you requested was not found",
        "page you are looking for could not be found", "page you are looking for cannot be found",
        "we cant find that page", "we couldnt find that page", "we cant find the page", "we couldnt find the page",
        "we cant find this page", "we couldnt find this page"
    ]

    /// "404", "error 404", "oops page not found", "404 not found", "page not found 404". Words like "oops" and "error"
    /// are dropped from the front; a bare remainder counts only when "404" or "410" was there.
    static func isNotFoundPhrase(_ phrase: String) -> Bool {
        var words = phrase.split(separator: " ").map(String.init)
        var sawCode = false
        func dropCodes() {
            while let first = words.first, first == "404" || first == "410" || leadingFiller.contains(first) {
                if first == "404" || first == "410" { sawCode = true }
                words.removeFirst()
            }
            while let last = words.last, last == "404" || last == "410" || last == "error" {
                if last == "404" || last == "410" { sawCode = true }
                words.removeLast()
            }
        }
        dropCodes()
        let rest = words.joined(separator: " ")
        if rest.isEmpty { return sawCode }
        if rest == "gone" { return sawCode }
        return notFoundRemainders.contains(rest)
    }

    // MARK: - Site's own missing-page sentence

    /// A site whose missing page has a 200-looking title (Wikipedia titles it with the name asked for) says so in a
    /// sentence of its own, checked only on that site so an article quoting the sentence still imports.
    private static let siteSentences: [(host: String, sentence: String)] = [
        ("wikipedia.org", "wikipedia does not have an article with this exact name"),
        ("github.com", "this is not the web page you are looking for")
    ]

    static func siteSaysMissing(text: String, url: String) -> Bool {
        guard let host = URLComponents(string: url.trimmingCharacters(in: .whitespacesAndNewlines))?.host?.lowercased() else { return false }
        let body = normalizedSentence(text)
        return siteSentences.contains { site in
            (host == site.host || host.hasSuffix("." + site.host)) && body.contains(site.sentence)
        }
    }

    // MARK: - Normalizing

    private static func precomposedLowercase(_ text: String) -> String {
        text.precomposedStringWithCompatibilityMapping.lowercased()
    }

    /// Lowercase, compatibility-folded, apostrophes dropped ("doesn't" → "doesnt"), every other non-letter, non-digit a
    /// space, spaces collapsed.
    static func normalized(_ text: String) -> String {
        let folded = precomposedLowercase(text)
            .replacingOccurrences(of: "'", with: "")
            .replacingOccurrences(of: "\u{2019}", with: "")
        let spaced = String(folded.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " })
        return spaced.split(separator: " ").joined(separator: " ")
    }

    /// For sentence search in Markdown text: the same folding, so "**Wikipedia does not have an article** with this
    /// exact name" still matches.
    private static func normalizedSentence(_ text: String) -> String {
        normalized(String(text.prefix(20_000)))
    }

    private static func wordCount(_ text: String) -> Int {
        var count = 0
        var inWord = false
        for scalar in text.unicodeScalars {
            if CharacterSet.whitespacesAndNewlines.contains(scalar) { inWord = false } else if !inWord { inWord = true; count += 1 }
            if count > titleRuleWordLimit { break }
        }
        return count
    }
}
