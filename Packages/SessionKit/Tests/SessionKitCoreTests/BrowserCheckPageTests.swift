import XCTest
@testable import SessionKit

/// #7202: a site's "checking your browser" page must never be saved as the article. The fixtures are what the iPhone
/// app's capture script returned on 2027-01-02 for seven real paper addresses that answered with a success status.
final class BrowserCheckPageTests: XCTestCase {
    private struct Saved: Decodable { let url: String; let status: Int; let title: String; let text: String }

    private func saved(_ name: String) throws -> Saved {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/browser-checks/\(name).json")
        return try JSONDecoder().decode(Saved.self, from: Data(contentsOf: file))
    }

    func testEverySavedCheckPageIsACheck() throws {
        for name in ["pmc", "pubmed", "openreview", "hal", "aaai", "jstor", "elife"] {
            let page = try saved(name)
            XCTAssertTrue(BrowserCheckPage.isCheck(title: page.title, text: page.text), name)
        }
    }

    func testTitlesMatchInAnyCaseAndWithEitherApostrophe() throws {
        let text = try saved("aaai").text
        for title in ["Making sure you're not a bot!", "MAKING SURE YOU\u{2019}RE NOT A BOT", "  making sure you\u{2019}re not a bot!  "] {
            XCTAssertTrue(BrowserCheckPage.isCheck(title: title, text: text), title)
        }
    }

    func testNeighboursStillImport() throws {
        let anubis = try saved("hal").text
        let challenge = try saved("jstor").text
        let long = String(repeating: "Sites now ask a browser to prove itself before it reads. ", count: 120)
        let neighbours: [(String, String, String)] = [
            ("a long article about bot checks, titled as one", "Making sure you're not a bot!", long + anubis),
            ("a long article that quotes a challenge", "Client Challenge", long + challenge),
            ("an article titled like a check", "Making sure you're not a bot", "Last week a library asked me to wait while it counted to a million."),
            ("the same title in other case", "MAKING SURE YOU\u{2019}RE NOT A BOT", "A short column about the puzzles sites set for visitors."),
            ("a short post that mentions a check", "Why is my library so slow?", "It says checking your browser before accessing, then waits."),
            ("a post titled like a check with its own words", "Checking your browser", "Open the settings and look at which extensions you have installed."),
            ("a post quoting a check under its own title", "How Anubis works", anubis),
            ("a title that only starts like a check", "Client Challenge: winning back a lost account", challenge),
            ("empty text", "Client Challenge", ""),
            ("empty title", "", challenge)
        ]
        for (name, title, text) in neighbours {
            XCTAssertFalse(BrowserCheckPage.isCheck(title: title, text: text), name)
        }
    }

    func testTheInboxFilesItAsAccess() {
        XCTAssertEqual(ImportInboxReason.diagnosticKind(BrowserCheckPage.reason), "access")
        XCTAssertEqual(ImportInboxReason.plain(BrowserCheckPage.reason), BrowserCheckPage.reason)
    }
}
