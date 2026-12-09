import Foundation
import XCTest
@testable import SessionKit

/// #4677, #6018: Play over music. A play start never turns mixing on; only the listener's tap does, per item. The
/// decision at a play start, the hint that offers it, and the stored keys.
final class MusicMixDecisionTests: XCTestCase {
    private let music = InterruptionBackgroundHold.OtherAudio(isPlaying: true, secondaryShouldBeSilenced: true)
    /// A Maps prompt or another mixable sound: playing, but iOS doesn't ask a secondary app to silence itself.
    private let mapsPrompt = InterruptionBackgroundHold.OtherAudio(isPlaying: true, secondaryShouldBeSilenced: false)

    private func decide(
        newItem: Bool = true, mixing: Bool = false, tapped: Bool = false, recording: Bool = false, friend: Bool = false
    ) -> MusicMixDecision {
        MusicMixDecision.decide(isNewItem: newItem, alreadyMixing: mixing, listenerJustChoseMixing: tapped,
                                isRecording: recording, isFriendMarginPlaying: friend)
    }

    /// #6018: on build 39 a play start mixed by itself whenever the switch was on and any non-mixable audio played,
    /// which the owner's rule forbids ("mixing only happens when there is a positive control done by the user per item").
    func testAPlayStartNeverTurnsMixingOnByItself() {
        XCTAssertEqual(decide(), .alone)
        XCTAssertEqual(decide(newItem: false), .alone)
        for newItem in [true, false] {
            for mixing in [true, false] {
                for tapped in [true, false] {
                    XCTAssertNotEqual(decide(newItem: newItem, mixing: mixing, tapped: tapped), .overMusic(lowers: false))
                    XCTAssertNotEqual(decide(newItem: newItem, mixing: mixing, tapped: tapped), .overMusic(lowers: true))
                }
            }
        }
    }

    func testANewItemStartsAloneEvenAfterTheLastItemMixed() {
        XCTAssertEqual(decide(newItem: true, mixing: true), .alone)
    }

    func testPlayOnTheItemTheListenerChoseToMixKeepsItMixed() {
        XCTAssertEqual(decide(newItem: false, mixing: true), .unchanged)
    }

    func testTheStartInsideTheListenersTapKeepsTheMixingTheyChose() {
        XCTAssertEqual(decide(newItem: true, mixing: true, tapped: true), .unchanged)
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
        XCTAssertEqual(MusicMixDecision.overMusic(lowers: false).diagnostic, "over_music")
        XCTAssertEqual(MusicMixDecision.overMusic(lowers: true).diagnostic, "over_music_lowered")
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

    func testTheSwitchReusesTheOldShowMixKeySoAnOldListenerIsOnAndTheLastBuildStillReadsIt() {
        XCTAssertEqual(MusicMixPreferences.keepsMusicPlayingKey, "showsMixWithOtherAudioOption")
        XCTAssertEqual(MusicMixPreferences.voiceLevelKey, "mixedPlaybackVolume")
        XCTAssertFalse(MusicMixPreferences.keepsMusicPlaying(defaults))
        defaults.set(true, forKey: "showsMixWithOtherAudioOption")
        XCTAssertTrue(MusicMixPreferences.keepsMusicPlaying(defaults))
    }

    func testMusicFullIsTheDefaultTileUntilTheListenerChoosesLowered() {
        XCTAssertFalse(MusicMixPreferences.lowersMusic(defaults))
        defaults.set(true, forKey: MusicMixPreferences.lowersMusicKey)
        XCTAssertTrue(MusicMixPreferences.lowersMusic(defaults))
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

    func testTheHintKeyIsSeparateAndStartsUnseen() {
        XCTAssertFalse(MusicMixPreferences.hintSeen(defaults))
        defaults.set(true, forKey: MusicMixPreferences.hintSeenKey)
        XCTAssertTrue(MusicMixPreferences.hintSeen(defaults))
        XCTAssertEqual(Set([MusicMixPreferences.keepsMusicPlayingKey, MusicMixPreferences.voiceLevelKey,
                            MusicMixPreferences.lowersMusicKey, MusicMixPreferences.hintSeenKey]).count, 4)
    }
}

final class MusicMixHintPolicyTests: XCTestCase {
    private let showing = MusicMixHintPolicy.Conditions(
        nowPaneOnScreen: true, itemIsPlaying: false, musicIsPlaying: true, keepsMusicPlaying: false,
        hintSeen: false, isRecording: false, firstRunGatePasses: true
    )

    func testItShowsAtACollisionOnNowPlaying() {
        XCTAssertTrue(MusicMixHintPolicy.shows(showing))
    }

    /// #6018: with Play over music on, the line is the per-item control that starts mixing, so it shows at every
    /// collision, seen or not; with it off, once ever.
    func testWithTheSwitchOnItShowsAtEveryCollision() {
        var on = showing
        on.keepsMusicPlaying = true
        XCTAssertTrue(MusicMixHintPolicy.shows(on))
        on.hintSeen = true
        XCTAssertTrue(MusicMixHintPolicy.shows(on))
        on.itemIsPlaying = true
        XCTAssertFalse(MusicMixHintPolicy.shows(on), "never over an item that is already playing")
        var off = showing
        off.hintSeen = true
        XCTAssertFalse(MusicMixHintPolicy.shows(off))
    }

    func testEachConditionTurnedTheOtherWayHidesIt() {
        let flips: [(String, WritableKeyPath<MusicMixHintPolicy.Conditions, Bool>)] = [
            ("Now pane off screen", \.nowPaneOnScreen), ("item playing", \.itemIsPlaying),
            ("no music", \.musicIsPlaying), ("seen", \.hintSeen),
            ("recording", \.isRecording), ("first run", \.firstRunGatePasses),
        ]
        for (name, path) in flips {
            var conditions = showing
            conditions[keyPath: path].toggle()
            XCTAssertFalse(MusicMixHintPolicy.shows(conditions), name)
        }
    }

    func testTheFirstRunGate() {
        // The guide is done.
        XCTAssertTrue(MusicMixHintPolicy.firstRunGatePasses(guide: FirstRunGuide(stored: "done"), hasEarlierLaunch: false))
        // An install from before the guide that has launched before.
        XCTAssertTrue(MusicMixHintPolicy.firstRunGatePasses(guide: FirstRunGuide(stored: nil), hasEarlierLaunch: true))
        // A fresh install's first launch.
        XCTAssertFalse(MusicMixHintPolicy.firstRunGatePasses(guide: FirstRunGuide(stored: nil), hasEarlierLaunch: false))
        // While the guide runs, and above all while it is on Now Playing.
        for step in ["pick", "listen", "margin"] {
            XCTAssertFalse(MusicMixHintPolicy.firstRunGatePasses(guide: FirstRunGuide(stored: step), hasEarlierLaunch: true), step)
        }
    }
}
