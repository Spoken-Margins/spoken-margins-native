import AVFoundation
import SessionKit
import SessionKitAudio
import SessionKitPersistence
import XCTest
@testable import SpokenMarginsApp

/// Who owes the source back after a shared Margin (#997). These tests drive the real model with a
/// real source player and a real shared Margin voice, and say what the listener gets: the source
/// comes back, or it does not. They pass on the two stored booleans this slice removes and must pass
/// unchanged on `SharedMarginReturnClaim`. Row ids are those of the "Shared Margin return claim"
/// table in `docs/gate1-playback-transition-table.md`.
@MainActor
final class SharedMarginReturnAppTests: XCTestCase {
    // The AudioAdapters plan runs with the app's data removed, so the first-use voice choice is still
    // pending and startItem() would wait on the terms sheet (#599). Same setup as MediaPlaybackInterruptionTests.
    private static let firstUseVoiceKeys = [
        "supertonicTTSMigrationV1", "supertonicVoicePendingTermsV1", "ttsMode", "ttsVoiceSelection",
        SpokenMarginsTerms.acceptanceVersionKey, SpokenMarginsTerms.acceptanceDateKey
    ]
    private var priorDefaults: [String: Any] = [:]

    override func setUpWithError() throws {
        try super.setUpWithError()
        let defaults = UserDefaults.standard
        priorDefaults = [:]
        for key in Self.firstUseVoiceKeys {
            priorDefaults[key] = defaults.object(forKey: key)
            defaults.removeObject(forKey: key)
        }
        defaults.set(true, forKey: "supertonicTTSMigrationV1")
        defaults.set(AppTTSVoiceSelection.system.rawValue, forKey: "ttsVoiceSelection")
        defaults.set("systemImmediate", forKey: "ttsMode")
    }

    override func tearDownWithError() throws {
        let defaults = UserDefaults.standard
        for key in Self.firstUseVoiceKeys {
            if let value = priorDefaults[key] { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
        }
        try super.tearDownWithError()
    }

    // #6913: a reply box open while a friend's voice in a moment ends. The end tried to resume the source, which the open
    // box refuses, so it retried, gave up and showed "could not resume". Now Save or Cancel of the box plays the source.
    func testAReplyBoxOpenWhileAFriendsMomentVoiceEndsShowsNoFailureAndSavePlaysTheSource() async throws {
        let fixture = try await ReturnFixture.make(sourcePlaying: true, voiceSeconds: 3)
        defer { fixture.cleanUp() }
        let model = fixture.model
        model.playSharedMarginMoment(SharedMarginRow(interjection: fixture.record, layer: fixture.layer, itemTitle: "Real source"))
        try await fixture.waitUntil("the friend's voice plays in the moment") { model.marginMomentConductor?.isPlayingVoice == true }

        model.beginWrittenMargin()
        XCTAssertNotNil(model.writtenMarginDraft, "the box opens over the sounding voice")
        XCTAssertEqual(model.marginMomentConductor?.isPlayingVoice, true, "precondition: the voice plays on under the box")

        // The voice's end stops it and resumes in one main-actor job, so this wait is the signal.
        try await fixture.waitUntil("the friend's voice ends") { model.marginMomentConductor?.isPlayingVoice != true }
        assertTheReturnWaitsForTheBox(fixture)

        model.saveWrittenMargin(text: "An answer")
        try await fixture.waitUntil("the source plays on") { model.snapshot.status == .playing }
        XCTAssertNil(model.lastError)
    }

    // #6913, the same through your own Margin's voice, closed with Cancel.
    func testAReplyBoxOpenWhileYourOwnMarginEndsShowsNoFailureAndCancelPlaysTheSource() async throws {
        let fixture = try await ReturnFixture.make(sourcePlaying: true, withFriendRecord: false)
        defer { fixture.cleanUp() }
        let model = fixture.model
        let own = try fixture.addOwnMargin(id: "mine", atMediaTimeMs: 100, voiceSeconds: 3)
        model.toggleInterjectionAudioPlayback(own)
        XCTAssertEqual(model.snapshot.status, .paused, "precondition: your Margin paused the source")
        model.beginWrittenMargin()
        XCTAssertNotNil(model.writtenMarginDraft)

        try await fixture.waitUntil("your Margin ends") { !model.isPlayingInterjectionAudio(own) }
        assertTheReturnWaitsForTheBox(fixture)

        model.cancelWrittenMargin()
        try await fixture.waitUntil("the source plays on") { model.snapshot.status == .playing }
        XCTAssertNil(model.lastError)
    }

    private func assertTheReturnWaitsForTheBox(_ fixture: ReturnFixture, file: StaticString = #filePath, line: UInt = #line) {
        let model = fixture.model
        XCTAssertFalse(Gate1AppModel.marginReturnResume.isRetrying, "nothing tries to resume while the box is open", file: file, line: line)
        XCTAssertNil(model.lastError, "no failure is shown", file: file, line: line)
        XCTAssertNotNil(model.writtenMarginDraft, "the box stays open", file: file, line: line)
        XCTAssertEqual(model.snapshot.status, .paused, file: file, line: line)
    }

    // R01, R03: the offer paused the playing source, so dismissing it brings the source back.
    func testDismissingAPromptThatPausedThePlayingSourceResumesIt() async throws {
        let fixture = try await ReturnFixture.make(sourcePlaying: true)
        defer { fixture.cleanUp() }
        let model = fixture.model
        XCTAssertTrue(model.jumpToImportedCommentary(interjectionID: fixture.record.id))
        XCTAssertNotNil(model.pendingImportedCommentary)
        XCTAssertEqual(model.snapshot.status, .paused, "the offer paused the source")

        model.dismissPendingImportedCommentary()
        try await fixture.waitUntil("the source plays again") { model.snapshot.status == .playing }
        XCTAssertNil(model.pendingImportedCommentary)
    }

    // #3059: with auto-play off, playback reaching a shared Margin sounds a tone and the episode plays on. The card
    // waits for a tap without having paused anything, so dismissing it owes the source nothing.
    func testToneOnlyLeavesThePlayingSourcePlayingAndDismissingOwesNothing() async throws {
        let fixture = try await ReturnFixture.make(sourcePlaying: true)
        defer { fixture.cleanUp() }
        let model = fixture.model
        try await fixture.waitUntil("playback reaches the shared Margin at 1 s and offers it", timeout: 8) {
            model.pendingImportedCommentary != nil
        }
        XCTAssertEqual(model.snapshot.status, .playing, "a tone, not a stop")
        XCTAssertEqual(model.sharedMarginReturn, .none, "nothing was paused, so nothing is owed back")

        model.dismissPendingImportedCommentary()
        XCTAssertEqual(model.snapshot.status, .playing)
        // A re-offer would come from a playback tick, which runs the offer check in the job that moves the clock, so a
        // clock past the dismiss is the signal; a fixed 300 ms passed for a tick slower than that (#4313).
        let dismissedAtMs = model.snapshot.currentMediaTimeMs ?? 0
        try await fixture.waitUntil("a playback tick after the dismiss has run the offer check") {
            (model.snapshot.currentMediaTimeMs ?? 0) > dismissedAtMs
        }
        XCTAssertEqual(model.snapshot.status, .playing)
        XCTAssertNil(model.pendingImportedCommentary, "the dismissed Margin is not offered again")
    }

    // #4444 (#3059): the tone over a playing episode neither ducks nor interrupts it. `snapshot.status` can stay `.playing`
    // while the audio session changes, so this reads the session and the episode player's rate, before and after.
    private struct SessionFacts: Equatable {
        let category: AVAudioSession.Category
        let mode: AVAudioSession.Mode
        let options: AVAudioSession.CategoryOptions
        let otherAudioPlaying: Bool

        static func now() -> SessionFacts {
            let session = AVAudioSession.sharedInstance()
            return SessionFacts(category: session.category, mode: session.mode, options: session.categoryOptions,
                                otherAudioPlaying: session.isOtherAudioPlaying)
        }
    }

    /// With auto-play off and the tone sounding (a muted layer makes none), runs the episode to the Margin and checks what
    /// the tone did to the session. Every claim is an assertion.
    private func assertToneLeavesTheSessionAndTheEpisodeAlone(
        mixingWithOtherAudio: Bool, file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        let fixture = try await ReturnFixture.make(sourcePlaying: true, isMuted: false)
        defer { fixture.cleanUp() }
        let model = fixture.model
        if mixingWithOtherAudio {
            // The episode plays over another app's audio: the `.mixWithOthers` session `MixedPlaybackAudioSessionTests` sets up.
            try fixture.sourcePlayer.setMixesWithOtherAudio(true)
            XCTAssertTrue(AVAudioSession.sharedInstance().categoryOptions.contains(.mixWithOthers), file: file, line: line)
        }
        let before = SessionFacts.now()
        let rateBefore = try XCTUnwrap(fixture.sourcePlayer.currentPlayerRate(), file: file, line: line)
        // Taken first, so a runner slow enough to cross the Margin before here fails loudly instead of comparing the session with itself.
        XCTAssertNil(model.pendingImportedCommentary, "the Margin was crossed before the session was read: nothing to compare", file: file, line: line)

        try await fixture.waitUntil("playback reaches the shared Margin at 1 s and sounds its tone", timeout: 8) {
            model.pendingImportedCommentary != nil
        }
        let tone = try XCTUnwrap(model.marginVoicePlayer.cuePlayer, "the tone started (the player exists once play() returned)", file: file, line: line)
        // `play()`'s result is not kept, and the chime is 0.27 s against a 20 ms poll, so "sounding" is not asserted: the
        // player exists once `play()` returned, and the session facts below are read at the prompt, not over its length.
        XCTAssertGreaterThan(tone.duration, 0.2, "it is the chime, not an empty player", file: file, line: line)
        let after = SessionFacts.now()
        XCTAssertEqual(after, before, "the tone changed the audio session: category, mode, options or other audio", file: file, line: line)
        XCTAssertFalse(after.options.contains(.duckOthers), "the tone ducked other audio", file: file, line: line)
        XCTAssertEqual(after.options.contains(.mixWithOthers), mixingWithOtherAudio, file: file, line: line)
        XCTAssertEqual(model.snapshot.status, .playing, "a tone, not a stop", file: file, line: line)
        let rateAfter = try XCTUnwrap(fixture.sourcePlayer.currentPlayerRate(), file: file, line: line)
        XCTAssertEqual(rateAfter, rateBefore, "the tone changed the episode's player rate", file: file, line: line)
        // `currentPlayerRate()` falls back to the asked-for rate when the player is stopped, and the status can stay
        // `.playing` while the audio changes, so the proof that the tone did not stop the episode is its clock moving on.
        let clockAtTone = fixture.sourcePlayer.currentMediaTimeMs() ?? 0
        try await fixture.waitUntil("the episode's own clock moves on after the tone") {
            (fixture.sourcePlayer.currentMediaTimeMs() ?? 0) > clockAtTone + 100
        }
        XCTAssertEqual(model.sharedMarginReturn, .none, "nothing was paused, so nothing is owed back", file: file, line: line)
    }

    func testToneOverAPlayingEpisodeDoesNotTouchTheAudioSession() async throws {
        try await assertToneLeavesTheSessionAndTheEpisodeAlone(mixingWithOtherAudio: false)
    }

    func testToneOverAnEpisodeMixingWithAnotherAppLeavesThatSessionAsItWas() async throws {
        try await assertToneLeavesTheSessionAndTheEpisodeAlone(mixingWithOtherAudio: true)
    }

    // R02, R04: the source was already paused when the offer arrived, so dismissing leaves it paused.
    func testDismissingAPromptOverAnAlreadyPausedSourceLeavesItPaused() async throws {
        let fixture = try await ReturnFixture.make(sourcePlaying: true)
        defer { fixture.cleanUp() }
        let model = fixture.model
        model.pause()
        XCTAssertEqual(model.snapshot.status, .paused)
        XCTAssertTrue(model.jumpToImportedCommentary(interjectionID: fixture.record.id))
        XCTAssertNotNil(model.pendingImportedCommentary)

        model.dismissPendingImportedCommentary()
        // The dismiss decides at once; its one deferred path is the card's auto-play task, which it drops (#4313).
        XCTAssertNil(model.importedCommentaryAutoPlayTask, "no deferred card task is left to resume it")
        XCTAssertEqual(model.snapshot.status, .paused, "nothing paused it for the offer, so nothing owes it back")
    }

    // R07, R13: Listen on the offer keeps the promise, and Return keeps it exactly once.
    func testListeningToAnOfferThatPausedTheSourceBringsItBackOnceOnReturn() async throws {
        let fixture = try await ReturnFixture.make(sourcePlaying: true)
        defer { fixture.cleanUp() }
        let model = fixture.model
        XCTAssertTrue(model.jumpToImportedCommentary(interjectionID: fixture.record.id))

        model.listenToPendingImportedCommentary()
        XCTAssertNotNil(model.playingImportedCommentary)
        XCTAssertEqual(model.snapshot.status, .paused)

        model.returnToSourceFromImportedCommentary()
        try await fixture.waitUntil("the source plays again") { model.snapshot.status == .playing }
        model.pause()
        model.returnToSourceFromImportedCommentary()
        XCTAssertEqual(model.snapshot.status, .paused, "a second return cannot resume it again")
    }

    // R06: Listen from the Timeline while the source plays pauses it and owes it back.
    func testListeningWhileTheSourcePlaysBringsItBackOnReturn() async throws {
        let fixture = try await ReturnFixture.make(sourcePlaying: true)
        defer { fixture.cleanUp() }
        let model = fixture.model

        model.listenToImportedCommentary(layerID: fixture.layer.id, interjectionID: fixture.record.id)
        XCTAssertEqual(model.snapshot.status, .paused)
        model.returnToSourceFromImportedCommentary()
        try await fixture.waitUntil("the source plays again") { model.snapshot.status == .playing }
    }

    // R08: Listen over a source the listener had paused owes nothing.
    func testListeningOverAPausedSourceWithNoOfferLeavesItPausedOnReturn() async throws {
        let fixture = try await ReturnFixture.make(sourcePlaying: true)
        defer { fixture.cleanUp() }
        let model = fixture.model
        model.pause()

        model.listenToImportedCommentary(layerID: fixture.layer.id, interjectionID: fixture.record.id)
        XCTAssertNotNil(model.playingImportedCommentary)
        model.returnToSourceFromImportedCommentary()
        // Return decides at once (its first resume attempt is synchronous), and the stop drops the voice's end-of-play
        // poll, so nothing is left to resume it later; a fixed 300 ms only gave a poll that survived time to fire (#4313).
        XCTAssertNil(model.marginVoicePlayer.completionTask, "the voice's end-of-play poll is gone")
        XCTAssertEqual(model.snapshot.status, .paused)
    }

    // R09: Retry replaces a failed voice, and the promise made for the first attempt carries to the second.
    func testRetryingAFailedVoiceKeepsThePromiseToBringTheSourceBack() async throws {
        let fixture = try await ReturnFixture.make(sourcePlaying: true, voiceIsReadable: false)
        defer { fixture.cleanUp() }
        let model = fixture.model

        model.listenToImportedCommentary(layerID: fixture.layer.id, interjectionID: fixture.record.id)
        try await fixture.waitUntil("the failure shows") { model.importedCommentaryPhase.isFailed }
        model.retryImportedCommentary()
        try await fixture.waitUntil("the retry fails too") { model.importedCommentaryPhase.isFailed }
        XCTAssertEqual(model.snapshot.status, .paused)

        model.returnToSourceFromImportedCommentary()
        try await fixture.waitUntil("the source plays again") { model.snapshot.status == .playing }
    }

    // R19: today's behaviour, kept until a test says it may change. Opening another session clears the
    // card without answering the offer (G1 startNewSession, openSession, resumeSession set
    // `pendingImportedCommentary = nil`), so the offer's promise survives and a later direct Listen over the
    // paused source inherits it.
    func testAnOfferClearedWithoutAnswerStillOwesTheSourceToALaterListen() async throws {
        let fixture = try await ReturnFixture.make(sourcePlaying: true)
        defer { fixture.cleanUp() }
        let model = fixture.model
        XCTAssertTrue(model.jumpToImportedCommentary(interjectionID: fixture.record.id))
        XCTAssertEqual(model.snapshot.status, .paused)
        model.pendingImportedCommentary = nil // what the session-opening paths do

        model.listenToImportedCommentary(layerID: fixture.layer.id, interjectionID: fixture.record.id)
        model.returnToSourceFromImportedCommentary()
        try await fixture.waitUntil("the source plays again") { model.snapshot.status == .playing }
    }

    // R12, R15: stopping the voice by any route but Return owes nothing afterwards.
    func testStoppingTheVoiceDropsThePromiseToBringTheSourceBack() async throws {
        let fixture = try await ReturnFixture.make(sourcePlaying: true)
        defer { fixture.cleanUp() }
        let model = fixture.model

        model.listenToImportedCommentary(layerID: fixture.layer.id, interjectionID: fixture.record.id)
        model.stopInterjectionAudioPlayback()
        model.returnToSourceFromImportedCommentary()
        // Return decides at once (its first resume attempt is synchronous), and the stop drops the voice's end-of-play
        // poll, so nothing is left to resume it later; a fixed 300 ms only gave a poll that survived time to fire (#4313).
        XCTAssertNil(model.marginVoicePlayer.completionTask, "the voice's end-of-play poll is gone")
        XCTAssertEqual(model.snapshot.status, .paused)
    }

    // R12: stopping the voice keeps the offer's promise (the card's own answer is still owed).
    func testStoppingTheVoiceKeepsTheOffersPromise() async throws {
        let fixture = try await ReturnFixture.make(sourcePlaying: true)
        defer { fixture.cleanUp() }
        let model = fixture.model
        XCTAssertTrue(model.jumpToImportedCommentary(interjectionID: fixture.record.id))
        model.stopInterjectionAudioPlayback()
        XCTAssertNotNil(model.pendingImportedCommentary)

        model.dismissPendingImportedCommentary()
        try await fixture.waitUntil("the source plays again") { model.snapshot.status == .playing }
    }

    // #1538 (owner's call): your own Margin, played from its detail, ends and the source plays again by itself,
    // then the item's later spoken Margins follow as playback reaches them.
    func testAnOwnMarginThatPausedTheSourceBringsItBackAndLaterMarginsFollow() async throws {
        let fixture = try await ReturnFixture.make(sourcePlaying: true)
        defer { fixture.cleanUp() }
        let model = fixture.model
        let heard = try fixture.addOwnMargin(id: "own-heard", atMediaTimeMs: 100, voiceSeconds: 1)
        let later = try fixture.addOwnMargin(id: "own-later", atMediaTimeMs: 4_500, voiceSeconds: 1)
        _ = try fixture.addOwnMargin(id: "own-earlier", atMediaTimeMs: 0, voiceSeconds: 1)
        // The fixture's shared Margin sits at 1 s and would pause the source for its own offer when playback crosses
        // it after the resume. Start past it, so the only Margin ahead is the later one.
        try await fixture.seekPastTheSharedMargin()

        model.toggleInterjectionAudioPlayback(heard)
        XCTAssertEqual(model.snapshot.status, .paused, "playing your Margin from its detail pauses the source")
        XCTAssertTrue(model.isPlayingInterjectionAudio(heard))

        try await fixture.waitUntil("the Margin ends", timeout: 10) { !model.isPlayingInterjectionAudio(heard) }
        try await fixture.waitUntil("the source plays again") { model.snapshot.status == .playing }
        let moment = try XCTUnwrap(model.marginMoment, "the later Margin is waiting for playback to reach it")
        XCTAssertEqual(moment.phase, .listening)
        XCTAssertEqual(moment.unplayed.map(\.marginId), [Gate1AppModel.marginIdentity(later)],
                       "the Margin just heard and the one before the resume point never play again")

        try await fixture.waitUntil("playback reaches the later Margin and it plays", timeout: 10) { model.marginMoment?.isPlayingMargin == true }
        try await fixture.waitUntil("the source carries on after it", timeout: 10) {
            model.snapshot.status == .playing && model.marginMoment == nil
        }
    }

    // #1672 audit: only the Margin just recorded over a Margin is skipped when it ends. Another Margin of yours that
    // happens to sit within a fraction of a second of it still plays when playback reaches it.
    func testALaterOwnMarginRightNextToTheOneHeardStillFollowsIt() async throws {
        let fixture = try await ReturnFixture.make(sourcePlaying: true)
        defer { fixture.cleanUp() }
        let model = fixture.model
        let heard = try fixture.addOwnMargin(id: "own-heard", atMediaTimeMs: 4_400, voiceSeconds: 1)
        let neighbour = try fixture.addOwnMargin(id: "own-neighbour", atMediaTimeMs: 4_500, voiceSeconds: 1)
        try await fixture.seekPastTheSharedMargin()

        model.toggleInterjectionAudioPlayback(heard)
        try await fixture.waitUntil("the Margin ends", timeout: 10) { !model.isPlayingInterjectionAudio(heard) }
        try await fixture.waitUntil("the source plays again") { model.snapshot.status == .playing }
        let moment = try XCTUnwrap(model.marginMoment, "the neighbouring Margin is waiting for playback to reach it")
        XCTAssertEqual(moment.unplayed.map(\.marginId), [Gate1AppModel.marginIdentity(neighbour)])
    }

    // #1538: moving from one of your Margins to another while the first plays keeps the promise to bring the source back.
    func testSwitchingFromOneOwnMarginToAnotherStillBringsTheSourceBackWhenTheSecondEnds() async throws {
        let fixture = try await ReturnFixture.make(sourcePlaying: true)
        defer { fixture.cleanUp() }
        let model = fixture.model
        let first = try fixture.addOwnMargin(id: "own-first", atMediaTimeMs: 100, voiceSeconds: 5)
        let second = try fixture.addOwnMargin(id: "own-second", atMediaTimeMs: 150, voiceSeconds: 1)

        model.toggleInterjectionAudioPlayback(first)
        XCTAssertEqual(model.snapshot.status, .paused)
        model.toggleInterjectionAudioPlayback(second)
        XCTAssertFalse(model.isPlayingInterjectionAudio(first))
        XCTAssertTrue(model.isPlayingInterjectionAudio(second))

        try await fixture.waitUntil("the second Margin ends", timeout: 10) { !model.isPlayingInterjectionAudio(second) }
        try await fixture.waitUntil("the source plays again") { model.snapshot.status == .playing }
    }

    // #1538: the listener had paused the source themselves, so a Margin that ends owes it nothing.
    func testAnOwnMarginPlayedOverAPausedSourceLeavesItPausedWhenItEnds() async throws {
        let fixture = try await ReturnFixture.make(sourcePlaying: true)
        defer { fixture.cleanUp() }
        let model = fixture.model
        let heard = try fixture.addOwnMargin(id: "own-heard", atMediaTimeMs: 100, voiceSeconds: 1)
        model.pause()
        XCTAssertEqual(model.snapshot.status, .paused)

        model.toggleInterjectionAudioPlayback(heard)
        try await fixture.waitUntil("the Margin ends", timeout: 10) { !model.isPlayingInterjectionAudio(heard) }
        // The end handler stops the voice and decides the resume in one main-actor job, so the wait above is the signal;
        // a fixed 400 ms after it added nothing (#4313).
        XCTAssertEqual(model.snapshot.status, .paused)
        XCTAssertNil(model.marginMoment)
    }

    // #1538: stopping your Margin yourself is not it ending, so the source stays where the listener left it.
    func testStoppingAnOwnMarginYourselfLeavesTheSourcePaused() async throws {
        let fixture = try await ReturnFixture.make(sourcePlaying: true)
        defer { fixture.cleanUp() }
        let model = fixture.model
        let heard = try fixture.addOwnMargin(id: "own-heard", atMediaTimeMs: 100, voiceSeconds: 5)

        model.toggleInterjectionAudioPlayback(heard)
        XCTAssertEqual(model.snapshot.status, .paused)
        let poll = try XCTUnwrap(model.marginVoicePlayer.completionTask, "the end-of-voice poll is running")
        model.toggleInterjectionAudioPlayback(heard)
        XCTAssertFalse(model.isPlayingInterjectionAudio(heard))
        // Only the poll could call the Margin ended and resume the source, and a cancelled poll returns without doing so;
        // the stop cancels it at once. A fixed 600 ms could never have caught a live poll with a 5 s voice (#4313).
        XCTAssertTrue(poll.isCancelled, "the stop cancelled the poll, so no end can resume the source later")
        XCTAssertEqual(model.snapshot.status, .paused)
        XCTAssertNil(model.marginMoment)
    }

    // #1538 audit: the listener resumed the source over their Margin (Lock Screen, headphones) and then paused it
    // again, so the Margin ending must not start it.
    func testASourceTheListenerResumedAndPausedOverAnOwnMarginStaysPausedWhenItEnds() async throws {
        let fixture = try await ReturnFixture.make(sourcePlaying: true)
        defer { fixture.cleanUp() }
        let model = fixture.model
        let heard = try fixture.addOwnMargin(id: "own-heard", atMediaTimeMs: 100, voiceSeconds: 2)

        model.toggleInterjectionAudioPlayback(heard)
        XCTAssertEqual(model.snapshot.status, .paused)
        model.resumePlayback()
        XCTAssertTrue(model.snapshot.status.isPlaybackActive)
        model.pause()
        XCTAssertEqual(model.snapshot.status, .paused)

        try await fixture.waitUntil("the Margin ends", timeout: 10) { !model.isPlayingInterjectionAudio(heard) }
        // The end handler stops the voice and decides the resume in one main-actor job, so the wait above is the signal;
        // a fixed 400 ms after it added nothing (#4313).
        XCTAssertEqual(model.snapshot.status, .paused)
        XCTAssertNil(model.marginMoment)
    }

    // #1538 audit: a sleep timer that runs out while the Margin plays is the end of listening, so the Margin
    // ending must not start the source with no timer left.
    func testASleepTimerThatRunsOutDuringAnOwnMarginLeavesTheSourcePausedWhenItEnds() async throws {
        let fixture = try await ReturnFixture.make(sourcePlaying: true)
        defer { fixture.cleanUp() }
        let model = fixture.model
        let heard = try fixture.addOwnMargin(id: "own-heard", atMediaTimeMs: 100, voiceSeconds: 2)

        model.armSleepTimer(.minutes15)
        defer { model.cancelSleepTimer() }
        guard case .armed(_, let deadline?, _) = model.sleepTimerState else {
            return XCTFail("Expected armed sleep timer")
        }
        model.toggleInterjectionAudioPlayback(heard)
        XCTAssertEqual(model.snapshot.status, .paused)
        model.reconcileSleepTimer(now: deadline.addingTimeInterval(1))
        XCTAssertEqual(model.sleepTimerState, .inactive)

        try await fixture.waitUntil("the Margin ends", timeout: 10) { !model.isPlayingInterjectionAudio(heard) }
        // The end handler stops the voice and decides the resume in one main-actor job, so the wait above is the signal;
        // a fixed 400 ms after it added nothing (#4313).
        XCTAssertEqual(model.snapshot.status, .paused)
    }

    // Audit 2026-12-18: the same end of listening during a friend's Margin. The voice paused the source, so the timer had
    // nothing to pause, and the voice's end used to start the episode again with no timer left.
    func testASleepTimerThatRunsOutDuringAFriendsMarginLeavesTheSourcePausedWhenItEnds() async throws {
        let fixture = try await ReturnFixture.make(sourcePlaying: true)
        defer { fixture.cleanUp() }
        let model = fixture.model

        model.armSleepTimer(.minutes15)
        defer { model.cancelSleepTimer() }
        guard case .armed(_, let deadline?, _) = model.sleepTimerState else {
            return XCTFail("Expected armed sleep timer")
        }
        model.listenToImportedCommentary(layerID: fixture.layer.id, interjectionID: fixture.record.id)
        XCTAssertEqual(model.snapshot.status, .paused)
        model.reconcileSleepTimer(now: deadline.addingTimeInterval(1))
        XCTAssertEqual(model.sleepTimerState, .inactive)

        model.marginVoiceSharedPlaybackEnded() // what the voice player calls at the voice's natural end
        XCTAssertNil(model.playingImportedCommentary)
        XCTAssertEqual(model.snapshot.status, .paused, "the return runs at once in the end handler, so this is its result")
    }

    // Audit of #6394 on a3f6137: the listener paused a friend's Margin at bedtime and the timer ran out with nothing to
    // pause. The next morning's Play resumes the voice, and when it ends the episode plays on, as before the timer.
    func testAfterASleepTimerEndsPlayOnAPausedFriendsMarginBringsTheSourceBackWhenItEnds() async throws {
        let fixture = try await ReturnFixture.make(sourcePlaying: true)
        defer { fixture.cleanUp() }
        let model = fixture.model

        model.armSleepTimer(.minutes15)
        defer { model.cancelSleepTimer() }
        guard case .armed(_, let deadline?, _) = model.sleepTimerState else {
            return XCTFail("Expected armed sleep timer")
        }
        model.listenToImportedCommentary(layerID: fixture.layer.id, interjectionID: fixture.record.id)
        model.setImportedCommentaryPaused(true)
        model.reconcileSleepTimer(now: deadline.addingTimeInterval(1))
        XCTAssertFalse(model.sourceMayReturnAfterSleepTimer, "the timer ran out over the paused voice")

        model.resumePlayback() // the listener's Play, in the app or on the Lock Screen
        XCTAssertTrue(model.sourceMayReturnAfterSleepTimer, "the listener's Play ends the hold")
        model.marginVoiceSharedPlaybackEnded()
        try await fixture.waitUntil("the source plays again") { model.snapshot.status.isPlaybackActive }
    }

    // Audit 2026-12-18: a Margin moment or a review brings the source back through `resumePlayback(returningFromMargin:)`
    // (the conductor's source callback). After the timer ends that return is refused; once the listener plays the source
    // again, a later Margin's return works as before.
    func testAfterASleepTimerEndsAMarginReturnWaitsForTheListenerToPlay() async throws {
        let fixture = try await ReturnFixture.make(sourcePlaying: true)
        defer { fixture.cleanUp() }
        let model = fixture.model

        model.armSleepTimer(.minutes15)
        defer { model.cancelSleepTimer() }
        guard case .armed(_, let deadline?, _) = model.sleepTimerState else {
            return XCTFail("Expected armed sleep timer")
        }
        model.reconcileSleepTimer(now: deadline.addingTimeInterval(1))
        XCTAssertEqual(model.snapshot.status, .paused)

        model.resumePlayback(returningFromMargin: true)
        XCTAssertEqual(model.snapshot.status, .paused, "a moment's voice ending after the timer ran out does not start the source")

        model.resumePlayback()
        try await fixture.waitUntil("the listener's Play starts the source") { model.snapshot.status.isPlaybackActive }
        model.listenToImportedCommentary(layerID: fixture.layer.id, interjectionID: fixture.record.id)
        XCTAssertEqual(model.snapshot.status, .paused)
        model.marginVoiceSharedPlaybackEnded()
        try await fixture.waitUntil("a later Margin brings the source back") { model.snapshot.status.isPlaybackActive }
    }

    // #6391: a card that paused the source before the timer ran out, auto-played after it, carries on what was under
    // way, so its end leaves the source paused.
    func testAfterASleepTimerEndsACardsAutoPlayLeavesTheSourcePaused() async throws {
        try await runCardAfterSleepTimer(byListener: false, expectSourcePlays: false)
    }

    // #6391: the listener's own Listen on that card is a new start, so the voice's end brings the source back.
    func testAfterASleepTimerEndsTheListenersListenOnTheCardBringsTheSourceBack() async throws {
        try await runCardAfterSleepTimer(byListener: true, expectSourcePlays: true)
    }

    private func runCardAfterSleepTimer(byListener: Bool, expectSourcePlays: Bool) async throws {
        let fixture = try await ReturnFixture.make(sourcePlaying: true)
        defer { fixture.cleanUp() }
        let model = fixture.model

        model.armSleepTimer(.minutes15)
        defer { model.cancelSleepTimer() }
        guard case .armed(_, let deadline?, _) = model.sleepTimerState else {
            return XCTFail("Expected armed sleep timer")
        }
        XCTAssertTrue(model.jumpToImportedCommentary(interjectionID: fixture.record.id))
        XCTAssertEqual(model.snapshot.status, .paused, "the offer paused the source")
        model.reconcileSleepTimer(now: deadline.addingTimeInterval(1))
        XCTAssertEqual(model.sleepTimerState, .inactive)

        model.listenToPendingImportedCommentary(byListener: byListener)
        XCTAssertNotNil(model.playingImportedCommentary)
        model.marginVoiceSharedPlaybackEnded()
        if expectSourcePlays {
            try await fixture.waitUntil("the source plays again") { model.snapshot.status.isPlaybackActive }
        } else {
            XCTAssertEqual(model.snapshot.status, .paused, "the return runs at once in the end handler, so this is its result")
        }
    }

    // #6391: the listener tapping their own Margin the next morning is a new start; the sleep timer's hold is over.
    func testAfterASleepTimerEndsTheListenersOwnMarginTapEndsTheHold() async throws {
        let fixture = try await ReturnFixture.make(sourcePlaying: true)
        defer { fixture.cleanUp() }
        let model = fixture.model
        let heard = try fixture.addOwnMargin(id: "own-morning", atMediaTimeMs: 100, voiceSeconds: 1)

        model.armSleepTimer(.minutes15)
        defer { model.cancelSleepTimer() }
        guard case .armed(_, let deadline?, _) = model.sleepTimerState else {
            return XCTFail("Expected armed sleep timer")
        }
        model.reconcileSleepTimer(now: deadline.addingTimeInterval(1))
        XCTAssertFalse(model.sourceMayReturnAfterSleepTimer)

        model.toggleInterjectionAudioPlayback(heard)
        XCTAssertTrue(model.sourceMayReturnAfterSleepTimer)
        model.stopInterjectionAudioPlayback()
    }

    // #6391: Return to Source on a friend's Margin is the listener asking for the episode, so it is never held.
    func testAfterASleepTimerEndsReturnToSourceStillBringsTheSourceBack() async throws {
        let fixture = try await ReturnFixture.make(sourcePlaying: true)
        defer { fixture.cleanUp() }
        let model = fixture.model

        model.armSleepTimer(.minutes15)
        defer { model.cancelSleepTimer() }
        guard case .armed(_, let deadline?, _) = model.sleepTimerState else {
            return XCTFail("Expected armed sleep timer")
        }
        model.listenToImportedCommentary(layerID: fixture.layer.id, interjectionID: fixture.record.id)
        model.reconcileSleepTimer(now: deadline.addingTimeInterval(1))
        XCTAssertFalse(model.sourceMayReturnAfterSleepTimer)

        model.returnToSourceFromImportedCommentary()
        try await fixture.waitUntil("Return to Source plays the episode") { model.snapshot.status.isPlaybackActive }
    }

    // #1538: an article has no media clock for later Margins to wait on, so the source resumes and nothing more starts.
    func testAnOwnMarginOnAnArticleBringsTheSourceBackWithoutAMarginMoment() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "margin-return-article-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let db = root.appending(path: "library.sqlite")
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient(), databaseURLOverride: db)
        model.resetAndSeed()
        defer { model.stopInterjectionAudioPlayback(); model.pause() }
        model.startItem(id: "item-pill")
        let sessionID = try XCTUnwrap(model.snapshot.sessionId, "terms gate: \(model.diagnostics["termsGate"] ?? "none"), \(model.statusMessage)")
        XCTAssertEqual(model.snapshot.status, .playing)
        let voice = root.appending(path: "own.wav")
        try FileManager.default.moveItem(at: try ReturnFixture.makeWAV(duration: 1), to: voice)
        let own = Interjection(
            id: "own-article", itemId: "item-pill", sessionId: sessionID,
            targetType: .item, targetId: "item-pill", createdAt: Date(), roughPercent: 3,
            anchor: Anchor(anchorType: .text, startChar: 10, endChar: 20, anchorBefore: "Before", anchorAfter: "After"),
            audioPath: voice.path, audioStatus: "recorded", transcriptionStatus: "complete",
            transcript: nil, cleanedTranscript: nil, displayText: "My Margin", status: "active"
        )
        try SQLiteSessionStore(path: db.path).saveInterjection(own)

        model.toggleInterjectionAudioPlayback(own)
        XCTAssertEqual(model.snapshot.status, .paused)
        XCTAssertTrue(model.isPlayingInterjectionAudio(own))
        let deadline = Date().addingTimeInterval(10)
        while model.isPlayingInterjectionAudio(own), Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertFalse(model.isPlayingInterjectionAudio(own), "the Margin reached its end")
        XCTAssertEqual(model.snapshot.status, .playing, "the article is playing again by itself")
        XCTAssertNil(model.marginMoment)
    }
}

@MainActor
struct ReturnFixture {
    let model: Gate1AppModel
    let layer: ImportedCommentaryLayer
    let record: ImportedCommentaryInterjection
    /// The real source player, so a test can read what is sounding, not only what the model reports.
    let sourcePlayer: AVPlayerStreamPlaybackClient
    private let root: URL
    private let files: [URL]
    /// The listening speed an earlier test left in `UserDefaults`, put back by `cleanUp()`.
    private let leftoverMediaRate: Any?

    /// Every fixture listens at 1×, the app's own default. The speed is one app-wide setting that also paces a friend's
    /// voice, so a speed an earlier test left behind changed how long "heard" took: the readings passed in the whole
    /// suite and timed out when their class ran alone (#6879).
    ///
    /// `writtenWords` makes the friend's Margin a written one (no recording, #3365); `unplaced` makes its layer a podcast
    /// still waiting for its placement pass, so the Margin has only the sender's time (#3059).
    /// `isMuted: false` lets the friend's Margin sound its tone; the default keeps it silent, as these tests always had it (#4444).
    /// `senderReadAloud: false` is a written Margin its sender asked not to be read aloud (#3427).
    /// `withFriendRecord: false` leaves the friend's Margin out of the store and the item, for a test about the listener's own
    /// Margins alone (#4938): clearing `sharedMarginRows` is not enough, because `refreshMarginRows()` reloads it from the store.
    static func make(sourcePlaying: Bool, voiceIsReadable: Bool = true, writtenWords: String? = nil, unplaced: Bool = false, isMuted: Bool = true, senderReadAloud: Bool? = nil, withFriendRecord: Bool = true, voiceSeconds: Int = 30,
        friendMarginAtMs: Int = 1_000,
        recordingClient: RecordingClient? = nil, microphonePermissionRequest: (() async -> Bool)? = nil) async throws -> ReturnFixture {
        let root = FileManager.default.temporaryDirectory.appending(path: "margin-return-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let sourceURL = try makeWAV(duration: 30)
        let voiceURL = try makeWAV(duration: TimeInterval(voiceSeconds))
        if !voiceIsReadable { try Data("not audio".utf8).write(to: voiceURL) }
        let db = root.appending(path: "library.sqlite")
        let leftoverMediaRate = UserDefaults.standard.object(forKey: "mediaPlaybackRate")
        UserDefaults.standard.removeObject(forKey: "mediaPlaybackRate") // before the model, which reads it as it is made
        let sourcePlayer = AVPlayerStreamPlaybackClient()
        let routed = RoutedAudioPlaybackClient(speech: NoopAudioPlaybackClient(), media: sourcePlayer)
        // `recordingClient` lets a test record a Margin over the friend's voice (#6777); with `microphonePermissionRequest`
        // too, the tap waits on that answer, so a test can switch to writing before the recording starts.
        let model = Gate1AppModel(audioPlaybackClient: routed, recordingClient: recordingClient,
            microphonePermissionRequest: microphonePermissionRequest, databaseURLOverride: db)
        model.resetAndSeed()
        let store = try SQLiteSessionStore(path: db.path)
        let itemID = "real-source"
        try store.seed(item: Item(id: itemID, title: "Real source", mediaType: "audiobook", text: nil,
            externalReference: sourceURL.absoluteString, status: "ready", externalReferenceType: "audiobook",
            media: ItemMedia(sourceType: .nativeMediaFile, url: sourceURL.absoluteString, durationMs: 30_000, nativeMediaId: "source-audio")))
        model.startItem(id: itemID)
        if sourcePlaying {
            try await pollUntil { (sourcePlayer.currentMediaTimeMs() ?? 0) >= 200 }
            XCTAssertGreaterThan(sourcePlayer.currentMediaTimeMs() ?? 0, 100, "the source is playing before the test starts")
            // The player's clock running is not the model's `.playing`: the model confirms the start on a later tick (#3332).
            try await pollUntil { model.snapshot.status == .playing }
            XCTAssertEqual(model.snapshot.status, .playing, "the model reports the source playing before the test starts")
        }
        let layer = ImportedCommentaryLayer(id: "received", itemId: itemID, packageDigest: "digest", packageId: "package",
            itemIdentity: SharedItemIdentity(itemType: unplaced ? .podcast : .other, title: "Source"),
            displayLabel: "Reviewer", importedAt: Date(), sourceResolutionStatus: .resolved,
            isEnabled: true, isMuted: isMuted, revealMode: .companion)
        let record = ImportedCommentaryInterjection(id: "note", layerId: layer.id, packageScopedId: "note", createdAt: Date(),
            anchorEvidence: PortableAnchorEvidence(anchorType: .media, mediaTimeMs: unplaced ? friendMarginAtMs : nil),
            approvedTranscript: writtenWords ?? "Reviewed words",
            audioPath: writtenWords == nil ? voiceURL.path : nil, audioDurationMs: writtenWords == nil ? voiceSeconds * 1_000 : nil,
            resolution: unplaced
                ? ImportedAnchorResolution(evidenceClass: .unresolved, localMediaTimeMs: nil, confidence: 0)
                : ImportedAnchorResolution(evidenceClass: .acousticVerified, localMediaTimeMs: friendMarginAtMs, confidence: 1),
            senderReadAloud: senderReadAloud) // the sender's choice, when a test is about a Margin the sender asked not to be read (#4934)
        // In the store, not only on the model: pause, seek and every transport call refresh the selected item
        // from the store, which would otherwise empty its Margins and make Listen and jump find nothing.
        if withFriendRecord {
            _ = try store.importCommentaryLayer(layer, interjections: [record])
            model.selectedItem.importedCommentaryLayers = [layer]
            model.selectedItem.importedCommentaryInterjections = [layer.id: [record]]
        }
        return ReturnFixture(model: model, layer: layer, record: record, sourcePlayer: sourcePlayer, root: root, files: [sourceURL, voiceURL],
            leftoverMediaRate: leftoverMediaRate)
    }

    /// One of your own spoken Margins on the source's current session, with a short voice and its place in the source.
    func addOwnMargin(id: String, atMediaTimeMs mediaTimeMs: Int, voiceSeconds: TimeInterval) throws -> Interjection {
        let voice = root.appending(path: "\(id).wav")
        try FileManager.default.moveItem(at: try Self.makeWAV(duration: voiceSeconds), to: voice)
        let own = Interjection(
            id: id, itemId: "real-source", sessionId: try XCTUnwrap(model.snapshot.sessionId),
            targetType: .item, targetId: "real-source", createdAt: Date(), roughPercent: 3,
            anchor: Anchor(anchorType: .transcript, startChar: 0, endChar: 0, anchorBefore: "", anchorAfter: "", mediaTimeMs: mediaTimeMs),
            audioPath: voice.path, audioStatus: "recorded", transcriptionStatus: "complete",
            transcript: nil, cleanedTranscript: nil, displayText: "My Margin", status: "active"
        )
        try SQLiteSessionStore(path: root.appending(path: "library.sqlite").path).saveInterjection(own)
        return own
    }

    /// One of your own written Margins on the source's current session, at its place in the source, saved to the store (#4938). No
    /// recording: a typed note, a Siri note or a Lock Screen Mark.
    @discardableResult
    func addOwnWrittenMargin(id: String, atMediaTimeMs mediaTimeMs: Int, words: String) throws -> Interjection {
        let note = Interjection(
            id: id, itemId: "real-source", sessionId: try XCTUnwrap(model.snapshot.sessionId),
            targetType: .item, targetId: "real-source", createdAt: Date(), roughPercent: 3,
            anchor: Anchor(anchorType: .transcript, startChar: 0, endChar: 0, anchorBefore: "", anchorAfter: "", mediaTimeMs: mediaTimeMs),
            audioPath: nil, audioStatus: "none", transcriptionStatus: "complete",
            transcript: words, cleanedTranscript: nil, displayText: words, status: "active", captureKind: .written
        )
        try SQLiteSessionStore(path: root.appending(path: "library.sqlite").path).saveInterjection(note)
        return note
    }

    /// Seeks the playing source to 1.5 s, past the shared Margin at 1 s, and waits until it is playing there. The seek
    /// reports its target time at once while the player is still `.starting` (#3332: asserting `.playing` on the time
    /// alone failed on hosted runners), so the status is part of the wait, not an assertion made after it.
    func seekPastTheSharedMargin() async throws {
        model.seekMedia(toMediaTimeMs: 1_500)
        try await waitUntil("the source is playing past the shared Margin") {
            model.snapshot.status == .playing && (model.snapshot.currentMediaTimeMs ?? 0) >= 1_400
        }
        XCTAssertEqual(model.snapshot.status, .playing)
    }

    /// The deadline is a ceiling, not an estimate (docs/testing.md): a friend's voice counts as heard only after 5 s of
    /// it (#5701), so a 5 s deadline could not be met at 1× (#6879).
    func waitUntil(_ what: String, timeout: TimeInterval = 30, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else { return XCTFail("timed out waiting until \(what)") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    /// The written Margin's reading, as the app names it.
    var writtenReading: WrittenMarginReading? {
        WrittenMarginReadings.reading(for: ImportedCommentaryPrompt(layer: layer, interjection: record, index: 1, count: 1))
    }

    /// Puts a short real audio file where the reading's render would, without the iPhone voice, so a test can follow
    /// what the app does with a reading. With `ready`, the reader has also looked at it, as after a finished render.
    func seedReading(ready: Bool) async throws {
        let reading = try XCTUnwrap(writtenReading)
        let target = WrittenMarginReader.shared.fileURL(for: reading)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.moveItem(at: try Self.makeWAV(duration: 30), to: target)
        guard ready else { return }
        _ = WrittenMarginReader.shared.start(["seed": reading])
        await WrittenMarginReader.shared.waitUntilSettled([reading], upTo: 10)
        XCTAssertTrue(WrittenMarginReader.shared.isReady(reading), "the reader found the seeded reading (reader now: \(WrittenMarginReader.shared.activity))")
    }

    /// The reader is one lane for the whole test process, so a test that leaves a render behind makes the next test's
    /// reading wait behind it (#3423: a seeded reading timed out at 10 s). Call this from the test class's `tearDown`: it
    /// waits, without a delay of its own, for the readings someone is waiting on, and fails the test that left the reader
    /// busy, not the one after it. It starts no render.
    static func expectSharedReaderIdle(file: StaticString = #filePath, line: UInt = #line) async {
        let activity = await WrittenMarginReader.shared.settle(upTo: 5)
        XCTAssertTrue(activity.isIdle, "this test left the shared written-Margin reader busy (\(activity)), so the next reading would wait behind it", file: file, line: line)
    }

    func cleanUp() {
        // The reading's file goes only once the reader has no render of it queued or running. Removed earlier, a render
        // that was about to look for the file finds none and starts a real speech render, which can block the one lane.
        if let reading = writtenReading {
            let file = WrittenMarginReader.shared.fileURL(for: reading)
            WrittenMarginReader.shared.whenSettled(reading) {
                try? FileManager.default.removeItem(at: file)
                WrittenMarginReader.shared.forget(reading)
            }
        }
        model.stopInterjectionAudioPlayback()
        model.pendingImportedCommentary = nil
        model.pause()
        UserDefaults.standard.set(leftoverMediaRate, forKey: "mediaPlaybackRate") // nil removes it
        for url in files + [root] { try? FileManager.default.removeItem(at: url) }
    }

    static func makeWAV(duration: TimeInterval) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "margin-return-\(UUID().uuidString).wav")
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
        let frames = AVAudioFrameCount(44_100 * duration)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
        return url
    }
}
