import SessionKit
import XCTest

/// Where a shared Margin sits on the Timeline (#6191): an AI list's stops are placed by quote, with no time.
final class SharedMarginTimelinePlaceTests: XCTestCase {
    private func place(time: Int? = nil, char: Int? = nil, rough: Int? = nil, duration: Int? = nil, length: Int? = nil)
        -> SharedMarginTimelinePlace {
        SharedMarginTimelinePlace.place(mediaTimeMs: time, startChar: char, roughPercent: rough, durationMs: duration, sourceLength: length)
    }

    func testAStopPlacedInTheTextReadsItsPlaceThroughTheText() {
        XCTAssertEqual(place(char: 0, length: 10_000), SharedMarginTimelinePlace(position: 0, precisePosition: 0))
        XCTAssertEqual(place(char: 120, length: 10_000), SharedMarginTimelinePlace(position: 1, precisePosition: 1.2))
        XCTAssertEqual(place(char: 6_000, length: 10_000), SharedMarginTimelinePlace(position: 60, precisePosition: 60))
    }

    func testAStopPlacedInTheTextIsNeverTheEnd() {
        // The bug: no time and no rough percent fell back to 100.
        XCTAssertNotEqual(place(char: 120, length: 10_000).position, 100)
    }

    func testATimeInTheListenersCopyWinsOverTheText() {
        XCTAssertEqual(place(time: 30_000, char: 9_000, rough: 80, duration: 100_000, length: 10_000),
                       SharedMarginTimelinePlace(position: 30, precisePosition: 30))
    }

    func testATimeWithNoKnownLengthFallsToTheText() {
        XCTAssertEqual(place(time: 30_000, char: 2_500, length: 10_000).position, 25)
        XCTAssertEqual(place(time: 30_000, char: 2_500, duration: 0, length: 10_000).position, 25)
    }

    func testTheRoughPercentStaysWhenThereIsNoTimeAndNoTextPlace() {
        XCTAssertEqual(place(rough: 42, duration: 100_000, length: 10_000), SharedMarginTimelinePlace(position: 42, precisePosition: nil))
        XCTAssertEqual(place(char: 50, rough: 42, length: 0), SharedMarginTimelinePlace(position: 42, precisePosition: nil),
                       "an item with no text has nothing to measure the place against")
        XCTAssertEqual(place(rough: 140).position, 100)
        XCTAssertEqual(place(rough: -5).position, 0)
    }

    func testNothingKnownStaysAtTheEnd() {
        XCTAssertEqual(place(), SharedMarginTimelinePlace(position: 100, precisePosition: nil))
        XCTAssertEqual(place(char: -1, length: 10_000), SharedMarginTimelinePlace(position: 100, precisePosition: nil))
    }

    func testAPlaceBeyondTheEndIsClampedTo100() {
        XCTAssertEqual(place(time: 120_000, duration: 100_000).position, 100)
        XCTAssertEqual(place(char: 12_000, length: 10_000).position, 100)
    }
}
