import Foundation
import XCTest
@testable import SessionKit

/// The words on the card Messages draws for a share link (#5625): the episode and show, and who left how many Margins.
final class ShareLinkCardTests: XCTestCase {
    private func preview(title: String, show: String?) throws -> ShareLinkPreview {
        try ShareLinkPreviewBuilder.make(title: title, show: show, pageURL: nil, enclosureURL: nil, marginTexts: ["a"])
    }

    func testTheTitleNamesTheEpisodeAndTheShow() throws {
        let card = ShareLinkCard.make(
            preview: try preview(title: "The Long Way Home", show: "Radiolab"), marginCount: 3, senderName: "Cole")
        XCTAssertEqual(card.title, "The Long Way Home · Radiolab")
        XCTAssertEqual(card.itemTitle, "The Long Way Home")
        XCTAssertEqual(card.pill, "3 Margins from Cole")
        XCTAssertEqual(card.show, "Radiolab")
        XCTAssertEqual(card.hook, "Cole said:")
        XCTAssertEqual(card.promise, "Tap to read what Cole wrote.")
    }

    /// The picture's hook names the sender and promises their words, and their voice only when a Margin is their voice.
    func testTheHookAndPromiseRows() throws {
        let rows: [(count: Int, voice: Int, name: String?, hook: String, promise: String)] = [
            (1, 0, "Cole", "Cole said:", "Tap to read what Cole wrote."),
            (5, 0, "Cole", "Cole said:", "Tap to read what Cole wrote."),
            (1, 1, "Cole", "Cole said:", "Tap to read it and hear Cole’s voice."),
            (5, 2, "Cole", "Cole said:", "Tap to read them and hear Cole’s voice."),
            (5, 5, nil, "Your friend said:", "Tap to read them and hear their voice."),
            (2, 0, "  ", "Your friend said:", "Tap to read what your friend wrote."),
            (0, 0, " Cole \n Miller ", "Cole Miller said:", "Tap to read what Cole Miller wrote."),
        ]
        for row in rows {
            let card = ShareLinkCard.make(
                preview: try preview(title: "Episode", show: nil), marginCount: row.count, voiceCount: row.voice, senderName: row.name)
            XCTAssertEqual(card.hook, row.hook, "\(row)")
            XCTAssertEqual(card.promise, row.promise, "\(row)")
        }
    }

    /// The show is left off when blank or the same as the title, so the picture never says it twice.
    func testTheShowIsKeptOnlyWhenItSaysSomething() throws {
        XCTAssertNil(ShareLinkCard.make(preview: try preview(title: "Radiolab", show: "radiolab"), marginCount: 1, senderName: nil).show)
        XCTAssertNil(ShareLinkCard.make(preview: try preview(title: "Episode", show: " \n "), marginCount: 1, senderName: nil).show)
        XCTAssertEqual(ShareLinkCard.make(preview: try preview(title: "E", show: " Show\tName "), marginCount: 1, senderName: nil).show, "Show Name")
    }

    /// No word of any Margin reaches the card: the hook is the sender's name and an ellipsis (owner, 2026-12-04).
    func testTheCardQuotesNoMargin() throws {
        let secret = "the secret words of my Margin"
        let preview = try ShareLinkPreviewBuilder.make(title: "Episode", show: "Show", pageURL: nil, enclosureURL: nil, marginTexts: [secret])
        let card = ShareLinkCard.make(preview: preview, marginCount: 1, voiceCount: 1, senderName: "Cole")
        for words in [card.itemTitle, card.show ?? "", card.title, card.pill, card.hook, card.promise] {
            XCTAssertFalse(words.contains("secret"), words)
        }
    }

    /// A table of neighbouring inputs for the title line.
    func testTitleRows() throws {
        let rows: [(title: String, show: String?, want: String)] = [
            ("Episode", nil, "Episode"),
            ("Episode", "", "Episode"),
            ("Episode", "   ", "Episode"),
            ("  Episode \n Two  ", " Show\tName ", "Episode Two · Show Name"),
            ("Radiolab", "radiolab", "Radiolab"),
            ("Café", "Café", "Café"),
            ("", "Show", "Shared Margins · Show"),
        ]
        for row in rows {
            let card = ShareLinkCard.make(preview: try preview(title: row.title, show: row.show), marginCount: 1, senderName: nil)
            XCTAssertEqual(card.title, row.want, "title \(row.title.debugDescription), show \(String(describing: row.show).debugDescription)")
        }
    }

    func testThePillCountsAndNamesTheSender() {
        XCTAssertEqual(ShareLinkCard.pill(count: 1, senderName: "Cole"), "1 Margin from Cole")
        XCTAssertEqual(ShareLinkCard.pill(count: 2, senderName: "Cole"), "2 Margins from Cole")
        XCTAssertEqual(ShareLinkCard.pill(count: 0, senderName: "Cole"), "1 Margin from Cole", "a link always has a Margin")
        XCTAssertEqual(ShareLinkCard.pill(count: 4, senderName: nil), "4 Margins from a friend")
        XCTAssertEqual(ShareLinkCard.pill(count: 4, senderName: ""), "4 Margins from a friend")
        XCTAssertEqual(ShareLinkCard.pill(count: 4, senderName: " \n "), "4 Margins from a friend")
        XCTAssertEqual(ShareLinkCard.pill(count: 1, senderName: " Cole \n Miller "), "1 Margin from Cole Miller")
    }

    func testALongNameIsCutToOneLine() {
        let name = String(repeating: "Bartholomew ", count: 5)
        let pill = ShareLinkCard.pill(count: 1, senderName: name)
        let shown = pill.replacingOccurrences(of: "1 Margin from ", with: "")
        XCTAssertLessThanOrEqual(shown.count, ShareLinkCard.maximumNameCharacters)
        XCTAssertTrue(shown.hasSuffix("…"))
        XCTAssertFalse(shown.contains(" …"), "no space before the ellipsis")
        let exact = String(repeating: "a", count: ShareLinkCard.maximumNameCharacters)
        XCTAssertEqual(ShareLinkCard.pill(count: 1, senderName: exact), "1 Margin from \(exact)")
    }
}
