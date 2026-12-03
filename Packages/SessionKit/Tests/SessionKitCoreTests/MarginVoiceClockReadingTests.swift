import XCTest
import SessionKit

/// The two clock rules of the Margin voice pollers (#993). Values sit clearly inside or outside the tolerance:
/// `2.0 - 0.05` is not exactly `1.95` in binary, so an exact-boundary row would test the float, not the rule.
final class MarginVoiceClockReadingTests: XCTestCase {
    func testAVoiceHasSoundedOnlyOnceTheClockIsPositiveAndFinite() {
        for current in [Double.nan, .infinity, -.infinity, -1, -0.0, 0] {
            XCTAssertFalse(MarginVoiceClockReading(duration: 2, current: current).hasSounded, "current \(current)")
        }
        for current in [0.0001, 0.5, 2, 3] {
            XCTAssertTrue(MarginVoiceClockReading(duration: 2, current: current).hasSounded, "current \(current)")
        }
        XCTAssertTrue(MarginVoiceClockReading(duration: .nan, current: 0.5).hasSounded, "sounding does not depend on the duration")
    }

    func testAVoiceHasEndedWhenTheClockIsWithinTheToleranceOfAKnownDuration() {
        for current in [1.96, 1.99, 2, 2.5] {
            XCTAssertTrue(MarginVoiceClockReading(duration: 2, current: current).hasReachedEnd, "current \(current)")
        }
        for current in [0.0, 0.0001, 1.0, 1.9, 1.94] {
            XCTAssertFalse(MarginVoiceClockReading(duration: 2, current: current).hasReachedEnd, "current \(current)")
        }
    }

    func testAnUnknownOrEmptyDurationNeverEndsAVoice() {
        for duration in [Double.nan, .infinity, -1, 0] {
            XCTAssertFalse(MarginVoiceClockReading(duration: duration, current: 5).hasReachedEnd, "duration \(duration)")
        }
    }

    func testAnUnreadableClockNeverEndsAVoice() {
        for current in [Double.nan, .infinity, -.infinity] {
            XCTAssertFalse(MarginVoiceClockReading(duration: 2, current: current).hasReachedEnd, "current \(current)")
        }
    }

    /// #5701: the owner's friend's Margin (79 s) was marked heard by a voice he never heard. Heard means 5 s of the
    /// voice, or all of a shorter one; a start that is cut off leaves it new.
    func testAVoiceIsHeardAfterFiveSecondsOrAtTheEndOfAShorterOne() {
        for current in [0.0001, 0.2, 1, 4.9] {
            XCTAssertFalse(MarginVoiceClockReading(duration: 79, current: current).hasBeenHeard, "79 s voice at \(current)")
        }
        for current in [5.0, 5.1, 40, 79] {
            XCTAssertTrue(MarginVoiceClockReading(duration: 79, current: current).hasBeenHeard, "79 s voice at \(current)")
        }
        XCTAssertFalse(MarginVoiceClockReading(duration: 2, current: 1.5).hasBeenHeard, "a 2 s voice part-way")
        XCTAssertTrue(MarginVoiceClockReading(duration: 2, current: 1.99).hasBeenHeard, "a 2 s voice at its end")
        XCTAssertFalse(MarginVoiceClockReading(duration: .nan, current: 4).hasBeenHeard, "an unknown length needs the full 5 s")
        XCTAssertTrue(MarginVoiceClockReading(duration: .nan, current: 5).hasBeenHeard)
        for current in [Double.nan, .infinity, 0, -1] {
            XCTAssertFalse(MarginVoiceClockReading(duration: 79, current: current).hasBeenHeard, "unreadable clock \(current)")
        }
        XCTAssertEqual(MarginVoiceClockReading.heardAfterSeconds, 5)
    }

    func testTheToleranceIsFiftyMilliseconds() {
        XCTAssertEqual(MarginVoiceClockReading.endTolerance, 0.05)
    }
}
