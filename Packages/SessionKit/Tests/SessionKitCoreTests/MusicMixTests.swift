import Foundation
import XCTest
@testable import SessionKit

/// #6018, #6326: mixing with other audio. A play start never turns mixing on; only the listener's Mix tap does, per
/// item. The decision at a play start, the paused-item route rule, and the stored keys.
final class MusicMixDecisionTests: XCTestCase {
    private let music = InterruptionBackgroundHold.OtherAudio(isPlaying: true, secondaryShouldBeSilenced: true)
    /// A Maps prompt or another mixable sound: playing, but iOS doesn't ask a secondary app to silence itself.
    private let mapsPrompt = InterruptionBackgroundHold.OtherAudio(isPlaying: true, secondaryShouldBeSilenced: false)

    private func decide(
        newItem: Bool = true, mixing: Bool = false, recording: Bool = false, friend: Bool = false
    ) -> MusicMixDecision {
        MusicMixDecision.decide(isNewItem: newItem, alreadyMixing: mixing,
                                isRecording: recording, isFriendMarginPlaying: friend)
    }

    /// #6018: on build 39 a play start mixed by itself whenever the switch was on and any non-mixable audio played,
    /// which the owner's rule forbids ("mixing only happens when there is a positive control done by the user per item").
    func testAPlayStartNeverTurnsMixingOnByItself() {
        XCTAssertEqual(decide(), .alone)
        XCTAssertEqual(decide(newItem: false), .alone)
        XCTAssertEqual(decide(newItem: true), .alone)
    }

    func testANewItemStartsAloneEvenAfterTheLastItemMixed() {
        XCTAssertEqual(decide(newItem: true, mixing: true), .alone)
    }

    func testPlayOnTheItemTheListenerChoseToMixKeepsItMixed() {
        XCTAssertEqual(decide(newItem: false, mixing: true), .unchanged)
    }

    func testAMapsPromptIsNotMusic() {
        XCTAssertFalse(mapsPrompt.isMusic)
        // The silence hint alone, with nothing playing, isn't music either.
        XCTAssertFalse(InterruptionBackgroundHold.OtherAudio(isPlaying: false, secondaryShouldBeSilenced: true).isMusic)
    }

    func testAudioWhileAnotherAppRecordsIsNotMusic() {
        // #4412: never play over another app's microphone.
        XCTAssertFalse(InterruptionBackgroundHold.OtherAudio(
            isPlaying: true, secondaryShouldBeSilenced: true, otherAppHoldsMicrophone: true
        ).isMusic)
        XCTAssertTrue(music.isMusic)
    }

    func testRecordingAndAFriendsMarginLeaveTheModeAlone() {
        for mixing in [true, false] {
            XCTAssertEqual(decide(mixing: mixing, recording: true), .unchanged)
            XCTAssertEqual(decide(mixing: mixing, friend: true), .unchanged)
        }
    }

    func testDiagnosticsNameEachDecision() {
        XCTAssertEqual(MusicMixDecision.alone.diagnostic, "alone")
        XCTAssertEqual(MusicMixDecision.unchanged.diagnostic, "unchanged")
    }
}

final class MusicMixPreferencesTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suite: String!

    override func setUp() {
        super.setUp()
        suite = "MusicMixPreferencesTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    func testTheSwitchKeepsTheKeyEveryBuildHasUsed() {
        XCTAssertEqual(MusicMixPreferences.keepsMusicPlayingKey, "showsMixWithOtherAudioOption")
        XCTAssertEqual(MusicMixPreferences.voiceLevelKey, "mixedPlaybackVolume")
        XCTAssertFalse(MusicMixPreferences.keepsMusicPlaying(defaults))
        defaults.set(true, forKey: "showsMixWithOtherAudioOption")
        XCTAssertTrue(MusicMixPreferences.keepsMusicPlaying(defaults))
    }

    func testTheVoiceLevelIsOneUntilStoredAndIsClamped() {
        XCTAssertEqual(MusicMixPreferences.voiceLevel(defaults), 1)
        defaults.set(0.35, forKey: MusicMixPreferences.voiceLevelKey)
        XCTAssertEqual(MusicMixPreferences.voiceLevel(defaults), 0.35, accuracy: 0.0001)
        defaults.set(2.0, forKey: MusicMixPreferences.voiceLevelKey)
        XCTAssertEqual(MusicMixPreferences.voiceLevel(defaults), 1)
        defaults.set(-1.0, forKey: MusicMixPreferences.voiceLevelKey)
        XCTAssertEqual(MusicMixPreferences.voiceLevel(defaults), 0)
    }
}

/// #6326: opening the app with an item paused while Spotify plays must not stop Spotify.
final class PausedItemRoutePolicyTests: XCTestCase {
    func testAPausedItemLeavesAnotherAppsAudioAlone() {
        XCTAssertFalse(PausedItemRoutePolicy.mayTakeRoute(itemIsPlaying: false, otherAudioIsPlaying: true))
    }

    func testAPausedItemMayTakeTheRouteWhenNothingElseIsPlaying() {
        XCTAssertTrue(PausedItemRoutePolicy.mayTakeRoute(itemIsPlaying: false, otherAudioIsPlaying: false))
    }

    func testAPlayingItemKeepsTheRouteWhateverElseIsPlaying() {
        XCTAssertTrue(PausedItemRoutePolicy.mayTakeRoute(itemIsPlaying: true, otherAudioIsPlaying: true))
        XCTAssertTrue(PausedItemRoutePolicy.mayTakeRoute(itemIsPlaying: true, otherAudioIsPlaying: false))
    }
}

/// #6326 audit: a Mix tap on an item with no session, or on another item's session, was undone by the next Play.
final class MixControlAvailabilityTests: XCTestCase {
    func testMixIsOfferedOnlyOnTheLoadedItem() {
        XCTAssertTrue(MixControlAvailability.isOnTheShownItem(sessionId: "s1", sessionItemId: "a", shownItemId: "a"))
    }

    func testNoSessionYetMeansNoMix() {
        XCTAssertFalse(MixControlAvailability.isOnTheShownItem(sessionId: nil, sessionItemId: nil, shownItemId: "a"))
        XCTAssertFalse(MixControlAvailability.isOnTheShownItem(sessionId: nil, sessionItemId: "a", shownItemId: "a"))
    }

    func testAnotherItemsSessionIsNotTheShownItems() {
        XCTAssertFalse(MixControlAvailability.isOnTheShownItem(sessionId: "s1", sessionItemId: "a", shownItemId: "b"))
        XCTAssertFalse(MixControlAvailability.isOnTheShownItem(sessionId: "s1", sessionItemId: nil, shownItemId: "b"))
    }
}
