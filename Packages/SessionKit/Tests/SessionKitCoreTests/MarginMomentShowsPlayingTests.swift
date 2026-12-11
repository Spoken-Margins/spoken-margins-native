import XCTest
@testable import SessionKit

/// #6154 (found on the owner's phone, Build 39): a review keeps its next Margin as `target` from the moment the one before
/// it ends, and the Margins tab drew that target as "Playing", with no jump arrow, ten minutes before it came up.
final class MarginMomentShowsPlayingTests: XCTestCase {
    private let first = MarginMomentAnchor(marginId: "shared::a", mediaTimeMs: 41_000)
    private let second = MarginMomentAnchor(marginId: "shared::b", mediaTimeMs: 88_000)
    private let far = MarginMomentAnchor(marginId: "shared::c", mediaTimeMs: 720_000)
    private let last = MarginMomentAnchor(marginId: "shared::d", mediaTimeMs: 845_000)

    /// The owner's case: the 0:41 and 1:28 Margins played, the source plays on at 1:36 and 4:12, the 12:00 Margin is next.
    func testAReviewsNextMarginFarAheadIsNotPlaying() throws {
        var review = try XCTUnwrap(MarginMomentSequence(itemId: "ep", reviewing: [first, second, far, last]))
        XCTAssertEqual(review.progressed(from: 40_000, to: 41_200)?.marginId, first.marginId)
        review.marginFinished(sourceAtMediaTimeMs: 41_200)
        XCTAssertEqual(review.progressed(from: 87_500, to: 88_100)?.marginId, second.marginId)
        review.marginFinished(sourceAtMediaTimeMs: 88_100)
        XCTAssertEqual(review.target.marginId, far.marginId, "the review's target moves on to the far Margin")

        for position in [96_000, 252_000, 600_000] {
            XCTAssertFalse(review.showsPlaying(marginId: far.marginId, atPosition: position), "at \(position) ms")
            XCTAssertFalse(review.showsPlaying(marginId: second.marginId, atPosition: position), "a played Margin, at \(position) ms")
        }
        // Inside its own run-up the lead-in the listener hears is that Margin's.
        let runUp = review.leadInMs(for: far)
        XCTAssertTrue(review.showsPlaying(marginId: far.marginId, atPosition: far.mediaTimeMs - runUp))
        XCTAssertTrue(review.showsPlaying(marginId: far.marginId, atPosition: far.mediaTimeMs - 1_000))
        XCTAssertFalse(review.showsPlaying(marginId: last.marginId, atPosition: far.mediaTimeMs - 1_000))
        // Its voice has the floor.
        XCTAssertEqual(review.progressed(from: 719_500, to: 720_100)?.marginId, far.marginId)
        XCTAssertTrue(review.showsPlaying(marginId: far.marginId, atPosition: 720_100))
        XCTAssertFalse(review.showsPlaying(marginId: last.marginId, atPosition: 720_100))
    }

    /// A row tapped from the Margins tab keeps saying Playing through its lead-in and its voice (#3216).
    func testATappedMarginIsPlayingThroughItsLeadInAndVoice() {
        var moment = MarginMomentSequence(itemId: "ep", target: far, otherMargins: [last])
        XCTAssertTrue(moment.showsPlaying(marginId: far.marginId, atPosition: moment.startMediaTimeMs))
        XCTAssertTrue(moment.showsPlaying(marginId: far.marginId, atPosition: moment.startMediaTimeMs - 500), "a seek that lands a little early")
        XCTAssertFalse(moment.showsPlaying(marginId: far.marginId, atPosition: nil), "no place yet")
        XCTAssertEqual(moment.progressed(from: 719_000, to: 720_200)?.marginId, far.marginId)
        XCTAssertTrue(moment.showsPlaying(marginId: far.marginId, atPosition: 720_200))
        moment.marginFinished(sourceAtMediaTimeMs: 720_200)
        // The moment keeps listening for the others; the Margin it played is heard, not playing.
        XCTAssertFalse(moment.showsPlaying(marginId: far.marginId, atPosition: 721_000))
        XCTAssertFalse(moment.showsPlaying(marginId: last.marginId, atPosition: 721_000))
    }

    /// The listener scrubbed back before a tapped Margin's run-up: it is ahead again, not playing.
    func testATargetLeftBehindByAScrubBackIsNotPlaying() {
        let moment = MarginMomentSequence(itemId: "ep", target: far, otherMargins: [])
        XCTAssertFalse(moment.showsPlaying(marginId: far.marginId, atPosition: 300_000))
        XCTAssertFalse(moment.showsPlaying(marginId: far.marginId, atPosition: far.mediaTimeMs + 10_000), "scrubbed past it")
    }
}
