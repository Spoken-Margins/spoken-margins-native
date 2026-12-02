import XCTest
@testable import SessionKit

/// #5602: the guided start's three steps and the eyebrow that names them.
final class FirstRunGuideTests: XCTestCase {
    func testNothingStoredMeansNoGuide() {
        let guide = FirstRunGuide(stored: nil)
        XCTAssertNil(guide.step)
        XCTAssertNil(guide.eyebrow(accessibilitySize: false))
        XCTAssertFalse(guide.showsOnNowPlaying)
        XCTAssertNil(FirstRunGuide(stored: "nonsense").step)
    }

    func testTheGuideRunsPickListenMarginDone() {
        var guide = FirstRunGuide.started
        XCTAssertEqual(guide.eyebrow(accessibilitySize: false), "Guided start · 1 of 3")
        XCTAssertFalse(guide.showsOnNowPlaying)
        XCTAssertFalse(guide.promptShown(), "the prompt can't be step 3 before sound has started")
        XCTAssertTrue(guide.soundStarted())
        XCTAssertEqual(guide.eyebrow(accessibilitySize: false), "Guided start · 2 of 3")
        XCTAssertTrue(guide.showsOnNowPlaying)
        XCTAssertFalse(guide.soundStarted(), "a second start changes nothing")
        XCTAssertTrue(guide.promptShown())
        XCTAssertEqual(guide.eyebrow(accessibilitySize: true), "3 of 3")
        XCTAssertEqual(guide.accessibilityLabel, "Guided start, step 3 of 3")
        XCTAssertTrue(guide.finish())
        XCTAssertEqual(guide.step, .done)
        XCTAssertNil(guide.eyebrow(accessibilitySize: false))
        XCTAssertFalse(guide.finish())
    }

    func testSkipEndsTheGuideFromThePick() {
        var guide = FirstRunGuide.started
        XCTAssertTrue(guide.finish())
        XCTAssertFalse(guide.soundStarted(), "a play after Skip is no step of the guide")
    }

    func testTheStoredValueRoundTrips() {
        var guide = FirstRunGuide.started
        guide.soundStarted()
        XCTAssertEqual(FirstRunGuide(stored: guide.storedValue), guide)
    }
}
