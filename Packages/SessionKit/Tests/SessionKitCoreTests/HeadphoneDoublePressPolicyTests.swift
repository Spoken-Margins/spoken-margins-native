import XCTest
@testable import SessionKit

final class HeadphoneDoublePressPolicyTests: XCTestCase {
    private func decide(_ s: HeadphoneRemoteSignal, _ a: HeadphoneDoublePressAction, _ r: Bool) -> HeadphoneDoublePressDecision {
        HeadphoneDoublePressPolicy.decide(signal: s, setting: a, isRecording: r)
    }

    func testTheSwitchFormRoundTripsBothValuesAndReadsAnUnknownValueAsOff() {
        // #5877: the toggle on "Without the screen" writes the same stored value as Settings' picker.
        XCTAssertEqual(HeadphoneDoublePressAction(addsMargin: true).rawValue, "addMargin")
        XCTAssertEqual(HeadphoneDoublePressAction(addsMargin: false).rawValue, "skipForward")
        for action in HeadphoneDoublePressAction.allCases {
            if action != .markPlace { XCTAssertEqual(HeadphoneDoublePressAction(addsMargin: action.addsMargin), action) }
        }
        XCTAssertFalse(HeadphoneDoublePressAction(storedValue: "somethingElse").addsMargin)
        XCTAssertFalse(HeadphoneDoublePressAction(storedValue: nil).addsMargin)
    }

    func testNextTrackAddsMarginWhenIdleAndSettingIsAddMargin() {
        XCTAssertEqual(decide(.nextTrack, .addMargin, false), .startMargin)
    }

    func testNextTrackSkipsForwardWhenSettingRestoresSkip() {
        XCTAssertEqual(decide(.nextTrack, .skipForward, false), .skipForward)
    }

    func testNextTrackEndsRecordingWhateverTheSetting() {
        XCTAssertEqual(decide(.nextTrack, .addMargin, true), .endMargin)
        XCTAssertEqual(decide(.nextTrack, .skipForward, true), .endMargin)
    }

    func testSkipForwardCommandAlwaysSkipsWhenIdle() {
        XCTAssertEqual(decide(.skipForward, .addMargin, false), .skipForward)
        XCTAssertEqual(decide(.skipForward, .skipForward, false), .skipForward)
    }

    func testSkipForwardCommandEndsRecording() {
        XCTAssertEqual(decide(.skipForward, .addMargin, true), .endMargin)
    }

    func testOtherSignalsPassThrough() {
        for setting in HeadphoneDoublePressAction.allCases {
            for recording in [false, true] {
                XCTAssertEqual(decide(.other, setting, recording), .passThrough)
            }
        }
    }

    /// #6854: the third choice marks, and still ends a recording.
    func testTheMarkChoiceMarksAndStillEndsARecording() {
        XCTAssertEqual(decide(.nextTrack, .markPlace, false), .markPlace)
        XCTAssertEqual(decide(.nextTrack, .markPlace, true), .endMargin)
        XCTAssertTrue(HeadphoneDoublePressAction.markPlace.takesNextTrack)
        XCTAssertFalse(HeadphoneDoublePressAction.skipForward.takesNextTrack)
    }

    func testSignalFromOrigin() {
        XCTAssertEqual(HeadphoneRemoteSignal(origin: "now_playing_live_speech_next_track"), .nextTrack)
        XCTAssertEqual(HeadphoneRemoteSignal(origin: "now_playing_live_speech"), .skipForward)
        XCTAssertEqual(HeadphoneRemoteSignal(origin: "compact_url"), .skipForward)
    }

    /// #2957: a listener who never chose gets skip forward, and an explicit Add a Margin is honored.
    func testSettingDefaultsToSkipForwardAndHonorsAStoredAddMargin() {
        XCTAssertEqual(HeadphoneDoublePressAction.default, .skipForward)
        XCTAssertEqual(HeadphoneDoublePressAction(storedValue: nil), .skipForward)
        XCTAssertEqual(HeadphoneDoublePressAction(storedValue: ""), .skipForward)
        XCTAssertEqual(HeadphoneDoublePressAction(storedValue: "garbage"), .skipForward)
        XCTAssertEqual(HeadphoneDoublePressAction(storedValue: "skipForward"), .skipForward)
        XCTAssertEqual(HeadphoneDoublePressAction(storedValue: "addMargin"), .addMargin)
    }

    func testAFreshInstallDoubleTapSkipsForward() {
        let setting = HeadphoneDoublePressAction(storedValue: nil)
        XCTAssertEqual(decide(.nextTrack, setting, false), .skipForward)
    }
}
