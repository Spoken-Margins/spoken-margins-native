import Foundation
import XCTest
@testable import SessionKit
import SessionKitPersistence

/// #5644: a missing Wikipedia or GitHub page shared from Safari was imported as an article made of the error page.
/// Safari's share sheet never sees the HTTP status, so the import judges the page's own words; a page the app fetches
/// fails on 404 or 410 with the same "Page not found" reason.
final class MissingPageCheckTests: XCTestCase {
    // The share preprocessor's real output (Chromium, 2026-12-09) for https://en.wikipedia.org/wiki/Zzqx_no_such_article_5644
    // (HTTP 404): Defuddle titles it with the name asked for, and the body carries Wikipedia's own sentence. Shortened.
    private let wikipediaMissing = BrowserTextHandoff(
        captureMode: .readablePage,
        source: BrowserTextSource(url: "https://en.wikipedia.org/wiki/Zzqx_no_such_article_5644", title: "Zzqx no such article 5644"),
        text: """
        Look for **Zzqx no such article 5644** on one of Wikipedia's [sister projects](https://en.wikipedia.org/wiki/Special:SiteMatrix "Special:SiteMatrix"):

        - [Wiktionary](https://en.wiktionary.org/wiki/Special:Search/Zzqx_no_such_article_5644) (dictionary)

        **Wikipedia does not have an article with this exact name.**
        - You need to [log in or create an account](https://en.wikipedia.org/w/index.php?title=Special:UserLogin) and be autoconfirmed to create new articles.
        """,
        contentFormat: .markdown)

    // The same capture of https://github.com/Spoken-Margins/spoken-margins-native/blob/main/no-such-file-5644 (HTTP 404):
    // the title is GitHub's "File not found" with the site name taken off, and the text is GitHub's session banner.
    private let githubMissing = BrowserTextHandoff(
        captureMode: .readablePage,
        source: BrowserTextSource(url: "https://github.com/Spoken-Margins/spoken-margins-native/blob/main/no-such-file-5644", title: "File not found"),
        text: "You signed in with another tab or window. Reload to refresh your session. You signed out in another tab or window. Reload to refresh your session. You switched accounts on another tab or window. Reload to refresh your session.",
        contentFormat: .markdown)

    private func page(_ title: String, _ text: String = "Sorry, we couldn't find that page. Try the search box or go home.",
                      url: String = "https://news.example/a/b") -> BrowserTextHandoff {
        BrowserTextHandoff(captureMode: .readablePage, source: BrowserTextSource(url: url, title: title), text: text, contentFormat: .markdown)
    }

    private func isMissing(_ handoff: BrowserTextHandoff) -> Bool {
        (try? MissingPageCheck.check(handoff)) == nil
    }

    private let longArticle = String(repeating: "The committee met again on Tuesday and the vote was not found to be binding. ", count: 60)

    func testTheRealWikipediaAndGitHubMissingPagesAreMissing() {
        XCTAssertTrue(isMissing(wikipediaMissing))
        XCTAssertTrue(isMissing(githubMissing))
    }

    func testNotFoundTitlesOnShortPagesAreMissing() {
        let titles = [
            "404", "404 Not Found", "Not Found", "Page Not Found", "page not found", "  Page not found\n",
            "PAGE NOT FOUND", "Error 404", "404 Error", "Error 404 - Not Found", "404 – Page Not Found!", "Oops! Page not found.",
            "Sorry, page not found", "Page not found · GitHub · GitHub", "File not found · GitHub", "Page Not Found | The Atlantic",
            "The Atlantic | Page Not Found", "This page doesn’t exist", "This page doesn't exist - Example News",
            "The page cannot be found", "410 Gone", "Page not found 404", "404 | Page not found", "Ｐａｇｅ ｎｏｔ ｆｏｕｎｄ",
            "Page cannot be found", "Oops, that page can't be found", "Sorry, we couldn't find that page",
            "The page you requested could not be found", "We can’t find that page | Example", "Whoops! 404"
        ]
        for title in titles { XCTAssertTrue(isMissing(page(title)), title) }
    }

    func testRealArticlesStillImport() {
        let kept: [(String, String)] = [
            ("HTTP 404", longArticle),                                          // Wikipedia's article about 404, long
            ("Not Found", longArticle),                                         // a long article titled "Not Found"
            ("Lost and Found", "A short note about the lost and found office."),
            ("Not Found Here: why the search failed", "A short essay."),
            ("Why the bill was not found constitutional", "The court ruled on Tuesday."),
            ("Inside the newsroom | 404 Media", "A short piece from 404 Media."), // a site named 404
            ("The 404 Problem", "Short."),
            ("Error", "Short."),
            ("Gone", "A short poem about leaving."),
            ("", "A page with no title."),
            ("Weekly notes", "Page not found errors fell by half this week after the migration.")
        ]
        for (title, text) in kept { XCTAssertFalse(isMissing(page(title, text)), title) }
    }

    func testAnArticleQuotingASiteSentenceOffThatSiteImports() {
        let quote = "Editors were puzzled when it said \"Wikipedia does not have an article with this exact name.\" Here is why."
        XCTAssertFalse(isMissing(page("When Wikipedia forgets", quote, url: "https://blog.example/wiki-gaps")))
        // A long GitHub README that jokes with GitHub's own missing-page line is still a README.
        let readme = "# Droids\n\nThis is not the web page you are looking for. " + longArticle
        XCTAssertFalse(isMissing(page("droids/README.md", readme, url: "https://github.com/someone/droids")))
        // The same sentence on a Wikipedia language site is its missing page.
        XCTAssertTrue(isMissing(page("Kein Artikel", "**Wikipedia does not have an article with this exact name.**", url: "https://de.wikipedia.org/wiki/X")))
    }

    func testOnlyReadablePagesAreJudged() {
        for mode in [BrowserTextCaptureMode.selectedText, .markdownFile, .plainTextFile] {
            let handoff = BrowserTextHandoff(captureMode: mode, source: BrowserTextSource(url: "https://x.example/404", title: "404 Not Found"),
                                             text: "Notes.", contentFormat: .plainText)
            XCTAssertFalse(isMissing(handoff), mode.rawValue)
        }
    }

    func testReasonsReadAsNotFound() {
        XCTAssertEqual(MissingPageCheck.reason(forHTTPStatus: 404), "Page not found: the site answered HTTP 404.")
        XCTAssertNotNil(MissingPageCheck.reason(forHTTPStatus: 410))
        for status in [200, 401, 403, 429, 500] { XCTAssertNil(MissingPageCheck.reason(forHTTPStatus: status), "\(status)") }
        let reasons = [MissingPageCheck.reason, MissingPageCheck.reason(forHTTPStatus: 404)!, MissingPageCheck.reason(forHTTPStatus: 410)!]
        for reason in reasons {
            XCTAssertEqual(ImportInboxReason.plain(reason), reason)
            XCTAssertEqual(ImportInboxReason.diagnosticKind(reason), "not_found", reason)
        }
        XCTAssertEqual(MissingPageCheck.MissingPage().localizedDescription, MissingPageCheck.reason)
    }

    func testALinkFallbackPassesAMissingPageOnAsItIs() {
        let missing = LinkArticleFallbackError(extractorFailure: MissingPageCheck.reason(forHTTPStatus: 404)!)
        XCTAssertEqual(missing.errorDescription, "Page not found: the site answered HTTP 404.")
        let other = LinkArticleFallbackError(extractorFailure: "No readable article text was found.")
        XCTAssertEqual(other.errorDescription, "This link has no podcast audio, and its article text could not be read. No readable article text was found.")
    }

    // MARK: - The real import on a real store

    func testTheImportRefusesAMissingPageAndWritesNothing() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try SQLiteSessionStore(path: root.appendingPathComponent("library.sqlite").path)
        let engine = SessionEngine(profile: RuntimeCapabilityProfile(id: "test", displayName: "Test",
            capabilities: ["sync": ["canonical_persistence", "browser_session_handoff"]]), repository: store)

        XCTAssertThrowsError(try engine.importBrowserTextInBackgroundWithOutcome(wikipediaMissing)) { error in
            XCTAssertEqual(error as? MissingPageCheck.MissingPage, MissingPageCheck.MissingPage())
            XCTAssertEqual(error.localizedDescription, MissingPageCheck.reason)
        }
        XCTAssertThrowsError(try engine.importBrowserText(githubMissing))
        XCTAssertEqual(try store.listItems().count, 0)

        let article = page("Not Found", longArticle, url: "https://news.example/not-found-essay")
        XCTAssertNoThrow(try engine.importBrowserTextInBackground(article))
        XCTAssertEqual(try store.listItems().count, 1)
    }
}
