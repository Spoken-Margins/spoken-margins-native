import XCTest
@testable import SessionKit

/// The item screen's preview rows are the reading page's first rows (#5989). The Test Desk found a Margin made at 1% in a
/// second listen sitting second on the reading page but missing from the preview, which started the Margins list instead.
final class ItemScreenPreviewOrderTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_790_000_000)

    /// 100 paragraphs of equal length, so paragraph N starts at N% of the text.
    private let text = (0..<100).map { String(format: "Paragraph %03d of the article, with words.", $0) }.joined(separator: "\n")

    private func margin(_ id: String, session: String, percent: Int, madeAfter seconds: TimeInterval) -> Interjection {
        let start = ItemNotebook.paragraphStarts(text)[percent]
        return Interjection(
            id: id, itemId: "item", sessionId: session, targetType: .item, targetId: "item",
            createdAt: base.addingTimeInterval(seconds), roughPercent: percent,
            anchor: Anchor(anchorType: .text, startChar: start, endChar: start + 5, anchorBefore: "", anchorAfter: "Paragraph"),
            audioPath: nil, audioStatus: "none", transcriptionStatus: "complete", transcript: nil,
            cleanedTranscript: nil, displayText: "Margin \(id)", status: "active")
    }

    private func item(own: [Interjection]) -> ItemDetailState {
        var item = ItemDetailState()
        item.id = "item"
        item.text = text
        // The open session's Margins only; the earlier listen's come through the Margins list's rows.
        item.interjections = own.filter { $0.sessionId == "session-2" }
        return item
    }

    private func ids(_ rows: [MarginsControlCenter.Row]) -> [String] { rows.map(MarginsReadingSections.notebookId(for:)) }

    func testPreviewStartsWithTheReadingPagesMarginsAcrossTwoListens() {
        // The first listen was heard (timed Margins), the second read: the list puts timed Margins first, untimed ones
        // by their passage after them (#6752), so the second listen's Margin at 1% still sits last there.
        var three = margin("three", session: "session-1", percent: 3, madeAfter: 0)
        three.anchor.mediaTimeMs = 30_000
        var ten = margin("ten", session: "session-1", percent: 10, madeAfter: 60)
        ten.anchor.mediaTimeMs = 100_000
        let own = [three, ten, margin("one", session: "session-2", percent: 1, madeAfter: 3_600)]
        let rows = MarginsControlCenter.rows(itemId: "item", localMargins: own, layers: [], importedMargins: [])
        // What the preview showed before: the Margins list's own order, which keeps the second listen's Margin apart.
        XCTAssertNotEqual(ids(Array(rows.prefix(2))), ["one", "three"], "the fixture must disagree with the list's order")

        let page = MarginsReadingSections.openItemPage(item(own: own), rows: rows, ownMargins: own)
        XCTAssertEqual(ids(MarginsReadingSections.rows(of: page)), ["one", "three", "ten"])
        XCTAssertEqual(ids(MarginsReadingSections.itemScreenRows(page)), ["one", "three", "ten"])
        XCTAssertEqual(MarginsReadingSections.rows(of: page).count, rows.count, "the count heading still agrees")
    }

    func testPreviewIsCutToThreeAndAMissingPassageComesLast() {
        let own = [
            margin("gone", session: "session-1", percent: 2, madeAfter: 0),
            margin("five", session: "session-1", percent: 5, madeAfter: 10),
            margin("six", session: "session-1", percent: 6, madeAfter: 20),
            margin("seven", session: "session-1", percent: 7, madeAfter: 30),
            margin("one", session: "session-2", percent: 1, madeAfter: 3_600),
        ]
        var drafts = DraftDetail()
        drafts.textCharacterCount = text.count
        drafts.placements = ["gone": .missing]
        let rows = MarginsControlCenter.rows(itemId: "item", localMargins: own, layers: [], importedMargins: [])
        let page = MarginsReadingSections.openItemPage(item(own: own), rows: rows, ownMargins: own, drafts: drafts)
        XCTAssertEqual(ids(MarginsReadingSections.itemScreenRows(page)), ["one", "five", "six"])
        XCTAssertEqual(ids(MarginsReadingSections.rows(of: page)).last, "gone")
    }

    /// Before the Margins list has read a just-opened item, the item's own Margins place the rows (`ownMargins` nil).
    func testBeforeTheListArrivesTheItemsOwnMarginsPlaceTheRows() {
        let own = [
            margin("three", session: "session-2", percent: 3, madeAfter: 0),
            margin("one", session: "session-2", percent: 1, madeAfter: 60),
        ]
        var item = item(own: own)
        item.interjections = own
        let rows = MarginsControlCenter.rows(item: item)
        let page = MarginsReadingSections.openItemPage(item, rows: rows, ownMargins: nil)
        XCTAssertEqual(ids(MarginsReadingSections.itemScreenRows(page)), ["one", "three"])
    }
}
