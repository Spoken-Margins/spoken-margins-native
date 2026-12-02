import Foundation
@testable import SessionKit
import XCTest

/// The two gates the 2026-11-19 lane T4 run on the Margins tab found closed with the UI-test fixture (#3216): the arrival
/// preview on the item screen and the Autoplay menu on the Margins tab. Both read the open item's own state.
final class MarginsTabSeedGatesTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_777_000_000)

    private func seededItem() -> ItemDetailState {
        var item = ItemDetailState()
        item.id = UITestingLaunchSeed.podcastItemId
        item.interjections = MarginsTabUITestSeed.ownMargins(createdAt: t0) { "UITestMarginsTab/\($0).caf" }
        item.importedCommentaryLayers = MarginsTabUITestSeed.layers(importedAt: t0)
        for layer in item.importedCommentaryLayers {
            item.importedCommentaryInterjections[layer.id] = MarginsTabUITestSeed.friendMargins(
                layerId: layer.id, createdAt: t0) { "UITestMarginsTab/\($0).caf" }
        }
        return item
    }

    func testTheSeededFriendsLayersCountForTheAutoplayMenu() {
        let item = seededItem()
        let eligible = item.importedCommentaryLayers.filter {
            SharedMarginPrompts.isLayerPlaybackEligible($0, records: item.importedCommentaryInterjections[$0.id] ?? [])
        }
        XCTAssertEqual(eligible.map(\.id), [MarginsTabUITestSeed.samLayerId, MarginsTabUITestSeed.raeLayerId])
    }

    func testTheArrivalPreviewShowsForTheSeededItemAtZero() {
        let rows = MarginsControlCenter.rows(item: seededItem())
        XCTAssertTrue(MarginsControlCenter.opensOnMarginsTab(rows))
        let atZero = Position(charOffset: 0, mediaTimeMs: 0, chapterId: nil)
        XCTAssertTrue(MarginsArrivalPreview.shows(rows, resumePlace: atZero, hasFinishedSession: false))
        let atPlace = Position(charOffset: 0, mediaTimeMs: MarginsTabUITestSeed.placeSeconds * 1_000, chapterId: nil)
        XCTAssertFalse(MarginsArrivalPreview.shows(rows, resumePlace: atPlace, hasFinishedSession: false))
    }

    /// The item's own state still holds a hidden sender's layer; the rows read from it leave the sender out, as the
    /// Margins list does, so the arrival preview never opens for Margins the listener hid (#5658 review).
    func testAHiddenSendersMarginsLeaveTheFallbackRows() {
        let samSender = String(repeating: "5a", count: 16) // a sender id is 32 lowercase hex characters
        var item = seededItem()
        item.importedCommentaryLayers = item.importedCommentaryLayers.map { layer in
            var layer = layer
            if layer.id == MarginsTabUITestSeed.samLayerId { layer.senderId = samSender }
            return layer
        }
        let samIds = Set((item.importedCommentaryInterjections[MarginsTabUITestSeed.samLayerId] ?? []).map(\.id))
        XCTAssertFalse(samIds.isEmpty)
        func importedIds(_ rows: [MarginsControlCenter.Row]) -> Set<String> {
            Set(rows.compactMap { if case .imported(let id) = $0.reference { return id } else { return nil } })
        }
        XCTAssertTrue(samIds.isSubset(of: importedIds(MarginsControlCenter.rows(item: item))))
        var hidden = HiddenSenders()
        XCTAssertTrue(hidden.hide(samSender, displayLabel: "Sam"))
        let rows = MarginsControlCenter.rows(item: item, hiddenSenders: hidden)
        XCTAssertTrue(importedIds(rows).isDisjoint(with: samIds), "Sam is hidden")
        XCTAssertFalse(importedIds(rows).isEmpty, "Rae is not")
    }

    private func countedRows(_ item: ItemDetailState) -> [MarginsControlCenter.Row] {
        MarginsControlCenter.countedRows(
            MarginsControlCenter.rows(item: item), layers: item.importedCommentaryLayers,
            importedMargins: item.importedCommentaryInterjections.values.flatMap { $0 })
    }

    private func importedIds(_ rows: [MarginsControlCenter.Row]) -> Set<String> {
        Set(rows.compactMap { if case .imported(let id) = $0.reference { return id } else { return nil } })
    }

    /// A friend the listener turned off, or whose Margins matched the wrong source, opens no arrival preview and no
    /// Margins tab, and "Start with unheard Margins" can't play them (#5680 audit, finding 2). The list still shows them.
    func testATurnedOffFriendOpensNothingAndStartsNothing() {
        var item = seededItem()
        let samIds = Set((item.importedCommentaryInterjections[MarginsTabUITestSeed.samLayerId] ?? []).map(\.id))
        let raeIds = Set((item.importedCommentaryInterjections[MarginsTabUITestSeed.raeLayerId] ?? []).map(\.id))
        XCTAssertEqual(importedIds(countedRows(item)), samIds.union(raeIds), "both friends count while their layers are on")

        item.importedCommentaryLayers = item.importedCommentaryLayers.map { layer in
            var layer = layer
            if layer.id == MarginsTabUITestSeed.samLayerId { layer.isEnabled = false }
            if layer.id == MarginsTabUITestSeed.raeLayerId { layer.sourceResolutionStatus = .wrongSource }
            return layer
        }
        let counted = countedRows(item)
        XCTAssertTrue(importedIds(counted).isEmpty)
        XCTAssertEqual(counted.filter(\.isYours).count, MarginsControlCenter.rows(item: item).filter(\.isYours).count)
        XCTAssertTrue(MarginsControlCenter.opensOnMarginsTab(MarginsControlCenter.rows(item: item)), "the list still shows them")
        XCTAssertFalse(MarginsControlCenter.opensOnMarginsTab(counted))
        let atZero = Position(charOffset: 0, mediaTimeMs: 0, chapterId: nil)
        XCTAssertFalse(MarginsArrivalPreview.shows(counted, resumePlace: atZero, hasFinishedSession: false))
        XCTAssertNil(MarginsArrivalPreview.startWithUnheard(counted) { _ in true })
    }

    /// Rows read before the Margins list arrives can't start; the button is then disabled rather than closing the
    /// preview with nothing playing (#5680 audit, finding 2, scenario B).
    func testStartWithUnheardPassesOverRowsThatCannotStart() {
        let rows = countedRows(seededItem())
        let unheard = rows.filter { $0.hearing == .unheard }
        XCTAssertGreaterThan(unheard.count, 1)
        XCTAssertNil(MarginsArrivalPreview.startWithUnheard(rows) { _ in false })
        XCTAssertEqual(MarginsArrivalPreview.startWithUnheard(rows) { $0.id != unheard[0].id }?.id, unheard[1].id)
        XCTAssertEqual(MarginsArrivalPreview.startWithUnheard(rows) { _ in true }?.id, unheard[0].id)
    }

    /// A go-to that asks for Now (a friend's silent Margin, #4934; a moment from outside playback, #3961) opens the
    /// rebuilt playback screen on Now, even with unheard Margins; the next plain open goes back to the Margins tab
    /// (#5680 audit, finding 1).
    func testAGoToThatAskedForNowOpensOnNow() {
        let rows = countedRows(seededItem())
        let itemId = UITestingLaunchSeed.podcastItemId
        var opening = PlaybackOpeningPane()
        XCTAssertTrue(opening.opensOnMarginsTab(itemId: itemId, rows: rows))
        opening.requestNow(itemId: itemId)
        XCTAssertFalse(opening.opensOnMarginsTab(itemId: itemId, rows: rows))
        XCTAssertTrue(opening.opensOnMarginsTab(itemId: itemId, rows: rows), "the open used the request up")

        opening.requestNow(itemId: "another-item")
        XCTAssertTrue(opening.opensOnMarginsTab(itemId: itemId, rows: rows), "a request is for its own item")
        opening.requestNow(itemId: itemId)
        opening.screenClosed()
        XCTAssertTrue(opening.opensOnMarginsTab(itemId: itemId, rows: rows), "leaving the screen drops an unused request")
    }

    /// Your own voice Margin started from the Margins tab asks for Now too (`playMarginMoment`); the tab keeps it, where
    /// its row shows it playing. A landing with a card still goes to Now, the only pane that draws the card.
    func testANowRequestKeepsAJumpFromTheMarginsTabUnlessACardLanded() {
        XCTAssertFalse(PlaybackOpeningPane.nowRequestSwitchesPane(onMarginsTab: true, landingCardShown: false))
        XCTAssertTrue(PlaybackOpeningPane.nowRequestSwitchesPane(onMarginsTab: true, landingCardShown: true))
        XCTAssertTrue(PlaybackOpeningPane.nowRequestSwitchesPane(onMarginsTab: false, landingCardShown: false))
    }

    /// Inside the lead-in of your own Margin the press goes to the Margin, never back to the lead-in's start (#5680
    /// audit, finding 3). The fixture's walk Margin at 15:30 is a thread of yours alone.
    func testNextMarginInsideYourOwnLeadInGoesForwardToTheMargin() throws {
        let rows = countedRows(seededItem())
        let playheadMs = 915_000
        let skip = try XCTUnwrap(NextMarginSkip.next(playheadMs: playheadMs, rows: rows, autoplay: .all))
        XCTAssertEqual(skip.marginTimeMs, 930_000)
        XCTAssertEqual(skip.action, .playMargin)
        let target = try XCTUnwrap(rows.first { $0.reference == skip.firstToPlay })
        XCTAssertTrue(target.isYours)
        let press = skip.press(friendsMarginCanPlayNow: false, momentRunsForTarget: false)
        XCTAssertEqual(press, .seek(toMs: 930_000))
        XCTAssertEqual(skip.press(friendsMarginCanPlayNow: false, momentRunsForTarget: true), .playMomentNow)
        XCTAssertEqual(skip.press(friendsMarginCanPlayNow: true, momentRunsForTarget: false), .playFriendsMarginNow)

        let before = try XCTUnwrap(NextMarginSkip.next(playheadMs: 880_000, rows: rows, autoplay: .all))
        XCTAssertEqual(before.press(friendsMarginCanPlayNow: false, momentRunsForTarget: false), .startFromLeadIn)
    }
}
