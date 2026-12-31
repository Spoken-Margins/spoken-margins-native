import XCTest
@testable import SessionKit

/// #5835: a skip to the next queued item finishes the current one only near its end.
final class SkipCompletionRuleTests: XCTestCase {
    private func nearEnd(remaining: Int, of total: Int) -> Bool {
        SkipCompletionRule.isNearEnd(remainingSeconds: Double(remaining), totalSeconds: Double(total))
    }

    func testALongItemIsNearItsEndInItsLastTenth() {
        XCTAssertTrue(nearEnd(remaining: 360, of: 3_600))
        XCTAssertFalse(nearEnd(remaining: 361, of: 3_600))
    }

    func testAMiddlingItemIsNearItsEndInItsLastThreeMinutes() {
        XCTAssertTrue(nearEnd(remaining: 180, of: 1_200))
        XCTAssertFalse(nearEnd(remaining: 181, of: 1_200))
    }

    func testAShortItemIsNearItsEndOnlyInItsLastQuarter() {
        XCTAssertTrue(nearEnd(remaining: 30, of: 120))
        XCTAssertFalse(nearEnd(remaining: 31, of: 120))
        XCTAssertFalse(nearEnd(remaining: 120, of: 120), "a skip at the start of a two-minute item finishes nothing")
    }

    func testAnUnknownPlaceOrLengthIsNotNearTheEnd() {
        XCTAssertFalse(nearEnd(remaining: 0, of: 0))
        XCTAssertFalse(SkipCompletionRule.isNearEnd(mediaTimeMs: nil, durationMs: 60_000))
        XCTAssertFalse(SkipCompletionRule.isNearEnd(mediaTimeMs: 1_000, durationMs: nil))
        XCTAssertFalse(SkipCompletionRule.isNearEnd(mediaTimeMs: -1, durationMs: 60_000))
        XCTAssertFalse(SkipCompletionRule.isNearEnd(textOffset: nil, textLength: 100, playbackSpeed: 1))
        XCTAssertFalse(SkipCompletionRule.isNearEnd(textOffset: 0, textLength: 0, playbackSpeed: 1))
    }

    func testAudioUsesItsOwnLength() {
        XCTAssertTrue(SkipCompletionRule.isNearEnd(mediaTimeMs: 3_240_000, durationMs: 3_600_000))
        XCTAssertFalse(SkipCompletionRule.isNearEnd(mediaTimeMs: 3_239_000, durationMs: 3_600_000))
        XCTAssertTrue(SkipCompletionRule.isNearEnd(mediaTimeMs: 3_601_000, durationMs: 3_600_000), "a clock past the end")
    }

    func testTextUsesListeningTimeAtTheListenersSpeed() throws {
        // Twenty minutes of text at 1x.
        let perSecond = ListeningTimeEstimator.defaultCharactersPerSecond
        let length = Int(perSecond * 1_200)
        let threeAndAHalfMinutesLeft = length - Int(perSecond * 210)
        XCTAssertFalse(SkipCompletionRule.isNearEnd(textOffset: threeAndAHalfMinutesLeft, textLength: length, playbackSpeed: 1))
        // At 2x the same place is under two minutes from the end.
        XCTAssertTrue(SkipCompletionRule.isNearEnd(textOffset: threeAndAHalfMinutesLeft, textLength: length, playbackSpeed: 2))
    }
}
