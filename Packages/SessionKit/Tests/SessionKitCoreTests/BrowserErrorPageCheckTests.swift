import Foundation
import XCTest
@testable import SessionKit
import SessionKitPersistence

/// #5639: sharing a link Safari couldn't open (`https://example.invalid/x`) imported Safari's own "Can't Open Page"
/// error page as an article, with `data:text/html` as its source. The import now refuses it, so the share lands in
/// Import Inbox with a sentence that says Safari couldn't open the page.
final class BrowserErrorPageCheckTests: XCTestCase {
    /// What the share extension's preprocessor sent for Safari's error page (Test Desk, iPhone 17 simulator, iOS 26.5,
    /// main 1261c16, 2026-12-09): a `data:text/html` address, Safari's title and its message.
    private let safariMessage = "Safari can’t open the page because the server can’t be found."

    private func page(_ title: String, _ text: String, url: String) -> BrowserTextHandoff {
        BrowserTextHandoff(captureMode: .readablePage, source: BrowserTextSource(url: url, title: title), text: text, contentFormat: .markdown)
    }

    private func isErrorPage(_ handoff: BrowserTextHandoff) -> Bool {
        (try? BrowserErrorPageCheck.check(handoff)) == nil
    }

    private let longArticle = String(repeating: "Safari can't open the page, the reader wrote, and the story went on from there. ", count: 30)

    func testAddressesThatAreNotWebPagesAreErrorPages() {
        let addresses = [
            "data:text/html,", "data:text/html;charset=utf-8,%3Chtml%3E", "DATA:text/html,x", "  data:text/html,x\n",
            "blob:https://example.com/0f1e2d3c", "BLOB:https://example.com/x"
        ]
        for url in addresses { XCTAssertTrue(isErrorPage(page("Can't Open Page", safariMessage, url: url)), url) }
        // Any title and text at such an address: no article lives at data: or blob:.
        XCTAssertTrue(isErrorPage(page("Shared Web Page", "Some words.", url: "data:text/html,")))
    }

    func testRealPagesStillImport() {
        let addresses = [
            "https://news.example/a/b", "http://news.example/a", "HTTPS://NEWS.EXAMPLE/", "file:///private/var/page.html",
            "https://example.com/data:text", "https://about.example/blank", "https://blob.example/x", "", "news.example/a",
            // The share extension's address when the page's results carried none; the page's text is real.
            "about:blank"
        ]
        for url in addresses { XCTAssertFalse(isErrorPage(page("Weekly notes", "A short page.", url: url)), url) }
    }

    func testSafarisTitleAndMessageTogetherAreAnErrorPageAtAnyAddress() {
        let titles = ["Can't Open Page", "Can’t Open Page", "CAN'T OPEN PAGE", "  Cannot Open Page\n", "Ｃａｎ’ｔ Ｏｐｅｎ Ｐａｇｅ"]
        let messages = [
            safariMessage,
            "Safari can't open the page because the server can't be found.",
            "Safari cannot open the page because your iPhone is not connected to the internet.",
            "**Safari can’t open the page** “example.invalid/x” because Safari can’t find the server “example.invalid”."
        ]
        for title in titles {
            for message in messages {
                XCTAssertTrue(isErrorPage(page(title, message, url: "https://example.invalid/x")), "\(title) / \(message)")
            }
        }
    }

    func testEitherAloneIsAnArticle() {
        let kept: [(String, String)] = [
            ("Can't Open Page", "A short story about a door that wouldn't open."),        // the title, not Safari's message
            ("Why Safari fails", safariMessage),                                           // the message, not Safari's title
            ("Can't Open Page", longArticle),                                              // a long page with both
            ("Can't Open Page: a review", safariMessage),                                  // a longer title
            ("", ""),
        ]
        for (title, text) in kept { XCTAssertFalse(isErrorPage(page(title, text, url: "https://news.example/a")), title) }
    }

    func testOnlyReadablePagesAreJudged() {
        for mode in [BrowserTextCaptureMode.selectedText, .markdownFile, .plainTextFile] {
            let handoff = BrowserTextHandoff(captureMode: mode, source: BrowserTextSource(url: "about:blank", title: "Can't Open Page"),
                                             text: safariMessage, contentFormat: .plainText)
            XCTAssertFalse(isErrorPage(handoff), mode.rawValue)
        }
    }

    func testTheReasonReadsAsASentence() {
        XCTAssertEqual(ImportInboxReason.plain(BrowserErrorPageCheck.reason), BrowserErrorPageCheck.reason)
        XCTAssertEqual(BrowserErrorPageCheck.ErrorPage().localizedDescription, BrowserErrorPageCheck.reason)
        XCTAssertTrue(BrowserErrorPageCheck.reason.hasPrefix("Safari couldn't open this page"))
    }

    // MARK: - The share extension's payload, through the App Group store and the real import

    /// The JSON the share extension writes to the App Group for Safari's error page (`BrowserTextSharePayload`, as
    /// `SourceLinkShareViewController.browserPayload(fromResults:)` builds it from the preprocessor's results), read
    /// back by the store the app drains, imported on a real store, and quarantined with the import's reason as the app
    /// does (`Gate1AppModel+ImportInbox`).
    func testTheSharedErrorPageGoesToImportInboxWithItsReasonAndAddsNothing() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let payloadID = "browser-text-5639"
        let payload: [String: Any] = [
            "id": payloadID,
            "schemaVersion": "browser-text-handoff.v1",
            "captureMode": "readable_page",
            "contentFormat": "markdown",
            "source": ["url": "data:text/html,", "title": "Can’t Open Page"],
            "text": safariMessage,
            "requestedContinuation": ["startSession": false, "preferredPlaybackOwner": "app"],
            "createdAt": "2026-12-10T15:30:00Z"
        ]
        let folder = root.appendingPathComponent("BrowserTextHandoffs", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: payload).write(to: folder.appendingPathComponent("\(payloadID).json"))

        let handoffStore = Gate5BrowserTextHandoffStore(baseDirectory: root)
        let handoff = try handoffStore.handoff(payloadID: payloadID)
        let store = try SQLiteSessionStore(path: root.appendingPathComponent("library.sqlite").path)
        let engine = SessionEngine(profile: RuntimeCapabilityProfile(id: "test", displayName: "Test",
            capabilities: ["sync": ["canonical_persistence", "browser_session_handoff"]]), repository: store)

        var reason: String?
        XCTAssertThrowsError(try engine.importBrowserTextInBackgroundWithOutcome(handoff)) { error in
            XCTAssertEqual(error as? BrowserErrorPageCheck.ErrorPage, BrowserErrorPageCheck.ErrorPage())
            reason = error.localizedDescription
        }
        XCTAssertThrowsError(try engine.importBrowserText(handoff))
        XCTAssertEqual(try store.listItems().count, 0)

        try handoffStore.quarantine(payloadID: payloadID, reason: try XCTUnwrap(reason))
        let failed = try handoffStore.failedHandoffs()
        XCTAssertEqual(failed.map(\.id), [payloadID])
        XCTAssertEqual(failed.first.map { ImportInboxReason.plain($0.reason) }, BrowserErrorPageCheck.reason)

        // A real page shared the same way still imports.
        let article = page("Weekly notes", "A short page about the week.", url: "https://news.example/weekly")
        XCTAssertNoThrow(try engine.importBrowserTextInBackground(article))
        XCTAssertEqual(try store.listItems().count, 1)
    }
}
