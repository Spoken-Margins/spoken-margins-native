import Foundation
import XCTest
@testable import SessionKit

/// #4677: Play over music, one remembered switch. The decision at a play start, the one-time hint, the stored keys,
/// and the watch that brings an item back over music started while it played.
final class MusicMixDecisionTests: XCTestCase {
    private let music = InterruptionBackgroundHold.OtherAudio(isPlaying: true, secondaryShouldBeSilenced: true)
    private let silence = InterruptionBackgroundHold.OtherAudio(isPlaying: false, secondaryShouldBeSilenced: false)
    /// A Maps prompt or another mixable sound: playing, but iOS doesn't ask a secondary app to silence itself.
    private let mapsPrompt = InterruptionBackgroundHold.OtherAudio(isPlaying: true, secondaryShouldBeSilenced: false)

    private func decide(
        keeps: Bool = true, lowers: Bool = false, audio: InterruptionBackgroundHold.OtherAudio,
        recording: Bool = false, friend: Bool = false
    ) -> MusicMixDecision {
        MusicMixDecision.decide(keepsMusicPlaying: keeps, lowersMusic: lowers, otherAudio: audio,
                                isRecording: recording, isFriendMarginPlaying: friend)
    }

    func testWithPlayOverMusicOnAPlayStartKeepsTheMusicWithTheListenersTile() {
        XCTAssertEqual(decide(audio: music), .overMusic(lowers: false))
        XCTAssertEqual(decide(lowers: true, audio: music), .overMusic(lowers: true))
    }

    func testWithNoMusicPlayingTheItemPlaysAloneAndKeepsTheLockScreen() {
        XCTAssertEqual(decide(audio: silence), .alone)
        XCTAssertEqual(decide(lowers: true, audio: silence), .alone)
    }

    func testAMapsPromptIsNotMusic() {
        XCTAssertFalse(mapsPrompt.isMusic)
        XCTAssertEqual(decide(audio: mapsPrompt), .alone)
        // The silence hint alone, with nothing playing, isn't music either.
        XCTAssertEqual(decide(audio: .init(isPlaying: false, secondaryShouldBeSilenced: true)), .alone)
    }

    func testAudioWhileAnotherAppRecordsIsNotMusic() {
        // #4412: never play over another app's microphone.
        XCTAssertFalse(InterruptionBackgroundHold.OtherAudio(
            isPlaying: true, secondaryShouldBeSilenced: true, otherAppHoldsMicrophone: true
        ).isMusic)
        XCTAssertTrue(music.isMusic)
    }

    func testWithPlayOverMusicOffEveryPlayStartIsExclusiveAsBefore() {
        XCTAssertEqual(decide(keeps: false, audio: music), .alone)
        XCTAssertEqual(decide(keeps: false, lowers: true, audio: music), .alone)
    }

    func testRecordingAndAFriendsMarginLeaveTheModeAlone() {
        for audio in [music, silence] {
            XCTAssertEqual(decide(audio: audio, recording: true), .unchanged)
            XCTAssertEqual(decide(audio: audio, friend: true), .unchanged)
            XCTAssertEqual(decide(keeps: false, audio: audio, friend: true), .unchanged)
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

    func testEachConditionTurnedTheOtherWayHidesIt() {
        let flips: [(String, WritableKeyPath<MusicMixHintPolicy.Conditions, Bool>)] = [
            ("Now pane off screen", \.nowPaneOnScreen), ("item playing", \.itemIsPlaying),
            ("no music", \.musicIsPlaying), ("already on", \.keepsMusicPlaying), ("seen", \.hintSeen),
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

/// They are async only because Linux XCTest can't run a synchronous main-actor test.
@MainActor
final class MusicTakeoverWatchTests: XCTestCase {
    private var now = Date(timeIntervalSince1970: 9_000)
    private var pending: [(at: Date, work: @MainActor () -> Void)] = []
    private var audio = InterruptionBackgroundHold.OtherAudio(isPlaying: true, secondaryShouldBeSilenced: true)

    private func makeWatch() -> MusicTakeoverWatch {
        MusicTakeoverWatch(
            probe: { [unowned self] in self.audio },
            now: { [unowned self] in self.now },
            schedule: { [unowned self] delay, work in self.pending.append((self.now.addingTimeInterval(delay), work)) }
        )
    }

    /// Runs every scheduled check due by `seconds` from now, advancing the clock to each.
    private func advance(_ seconds: TimeInterval) {
        let end = now.addingTimeInterval(seconds)
        while let next = pending.enumerated().min(by: { $0.element.at < $1.element.at }), next.element.at <= end {
            pending.remove(at: next.offset)
            now = next.element.at
            next.element.work()
        }
        now = end
    }

    func testMusicStillPlayingAtFifteenSecondsBringsTheItemBackOverIt() async {
        let watch = makeWatch()
        var tookOver = 0
        var endings: [MusicTakeoverWatch.Outcome] = []
        watch.interruptionBegan(takeOver: { tookOver += 1 }, finished: { endings.append($0) })

        advance(14.5)
        XCTAssertEqual(tookOver, 0, "the hold's announcement window is not over")
        XCTAssertTrue(watch.isWatching)
        advance(1)
        XCTAssertEqual(tookOver, 1)
        XCTAssertEqual(endings, [.tookOver])
        XCTAssertFalse(watch.isWatching)
        advance(30)
        XCTAssertEqual(tookOver, 1, "it takes over once")
    }

    func testAnAnnouncementThatClearsAtSixSecondsLeavesTheUsualResume() async {
        let watch = makeWatch()
        var tookOver = 0
        watch.interruptionBegan(takeOver: { tookOver += 1 })
        advance(6)
        audio = .init(isPlaying: false, secondaryShouldBeSilenced: false)
        advance(1)
        XCTAssertEqual(watch.outcome, .cleared)
        XCTAssertFalse(watch.isWatching)
        advance(20)
        XCTAssertEqual(tookOver, 0)
    }

    func testClearBeforeAnyMusicIsSeenIsNotTheEnd() async {
        // The music app starts a moment after our pause (#4412's case).
        audio = .init(isPlaying: false, secondaryShouldBeSilenced: false)
        let watch = makeWatch()
        var tookOver = 0
        watch.interruptionBegan(takeOver: { tookOver += 1 })
        advance(2)
        XCTAssertTrue(watch.isWatching)
        audio = .init(isPlaying: true, secondaryShouldBeSilenced: true)
        advance(14)
        XCTAssertEqual(tookOver, 1)
    }

    func testNoMusicAtAllEndsWithoutTakingOver() async {
        audio = .init(isPlaying: true, secondaryShouldBeSilenced: false) // a Maps prompt
        let watch = makeWatch()
        var tookOver = 0
        watch.interruptionBegan(takeOver: { tookOver += 1 })
        advance(16)
        XCTAssertEqual(watch.outcome, .noMusic)
        XCTAssertEqual(tookOver, 0)
    }

    func testTheListenerActingCancelsTheWatch() async {
        let watch = makeWatch()
        var tookOver = 0
        var endings: [MusicTakeoverWatch.Outcome] = []
        watch.interruptionBegan(takeOver: { tookOver += 1 }, finished: { endings.append($0) })
        advance(5)
        watch.cancel()
        XCTAssertEqual(endings, [.cancelled])
        advance(20)
        XCTAssertEqual(tookOver, 0)
        watch.cancel()
        XCTAssertEqual(endings, [.cancelled], "a second cancel reports nothing")
    }

    func testASecondBeganRestartsTheWindow() async {
        let watch = makeWatch()
        var tookOver = 0
        watch.interruptionBegan(takeOver: { tookOver += 1 })
        advance(10)
        watch.interruptionBegan(takeOver: { tookOver += 1 })
        advance(10)
        XCTAssertEqual(tookOver, 0, "the first watch's checks are stale")
        advance(6)
        XCTAssertEqual(tookOver, 1)
    }
}

final class MusicTakeoverGateTests: XCTestCase {
    private let open = MusicTakeoverGate.Conditions(
        keepsMusicPlaying: true, alreadyMixing: false, isFriendMarginPlaying: false, isPaused: true,
        stoppedHere: false, nowPlayingInFront: false, writtenMarginOpen: false, isOnACall: false
    )

    func testMusicInTheBackgroundWithTheSwitchOnMayTakeOver() {
        XCTAssertTrue(MusicTakeoverGate.mayTakeOver(open))
        XCTAssertNil(MusicTakeoverGate.refusal(open))
    }

    /// The audit on #5762: a call's audio reads as other audio playing, so without this the item came back during it.
    func testACallStopsTheTakeover() {
        var c = open
        c.isOnACall = true
        XCTAssertEqual(MusicTakeoverGate.refusal(c), "on_a_call")
    }

    func testEachConditionTurnedTheOtherWayStopsIt() {
        let flips: [(String, (inout MusicTakeoverGate.Conditions) -> Void)] = [
            ("switch_off", { $0.keepsMusicPlaying = false }),
            ("already_mixing", { $0.alreadyMixing = true }),
            ("friend_margin", { $0.isFriendMarginPlaying = true }),
            ("not_paused", { $0.isPaused = false }),
            ("stopped_here", { $0.stoppedHere = true }),
            ("on_a_call", { $0.isOnACall = true }),
            ("written_margin", { $0.writtenMarginOpen = true }),
            ("now_playing_in_front", { $0.nowPlayingInFront = true })
        ]
        for (reason, flip) in flips {
            var c = open
            flip(&c)
            XCTAssertEqual(MusicTakeoverGate.refusal(c), reason)
            XCTAssertFalse(MusicTakeoverGate.mayTakeOver(c), reason)
        }
    }
}
