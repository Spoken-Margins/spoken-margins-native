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

    /// #5873 Screen 6: the listener's own first Margin stopped early or couldn't play, so the guide ends quietly at
    /// once instead of sitting at "3 of 3" until the 120 s ceiling. Nobody else's Margin and a reached end never do,
    /// and a hear-it-land playback that replaced the stopped one keeps the guide waiting for its own end.
    func testAnOwnMarginLeftUnheardEndsTheGuideQuietly() {
        func ends(_ own: Bool, _ kind: MarginHearing.Kind, _ outcome: MarginHearing.Outcome, running: Bool = false) -> Bool {
            FirstRunGuide.endsQuietly(after: MarginHearing(isListenersOwn: own, kind: kind, outcome: outcome), playbackStillRunning: running)
        }
        XCTAssertTrue(ends(true, .spoken, .stoppedEarly))
        XCTAssertTrue(ends(true, .spoken, .couldNotPlay))
        XCTAssertFalse(ends(true, .spoken, .reachedEnd), "heard back: the done line ends it")
        XCTAssertFalse(ends(true, .written, .savedAndShown), "a written Margin shown is heard")
        XCTAssertFalse(ends(false, .spoken, .stoppedEarly), "a friend's Margin stopped is no step of the guide")
        XCTAssertFalse(ends(false, .spoken, .couldNotPlay))
        XCTAssertFalse(ends(true, .spoken, .stoppedEarly, running: true), "a second save's playback is still on its way")
    }

    func testTheStoredValueRoundTrips() {
        var guide = FirstRunGuide.started
        guide.soundStarted()
        XCTAssertEqual(FirstRunGuide(stored: guide.storedValue), guide)
    }
}
