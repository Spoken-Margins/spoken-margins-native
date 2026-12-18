import XCTest
@testable import SessionKit

/// Apple's on-device model is optional (owner's standing rule): a change in whether it is ready must never stop
/// listening or recording. The app rebuilt its engine on return to the foreground whenever the availability
/// changed, which stopped a playing item and failed outright during a recording.
final class RuntimeRebuildTimingTests: XCTestCase {
    private let idle = RuntimeRebuildTiming.Activity(
        isPlaybackActive: false, isRecording: false, hasOpenWrittenMargin: false, isMarginVoicePlaying: false
    )

    func testAnAvailabilityChangeRebuildsNowWhenNothingIsPlayingOrRecording() {
        XCTAssertEqual(RuntimeRebuildTiming.decide(cause: .onDeviceModelAvailabilityChanged, activity: idle), .rebuildNow)
    }

    func testAnAvailabilityChangeWaitsWhileAnyListeningOrRecordingIsUnderWay() {
        let busy: [RuntimeRebuildTiming.Activity] = [
            .init(isPlaybackActive: true, isRecording: false, hasOpenWrittenMargin: false, isMarginVoicePlaying: false),
            .init(isPlaybackActive: false, isRecording: true, hasOpenWrittenMargin: false, isMarginVoicePlaying: false),
            .init(isPlaybackActive: false, isRecording: false, hasOpenWrittenMargin: true, isMarginVoicePlaying: false),
            .init(isPlaybackActive: false, isRecording: false, hasOpenWrittenMargin: false, isMarginVoicePlaying: true),
            .init(isPlaybackActive: true, isRecording: true, hasOpenWrittenMargin: true, isMarginVoicePlaying: true),
        ]
        for activity in busy {
            XCTAssertEqual(
                RuntimeRebuildTiming.decide(cause: .onDeviceModelAvailabilityChanged, activity: activity),
                .waitUntilIdle,
                "\(activity)"
            )
        }
    }

    /// A setting the listener changed (voice, runtime profile, Terms) stops playback on purpose and keeps doing so.
    func testAListenerSettingChangeRebuildsNowEvenWhilePlaying() {
        let playing = RuntimeRebuildTiming.Activity(
            isPlaybackActive: true, isRecording: false, hasOpenWrittenMargin: false, isMarginVoicePlaying: false
        )
        XCTAssertEqual(RuntimeRebuildTiming.decide(cause: .listenerChangedSetting, activity: playing), .rebuildNow)
        XCTAssertEqual(RuntimeRebuildTiming.decide(cause: .listenerChangedSetting, activity: idle), .rebuildNow)
    }
}
