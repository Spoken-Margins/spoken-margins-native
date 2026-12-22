import SessionKit
import SessionKitPersistence
import XCTest
@testable import SpokenMarginsApp

/// #6749: a change to a Margin's words must reach the open player's own copy of its Margins (`selectedItem.interjections`,
/// which Now's recent Margins and the Timeline read), not only the Margins list. Fix the words, and the Tidy card's taps,
/// refreshed only the list, so the open player showed the old words until a relaunch. `marginWordsChanged(itemId:)` now
/// refreshes both.
@MainActor
final class OpenItemMarginWordsRefreshTests: XCTestCase {
    private static let spoken = "Rule two should cite Smyth."
    private static let fixed = "Rule two should cite Smith."

    /// A model with "item-pill" open and a spoken Margin of its current session already in the open item's copy.
    private func makeModel() throws -> (Gate1AppModel, Interjection, URL) {
        let root = FileManager.default.temporaryDirectory.appending(path: "open-item-margin-words-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = root.appending(path: "library.sqlite")
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient(), databaseURLOverride: url)
        model.resetAndSeed()
        model.startItem(id: "item-pill")
        let sessionId = try XCTUnwrap(model.snapshot.sessionId)
        let store = try SQLiteSessionStore(path: url.path)
        let margin = Interjection(
            id: "open-item-margin", itemId: "item-pill", sessionId: sessionId, targetType: .item, targetId: "item-pill",
            createdAt: Date(timeIntervalSince1970: 1), roughPercent: 50,
            anchor: Anchor(anchorType: .text, startChar: 0, endChar: 5, anchorBefore: "Before.", anchorAfter: "After."),
            audioPath: "interjections/open-item-margin.m4a", audioStatus: "saved", transcriptionStatus: "transcribed",
            transcript: Self.spoken, cleanedTranscript: nil, displayText: Self.spoken, status: "active"
        )
        try store.saveInterjection(margin)
        model.refreshSelectedItem()
        XCTAssertEqual(try shown(model, margin), Self.spoken, "setup: the open item holds the Margin")
        return (model, margin, root)
    }

    /// The words the open player shows for `margin`, once every background refresh a change started has landed.
    private func settledShown(_ model: Gate1AppModel, _ margin: Interjection) async throws -> String? {
        await model.settleMarginRows()
        await model.settleItemReload()
        return try shown(model, margin)
    }

    private func shown(_ model: Gate1AppModel, _ margin: Interjection) throws -> String? {
        try XCTUnwrap(model.selectedItem.interjections.first { $0.id == margin.id && $0.sessionId == margin.sessionId }).displayText
    }

    func testFixTheWordsReachesTheOpenPlayer() async throws {
        let (model, margin, root) = try makeModel()
        defer { try? FileManager.default.removeItem(at: root) }

        XCTAssertTrue(model.fixMarginWords(margin, text: Self.fixed, basedOn: Self.spoken))

        let shownAfter = try await settledShown(model, margin)
        XCTAssertEqual(shownAfter, Self.fixed)
    }

    func testTidyTapsReachTheOpenPlayer() async throws {
        let (model, margin, root) = try makeModel()
        defer { try? FileManager.default.removeItem(at: root) }
        let tidy = MarginTidyProposal(text: "Rule two cites Smyth.", source: .fillers)

        model.useTidyVersion(margin, proposal: tidy, basedOn: Self.spoken)
        let tidied = try await settledShown(model, margin)
        XCTAssertEqual(tidied, tidy.text)

        model.useOriginalWords(of: margin)
        let original = try await settledShown(model, margin)
        XCTAssertEqual(original, Self.spoken)

        model.keepMarginAsSpoken(margin)
        await model.settleMarginRows()
        await model.settleItemReload()
        let kept = try XCTUnwrap(model.selectedItem.interjections.first { $0.id == margin.id })
        XCTAssertEqual(kept.tidyDecision?.choice, .keptOriginal)
    }

    /// A share or reply sheet can hold another item in `selectedItem` while this one plays. A word change on the playing
    /// item's Margin must not reload the playing item over the sheet's, or the packet would name the wrong source.
    func testAWordChangeLeavesASheetsOtherItemInPlace() async throws {
        let (model, margin, root) = try makeModel()
        defer { try? FileManager.default.removeItem(at: root) }
        var sheetItem = ItemDetailState()
        sheetItem.id = "sheet-item"
        sheetItem.title = "Another item"
        model.selectedItem = sheetItem

        XCTAssertTrue(model.fixMarginWords(margin, text: Self.fixed, basedOn: Self.spoken))
        await model.settleMarginRows()
        await model.settleItemReload()

        XCTAssertEqual(model.selectedItem.id, "sheet-item")
    }
}
