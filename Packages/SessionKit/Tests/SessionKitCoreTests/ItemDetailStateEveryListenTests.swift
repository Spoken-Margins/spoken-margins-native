@testable import SessionKit
import XCTest

/// The listener's own Margins on an item from every listen (#5533): what the item screen's pill, Review Margins and the
/// heading list's loading fallback count, so they agree with the Library row, Share and the Margins tab.
final class ItemDetailStateEveryListenTests: XCTestCase {
    private let link = MarginPacketIdentity(packageDigest: String(repeating: "a", count: 64), packageScopedId: "a-1")

    private func margin(
        _ id: String, session: String, item: String = "item-1", time: Double = 10, status: String = "active",
        sharedAs: [MarginPacketIdentity]? = nil
    ) -> Interjection {
        var margin = Interjection(
            id: id, itemId: item, sessionId: session, targetType: .item, targetId: item,
            createdAt: Date(timeIntervalSince1970: time), roughPercent: 0,
            anchor: Anchor(anchorType: .text, startChar: 0, endChar: 4, anchorBefore: "", anchorAfter: ""),
            audioPath: nil, audioStatus: "not_recorded", transcriptionStatus: "transcribed",
            transcript: id, cleanedTranscript: nil, displayText: nil, status: status)
        margin.sharedAs = sharedAs
        return margin
    }

    /// The issue's case: a replay holding one Margin, after a first listen holding two. The pill said "1 Margin" while
    /// Share said "3 of 3 selected".
    private func twoListens() -> ItemDetailState {
        var item = ItemDetailState()
        item.id = "item-1"
        let replay = margin("ij-r1", session: "replay", time: 30)
        item.interjections = [replay]
        var stored = replay
        stored.sharedAs = [link]
        item.itemOwnMargins = [margin("ij-f1", session: "first", time: 10), margin("ij-f2", session: "first", time: 20), stored]
        return item
    }

    func testTheReplayAndTheFirstListenBothCount() {
        let item = twoListens()
        XCTAssertEqual(item.everyListenOwnMargins.count, 3)
        XCTAssertEqual(
            ItemMarginsPill.text(ownCount: item.everyListenOwnMargins.count, friendIntroShowing: false), "3 Margins")
        // The open listen's fresh copy wins, and the stored copy's share identity joins it.
        let replay = item.everyListenOwnMargins.first { $0.id == "ij-r1" }
        XCTAssertEqual(replay?.sharedAs, [link])
    }

    func testTheSameIdInTwoListensCountsTwice() {
        var item = ItemDetailState()
        item.id = "item-1"
        item.interjections = [margin("ij-001", session: "replay")]
        item.itemOwnMargins = [margin("ij-001", session: "first"), margin("ij-001", session: "replay")]
        XCTAssertEqual(item.everyListenOwnMargins.map(\.sessionId), ["replay", "first"])
    }

    func testAMarginDeletedInPlaceDropsOutBeforeTheReload() {
        var item = twoListens()
        item.interjections[0].status = "deleted"
        XCTAssertEqual(item.everyListenOwnMargins.map(\.id), ["ij-f1", "ij-f2"])
        item.interjections[0].status = "active"
        XCTAssertEqual(item.everyListenOwnMargins.count, 3, "Undo brings it back")
    }

    func testJustAfterStartOverTheEarlierListensStillCount() {
        var item = twoListens()
        item.interjections = []
        XCTAssertEqual(item.everyListenOwnMargins.count, 3)
    }

    func testAHandBuiltStateWithOnlyTheOpenListenStillCounts() {
        var item = ItemDetailState()
        item.id = "item-1"
        item.interjections = [margin("ij-1", session: "s"), margin("ij-2", session: "s", status: "deleted")]
        XCTAssertEqual(item.everyListenOwnMargins.map(\.id), ["ij-1"])
    }

    func testAnotherItemsMarginIsIgnored() {
        var item = twoListens()
        item.itemOwnMargins.append(margin("ij-other", session: "elsewhere", item: "item-2"))
        item.interjections.append(margin("ij-other-open", session: "replay", item: "item-2"))
        XCTAssertEqual(item.everyListenOwnMargins.count, 3)
    }

    /// The heading list's loading fallback counts every listen too, so it doesn't start at 1 and jump to 3.
    func testTheFallbackRowsCountEveryListen() {
        var item = twoListens()
        item.itemOwnMargins.append(margin("ij-gone", session: "first", time: 25, status: "deleted"))
        let local = MarginsControlCenter.rows(item: item).filter { if case .local = $0.reference { true } else { false } }
        XCTAssertEqual(local.count, 3)
    }
}
