import Foundation
import SessionKit
import XCTest

final class AddedToLibraryConfirmationTests: XCTestCase {
    func testPlayNowIsOfferedOnlyWhenNowPlayingIsEmpty() {
        let empty = AddedToLibraryConfirmation(title: "The Long Article", nowPlayingIsEmpty: true)
        XCTAssertEqual(empty.message, "Added The Long Article to Library.")
        XCTAssertTrue(empty.offersPlayNow)
        XCTAssertEqual(empty.nextStep, .playNow)

        let busy = AddedToLibraryConfirmation(title: "The Long Article", nowPlayingIsEmpty: false)
        XCTAssertEqual(busy.message, "Added The Long Article to Library.", "the mini-player shows what plays (#5876)")
        XCTAssertFalse(busy.offersPlayNow)
        XCTAssertEqual(busy.nextStep, .playNext)
    }

    /// #5876: the banner's one next step. Playing, paused and recording all hold Now Playing, so they get Play next and
    /// never replace it (#784); a show's link not yet followed gets Follow, even when nothing plays.
    func testNextStepTable() {
        let show = ShowOffer(feedURL: URL(string: "https://feeds.example.com/show.rss")!, title: "The Example Show")
        let paused: [SessionPhase] = [.itemPlayback, .recordingInterjection, .idle]
        for phase in paused {
            let empty = AddedToLibraryConfirmation.nowPlayingIsEmpty(sessionId: "s", phase: phase)
            XCTAssertEqual(AddedToLibraryConfirmation.nextStep(nowPlayingIsEmpty: empty, show: nil, showIsFollowed: false),
                           .playNext, "\(phase)")
        }
        let rows: [(empty: Bool, show: ShowOffer?, followed: Bool, step: AddedToLibraryConfirmation.NextStep)] = [
            (true, nil, false, .playNow),
            (false, nil, false, .playNext),
            (true, show, false, .follow(show)),
            (false, show, false, .follow(show)),
            (true, show, true, .playNow),
            (false, show, true, .playNext),
        ]
        for row in rows {
            XCTAssertEqual(AddedToLibraryConfirmation.nextStep(nowPlayingIsEmpty: row.empty, show: row.show, showIsFollowed: row.followed),
                           row.step, "\(row)")
        }
        let added = AddedToLibraryConfirmation(title: "Episode 9", nowPlayingIsEmpty: true, show: show)
        XCTAssertEqual(added.message, "Added the newest episode of The Example Show.")
        XCTAssertEqual(added.nextStep, .follow(show))
        XCTAssertEqual(AddedToLibraryConfirmation.playNextAccessibilityLabel(title: "Episode 9"), "Play next, Episode 9")
        XCTAssertEqual(AddedToLibraryConfirmation.followAccessibilityLabel(show: "The Example Show"), "Follow, The Example Show")
    }

    /// #828: several Safari shares imported together get one message, never a Play now.
    func testSeveralItemsGetOneMessage() {
        XCTAssertEqual(AddedToLibraryConfirmation.message(addedCount: 3, nowPlayingIsEmpty: true), "Added 3 to Library.")
        XCTAssertEqual(
            AddedToLibraryConfirmation.message(addedCount: 2, nowPlayingIsEmpty: false),
            "Added 2 to Library."
        )
    }

    func testAnOpenSessionHoldsNowPlayingUntilItEnds() {
        XCTAssertTrue(AddedToLibraryConfirmation.nowPlayingIsEmpty(sessionId: nil, phase: .idle))
        for phase in [SessionPhase.idle, .itemPlayback, .recordingInterjection, .summaryPlayback, .conversation] {
            XCTAssertFalse(AddedToLibraryConfirmation.nowPlayingIsEmpty(sessionId: "session-1", phase: phase), "\(phase)")
        }
        XCTAssertTrue(AddedToLibraryConfirmation.nowPlayingIsEmpty(sessionId: "session-1", phase: .finished))
        XCTAssertTrue(AddedToLibraryConfirmation.nowPlayingIsEmpty(sessionId: "session-1", phase: .abandoned))
    }

    func testVoiceOverNamesTheItem() {
        XCTAssertEqual(AddedToLibraryConfirmation.playNowAccessibilityLabel(title: "Episode 12"), "Play now, Episode 12")
    }

    func testAConfirmationWithAnActionStaysLongEnoughToReach() {
        XCTAssertEqual(FeedbackBannerPolicy.autoDismissSeconds(for: .success), 3)
        XCTAssertEqual(FeedbackBannerPolicy.autoDismissSeconds(for: .success, offersAction: true), 8)
        XCTAssertNil(FeedbackBannerPolicy.autoDismissSeconds(for: .error, offersAction: true))
    }
}
