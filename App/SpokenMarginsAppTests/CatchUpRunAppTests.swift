import AVFoundation
import SessionKit
import SessionKitAudio
import SessionKitPersistence
import XCTest
@testable import SpokenMarginsApp

/// The app's wiring of a catch-up run (#4785, #5238, #5214): on an item the listener finished, a friend's reply to one of
/// the listener's own Margins plays by itself, pauses after the last reply and leaves the caught-up card. The rules are
/// host-tested in SessionKit (`ConversationCatchUpTests`, `CatchUpRunTests`, `CatchUpPlaceTests`); these tests drive the
/// real model, store, player and recordings, so a break in starting the run's session, pausing it, showing the card or
/// giving a re-listen's place back shows here.
///
/// The episode is a 30 s recording. The listener's own Margin and the friend's reply are two-second voices at 1 s.
/// Starting state 13 puts the reply at the end of the copy, or past it (#7170).
@MainActor
final class CatchUpRunAppTests: XCTestCase {
    private static let item = "real-source"
    private static let abandoned = "abandoned-session"

    // As in `MediaPlaybackInterruptionTests`: the listener has already kept the iOS voice, so no Terms sheet holds a start.
    private static let firstUseVoiceKeys = [
        "supertonicTTSMigrationV1", "supertonicVoicePendingTermsV1", "ttsMode", "ttsVoiceSelection",
        SpokenMarginsTerms.acceptanceVersionKey, SpokenMarginsTerms.acceptanceDateKey
    ]
    private var priorFirstUseVoiceDefaults: [String: Any] = [:]

    override func setUpWithError() throws {
        try super.setUpWithError()
        let defaults = UserDefaults.standard
        priorFirstUseVoiceDefaults = [:]
        for key in Self.firstUseVoiceKeys {
            priorFirstUseVoiceDefaults[key] = defaults.object(forKey: key)
            defaults.removeObject(forKey: key)
        }
        defaults.set(true, forKey: "supertonicTTSMigrationV1")
        defaults.set(AppTTSVoiceSelection.system.rawValue, forKey: "ttsVoiceSelection")
        defaults.set("systemImmediate", forKey: "ttsMode")
    }

    override func tearDownWithError() throws {
        let defaults = UserDefaults.standard
        for key in Self.firstUseVoiceKeys {
            if let value = priorFirstUseVoiceDefaults[key] {
                defaults.set(value, forKey: key)
            } else {
                defaults.removeObject(forKey: key)
            }
        }
        try super.tearDownWithError()
    }

    // MARK: - Starting states 1 to 4

    func testFinishedAt99PercentStartsANewSessionPausesAfterTheReplyAndShowsTheCard() throws {
        let setup = try makeSetup(.at99)
        defer { setup.cleanUp() }
        try runAndAssertCaughtUp(setup, sessionsAdded: 1)
    }

    /// Row 1 as the relaunch finds it: the 99% session is the loaded one when the run starts.
    func testTheLoadedSessionAt99PercentIsNotMovedByTheRun() throws {
        let setup = try makeSetup(.at99)
        defer { setup.cleanUp() }
        let relaunched = try setup.relaunch()
        defer { quiet(relaunched) }
        XCTAssertEqual(relaunched.snapshot.sessionId, setup.finishedSessionId, "the 99% session is loaded")
        try runAndAssertCaughtUp(setup, on: relaunched, sessionsAdded: 1)
    }

    func testAFinishedSessionStartsANewSessionAndStaysFinished() throws {
        let setup = try makeSetup(.finished)
        defer { setup.cleanUp() }
        try runAndAssertCaughtUp(setup, sessionsAdded: 1)
    }

    func testFinishedByTheMarkOnlyStartsASessionAndKeepsTheMark() throws {
        let setup = try makeSetup(.markedOnly)
        defer { setup.cleanUp() }
        let mark = try XCTUnwrap(setup.fixture.store.loadItemSummary(id: Self.item)?.sourceCompletedAt)
        try runAndAssertCaughtUp(setup, sessionsAdded: 1)
        XCTAssertEqual(try setup.fixture.store.loadItemSummary(id: Self.item)?.sourceCompletedAt, mark, "the mark is kept")
    }

    func testAReListenIsResumedAndNoSessionIsAdded() throws {
        let setup = try makeSetup(.finishedThenReListening)
        defer { setup.cleanUp() }
        XCTAssertTrue(setup.model.selectedItemCatchUpResumesARelisten(), "the second button is Continue")
        try runAndAssertCaughtUp(setup, sessionsAdded: 0)
        XCTAssertEqual(setup.model.snapshot.sessionId, setup.reListenSessionId, "the re-listen is the one that played")
        let owed = try XCTUnwrap(setup.model.reviewPlaces.owed(itemId: Self.item), "the re-listen's place stays owed (#5238)")
        XCTAssertEqual(owed.returnToMediaTimeMs, 12_000, accuracy: 500)
        XCTAssertNotNil(owed.heldAtMediaTimeMs, "held where the run stopped")
    }

    // MARK: - Device conditions

    func testTwoTapsStartOneRunAndOneSession() throws {
        let setup = try makeSetup(.finished)
        defer { setup.cleanUp() }
        let model = setup.model
        startRun(model)
        let conductor = try XCTUnwrap(model.marginMomentConductor)
        startRun(model)
        XCTAssertTrue(model.marginMomentConductor === conductor, "the second tap starts no second sequence")
        XCTAssertEqual(try setup.sessions().count, 2, "one session added")
        try waitForTheRunToEnd(model)
        XCTAssertEqual(try setup.sessions().count, 2)
    }

    /// Quit mid-run, over the real store: nothing finished has changed, the reply stays new and no card comes back.
    func testRelaunchingMidRunLeavesTheFinishedSessionTheReplyAndNoCard() throws {
        let setup = try makeSetup(.at99)
        defer { setup.cleanUp() }
        let before = try setup.finishedFacts()
        startRun(setup.model)
        try waitUntil("the run's first voice plays") { setup.model.marginMoment?.isPlayingMargin == true }
        XCTAssertEqual(setup.model.catchUp?.run.isRunning, true, "a catch-up run is what's cut off")
        setup.model.pause() // the app ends here: nothing runs the run's own ending

        let relaunched = try setup.relaunch()
        defer { quiet(relaunched) }
        XCTAssertNil(relaunched.catchUp, "the card is not restored")
        XCTAssertNil(relaunched.caughtUpCard)
        XCTAssertEqual(try setup.finishedFacts(), before)
        XCTAssertNil(try setup.fixture.storedRecord()?.firstHeardAt, "the reply stays new")
    }

    func testOfflineWithoutTheDownloadStartsNothingAndTheReplyStaysNew() throws {
        let setup = try makeSetup(.finished)
        defer { setup.cleanUp() }
        let model = setup.model
        let address = "https://example.invalid/episode.mp3"
        try setup.fixture.store.seed(item: Item(
            id: Self.item, title: "Real source", mediaType: "podcast", text: nil, externalReference: address,
            status: "ready", externalReferenceType: "podcast",
            media: ItemMedia(sourceType: .remoteStream, url: address, durationMs: 30_000, nativeMediaId: "source-audio")))
        model.connectivity.update(transport: .unavailable, isOffline: true)

        startRun(model)

        XCTAssertEqual(model.lastError, OfflinePlayability.episodeStartBlockedMessage(hasSavedAudio: false, isOffline: true))
        XCTAssertEqual(try setup.sessions().count, 1, "no session added")
        XCTAssertNil(model.catchUp)
        XCTAssertNil(model.marginMoment)
        XCTAssertNil(try setup.fixture.storedRecord()?.firstHeardAt, "the reply stays new")
    }

    func testAnotherPlayingItemIsPausedAndKeepsItsPlace() throws {
        let setup = try makeSetup(.finished)
        defer { setup.cleanUp() }
        let model = setup.model
        let other = try makeWAV(duration: 30)
        defer { try? FileManager.default.removeItem(at: other) }
        try setup.fixture.store.seed(item: Item(
            id: "other-source", title: "Other", mediaType: "audiobook", text: nil, externalReference: other.absoluteString,
            status: "ready", externalReferenceType: "audiobook",
            media: ItemMedia(sourceType: .nativeMediaFile, url: other.absoluteString, durationMs: 30_000, nativeMediaId: "other-audio")))
        model.startItem(id: "other-source")
        XCTAssertTrue(model.seekMedia(toMediaTimeMs: 12_000))
        try waitUntil("the other item plays") { model.snapshot.status == .playing }
        let otherSession = try XCTUnwrap(model.snapshot.sessionId)
        model.openItem(id: Self.item)

        startRun(model)
        try waitForTheRunToEnd(model)

        XCTAssertEqual(model.snapshot.itemId, Self.item, "Now names the run's item")
        XCTAssertEqual(model.snapshot.status, .paused)
        let kept = try XCTUnwrap(setup.fixture.store.loadSession(id: otherSession))
        XCTAssertEqual(try XCTUnwrap(kept.position.mediaTimeMs), 12_000, accuracy: 3_000, "its place is saved")
    }

    /// Starting state 13: a reply anchored at the end of this copy. The lead-in runs to the end; the run still ends
    /// paused with the card, and the queue doesn't move on.
    func testAReplyAtTheEndOfTheCopyStillEndsPausedWithTheCardAndUpNextWaits() throws {
        try assertARunAtTheEndKeepsUpNextWaiting(replyAtMs: 30_000)
    }

    /// The same for a reply placed past the end: the sender's copy was longer.
    func testAReplyPastTheEndOfTheCopyStillEndsPausedWithTheCardAndUpNextWaits() throws {
        try assertARunAtTheEndKeepsUpNextWaiting(replyAtMs: 31_000)
    }

    private func assertARunAtTheEndKeepsUpNextWaiting(replyAtMs: Int) throws {
        let setup = try makeSetup(.finished, replyAtMs: replyAtMs)
        defer { setup.cleanUp() }
        let model = setup.model
        let next = try makeWAV(duration: 30)
        defer { try? FileManager.default.removeItem(at: next) }
        try setup.fixture.store.seed(item: Item(
            id: "queued-source", title: "Queued", mediaType: "audiobook", text: nil, externalReference: next.absoluteString,
            status: "ready", externalReferenceType: "audiobook",
            media: ItemMedia(sourceType: .nativeMediaFile, url: next.absoluteString, durationMs: 30_000, nativeMediaId: "queued-audio")))
        try model.refreshLibraryRows(store: setup.fixture.store)
        PlayQueueController.update(model) { $0.clear(); $0.append("queued-source") }
        defer { PlayQueueController.update(model) { $0.clear() } }

        startRun(model)
        try waitForTheRunToEnd(model, timeout: 60)
        // fixed-sleep ok: time is the subject. The queue starts the next item a moment after a source finishes, and
        // nothing says it has decided not to.
        RunLoop.main.run(until: Date().addingTimeInterval(3))

        XCTAssertEqual(model.snapshot.itemId, Self.item, "Up Next didn't start")
        XCTAssertNotEqual(model.snapshot.status, .playing)
        XCTAssertNotNil(model.caughtUpCard)
        XCTAssertNotNil(try setup.fixture.storedRecord()?.firstHeardAt, "the reply played")
    }

    func testARunStoppedByAJumpLeavesNoCardForALaterReview() throws {
        let setup = try makeSetup(.finished, secondReplyAtMs: 25_000)
        defer { setup.cleanUp() }
        let model = setup.model
        startRun(model)
        try waitUntil("the run's first voice plays") { model.marginMoment?.isPlayingMargin == true }
        XCTAssertEqual(model.catchUp?.run.isRunning, true, "a catch-up run is what's stopped")
        model.endMarginMoment() // what a Timeline jump does
        XCTAssertNil(model.catchUp)

        model.reviewNewMargins(itemId: Self.item, thenContinue: false)
        XCTAssertEqual(model.marginMoment?.isReview, true)
        try waitForTheRunToEnd(model, timeout: 45)

        XCTAssertNil(model.catchUp)
        XCTAssertNil(model.caughtUpCard, "an ordinary review never ends on the caught-up card")
    }

    // MARK: - The reply window and the re-listen's place (#5238)

    func testAMarginMadeRightAfterTheReplyAnswersIt() throws {
        let setup = try makeSetup(.finished)
        defer { setup.cleanUp() }
        let model = setup.model
        startRun(model)
        try waitForTheRunToEnd(model)

        let saved = try saveASpokenMargin(setup)

        XCTAssertEqual(saved.replyTo, setup.fixture.record.replyLink(in: setup.fixture.layer))
    }

    func testStoppingTheRunEndsTheReplyWindow() throws {
        let setup = try makeSetup(.finishedThenReListening, secondReplyAtMs: 25_000)
        defer { setup.cleanUp() }
        let model = setup.model
        startRun(model)
        try waitUntil("the first reply's voice is heard") { try setup.fixture.storedRecord()?.firstHeardAt != nil }
        model.stopReviewingNewMargins() // back to the re-listen's place

        let saved = try saveASpokenMargin(setup)

        XCTAssertNil(saved.replyTo, "Stop jumped away from the reply")
    }

    func testTheNextLeadInEndsTheReplyWindow() throws {
        let setup = try makeSetup(.finished, secondReplyAtMs: 25_000)
        defer { setup.cleanUp() }
        let model = setup.model
        startRun(model)
        try waitUntil("the first reply's voice has played") {
            try setup.fixture.storedRecord()?.firstHeardAt != nil && model.marginMomentConductor?.isPlayingVoice == false
        }
        model.goToNextMargin() // the card's Next Margin: the hop to the second reply's lead-in
        try waitUntil("the run is in the second lead-in") { (model.snapshot.currentMediaTimeMs ?? 0) > 15_000 }

        let saved = try saveASpokenMargin(setup)

        XCTAssertNil(saved.replyTo, "the jump to the next reply ended the window")
    }

    func testAScrubAfterTheRunDropsTheOwedPlace() throws {
        let setup = try reListenRunToItsEnd()
        defer { setup.cleanUp() }
        let model = setup.model

        XCTAssertTrue(model.seekMedia(toMediaTimeMs: 20_000))

        XCTAssertNil(model.reviewPlaces.owed(itemId: Self.item), "the move is the listener's new place")
        model.resumePlayback()
        XCTAssertGreaterThan(model.snapshot.currentMediaTimeMs ?? 0, 19_000, "Play goes on from there")
    }

    func testACompactPlayGivesTheReListensPlaceBack() throws {
        let setup = try reListenRunToItsEnd()
        defer { setup.cleanUp() }
        let model = setup.model

        model.dispatchGate2CompactCommand(.play)

        try waitUntil("Play lands on the re-listen's place", timeout: 4) { (model.snapshot.currentMediaTimeMs ?? 0) >= 11_500 }
        XCTAssertNil(model.reviewPlaces.owed(itemId: Self.item))
    }

    func testACompactPlayThatOnlyResumesAMarginsVoiceGivesNothingBack() throws {
        let setup = try reListenRunToItsEnd()
        defer { setup.cleanUp() }
        let model = setup.model
        let own = try XCTUnwrap(model.ownMargins(itemId: Self.item).first { $0.id == "own-margin" })
        model.toggleInterjectionAudioPlayback(own)
        try waitUntil("the listener's Margin plays") { model.playingInterjectionAudioId != nil }
        model.pause()

        model.dispatchGate2CompactCommand(.play)

        XCTAssertNotNil(model.reviewPlaces.owed(itemId: Self.item), "still owed")
        XCTAssertLessThan(model.snapshot.currentMediaTimeMs ?? .max, 5_000, "the source didn't move")
    }

    func testClosingThePlayerGivesTheReListensPlaceBack() throws {
        let setup = try reListenRunToItsEnd()
        defer { setup.cleanUp() }
        let model = setup.model
        let session = try XCTUnwrap(model.snapshot.sessionId)

        model.endSession()

        XCTAssertNil(model.reviewPlaces.owed(itemId: Self.item))
        let saved = try XCTUnwrap(setup.fixture.store.loadSession(id: session))
        XCTAssertEqual(try XCTUnwrap(saved.position.mediaTimeMs), 12_000, accuracy: 1_000)
    }

    func testSavingTwoMarginsKeepsTheSourcePausedAndPlayLandsOnTheReListensPlace() throws {
        let setup = try reListenRunToItsEnd()
        defer { setup.cleanUp() }
        let model = setup.model

        _ = try saveASpokenMargin(setup)
        XCTAssertEqual(model.snapshot.status, .paused)
        _ = try saveASpokenMargin(setup, expectedCount: 3)
        XCTAssertEqual(model.snapshot.status, .paused)

        model.resumePlayback()

        try waitUntil("Play lands on the re-listen's place", timeout: 4) { (model.snapshot.currentMediaTimeMs ?? 0) >= 11_500 }
        XCTAssertNil(model.reviewPlaces.owed(itemId: Self.item))
    }

    func testARelaunchAfterTheRunGivesTheReListensPlaceBack() throws {
        let setup = try reListenRunToItsEnd()
        defer { setup.cleanUp() }

        let relaunched = try setup.relaunch()
        defer { quiet(relaunched) }

        XCTAssertEqual(relaunched.snapshot.sessionId, setup.reListenSessionId)
        XCTAssertEqual(try XCTUnwrap(relaunched.snapshot.currentMediaTimeMs), 12_000, accuracy: 1_000)
        XCTAssertNil(relaunched.reviewPlaces.owed(itemId: Self.item))
    }

    // MARK: - Set up

    private enum ListeningHistory {
        /// One session stopped at 99%.
        case at99
        /// One finished session.
        case finished
        /// Marked complete, with no session.
        case markedOnly
        /// A finished session, and a newer listen left at 40%.
        case finishedThenReListening
    }

    private struct Setup {
        let fixture: SharedMarginHearingFixture
        let finishedSessionId: String?
        let reListenSessionId: String?
        var model: Gate1AppModel { fixture.model }

        @MainActor
        func sessions() throws -> [Session] {
            try fixture.store.loadSessions(itemId: CatchUpRunAppTests.item)
        }

        /// What a run must never change on a session that was finished before it.
        @MainActor
        func finishedFacts() throws -> [String] {
            guard let id = finishedSessionId else { return [] }
            let session = try XCTUnwrap(fixture.store.loadSession(id: id))
            return ["\(session.phase)", session.status, "\(session.completedAt?.timeIntervalSince1970 ?? 0)",
                    "\(session.completionPercent)"]
        }

        /// A new model over the same store and owed places, as the next launch is.
        @MainActor
        func relaunch() throws -> Gate1AppModel {
            let relaunched = Gate1AppModel(
                audioPlaybackClient: RoutedAudioPlaybackClient(speech: NoopAudioPlaybackClient(), media: AVPlayerStreamPlaybackClient()),
                recordingClient: NoopRecordingClient(), databaseURLOverride: fixture.databaseURL)
            relaunched.reviewPlaces = ReviewReturnPlaces(defaults: fixture.reviewPlaceDefaults)
            relaunched.bootstrapLibraryIfNeeded()
            return relaunched
        }

        @MainActor
        func cleanUp() {
            model.endMarginMoment()
            model.pause()
            fixture.cleanUp()
        }
    }

    /// The finished episode as the listener holds it when a reply arrives: their own Margin, shared once, the friend's
    /// reply to it, and the item's page open.
    private func makeSetup(_ history: ListeningHistory, replyAtMs: Int = 1_000, secondReplyAtMs: Int? = nil) throws -> Setup {
        let mine = MarginPacketIdentity(packageDigest: "digest-mine", packageScopedId: "mine-1")
        let fixture = try SharedMarginHearingFixture(
            itemID: Self.item, makeWAV: makeWAV, recordingClient: NoopRecordingClient(), secondMarginAtMs: secondReplyAtMs,
            marginAtMs: replyAtMs, replyTo: MarginReplyLink.replying(to: mine, parentConversationId: nil))
        let model = fixture.model

        var finishedSessionId: String?
        var reListenSessionId: String?
        if history == .markedOnly {
            // The listener's own Margin needs a session to be read from: an abandoned one, which neither counts as
            // listening nor is resumed.
            try fixture.store.saveSession(Session(
                id: Self.abandoned, itemId: Self.item, status: "abandoned", phase: .abandoned,
                currentTargetType: .transcriptBackedMedia, currentTargetId: Self.item,
                position: Position(charOffset: 0, mediaTimeMs: 0), completionPercent: 0, playbackRate: 1))
            model.markItemCompleted(id: Self.item)
        } else {
            // A real session of this item, as the engine writes one, then set to where the listener left it.
            model.startItem(id: Self.item)
            model.pause()
            let id = try XCTUnwrap(model.snapshot.sessionId)
            model.endSession()
            var session = try XCTUnwrap(fixture.store.loadSession(id: id))
            let earlier = Date().addingTimeInterval(-3_600)
            session.createdAt = earlier
            session.updatedAt = earlier
            if history == .at99 {
                session.status = "in_progress"
                session.phase = .itemPlayback
                session.completedAt = nil
                session.completionPercent = 99
                session.position.mediaTimeMs = 29_700
            } else {
                session.status = "finished"
                session.phase = .finished
                session.completedAt = earlier
                session.completionPercent = 100
                session.position.mediaTimeMs = 30_000
            }
            try fixture.store.saveSession(session)
            finishedSessionId = id
            if history == .finishedThenReListening {
                var again = session
                again.id = "re-listen"
                again.createdAt = Date().addingTimeInterval(-600)
                again.updatedAt = again.createdAt
                again.completedAt = nil
                again.status = "in_progress"
                again.phase = .itemPlayback
                again.completionPercent = 40
                again.position.mediaTimeMs = 12_000
                try fixture.store.saveSession(again)
                reListenSessionId = again.id
            }
        }

        let own = try fixture.addOwnMargin(sessionID: finishedSessionId ?? Self.abandoned)
        try fixture.store.saveInterjection(own.recordingShare(as: mine))
        try model.refreshLibraryRows(store: fixture.store)
        model.refreshMarginRows()
        model.openItem(id: Self.item)

        XCTAssertNotNil(model.selectedItemCatchUp, "the page offers catch-up")
        return Setup(fixture: fixture, finishedSessionId: finishedSessionId, reListenSessionId: reListenSessionId)
    }

    /// What the page's big button does.
    private func startRun(_ model: Gate1AppModel) {
        model.reviewNewMargins(itemId: Self.item, thenContinue: false, catchUp: true)
    }

    private func waitForTheRunToEnd(_ model: Gate1AppModel, timeout: TimeInterval = 30) throws {
        try waitUntil("the run ends", timeout: timeout) { model.marginMoment == nil }
    }

    private func runAndAssertCaughtUp(
        _ setup: Setup, on relaunched: Gate1AppModel? = nil, sessionsAdded: Int,
        file: StaticString = #filePath, line: UInt = #line
    ) throws {
        let model = relaunched ?? setup.model
        relaunched?.openItem(id: Self.item)
        let before = try setup.finishedFacts()
        let sessionCount = try setup.sessions().count

        startRun(model)
        XCTAssertEqual(model.marginMoment?.isReview, true, "the run started", file: file, line: line)
        try waitForTheRunToEnd(model)

        XCTAssertEqual(try setup.finishedFacts(), before, "a finished session is unchanged", file: file, line: line)
        XCTAssertEqual(try setup.sessions().count, sessionCount + sessionsAdded, file: file, line: line)
        XCTAssertEqual(model.snapshot.itemId, Self.item, file: file, line: line)
        XCTAssertEqual(model.snapshot.status, .paused, "paused after the last reply", file: file, line: line)
        XCTAssertLessThan(model.snapshot.currentMediaTimeMs ?? .max, 6_000, "at the reply, not played on", file: file, line: line)
        XCTAssertEqual(model.catchUp?.run.state, .ended(stillNew: 0), file: file, line: line)
        XCTAssertNotNil(model.caughtUpCard, "the caught-up card shows", file: file, line: line)
        try waitUntil("the reply is stored as heard") { try setup.fixture.storedRecord()?.firstHeardAt != nil }
        try model.refreshLibraryRows(store: setup.fixture.store)
        let row = try XCTUnwrap(model.libraryItems.first { $0.id == Self.item }, file: file, line: line)
        XCTAssertTrue(row.isCompleted, file: file, line: line)
        XCTAssertEqual(row.sharedMargins.new, 0, "so it leaves Unfinished", file: file, line: line)
    }

    /// A run on a finished item with a re-listen at 12 s, played to its end: paused at the reply, the place owed.
    private func reListenRunToItsEnd() throws -> Setup {
        let setup = try makeSetup(.finishedThenReListening)
        startRun(setup.model)
        try waitForTheRunToEnd(setup.model)
        XCTAssertNotNil(setup.model.reviewPlaces.owed(itemId: Self.item)?.heldAtMediaTimeMs, "the place is owed")
        return setup
    }

    /// Records and saves a Margin the way the Add a Margin button does, and returns the one that is new.
    private func saveASpokenMargin(_ setup: Setup, expectedCount: Int = 2) throws -> Interjection {
        let model = setup.model
        // A save shields against an immediate second start, so the start is asked for until it takes.
        try waitUntil("the recording starts") {
            if !model.snapshot.isRecording { model.beginInterjection() }
            return model.snapshot.isRecording
        }
        model.finishInterjection()
        XCTAssertFalse(model.snapshot.isRecording)
        let all = try setup.sessions().flatMap { try setup.fixture.store.loadInterjections(sessionId: $0.id) }
        XCTAssertEqual(all.count, expectedCount, "the listener's earlier Margin and the new ones")
        return try XCTUnwrap(all.filter { $0.id != "own-margin" }.max { $0.createdAt < $1.createdAt })
    }

    private func quiet(_ model: Gate1AppModel) {
        model.endMarginMoment()
        model.pause()
    }

    private func waitUntil(_ what: String, timeout: TimeInterval = 30, _ condition: () throws -> Bool) throws {
        let deadline = Date().addingTimeInterval(timeout)
        while try !condition() {
            guard Date() < deadline else { return XCTFail("timed out waiting until \(what)") }
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
    }

    private func makeWAV(duration: TimeInterval) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "catch-up-\(UUID().uuidString).wav")
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
        let frameCount = AVAudioFrameCount(44_100 * duration)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount))
        buffer.frameLength = frameCount
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
        return url
    }
}
