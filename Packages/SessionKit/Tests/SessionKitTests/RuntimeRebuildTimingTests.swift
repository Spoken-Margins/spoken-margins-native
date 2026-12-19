import XCTest
@testable import SessionKit

/// #6384: Apple's on-device model is optional (owner's standing rule), so a change in whether it is ready must never
/// stop listening or recording. The app rebuilt its engine on return to the foreground whenever the availability
/// changed, which stopped a playing item and failed outright during a recording.
final class RuntimeRebuildTimingTests: XCTestCase {
    private let base = RuntimeCapabilityProfile(
        id: "phone-tablet-online",
        displayName: "Phone/Tablet Online",
        capabilities: [
            "sync": ["canonical_persistence"],
            "playback": ["realtime_tts"],
            "interjection": ["record_audio", "type_text"],
            "ai": ["generate_listening_map", "summarize_interjections", "provider_diagnostics"]
        ]
    )
    private var withoutModel: RuntimeCapabilityProfile { base.limitedToOnDeviceAI(foundationModelAvailable: false) }
    private var withModel: RuntimeCapabilityProfile { base.limitedToOnDeviceAI(foundationModelAvailable: true) }

    private func activity(
        playing: Bool = false, recording: Bool = false, writing: Bool = false,
        marginVoice: Bool = false, skim: Bool = false, friendCard: Bool = false
    ) -> RuntimeRebuildTiming.Activity {
        .init(isPlaybackActive: playing, isRecording: recording, hasOpenWrittenMargin: writing,
              isMarginVoicePlaying: marginVoice, isSkimSummaryPlaying: skim, hasPendingFriendMargin: friendCard)
    }

    private var busyActivities: [RuntimeRebuildTiming.Activity] {
        [activity(playing: true), activity(recording: true), activity(writing: true), activity(marginVoice: true),
         activity(skim: true), activity(friendCard: true)]
    }

    // MARK: The running engine takes the change in place, so nothing stops and nothing waits (review finding 1)

    func testAnAvailabilityChangeIsAdoptedInPlaceWhateverIsUnderWay() {
        for now in busyActivities + [activity()] {
            XCTAssertEqual(
                RuntimeRebuildTiming.decide(cause: .onDeviceModelAvailabilityChanged, activity: now, current: withoutModel, replacement: withModel),
                .adoptInPlace, "\(now)")
            XCTAssertEqual(
                RuntimeRebuildTiming.decide(cause: .onDeviceModelAvailabilityChanged, activity: now, current: withModel, replacement: withoutModel),
                .adoptInPlace, "\(now)")
        }
    }

    func testAPlayingEngineAdoptsTheNewProfileWithoutStopping() throws {
        let (engine, audio) = try makePlayingEngine(profile: withoutModel)
        let before = engine.currentSession
        XCTAssertNotNil(before)

        XCTAssertTrue(engine.adoptProfileChangingOnlyAI(withModel))

        XCTAssertEqual(engine.profile, withModel)
        XCTAssertTrue(engine.profile.has("ai", "summarize_interjections"))
        XCTAssertEqual(engine.currentSession?.id, before?.id)
        XCTAssertEqual(engine.currentSession?.status, before?.status)
        XCTAssertEqual(audio.stopCount, 0)
        XCTAssertEqual(audio.pauseCount, 0)
    }

    func testAnEngineWithAWrittenMarginOpenAdoptsTheNewProfileAndKeepsItOpen() throws {
        let (engine, _) = try makePlayingEngine(profile: withModel)
        _ = try engine.beginWrittenInterjection()

        XCTAssertTrue(engine.adoptProfileChangingOnlyAI(withoutModel))

        XCTAssertTrue(engine.hasOpenWrittenCapture)
        XCTAssertFalse(engine.profile.has("ai", "summarize_interjections"))
    }

    func testAProfileThatDiffersBeyondAIIsRefusedAndTheEngineKeepsItsOwn() throws {
        let (engine, _) = try makePlayingEngine(profile: withoutModel)
        let other = RuntimeCapabilityProfile(id: withoutModel.id, displayName: withoutModel.displayName,
                                             capabilities: ["playback": ["native_media"]], forbiddenCapabilities: withoutModel.forbiddenCapabilities)

        XCTAssertFalse(engine.adoptProfileChangingOnlyAI(other))
        XCTAssertEqual(engine.profile, withoutModel)
    }

    func testDiffersOnlyInAI() {
        XCTAssertTrue(withModel.differsOnlyInAI(from: withoutModel))
        XCTAssertTrue(withModel.differsOnlyInAI(from: withModel))
        XCTAssertFalse(withModel.differsOnlyInAI(from: base)) // another id and display name
        let reordered = RuntimeCapabilityProfile(id: withModel.id, displayName: withModel.displayName, capabilities: withModel.capabilities,
                                                 forbiddenCapabilities: withModel.forbiddenCapabilities.reversed())
        XCTAssertFalse(reordered.differsOnlyInAI(from: withoutModel)) // the struct's own ==: any other difference, even order, means a rebuild
        let extraForbidden = RuntimeCapabilityProfile(id: withModel.id, displayName: withModel.displayName, capabilities: withModel.capabilities,
                                                      forbiddenCapabilities: withModel.forbiddenCapabilities + ["x"])
        XCTAssertFalse(extraForbidden.differsOnlyInAI(from: withoutModel))
        var playback = withModel.capabilities
        playback["playback"] = ["native_media"]
        XCTAssertFalse(RuntimeCapabilityProfile(id: withModel.id, displayName: withModel.displayName, capabilities: playback,
                                                forbiddenCapabilities: withModel.forbiddenCapabilities).differsOnlyInAI(from: withoutModel))
    }

    // MARK: With no engine, the change is only recorded, so an engine built later reads it (second review, finding 2)

    func testWithNoEngineAnAvailabilityChangeIsOnlyRecordedWhateverIsUnderWay() {
        for now in busyActivities + [activity()] {
            for replacement in [withModel, withoutModel, nil] as [RuntimeCapabilityProfile?] {
                XCTAssertEqual(
                    RuntimeRebuildTiming.decide(cause: .onDeviceModelAvailabilityChanged, activity: now, current: nil, replacement: replacement),
                    .recordOnly, "\(now) \(String(describing: replacement?.id))")
            }
        }
    }

    // MARK: An engine whose new profile can't be adopted is rebuilt only when nothing is under way

    func testAnEngineThatCannotAdoptIsRebuiltNowWhenNothingIsUnderWay() {
        XCTAssertEqual(
            RuntimeRebuildTiming.decide(cause: .onDeviceModelAvailabilityChanged, activity: activity(), current: withoutModel, replacement: nil),
            .rebuildNow)
        XCTAssertEqual(
            RuntimeRebuildTiming.decide(cause: .onDeviceModelAvailabilityChanged, activity: activity(), current: withoutModel, replacement: base),
            .rebuildNow)
    }

    func testARebuildWaitsWhileAnythingIsUnderWayIncludingASkimSummaryOrAFriendsMarginCard() {
        for now in busyActivities {
            XCTAssertFalse(now.isIdle, "\(now)")
            XCTAssertEqual(
                RuntimeRebuildTiming.decide(cause: .onDeviceModelAvailabilityChanged, activity: now, current: withoutModel, replacement: base),
                .waitUntilIdle, "\(now)")
            XCTAssertEqual(
                RuntimeRebuildTiming.decide(cause: .onDeviceModelAvailabilityChanged, activity: now, current: withoutModel, replacement: nil),
                .waitUntilIdle, "\(now)")
        }
    }

    /// A setting the listener changed (voice, runtime profile, Terms) stops playback on purpose and keeps doing so.
    func testAListenerSettingChangeRebuildsNowEvenWhilePlaying() {
        XCTAssertEqual(
            RuntimeRebuildTiming.decide(cause: .listenerChangedSetting, activity: activity(playing: true), current: withoutModel, replacement: withModel),
            .rebuildNow)
        XCTAssertEqual(
            RuntimeRebuildTiming.decide(cause: .listenerChangedSetting, activity: activity(), current: nil, replacement: nil),
            .rebuildNow)
    }

    private func makePlayingEngine(profile: RuntimeCapabilityProfile) throws -> (SessionEngine, RecordingAudioClient) {
        let item = Item(id: "item-6384", title: "Pill", mediaType: "text", text: "One. Two. Three.", externalReference: nil, status: "ready")
        let repo = InMemorySessionRepository(items: [item.id: item])
        let audio = RecordingAudioClient()
        let engine = SessionEngine(profile: profile, repository: repo, audio: audio)
        _ = try engine.startSession(itemId: item.id)
        return (engine, audio)
    }
}
