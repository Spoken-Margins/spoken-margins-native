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
        newItem: Bool = true, mixing: Bool = false, chosen: Bool = false, recording: Bool = false, friend: Bool = false
    ) -> MusicMixDecision {
        MusicMixDecision.decide(isNewItem: newItem, alreadyMixing: mixing, listenerChoseMixForThisItem: chosen,
                                isRecording: recording, isFriendMarginPlaying: friend)
    }

    /// #6018: on build 39 a play start mixed by itself whenever the switch was on and any non-mixable audio played,
    /// which the owner's rule forbids ("mixing only happens when there is a positive control done by the user per item").
    func testAPlayStartNeverTurnsMixingOnByItself() {
        XCTAssertEqual(decide(), .alone)
        XCTAssertEqual(decide(newItem: false), .alone)
        XCTAssertEqual(decide(newItem: true), .alone)
    }

    /// #6326: a Mix tap made before the item starts, or on a finished item that is replayed, mixes that item's next start.
    func testAnItemTheListenerChoseMixForMixesEveryStart() {
        for newItem in [true, false] {
            for mixing in [true, false] {
                XCTAssertEqual(decide(newItem: newItem, mixing: mixing, chosen: true), .mixed)
            }
        }
    }

    func testRecordingAndAFriendsMarginBeatTheChoice() {
        XCTAssertEqual(decide(chosen: true, recording: true), .unchanged)
        XCTAssertEqual(decide(chosen: true, friend: true), .unchanged)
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
        XCTAssertEqual(MusicMixDecision.mixed.diagnostic, "mixed")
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

/// #6326 audits: the Mix choice belongs to an item, not to whichever session is open.
final class PerItemMixChoiceTests: XCTestCase {
    func testNothingIsChosenAtFirst() {
        XCTAssertFalse(PerItemMixChoice().applies(to: "a"))
        XCTAssertFalse(PerItemMixChoice().applies(to: nil))
    }

    func testTheChoiceAppliesToThatItemOnly() {
        var choice = PerItemMixChoice()
        choice.choose(itemId: "a")
        XCTAssertTrue(choice.applies(to: "a"))
        XCTAssertFalse(choice.applies(to: "b"))
        XCTAssertFalse(choice.applies(to: nil))
    }

    /// The audit on 4cf87d3: tapping Mix on B while A mixes must leave A's choice as it was.
    func testChoosingAnotherItemLeavesTheFirstItemsChoiceAlone() {
        var choice = PerItemMixChoice()
        choice.choose(itemId: "a")
        choice.choose(itemId: "b")
        XCTAssertTrue(choice.applies(to: "a"))
        XCTAssertTrue(choice.applies(to: "b"))
        choice.withdraw(itemId: "b")
        XCTAssertTrue(choice.applies(to: "a"))
        XCTAssertFalse(choice.applies(to: "b"))
    }

    func testStartingAnItemKeepsOnlyItsOwnChoice() {
        var choice = PerItemMixChoice()
        choice.choose(itemId: "a")
        choice.choose(itemId: "b")
        choice.keepOnly("b")
        XCTAssertFalse(choice.applies(to: "a"))
        XCTAssertTrue(choice.applies(to: "b"))
    }

    func testStartingAnItemThatWasNotChosenDropsEveryChoice() {
        var choice = PerItemMixChoice()
        choice.choose(itemId: "a")
        choice.keepOnly("c")
        XCTAssertFalse(choice.applies(to: "a"))
        choice.choose(itemId: "a")
        choice.keepOnly(nil)
        XCTAssertFalse(choice.applies(to: "a"))
        choice.choose(itemId: "a")
        choice.clear()
        XCTAssertFalse(choice.applies(to: "a"))
    }
}

final class MixControlAvailabilityTests: XCTestCase {
    func testLoweringIsOfferedOnlyOnTheLoadedItem() {
        XCTAssertTrue(MixControlAvailability.isOnTheShownItem(sessionId: "s1", sessionItemId: "a", shownItemId: "a"))
        XCTAssertFalse(MixControlAvailability.isOnTheShownItem(sessionId: nil, sessionItemId: "a", shownItemId: "a"))
        XCTAssertFalse(MixControlAvailability.isOnTheShownItem(sessionId: "s1", sessionItemId: "a", shownItemId: "b"))
    }
}
