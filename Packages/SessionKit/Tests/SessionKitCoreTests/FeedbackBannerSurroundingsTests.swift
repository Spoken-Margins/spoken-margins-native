import XCTest
@testable import SessionKit

/// #6208: a top banner leaves when its button is done, keeps clear of a Paste, and closes on a swipe up.
final class FeedbackBannerSurroundingsTests: XCTestCase {
    private typealias S = FeedbackBannerSurroundings
    private let show = ShowOffer(feedURL: URL(string: "https://example.com/feed.xml")!, title: "Imaginary Worlds")

    // Cole's case: a pasted podcast added with Play now, and he opened it and started it before the banner left.
    func testPlayNowIsDoneOnceTheAddedItemIsOpenOrAnythingPlays() {
        let idle = S.Context(nowPlayingIsEmpty: true)
        XCTAssertFalse(S.isDone(.playNow, itemId: "a", showIsFollowed: false, context: idle))
        XCTAssertTrue(S.isDone(.playNow, itemId: "a", showIsFollowed: false,
                               context: S.Context(nowPlayingIsEmpty: false, playingItemId: "a", openItemId: "a")))
        XCTAssertTrue(S.isDone(.playNow, itemId: "a", showIsFollowed: false, context: S.Context(nowPlayingIsEmpty: true, openItemId: "a")))
        XCTAssertTrue(S.isDone(.playNow, itemId: "a", showIsFollowed: false,
                               context: S.Context(nowPlayingIsEmpty: false, playingItemId: "b")))
        XCTAssertFalse(S.isDone(.playNow, itemId: "a", showIsFollowed: false, context: S.Context(nowPlayingIsEmpty: true, openItemId: "b")))
    }

    func testPlayNextIsDoneWhenTheItemPlaysOrIsOpenButNotForAnotherItem() {
        let other = S.Context(nowPlayingIsEmpty: false, playingItemId: "b", openItemId: "b")
        XCTAssertFalse(S.isDone(.playNext, itemId: "a", showIsFollowed: false, context: other))
        XCTAssertTrue(S.isDone(.playNext, itemId: "a", showIsFollowed: false,
                               context: S.Context(nowPlayingIsEmpty: false, playingItemId: "a")))
        XCTAssertTrue(S.isDone(.playNext, itemId: "a", showIsFollowed: false,
                               context: S.Context(nowPlayingIsEmpty: false, playingItemId: "b", openItemId: "a")))
    }

    func testFollowIsDoneOnceFollowed() {
        let idle = S.Context(nowPlayingIsEmpty: true)
        XCTAssertFalse(S.isDone(.follow(show), itemId: "a", showIsFollowed: false, context: idle))
        XCTAssertTrue(S.isDone(.follow(show), itemId: "a", showIsFollowed: true, context: idle))
        // Something else starting doesn't make Follow moot.
        XCTAssertFalse(S.isDone(.follow(show), itemId: "a", showIsFollowed: false,
                                context: S.Context(nowPlayingIsEmpty: false, playingItemId: "b")))
    }

    func testOpenIsDoneOnThatItemKeepSeparateNever() {
        let onIt = S.Context(nowPlayingIsEmpty: true, openItemId: "a")
        XCTAssertTrue(S.isDone(.open, itemId: "a", context: onIt))
        XCTAssertTrue(S.isDone(.open, itemId: "a", context: S.Context(nowPlayingIsEmpty: false, playingItemId: "a")))
        XCTAssertFalse(S.isDone(.open, itemId: "a", context: S.Context(nowPlayingIsEmpty: true, openItemId: "b")))
        XCTAssertFalse(S.isDone(.keepSeparate, itemId: "a", context: onIt))
    }

    // The Library's copied-link card sits where the banner floats; Cole couldn't reach its Paste.
    func testBannerMovesBelowAPasteItCovers() {
        let banner = S.Band(top: 100, bottom: 160)
        XCTAssertEqual(S.downwardShift(banner: banner, keepClear: [S.Band(top: 140, bottom: 220)]), 128) // to 228
        XCTAssertEqual(S.downwardShift(banner: banner, keepClear: [S.Band(top: 300, bottom: 360)]), 0)
        XCTAssertEqual(S.downwardShift(banner: banner, keepClear: []), 0)
        XCTAssertEqual(S.downwardShift(banner: banner, keepClear: [S.Band(top: 40, bottom: 100)]), 0) // touching, not covering
    }

    func testBannerClearsBandsItWouldLandOnAfterMoving() {
        let banner = S.Band(top: 100, bottom: 160)
        let bands = [S.Band(top: 250, bottom: 300), S.Band(top: 120, bottom: 200)] // unsorted on purpose
        XCTAssertEqual(S.downwardShift(banner: banner, keepClear: bands), 208) // below 200 lands on 250: below 300 + 8
    }

    func testBannerStaysWhenThereIsNoRoomBelow() {
        let banner = S.Band(top: 100, bottom: 160)
        XCTAssertEqual(S.downwardShift(banner: banner, keepClear: [S.Band(top: 120, bottom: 700)], limit: 760), 0)
        XCTAssertEqual(S.downwardShift(banner: banner, keepClear: [S.Band(top: 120, bottom: 600)], limit: 760), 508)
        XCTAssertEqual(S.downwardShift(banner: banner, keepClear: [S.Band(top: 120, bottom: 120)]), 0) // empty band
    }

    func testSwipeUpClosesDownNever() {
        XCTAssertTrue(S.swipeCloses(translation: -30, predictedEnd: -30))
        XCTAssertTrue(S.swipeCloses(translation: -10, predictedEnd: -90))
        XCTAssertFalse(S.swipeCloses(translation: -10, predictedEnd: -20))
        XCTAssertFalse(S.swipeCloses(translation: 80, predictedEnd: 200))
    }

    func testAddedBannerIsTwoLinesAtOrdinarySizesErrorsKeepSix() {
        XCTAssertEqual(S.messageLineLimit(kind: .success, accessibilitySize: false), 2)
        XCTAssertEqual(S.messageLineLimit(kind: .warning, accessibilitySize: false), 2)
        XCTAssertEqual(S.messageLineLimit(kind: .error, accessibilitySize: false), 6)
        XCTAssertNil(S.messageLineLimit(kind: .success, accessibilitySize: true))
    }

    // Before #6208 a banner with Play now took every tap but showed no ×.
    func testEveryBannerThatTakesTapsCanBeClosed() {
        XCTAssertTrue(S.takesTaps(kind: .success, offersAction: true, staysUntilDismissed: false))
        XCTAssertTrue(S.takesTaps(kind: .error, offersAction: false, staysUntilDismissed: true))
        XCTAssertTrue(S.takesTaps(kind: .warning, offersAction: false, staysUntilDismissed: true))
        XCTAssertFalse(S.takesTaps(kind: .success, offersAction: false, staysUntilDismissed: false))
    }
}
