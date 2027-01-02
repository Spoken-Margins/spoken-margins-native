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

/// #6326: opening the app with an item paused while Spotify plays must not stop Spotify. #7225: a just-paused article
/// must not ask for the audio session back.
final class PausedItemRoutePolicyTests: XCTestCase {
    private func may(playing: Bool = false, played: Bool = false, background: Bool = false, other: Bool = false) -> Bool {
        PausedItemRoutePolicy.mayTakeRoute(
            itemIsPlaying: playing, itemHasPlayed: played, appIsInBackground: background, otherAudioIsPlaying: other
        )
    }

    func testAPausedItemLeavesAnotherAppsAudioAlone() {
        XCTAssertFalse(may(other: true))
    }

    func testAPausedItemRestoredWithTheAppInFrontMayTakeTheRoute() {
        XCTAssertTrue(may())
    }

    func testAnItemPausedAfterPlayingNeverTakesTheRoute() {
        XCTAssertFalse(may(played: true))
        XCTAssertFalse(may(played: true, other: true))
        XCTAssertFalse(may(played: true, background: true))
    }

    func testNoPausedItemTakesTheRouteFromTheBackground() {
        XCTAssertFalse(may(background: true))
        XCTAssertFalse(may(background: true, other: true))
    }

    func testAPlayingItemKeepsTheRouteWhateverElseIsTrue() {
        XCTAssertTrue(may(playing: true, played: true, other: true))
        XCTAssertTrue(may(playing: true, played: true, background: true))
    }

    func testHistoryRemembersAnItemAfterItPauses() {
        var history = PlayedItemHistory()
        XCTAssertFalse(history.hasPlayed(itemId: "a", isPlaying: false))
        XCTAssertTrue(history.hasPlayed(itemId: "a", isPlaying: true))
        XCTAssertTrue(history.hasPlayed(itemId: "a", isPlaying: false))
        XCTAssertFalse(history.hasPlayed(itemId: "b", isPlaying: false))
        XCTAssertTrue(history.hasPlayed(itemId: "a", isPlaying: false), "showing another item forgets nothing")
        XCTAssertFalse(history.hasPlayed(itemId: nil, isPlaying: false))
        XCTAssertTrue(history.hasPlayed(itemId: nil, isPlaying: true))
    }
}

/// #6326 audits: the Mix choice is kept per item and tied to one play session.
final class PerItemMixChoiceTests: XCTestCase {
    func testNothingIsChosenAtFirst() {
        XCTAssertFalse(PerItemMixChoice().applies(to: "a"))
        XCTAssertFalse(PerItemMixChoice().applies(to: nil))
        XCTAssertFalse(PerItemMixChoice().choosesMix(for: "a", isNewSession: true))
    }

    /// A tap before the item starts applies to that item's next session, and then belongs to that session.
    func testATapBeforeTheItemStartsMixesItsNextSessionOnly() {
        var choice = PerItemMixChoice()
        choice.arm(itemId: "a")
        XCTAssertTrue(choice.applies(to: "a"))
        XCTAssertTrue(choice.choosesMix(for: "a", isNewSession: true))
        XCTAssertFalse(choice.choosesMix(for: "b", isNewSession: true))
        choice.began(itemId: "a", mixing: true, openSessionId: nil)
        choice.sessionChanged(openItemId: "a", openSessionId: "s1")
        XCTAssertEqual(choice.phases["a"], .session("s1"))
    }

    /// The morning/evening case: a replay is a new session and starts alone.
    func testAReplayIsANewSessionAndStartsAlone() {
        var choice = PerItemMixChoice()
        choice.bindToLive(itemId: "a", sessionId: "s1")
        XCTAssertTrue(choice.choosesMix(for: "a", isNewSession: false), "pause and Play keep the session's choice")
        XCTAssertFalse(choice.choosesMix(for: "a", isNewSession: true), "a new session of the same item starts alone")
        choice.began(itemId: "a", mixing: false, openSessionId: "s1")
        XCTAssertFalse(choice.applies(to: "a"))
    }

    func testTheSessionEndingEndsTheChoice() {
        var choice = PerItemMixChoice()
        choice.bindToLive(itemId: "a", sessionId: "s1")
        choice.sessionChanged(openItemId: "a", openSessionId: "s1")
        XCTAssertTrue(choice.applies(to: "a"))
        choice.sessionChanged(openItemId: nil, openSessionId: nil)
        XCTAssertFalse(choice.applies(to: "a"))
    }

    func testAnotherItemsSessionStartingEndsTheChoice() {
        var choice = PerItemMixChoice()
        choice.bindToLive(itemId: "a", sessionId: "s1")
        choice.began(itemId: "b", mixing: false, openSessionId: "s1")
        XCTAssertFalse(choice.applies(to: "a"))
        var other = PerItemMixChoice()
        other.bindToLive(itemId: "a", sessionId: "s1")
        other.sessionChanged(openItemId: "b", openSessionId: "s2")
        XCTAssertFalse(other.applies(to: "a"))
    }

    /// The audits on 4cf87d3 and 2c3b2fa: another item's waiting tap survives a start or Play of a different item.
    func testAWaitingTapSurvivesAnotherItemsStartAndResume() {
        var choice = PerItemMixChoice()
        choice.bindToLive(itemId: "a", sessionId: "s1")
        choice.arm(itemId: "b")
        choice.resumed(itemId: "a", mixing: true, openSessionId: "s1")
        XCTAssertTrue(choice.applies(to: "b"))
        XCTAssertTrue(choice.applies(to: "a"))
        choice.began(itemId: "c", mixing: false, openSessionId: "s1")
        XCTAssertTrue(choice.applies(to: "b"), "a waiting tap isn't a session's choice")
        XCTAssertFalse(choice.applies(to: "a"), "but the earlier session's choice ended")
    }

    func testAStartAnotherItemReplacedIsDropped() {
        var choice = PerItemMixChoice()
        choice.arm(itemId: "a")
        choice.began(itemId: "a", mixing: true, openSessionId: nil)
        choice.began(itemId: "c", mixing: false, openSessionId: nil)
        XCTAssertFalse(choice.applies(to: "a"))
    }

    func testTheOldSessionIsNotTakenForTheNewOne() {
        var choice = PerItemMixChoice()
        choice.arm(itemId: "a")
        choice.began(itemId: "a", mixing: true, openSessionId: "old")
        choice.sessionChanged(openItemId: "a", openSessionId: "old")
        XCTAssertEqual(choice.phases["a"], .starting(staleSessionId: "old"))
        choice.sessionChanged(openItemId: "a", openSessionId: "new")
        XCTAssertEqual(choice.phases["a"], .session("new"))
    }

    func testTheSameStartDecidedTwiceKeepsTheChoice() {
        var choice = PerItemMixChoice()
        choice.arm(itemId: "a")
        choice.began(itemId: "a", mixing: true, openSessionId: nil)
        XCTAssertTrue(choice.choosesMix(for: "a", isNewSession: true))
        choice.began(itemId: "a", mixing: true, openSessionId: nil)
        XCTAssertTrue(choice.applies(to: "a"))
    }

    func testAMixThatCouldNotBeAppliedIsNotClaimed() {
        var choice = PerItemMixChoice()
        choice.arm(itemId: "a")
        choice.began(itemId: "a", mixing: false, openSessionId: nil)
        XCTAssertFalse(choice.applies(to: "a"))
    }

    func testWithdrawAndClear() {
        var choice = PerItemMixChoice()
        choice.arm(itemId: "a")
        choice.arm(itemId: "b")
        choice.withdraw(itemId: "a")
        XCTAssertFalse(choice.applies(to: "a"))
        XCTAssertTrue(choice.applies(to: "b"))
        choice.clear()
        XCTAssertFalse(choice.applies(to: "b"))
    }
}

final class MixControlAvailabilityTests: XCTestCase {
    func testLoweringIsOfferedOnlyOnTheLoadedItem() {
        XCTAssertTrue(MixControlAvailability.isOnTheShownItem(sessionId: "s1", sessionItemId: "a", shownItemId: "a"))
        XCTAssertFalse(MixControlAvailability.isOnTheShownItem(sessionId: nil, sessionItemId: "a", shownItemId: "a"))
        XCTAssertFalse(MixControlAvailability.isOnTheShownItem(sessionId: "s1", sessionItemId: "a", shownItemId: "b"))
    }
}
