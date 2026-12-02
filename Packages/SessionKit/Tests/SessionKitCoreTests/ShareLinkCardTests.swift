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
