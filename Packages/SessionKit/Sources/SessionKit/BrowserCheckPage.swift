import Foundation

/// A site's "checking your browser" page that arrives with a success status, not the article or paper (#7202). The
/// app's page reader loads none of the page's remote scripts, so the check can't finish, and the check's own words were
/// saved as the item. Judged only where the app fetches the page itself (iPhone's `AppOwnedReadablePageExtractor`,
/// Android's `import.page`), never a page shared from Safari: there the listener is already past the check.
///
/// Narrow on purpose, like `MissingPageCheck`: a check page's whole title and one of its own sentences, on a short page.
/// An article with such a title, or one that quotes such a sentence, still imports. Nothing here tries to pass a check.
public enum BrowserCheckPage {
    /// The listener's words, in the place of "The site answered with HTTP 403 instead of the article." (a check page
    /// answers with a success status, so there is no refusal to name).
    public static let reason = "The site showed a browser check instead of the article."

    /// Longer pages are never judged a check. The longest real one, Anubis with its site's inline logo, is 469 words.
    static let wordLimit = 800

    /// Titles and sentences as `MissingPageCheck.normalized` leaves them: lowercase, no apostrophes or punctuation.
    private static let checks: [(title: String, sentences: [String])] = [
        // PubMed Central (reCAPTCHA) and PubMed.
        ("checking your browser recaptcha", ["checking your browser before accessing"]),
        ("checking your browser", ["checking your browser before accessing", "please wait this page will refresh automatically"]),
        // OpenReview.
        ("verifying your browser", ["complete the check below to continue"]),
        // Anubis: HAL, AAAI and many university sites.
        ("making sure youre not a bot", ["anubis requires the use of modern javascript features"]),
        // JSTOR and eLife.
        ("client challenge", ["a required part of this site couldnt load"])
    ]

    public static func isCheck(title: String, text: String) -> Bool {
        let title = MissingPageCheck.normalized(title)
        guard let check = checks.first(where: { $0.title == title }),
              text.split(whereSeparator: \.isWhitespace).count <= wordLimit else { return false }
        let body = MissingPageCheck.normalized(text)
        return check.sentences.contains { body.contains($0) }
    }
}
