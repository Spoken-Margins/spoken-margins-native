import XCTest
@testable import SessionKit

/// #5879: "Removing ums… 80%" sat still while the note played. A render quiet for 20 s while the note plays is started
/// again once, then the listener is told plainly that it is stuck and that a pause lets it finish.
final class SpokenNoteCleanStallTests: XCTestCase {
    func testAQuietRenderWhilePlayingIsStartedAgainOnceThenAsksForAPause() {
        let quiet = SpokenNoteCleanStall.quietSeconds
        XCTAssertEqual(SpokenNoteCleanStall.verdict(secondsSinceAdvance: quiet, isPlaying: true, restarts: 0), .restart)
        XCTAssertEqual(SpokenNoteCleanStall.verdict(secondsSinceAdvance: quiet, isPlaying: true, restarts: 1), .askToPause)
        XCTAssertEqual(SpokenNoteCleanStall.verdict(secondsSinceAdvance: quiet * 10, isPlaying: true, restarts: 3), .askToPause)
    }

    func testNothingHappensWhileMovingPausedOrBeforeTheRender() {
        let quiet = SpokenNoteCleanStall.quietSeconds
        XCTAssertEqual(SpokenNoteCleanStall.verdict(secondsSinceAdvance: quiet - 0.5, isPlaying: true, restarts: 0), .moving)
        XCTAssertEqual(SpokenNoteCleanStall.verdict(secondsSinceAdvance: quiet * 10, isPlaying: false, restarts: 0), .moving,
                       "a paused note's render is left to finish")
        XCTAssertEqual(SpokenNoteCleanStall.verdict(secondsSinceAdvance: nil, isPlaying: true, restarts: 0), .moving,
                       "a transcript reports only once a whole take is read, so no clock runs before the render")
    }

    func testTheStuckLinesSayWhatToDoAndNeverShowAMovingPercent() {
        let stuck = SpokenNoteCleanState.needsPause(fraction: 0.83)
        XCTAssertEqual(
            SpokenNoteCleanWords.caption(stuck, version: .withoutUms).line,
            "Removing ums is stuck at 80% while the note plays. Pause to let it finish. Playing as recorded until then."
        )
        XCTAssertEqual(SpokenNoteCleanWords.nowLine(stuck, version: .withoutUms), "Pause to finish removing ums")
        XCTAssertEqual(
            SpokenNoteCleanWords.caption(stuck).line,
            "Shortening long pauses is stuck at 80% while the note plays. Pause to let it finish. Playing as recorded until then."
        )
        XCTAssertEqual(SpokenNoteCleanWords.nowLine(stuck), "Pause to finish shortening pauses")
        XCTAssertFalse(stuck.offersTryAgain, "it is still being made: a pause finishes it")
        for version in [SpokenNoteAudioVersion.shorterPauses, .withoutUms] {
            XCTAssertFalse(SpokenNoteCleanWords.caption(stuck, version: version).line.contains("…"))
            XCTAssertNil(SpokenNoteCleanWords.caption(stuck, version: version).second)
        }
    }
}
