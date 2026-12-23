import AVFoundation
import SessionKit
import SessionKitAudio
import XCTest
@testable import SpokenMarginsApp

/// #3365: a tap on a friend's written Margin takes the voice path, with its reading as the audio. These tests drive the
/// real model, a real source player and a real file where the reading would be rendered; the iPhone voice itself is
/// `WrittenMarginReadingRuntimeTests`. Each reading's words are its own, so one test's file is never another's.
@MainActor
final class WrittenMarginTapAppTests: XCTestCase {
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

    /// Each test leaves the shared written-Margin reader idle, so a leak fails the test that made it (#3423).
    override func tearDown() async throws {
        await ReturnFixture.expectSharedReaderIdle()
        try await super.tearDown()
    }

    override func tearDownWithError() throws {
        let defaults = UserDefaults.standard
        for key in Self.firstUseVoiceKeys {
            if let value = priorDefaults[key] { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
        }
        try super.tearDownWithError()
    }

    /// The `margin.tap` lines the model has recorded, as `origin/outcome/reason` (#4447).
    private func tapLines(_ model: Gate1AppModel) -> [String] {
        model.playbackEventRecording.events.filter { $0.kind == "margin.tap" }.map {
            [$0.fields["origin"], $0.fields["outcome"], $0.fields["reason"]].compactMap { $0 }.joined(separator: "/")
        }
    }

    private func uniqueWords() -> String { "Lovely harbour \(UUID().uuidString)" }

    /// True while "Skip to the Margins" is holding for the fixture's item. With no entries `holdReview` starts nothing: it
    /// answers from the hold that is running, else finds no reading to wait for (#4313).
    private func reviewIsHeld(_ model: Gate1AppModel) -> Bool {
        WrittenMarginReadings.holdReview(itemId: "real-source", thenContinue: true, entries: [], model: model)
    }

    // A reading that is ready plays at once, as a voice Margin does: the source pauses, the card says the iPhone's voice
    // is reading the friend's words (never "speaking"), and the episode comes back when it ends.
    func testATapOnAWrittenMarginWhoseReadingIsReadyPlaysItLikeAVoiceAndBringsTheEpisodeBack() async throws {
        let fixture = try await ReturnFixture.make(sourcePlaying: true, writtenWords: uniqueWords())
        defer { fixture.cleanUp() }
        let model = fixture.model
        try await fixture.seedReading(ready: true)
        XCTAssertTrue(model.jumpToImportedCommentary(interjectionID: fixture.record.id))

        model.listenToPendingImportedCommentary()
        XCTAssertNotNil(model.playingImportedCommentary, "it plays at once, with no wait")
        XCTAssertEqual(model.snapshot.status, .paused, "the episode waits for the reading")
        // The card says "loading" until the voice's first health check (about 0.2 s); then it says whose words are read.
        try await fixture.waitUntil("the card says the iPhone's voice is reading") { model.pinnedMarginCard?.stage == .reading }
        XCTAssertTrue(model.pinnedMarginCard?.detail.contains("Your phone's voice is reading Reviewer's words.") == true, "\(String(describing: model.pinnedMarginCard?.detail))")

        model.returnToSourceFromImportedCommentary()
        try await fixture.waitUntil("the episode plays again after the reading") { model.snapshot.status == .playing }
    }

    // #6157: on Build 39 the owner heard a friend's Margin at the end of an item and had no way to answer it. Writing
    // while it plays now opens the written Margin as a reply to it, where it refused with "Return to the source".
    func testWritingWhileAFriendsMarginPlaysOpensAReplyToIt() async throws {
        let fixture = try await ReturnFixture.make(sourcePlaying: true, writtenWords: uniqueWords())
        defer { fixture.cleanUp() }
        let model = fixture.model
        try await fixture.seedReading(ready: true)
        XCTAssertTrue(model.jumpToImportedCommentary(interjectionID: fixture.record.id))
        model.listenToPendingImportedCommentary()
        let playing = try XCTUnwrap(model.playingImportedCommentary, "the friend's Margin plays")
        let expected = try XCTUnwrap(MarginReplyDraft(parent: playing.interjection, in: playing.layer)).link

        model.beginWrittenMargin()

        let draft = try XCTUnwrap(model.writtenMarginDraft, "the written Margin opens: \(String(describing: model.lastError))")
        XCTAssertEqual(draft.reply?.link, expected, "it answers the friend's Margin")
        XCTAssertNil(model.playingImportedCommentary, "the friend's voice stops for the writing")
        model.cancelWrittenMargin()
    }

    // #6414: Siri's Add Margin while a friend's Margin plays answers her at her place, and her voice plays on after the
    // save; the app's screen stays where it was. Before the fix the intent took the pencil's Reply path, which stopped her
    // voice and set the screen to the player. Removing `playOnVoiceHeldForWriting` from the save
    // leaves her paused, and fails the "plays on" asserts.
    func testSiriAddMarginWhileAFriendsMarginPlaysAnswersHerAndHerVoicePlaysOn() async throws {
        let fixture = try await ReturnFixture.make(sourcePlaying: true, writtenWords: uniqueWords())
        defer { fixture.cleanUp() }
        let model = fixture.model
        try await fixture.seedReading(ready: true)
        XCTAssertTrue(model.jumpToImportedCommentary(interjectionID: fixture.record.id))
        model.listenToPendingImportedCommentary()
        let playing = try XCTUnwrap(model.playingImportedCommentary, "the friend's Margin plays")
        XCTAssertFalse(model.importedCommentaryIsPaused, "her voice is sounding before Siri")
        let expected = try XCTUnwrap(MarginReplyDraft(parent: playing.interjection, in: playing.layer)).link
        model.screen = .home // anywhere but the player, so a move to it shows
        let sessionId = try XCTUnwrap(model.snapshot.sessionId)

        _ = try AddMarginShortcutAction.addWrittenMargin(text: "Siri words for #6414", to: model)

        XCTAssertEqual(model.playingImportedCommentary?.id, playing.id, "her Margin is still the one up: \(String(describing: model.lastError))")
        XCTAssertFalse(model.importedCommentaryIsPaused, "her voice plays on after the save")
        XCTAssertNil(model.heldMarginVoice, "nothing is left held")
        XCTAssertNil(model.marginCapture.voiceHeldForWriting, "nor kept for later")
        XCTAssertEqual(model.screen, .home, "a hands-free Margin does not move the app's screen")
        XCTAssertNil(model.writtenMarginDraft, "the draft closed with the save")
        let saved = try XCTUnwrap(model.store).loadInterjections(sessionId: sessionId).filter { $0.captureKind == .written }
        XCTAssertEqual(saved.map(\.replyTo), [expected], "the one written Margin answers her")
        model.stopImportedCommentaryPlayback(resumeSource: false) // the shared reader ends idle (tearDown)
    }

    // #3907: while a friend's written Margin is read, the episode is paused and silent (never "ducked"), and the audio
    // session lowers only other apps' audio, and only when the listener mixes with other audio and asked for it to be
    // lowered. Two asserts, one reading: the real source player's clock and the session options iOS would act on. Whether
    // another app audibly gets quieter is iOS's to do from those options, and is not asserted here.
    func testWhileAWrittenMarginIsReadTheEpisodeIsPausedAndOnlyOtherAppsAreLowered() async throws {
        for (mixes, lowers) in [(false, false), (false, true), (true, false), (true, true)] {
            let label = "mixes \(mixes), lowers \(lowers)"
            let fixture = try await ReturnFixture.make(sourcePlaying: true, writtenWords: uniqueWords())
            defer { fixture.cleanUp() }
            let model = fixture.model
            model.mixesWithOtherAudio = mixes
            model.lowersBackgroundAudio = lowers
            try await fixture.seedReading(ready: true)
            // Listen while the episode is still playing, so the pause is the listen path's own, not a jump's.
            model.listenToImportedCommentary(layerID: fixture.layer.id, interjectionID: fixture.record.id)
            XCTAssertNotNil(model.playingImportedCommentary, "the reading plays: \(label)")
            XCTAssertEqual(model.snapshot.status, .paused, "the episode is paused, not playing underneath: \(label)")
            // Silent, not quieter: the real source player's clock stands still while the reading plays. The model's
            // snapshot stops ticking once paused, so it is the player that is read.
            let pausedAtMs = fixture.sourcePlayer.currentMediaTimeMs() ?? 0
            try await Task.sleep(for: .milliseconds(400))
            let laterMs = fixture.sourcePlayer.currentMediaTimeMs() ?? 0
            XCTAssertEqual(laterMs, pausedAtMs, accuracy: 50, "the episode's own player is not advancing: \(label)")
            XCTAssertNotNil(model.playingImportedCommentary, "the reading is still going: \(label)")

            let session = AVAudioSession.sharedInstance()
            XCTAssertEqual(session.category, .playback, label)
            XCTAssertEqual(session.mode, .spokenAudio, label)
            XCTAssertEqual(session.categoryOptions.contains(.mixWithOthers), mixes, "other apps are mixed with only when the listener mixes: \(label)")
            XCTAssertEqual(session.categoryOptions.contains(.duckOthers), mixes && lowers, "other apps are lowered only when asked: \(label)")

            model.stopImportedCommentaryPlayback(resumeSource: false)
        }
    }

    // A friend's Margin on a podcast that hasn't been placed yet has only the sender's time. Listening needs no place
    // in the listener's copy: the reading plays and nothing is reported as failed.
    func testAWrittenMarginOnAnUnplacedLayerPlaysWithoutALocalTime() async throws {
        let fixture = try await ReturnFixture.make(sourcePlaying: true, writtenWords: uniqueWords(), unplaced: true)
        defer { fixture.cleanUp() }
        let model = fixture.model
        try await fixture.seedReading(ready: true)

        model.listenToImportedCommentary(layerID: fixture.layer.id, interjectionID: fixture.record.id)
        XCTAssertNotNil(model.playingImportedCommentary)
        XCTAssertEqual(model.snapshot.status, .paused)
        XCTAssertNil(model.lastError, "no failure line: the sender's time is enough to listen")
    }

    // The reading is not ready on the tap: it waits (with the existing line), then plays from the same path once it is.
    func testATapBeforeTheReadingIsReadyWaitsThenPlays() async throws {
        let fixture = try await ReturnFixture.make(sourcePlaying: true, writtenWords: uniqueWords())
        defer { fixture.cleanUp() }
        let model = fixture.model
        try await fixture.seedReading(ready: false) // on disk, not yet looked at: the reader still has to find it
        XCTAssertTrue(model.jumpToImportedCommentary(interjectionID: fixture.record.id))

        model.listenToPendingImportedCommentary()
        XCTAssertNil(model.playingImportedCommentary, "nothing plays before the reading is ready")
        try await fixture.waitUntil("the reading plays once it is ready") { model.playingImportedCommentary != nil }
        try await fixture.waitUntil("the card says the iPhone's voice is reading") { model.pinnedMarginCard?.stage == .reading }
    }

    // A tone-only card expires after a few seconds. Tapping Listen on a reading that isn't ready must stop that expiry,
    // or the card runs out during the wait and the listener gets silence with no line.
    func testTappingListenOnAReadingNotReadyStopsTheCardsExpiry() async throws {
        let fixture = try await ReturnFixture.make(sourcePlaying: true, writtenWords: uniqueWords())
        defer { fixture.cleanUp() }
        let model = fixture.model
        try await fixture.seedReading(ready: false)
        XCTAssertTrue(model.jumpToImportedCommentary(interjectionID: fixture.record.id))
        let expiry = Task { @MainActor in
            try? await Task.sleep(for: .seconds(30))
            model.dismissPendingImportedCommentary()
        }
        model.importedCommentaryAutoPlayTask = expiry
        defer { expiry.cancel() }

        model.listenToPendingImportedCommentary()
        XCTAssertTrue(expiry.isCancelled, "the card's expiry no longer runs once Listen is tapped")
        XCTAssertNil(model.importedCommentaryAutoPlayTask)
    }

    // "Hear only the Margins" holds for readings that aren't ready, but only while the listener does nothing else:
    // anything they do (here, pausing the episode) means the review never starts from the hold.
    func testAReviewHoldEndsWhenTheListenerDoesSomethingElse() async throws {
        let fixture = try await ReturnFixture.make(sourcePlaying: true, writtenWords: uniqueWords())
        defer { fixture.cleanUp() }
        let model = fixture.model
        try await fixture.seedReading(ready: false)

        model.reviewNewMargins(itemId: "real-source", thenContinue: true)
        XCTAssertNil(model.marginMoment, "the review waits for its readings")
        XCTAssertTrue(reviewIsHeld(model), "the review is holding for its reading")
        model.pause()
        // Wait for the reading to be ready, as the tap tests above do: a fixed sleep passes whenever the reading is
        // slower than it is (#3714). Only then is "the review did not start" something the hold could have got wrong.
        // A hold that ends cancels a render nobody else waits on, so the reading is made ready by the reader looking at the
        // seeded file itself, as `seedReading(ready: true)` does, rather than by hoping the hold's render got there first.
        let reading = try XCTUnwrap(fixture.writtenReading)
        _ = WrittenMarginReader.shared.start(["seed": reading])
        await WrittenMarginReader.shared.waitUntilSettled([reading], upTo: 10)
        XCTAssertTrue(WrittenMarginReader.shared.isReady(reading), "the reader found the seeded reading")
        // The hold's task starts the review, if it does, before it lets go of the hold, so once the hold is gone the
        // decision is made; a fixed 500 ms passed for a hold slower than that (#4313).
        try await fixture.waitUntil("the hold has ended", timeout: 10) { !reviewIsHeld(model) }
        XCTAssertNil(model.marginMomentConductor, "nothing was started when the hold ended")
        XCTAssertNil(model.marginMoment, "the listener moved on, so the review does not start by itself")
    }

    // The same hold, left alone, starts the review once the reading is ready.
    func testAReviewHoldStartsTheReviewWhenNothingElseHappens() async throws {
        let fixture = try await ReturnFixture.make(sourcePlaying: true, writtenWords: uniqueWords())
        defer { fixture.cleanUp() }
        let model = fixture.model
        try await fixture.seedReading(ready: false)

        model.reviewNewMargins(itemId: "real-source", thenContinue: true)
        try await fixture.waitUntil("the review starts", timeout: 10) { model.marginMoment != nil }
    }

    // Dismissing the card ends the wait: when the reading arrives, nothing plays.
    func testAWaitIsAbandonedWhenThePromptIsDismissed() async throws {
        let fixture = try await ReturnFixture.make(sourcePlaying: true, writtenWords: uniqueWords())
        defer { fixture.cleanUp() }
        let model = fixture.model
        try await fixture.seedReading(ready: false)
        XCTAssertTrue(model.jumpToImportedCommentary(interjectionID: fixture.record.id))

        model.listenToPendingImportedCommentary()
        model.dismissPendingImportedCommentary()
        let reading = try XCTUnwrap(fixture.writtenReading)
        try await fixture.waitUntil("the reading is ready, with nobody waiting for it") { WrittenMarginReader.shared.isReady(reading) }
        // fixed-sleep ok: the tap's wait is a private task (WrittenMarginReadings.tapWaits) that resumes a hop after the
        // reader answers, and nothing shows it has run; this is that hop's margin, not a guess at render time (#4313).
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertNil(model.playingImportedCommentary, "a dismissed card plays nothing when its reading arrives")
        XCTAssertNil(model.marginMoment)
        XCTAssertNil(model.pendingImportedCommentary)
        XCTAssertEqual(tapLines(model), [], "a card's wait is not a tap on a Margin's play button: a dismissed one leaves no margin.tap line (#4447)")
    }

    // Leaving the item's screen ends a tap's wait: when the reading arrives, nothing plays (the wiring behind `.onDisappear`).
    func testLeavingTheItemScreenEndsATapsWait() async throws {
        let fixture = try await ReturnFixture.make(sourcePlaying: true, writtenWords: uniqueWords())
        defer { fixture.cleanUp() }
        let model = fixture.model
        try await fixture.seedReading(ready: false)
        XCTAssertTrue(model.jumpToImportedCommentary(interjectionID: fixture.record.id))

        model.listenToPendingImportedCommentary()
        WrittenMarginReadings.leftItemScreen(try XCTUnwrap(fixture.layer.itemId))
        let reading = try XCTUnwrap(fixture.writtenReading)
        try await fixture.waitUntil("the reading is ready, with nobody waiting for it") { WrittenMarginReader.shared.isReady(reading) }
        // fixed-sleep ok: the tap's wait is a private task (WrittenMarginReadings.tapWaits) that resumes a hop after the
        // reader answers, and nothing shows it has run; this is that hop's margin, not a guess at render time (#4313).
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertNil(model.playingImportedCommentary, "the listener had left: nothing plays")
        XCTAssertEqual(tapLines(model), [], "a card's wait cancelled by leaving the item leaves no margin.tap line, only a play button's tap does (#4447)")
    }

    // The same for a review's hold: it never starts the review after the listener leaves the screen.
    func testLeavingTheItemScreenEndsAReviewsHold() async throws {
        let fixture = try await ReturnFixture.make(sourcePlaying: true, writtenWords: uniqueWords())
        defer { fixture.cleanUp() }
        let model = fixture.model
        try await fixture.seedReading(ready: false)

        model.reviewNewMargins(itemId: "real-source", thenContinue: true)
        XCTAssertNil(model.marginMoment, "the review waits for its readings")
        XCTAssertTrue(reviewIsHeld(model), "the review is holding for its reading")
        WrittenMarginReadings.leftItemScreen("real-source")
        // Wait for the reading to be ready, as the tap tests above do: a fixed sleep passes whenever the reading is
        // slower than it is (#3714). Only then is "the review did not start" something the hold could have got wrong.
        // A hold that ends cancels a render nobody else waits on, so the reading is made ready by the reader looking at the
        // seeded file itself, as `seedReading(ready: true)` does, rather than by hoping the hold's render got there first.
        let reading = try XCTUnwrap(fixture.writtenReading)
        _ = WrittenMarginReader.shared.start(["seed": reading])
        await WrittenMarginReader.shared.waitUntilSettled([reading], upTo: 10)
        XCTAssertTrue(WrittenMarginReader.shared.isReady(reading), "the reader found the seeded reading")
        // The hold's task starts the review, if it does, before it lets go of the hold, so once the hold is gone the
        // decision is made; a fixed 500 ms passed for a hold slower than that (#4313).
        try await fixture.waitUntil("the hold has ended", timeout: 10) { !reviewIsHeld(model) }
        XCTAssertNil(model.marginMomentConductor, "nothing was started when the hold ended")
        XCTAssertNil(model.marginMoment, "the listener left, so the review does not start by itself")
    }

    // A reading that cannot be played (here a file that isn't audio, as a failed or cleared render leaves) is a warning,
    // not a hearing: nothing plays and the Margin stays new.
    func testAWrittenMarginWhoseReadingFailsStaysNewAndPlaysNothing() async throws {
        let fixture = try await ReturnFixture.make(sourcePlaying: true, writtenWords: uniqueWords())
        defer { fixture.cleanUp() }
        let model = fixture.model
        let reading = try XCTUnwrap(fixture.writtenReading)
        let target = WrittenMarginReader.shared.fileURL(for: reading)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not audio".utf8).write(to: target)
        _ = WrittenMarginReader.shared.start(["seed": reading])
        await WrittenMarginReader.shared.waitUntilSettled([reading], upTo: 10)
        XCTAssertTrue(model.jumpToImportedCommentary(interjectionID: fixture.record.id))

        model.listenToPendingImportedCommentary()
        try await fixture.waitUntil("the failure is reported") { model.importedCommentaryPhase.isFailed }
        XCTAssertEqual(model.selectedItem.importedCommentaryInterjections[fixture.layer.id]?.first?.isNewToListener, true, "not marked heard")
    }

    // Permanent delete removes the item's readings; trash and Undo leave them. The files are the reader's, so this is the
    // wiring: `permanentlyDeleteItem` reaches `removeReadings`, the trash path does not.
    func testOnlyAPermanentDeleteRemovesAnItemsReadings() async throws {
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        model.resetAndSeed()
        let reading = WrittenMarginReading(intro: "Cole wrote:", text: uniqueWords(), itemId: "item-pill")
        let file = WrittenMarginReader.shared.fileURL(for: reading)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("a friend's words".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }

        model.moveItemToTrash(id: "item-pill")
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), "trash leaves the reading")
        model.undoLastTrash()
        await model.settleLibraryReload()
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), "and so does Undo")

        model.moveItemToTrash(id: "item-pill")
        model.permanentlyDeleteItem(id: "item-pill")
        try await pollUntil { !FileManager.default.fileExists(atPath: file.path) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "a permanent delete removes it")
    }
}
