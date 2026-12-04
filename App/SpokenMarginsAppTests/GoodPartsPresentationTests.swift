import XCTest
@testable import SessionKit
@testable import SpokenMarginsApp

/// #5475 audit: Find the good parts opened from a route inside a sheet (the Add sheet's Files route, Settings around Your
/// AI's Paste row) set its sheet while the root was still presenting, so it never appeared and the route said nothing.
/// The sheet now waits for the root to clear.
@MainActor
final class GoodPartsPresentationTests: XCTestCase {
    /// Whether another sheet covers the root, as the test sets it.
    private final class Cover {
        var isUp = true
    }

    private func sheet(_ itemId: String = "item") -> GoodPartsModel.Sheet {
        GoodPartsModel.Sheet(
            itemId: itemId, title: "Essay", kindLine: "Article", sourceLine: "Your AI gets this article's link",
            source: .link("https://example.org/essay"), strip: GoodPartsStripModel.make(chapters: [], textLength: 1_000), phase: .ask)
    }

    func testAClearRootPresentsAtOnce() {
        let model = GoodPartsModel()
        let opened = sheet()
        model.present(opened, whenClear: { false })
        XCTAssertEqual(model.sheet?.id, opened.id)
        XCTAssertNil(model.waitingSheetID)
    }

    func testACoveredRootPresentsOnceItClears() async throws {
        let model = GoodPartsModel()
        let cover = Cover()
        let opened = sheet()
        model.present(opened, whenClear: { cover.isUp })
        XCTAssertNil(model.sheet, "nothing is set while another sheet covers the root")
        XCTAssertEqual(model.waitingSheetID, opened.id)
        cover.isUp = false
        try await pollUntil { model.sheet != nil }
        XCTAssertEqual(model.sheet?.id, opened.id)
        XCTAssertNil(model.waitingSheetID)
    }

    func testANewerSheetOrOneOpenedMeanwhileWins() async throws {
        let model = GoodPartsModel()
        let cover = Cover()
        let first = sheet("a"), second = sheet("b")
        model.present(first, whenClear: { cover.isUp })
        model.present(second, whenClear: { cover.isUp })
        cover.isUp = false
        try await pollUntil { model.sheet != nil }
        XCTAssertEqual(model.sheet?.id, second.id)

        model.close()
        cover.isUp = true
        model.present(first, whenClear: { cover.isUp })
        let fromTheMenu = sheet("c")
        model.sheet = fromTheMenu
        cover.isUp = false
        try await pollUntil { model.waitingSheetID == nil }
        XCTAssertEqual(model.sheet?.id, fromTheMenu.id, "a sheet the listener opened is not replaced")
    }
}
