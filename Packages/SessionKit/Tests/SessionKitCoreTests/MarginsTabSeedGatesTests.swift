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
        opening.leftPlayback()
        opening.requestNow(itemId: itemId)
        XCTAssertFalse(opening.opensOnMarginsTab(itemId: itemId, rows: rows))
        opening.leftPlayback()
        XCTAssertTrue(opening.opensOnMarginsTab(itemId: itemId, rows: rows), "the open used the request up")

        opening.leftPlayback()
        opening.requestNow(itemId: "another-item")
        XCTAssertTrue(opening.opensOnMarginsTab(itemId: itemId, rows: rows), "a request is for its own item")
        opening.leftPlayback()
        opening.requestNow(itemId: itemId)
        opening.screenClosed()
        XCTAssertTrue(opening.opensOnMarginsTab(itemId: itemId, rows: rows), "leaving the screen drops an unused request")
    }

    /// A friend's card pinned at the top of Now as the screen opens keeps it on Now, the only pane that draws the card:
    /// the open on Margins hid it, and the card's Listen and Dismiss with it (#5728, `PlaybackPaneSwitchReachTests`).
    func testACardAlreadyUpKeepsTheOpenOnNow() {
        let rows = countedRows(seededItem())
        let itemId = UITestingLaunchSeed.podcastItemId
        var opening = PlaybackOpeningPane()
        XCTAssertFalse(opening.opensOnMarginsTab(itemId: itemId, rows: rows, cardShown: true))
        opening.screenClosed()
        XCTAssertFalse(opening.opensOnMarginsTab(itemId: itemId, rows: rows), "the open happened on Now; a rebuild keeps it")
        opening.leftPlayback()
        XCTAssertTrue(opening.opensOnMarginsTab(itemId: itemId, rows: rows), "with the card gone, the next open goes to Margins")
    }

    /// Only a card the listener must answer or is hearing holds the open on Now. A friend's item with an unheard Margin
    /// ahead always has the slot's countdown card up, and it still opens on Margins (#5738 audit, blocking 1).
    func testOnlyAWaitingOrPlayingMarginHoldsTheOpenOnNow() {
        let rows = countedRows(seededItem())
        let itemId = UITestingLaunchSeed.podcastItemId
        let standing = PlaybackOpeningPane.cardHoldsNow(
            friendsMarginWaiting: false, friendsMarginPlaying: false, momentRunning: false, silentLandingShown: false)
        XCTAssertFalse(standing, "an up-next, last, caught-up or saved card")
        var opening = PlaybackOpeningPane()
        XCTAssertTrue(opening.opensOnMarginsTab(itemId: itemId, rows: rows, cardShown: standing),
                      "a friend's item with a Margin ahead and no card to answer opens on Margins")
        for (waiting, playing, landing) in [(true, false, false), (false, true, false), (false, false, true)] {
            XCTAssertTrue(PlaybackOpeningPane.cardHoldsNow(
                friendsMarginWaiting: waiting, friendsMarginPlaying: playing, momentRunning: false, silentLandingShown: landing))
        }
    }

    /// "Hear new Margins first" and "Skip to Sam's Margin" start a review before the playback screen opens. Its card (the
    /// lead-in, Play now, Skip, Stop) is only drawn on Now, so the open stays there even though the friend's Margin is still
    /// unheard. Opening on Margins hid the card: the scripted journeys J9 and J14 found no lead-in, and J14's Play at the
    /// end of an episode sat in the lead-in at 4:40 with nothing on screen to say so (#5764, #5766).
    func testAReviewOrMomentTheListenerStartedKeepsTheOpenOnNow() {
        let rows = countedRows(seededItem())
        let itemId = UITestingLaunchSeed.podcastItemId
        let running = PlaybackOpeningPane.cardHoldsNow(
            friendsMarginWaiting: false, friendsMarginPlaying: false, momentRunning: true, silentLandingShown: false)
        XCTAssertTrue(running, "a review in its lead-in or playing holds Now")
        var opening = PlaybackOpeningPane()
        XCTAssertFalse(opening.opensOnMarginsTab(itemId: itemId, rows: rows, cardShown: running),
                       "the review's card is on Now, so the open is too")
        opening.leftPlayback()
        XCTAssertTrue(opening.opensOnMarginsTab(itemId: itemId, rows: rows, cardShown: false),
                      "with no review running, the same item opens on Margins")
    }

    /// The Next Margin pill's bottom room is left on Timeline and Margins, never on Now: there it stacked on Back to
    /// playing's band and made the dock and the page re-divide the screen on hosted runs (#5728).
    func testThePillsRoomIsNeverLeftOnNow() {
        XCTAssertEqual(NextMarginPillClearance.bottom(dockHidden: false, onNow: true), 0)
        XCTAssertEqual(NextMarginPillClearance.bottom(dockHidden: false, onNow: false), 60)
        XCTAssertEqual(NextMarginPillClearance.bottom(dockHidden: true, onNow: false), 0)
        // With no room taken on Now, the reserve still holds the band and a tap target (#5514).
        XCTAssertGreaterThanOrEqual(BoundedDockHeight.nowPaneReserve,
                                    BoundedDockHeight.backToPlayingBandMost + BoundedDockHeight.tapTarget
                                        + NextMarginPillClearance.bottom(dockHidden: false, onNow: true))
    }

    /// Wherever the pill can show, the end of the list can scroll clear of it: Timeline and Margins by the scroll view's
    /// margin, Now by room at the end of its own page, which only lengthens the page and never shrinks the scroll view
    /// (#5728 audit). With neither on Now, a podcast's last Nearby Margins row or the first-Margin card's Dismiss sat
    /// under the pill at the bottom of the page, out of reach.
    func testTheEndOfEveryPaneScrollsClearOfThePill() {
        for onNow in [true, false] {
            XCTAssertEqual(NextMarginPillClearance.bottom(dockHidden: false, onNow: onNow)
                               + NextMarginPillClearance.pageEnd(dockHidden: false, onNow: onNow),
                           NextMarginPillClearance.points, "onNow: \(onNow)")
        }
        XCTAssertEqual(NextMarginPillClearance.pageEnd(dockHidden: false, onNow: false), 0,
                       "Timeline and Margins already leave the room as a margin; not twice")
        XCTAssertEqual(NextMarginPillClearance.pageEnd(dockHidden: true, onNow: true), 0, "no dock, no pill")
    }

    /// Coming back from recording or writing a Margin, the permission prompt or the full Timeline rebuilds the playback
    /// screen with the same item. That is not an open: it stays on the pane the listener left, never switching to Margins
    /// (#5680 audit on e3f9af2, finding 2). A new item, or a fresh open after the Library or the item's screen, still does.
    func testARebuildWithTheSameItemIsNotAnOpen() {
        let rows = countedRows(seededItem())
        let itemId = UITestingLaunchSeed.podcastItemId
        var opening = PlaybackOpeningPane()
        XCTAssertTrue(opening.opensOnMarginsTab(itemId: itemId, rows: rows), "the first open of an item with unheard Margins")
        opening.screenClosed() // a recording took the screen
        XCTAssertFalse(opening.opensOnMarginsTab(itemId: itemId, rows: rows), "back from the recording: no switch")
        opening.screenClosed()
        XCTAssertFalse(opening.opensOnMarginsTab(itemId: itemId, rows: rows), "every rebuild after it too")

        XCTAssertTrue(opening.opensOnMarginsTab(itemId: "another-item", rows: rows), "a new item is an open")
        XCTAssertTrue(opening.opensOnMarginsTab(itemId: itemId, rows: rows), "and so is coming back to the first")

        opening.leftPlayback()
        XCTAssertTrue(opening.opensOnMarginsTab(itemId: itemId, rows: rows), "opening it again from the Library")
    }

    /// Your own voice Margin started from the Margins tab asks for Now too (`playMarginMoment`); the tab keeps it, where
    /// its row shows it playing. A landing with a card still goes to Now, the only pane that draws the card.
    func testANowRequestKeepsAJumpFromTheMarginsTabUnlessACardLanded() {
        XCTAssertFalse(PlaybackOpeningPane.nowRequestSwitchesPane(onMarginsTab: true, landingCardShown: false))
        XCTAssertTrue(PlaybackOpeningPane.nowRequestSwitchesPane(onMarginsTab: true, landingCardShown: true))
        XCTAssertTrue(PlaybackOpeningPane.nowRequestSwitchesPane(onMarginsTab: false, landingCardShown: false))
    }

    /// Inside the lead-in, each Margin's press does what its go-to does there and never moves the playhead back (#5680
    /// audit on e3f9af2, finding 1). The fixture's walk Margin at 15:30 is a thread of yours alone.
    func testNextMarginInsideTheLeadInGoesIntoTheMarginTheWayItsGoToDoes() throws {
        let rows = countedRows(seededItem())
        let playheadMs = 915_000
        let skip = try XCTUnwrap(NextMarginSkip.next(playheadMs: playheadMs, rows: rows, autoplay: .all))
        XCTAssertEqual(skip.marginTimeMs, 930_000)
        XCTAssertEqual(skip.action, .playMargin)
        let target = try XCTUnwrap(rows.first { $0.reference == skip.firstToPlay })
        XCTAssertTrue(target.isYours)
        let moment = MarginMomentSequence.defaultLeadInMs
        func press(_ goTo: NextMarginSkip.Target.GoTo, canPlayNow: Bool = false, runs: Bool = false) -> NextMarginSkip.Press {
            skip.press(playheadMs: playheadMs, target: .init(
                goTo: goTo, momentLeadInMs: goTo == .landsOnMargin ? 0 : moment, friendsMarginCanPlayNow: canPlayNow,
                momentRunsForTarget: runs))
        }
        XCTAssertEqual(press(.yourMoment), .startMomentAtMargin, "your spoken Margin is heard, not passed by a seek")
        XCTAssertEqual(press(.landsOnMargin), .goToMargin, "a silent friend's or your written Margin gets its card")
        XCTAssertEqual(press(.friendsMoment), .seek(toMs: 930_000))
        XCTAssertEqual(press(.yourMoment, runs: true), .playMomentNow)
        XCTAssertEqual(press(.friendsMoment, canPlayNow: true), .playFriendsMarginNow)

        let before = try XCTUnwrap(NextMarginSkip.next(playheadMs: 880_000, rows: rows, autoplay: .all))
        for goTo in [NextMarginSkip.Target.GoTo.yourMoment, .landsOnMargin, .friendsMoment] {
            XCTAssertEqual(before.press(playheadMs: 880_000, target: .init(goTo: goTo, momentLeadInMs: 20_000)), .startFromLeadIn)
        }
    }

    /// A moment's own run-up can be longer than the pill's 20 s: a sender's chosen length (up to 300 s) or a moment's
    /// 30 s. When it would start behind the playhead, the press goes into the Margin instead of back (#5680 audit on
    /// e3f9af2, finding 3). Sam's Margin at 10:00 with a 45 s lead-in, the playhead at 9:30.
    func testNextMarginNeverStartsAMomentBehindThePlayhead() throws {
        let skip = try XCTUnwrap(NextMarginSkip.next(playheadMs: 570_000, marginTimesMs: [600_000]))
        XCTAssertEqual(skip.action, .seekToLeadIn, "30 s ahead is outside the pill's 20 s lead-in")
        XCTAssertEqual(skip.press(playheadMs: 570_000, target: .init(goTo: .friendsMoment, momentLeadInMs: 45_000)),
                       .seek(toMs: 600_000))
        XCTAssertEqual(skip.press(playheadMs: 570_000, target: .init(goTo: .friendsMoment, momentLeadInMs: 45_000,
                                                                     friendsMarginCanPlayNow: true)), .playFriendsMarginNow)
        XCTAssertEqual(skip.press(playheadMs: 570_000, target: .init(goTo: .yourMoment, momentLeadInMs: 30_000)),
                       .startFromLeadIn, "a run-up that starts right at the playhead moves nothing back")
        XCTAssertEqual(skip.press(playheadMs: 575_000, target: .init(goTo: .yourMoment, momentLeadInMs: 30_000)),
                       .startMomentAtMargin)
        XCTAssertEqual(skip.press(playheadMs: 570_000, target: .init(goTo: .friendsMoment, momentLeadInMs: 25_000)),
                       .startFromLeadIn, "a run-up that starts ahead of the playhead still goes to the lead-in")
        XCTAssertEqual(skip.press(playheadMs: 570_000, target: .init(goTo: .landsOnMargin, momentLeadInMs: 45_000)),
                       .startFromLeadIn, "a go-to that lands on the Margin never goes back, whatever the sender chose")
    }
}
