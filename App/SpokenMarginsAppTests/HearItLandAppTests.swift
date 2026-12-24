import AVFoundation
import XCTest
import SessionKit
import SessionKitAudio
@testable import SpokenMarginsApp

/// #4713 (the visible PR) and #4715: after a new listener saves a spoken Margin the app plays it back in place, then the
/// speech-recognition card shows. Each test records a Margin on the seeded item through the real model, with a recorder that
/// hands back a real, playable file so the saved Margin has a voice to play. They run on `main-t3`, not per PR.
///
/// The voice must decode (#5488). The item plays on under the moment and the model's progress ticker fires every half
/// second; a Margin saved near the start of the item has almost no run-up, so a tick can reach its voice while a test is
/// still looking at the lead-in. With an unreadable file the conductor then gives the voice up at once, which ends the
/// playback and lets the speech card out. A long silent voice just plays on until the test ends it, as a real one would.
@MainActor
final class HearItLandAppTests: XCTestCase {
    private var priorOnboardingSteps: Any?
    private var priorTermsVersion: Any?
    private var priorTermsDate: Any?
    private var root: URL!
    private var originalOutcomeCue: MarginOutcomeCuePlaying!
    private var originalSpeech: SpeechAskController!
    private var speechDefaultsSuite: String!
    /// Every model a test built, so `tearDown` can wait for the work each one left running (#6144).
    private var models: [Gate1AppModel] = []
    /// The newest model's recorder, for a test that changes what the save gets back.
    private var recorder: FileRecordingClient!
    private let savedNews = "Margin saved. Transcription is continuing in the background."

    private final class SilentOutcomeCue: MarginOutcomeCuePlaying {
        func play(_ cue: MarginOutcomeCue) -> String { "skipped:test" }
        func stop() {}
    }

    private final class SilentReadyCue: MarginReadyCuePlaying {
        func playReadyCue() -> String { "skipped:test" }
    }

    /// Takes in audio and hands back a file that exists, so the saved Margin's voice resolves.
    private final class FileRecordingClient: RecordingClient {
        var fileURL: URL
        var integrity: FinalizedRecordingIntegrity?
        init(fileURL: URL) { self.fileURL = fileURL }
        func beginRecording() throws {}
        func finishRecording(audioRef: String?) throws -> String { fileURL.path }
        func finalizedRecordingIntegrity() -> FinalizedRecordingIntegrity? { integrity }
        func cancelRecording() throws {}
        func captureReading() -> RecordingCaptureReading? { RecordingCaptureReading(recorderRunning: true, capturedMs: 5_000) }
    }

    override func setUpWithError() throws {
        try super.setUpWithError()
        priorOnboardingSteps = UserDefaults.standard.object(forKey: Gate1AppModel.onboardingStepsKey)
        priorTermsVersion = UserDefaults.standard.object(forKey: SpokenMarginsTerms.acceptanceVersionKey)
        priorTermsDate = UserDefaults.standard.object(forKey: SpokenMarginsTerms.acceptanceDateKey)
        SpokenMarginsTerms.recordAcceptance()
        originalOutcomeCue = MarginOutcomeCuePlayer.shared
        MarginOutcomeCuePlayer.shared = SilentOutcomeCue()
        root = FileManager.default.temporaryDirectory.appending(path: "hear-it-land-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        HearItLandState.shared.reset()
        // Each test gets its own speech controller: undecided iOS answer, no earlier answer, no armed card, its own defaults.
        // The shared one carries whatever an earlier save in this process left on it.
        originalSpeech = SpeechAskController.shared
        speechDefaultsSuite = "HearItLandAppTests-\(UUID().uuidString)"
        SpeechAskController.shared = SpeechAskController(
            defaults: UserDefaults(suiteName: speechDefaultsSuite)!, access: { .notDetermined }, isSuppressed: { false },
            askSystem: {})
    }

    /// A save's transcription, and the source window after it, run on past the test's last line. Unit tests keep iOS's
    /// speech prompt closed (#5398), so each fails with `speech_recognition_not_yet_asked` and reports to whichever
    /// `SpeechAskController.shared` is installed when it lands (`noteTranscriptionWaitsForAnswer` → `marginIsWaiting`, or
    /// `noteSourceWindowHeld`). Landing in the next test's fresh controller before that test's own save, it armed the card
    /// with no playback to wait for, so the card was already up when the next test looked (#6144: three first-run failures
    /// of `testASecondSave…`, each straight after `testACancelled…`, the class's shortest test). Wait here, with this test's
    /// controller still installed, until that work has landed; the report is made in the same main-actor turn that marks
    /// the job finished. The wait and the hand-back are one teardown, so no ordering of XCTest's teardowns can undo it.
    override func tearDown() async throws {
        for model in models {
            try await pollUntil { model.speechAskWorkHasLanded }
            XCTAssertTrue(model.speechAskWorkHasLanded, "a save's transcription still runs after the test: \(model.transcriptionWorkInFlight)")
        }
        models = []
        HearItLandState.shared.reset()
        SpeechAskController.shared = originalSpeech
        UserDefaults.standard.removePersistentDomain(forName: speechDefaultsSuite)
        MarginOutcomeCuePlayer.shared = originalOutcomeCue
        try? FileManager.default.removeItem(at: root)
        let restored: [(Any?, String)] = [
            (priorOnboardingSteps, Gate1AppModel.onboardingStepsKey),
            (priorTermsVersion, SpokenMarginsTerms.acceptanceVersionKey),
            (priorTermsDate, SpokenMarginsTerms.acceptanceDateKey),
        ]
        for (value, key) in restored {
            if let value { UserDefaults.standard.set(value, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
        }
        try await super.tearDown()
    }

    /// A fresh-install model with the seeded item open and a spoken Margin recording on it. `sourcePaused` pauses the
    /// source first, as a listener who taps Add a Margin while paused does.
    private func recordingModel(sourcePaused: Bool = false, heardFirstMargin: Bool = false) throws -> Gate1AppModel {
        let voice = try silentVoice()
        recorder = FileRecordingClient(fileURL: voice)
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient(), recordingClient: recorder)
        models.append(model)
        model.captureWatcher = MarginCaptureWatcher(autoPoll: false, readyCue: SilentReadyCue())
        model.resetAndSeed()
        model.resetOnboardingProgressForTesting()
        if heardFirstMargin { model.markOnboardingSteps([.heardFirstMargin]) }
        model.startItem(id: "item-pill")
        if sourcePaused { model.pause() }
        model.beginInterjection()
        XCTAssertTrue(model.snapshot.isRecording, "precondition: the Margin is recording")
        return model
    }

    /// Thirty seconds of silence that AVAudioPlayer can open and play, far longer than any test here runs.
    private func silentVoice() throws -> URL {
        let url = root.appending(path: "margin-\(UUID().uuidString).wav")
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 8_000, channels: 1))
        let frames = AVAudioFrameCount(8_000 * 30)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        if let samples = buffer.floatChannelData?[0] { samples.update(repeating: 0, count: Int(frames)) } // silence, not leftovers
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
        return url
    }

    /// Saves the recording and waits for the playback's start, which reads the Margins off the main thread.
    private func finish(_ model: Gate1AppModel) async {
        model.finishInterjection()
        XCTAssertFalse(model.snapshot.isRecording, "precondition: the Margin saved")
        await HearItLandState.shared.pendingStart?.value
    }

    /// Which input refused the playback, as the save wrote it (#5398), for the failure message.
    private func skipped(_ model: Gate1AppModel) -> String { model.diagnostics["hearItLandSkipped"] ?? "nothing recorded" }

    /// A voice the moment could not play, which ends its playback early, for the failure message (#5488).
    private func voiceUnavailable(_ model: Gate1AppModel) -> String { model.diagnostics["marginMoment.voiceUnavailable"] ?? "none" }

    // MARK: the Design's four

    /// A first spoken save on a playing source starts the Margin's own moment with the five-second lead-in, the source plays
    /// on under it, and when the voice ends the card's line goes and the event "first Margin heard" is recorded.
    func testHearItLandPlaysAndResumes() async throws {
        let model = try recordingModel()
        defer { model.endMarginMoment(); model.pause() }
        await finish(model)

        let moment = try XCTUnwrap(model.marginMoment, "the saved Margin plays back in place; skipped for: \(skipped(model))")
        XCTAssertEqual(model.diagnostics["hearItLand"], "playBack")
        XCTAssertEqual(moment.unplayed, [moment.target], "only the new Margin: nothing keeps the card after the voice")
        XCTAssertLessThanOrEqual(moment.startMediaTimeMs, moment.target.mediaTimeMs, "the run-up starts before the Margin's place")
        XCTAssertEqual(model.hearItLandRun(forMomentTarget: moment.target.marginId), .hearItLand)
        XCTAssertTrue(model.snapshot.status.isPlaybackActive, "the source plays on (#1538)")
        XCTAssertFalse(model.isOnboardingStepComplete(.heardFirstMargin), "not heard until the voice ends")

        model.marginMomentVoiceEnded(moment.target, itemId: moment.itemId, reachedEnd: true)

        XCTAssertEqual(model.hearItLandRun(forMomentTarget: moment.target.marginId), .moment, "the lead-in line goes with the voice")
        XCTAssertNotNil(HearItLandState.shared.aftermath.playbackEndedAt)
        // Whose Margin it was is read off the main thread (#2256, 15e5ddec), so the event lands a moment after the voice
        // ends. Wait for it; the deadline is only a ceiling.
        try await pollUntil { model.isOnboardingStepComplete(.heardFirstMargin) }
        XCTAssertTrue(model.isOnboardingStepComplete(.heardFirstMargin), "the playback reaching its end is the event (#4711)")
    }

    /// "Save & resume" asks the source to play, so a spoken first save from a paused source plays back too (Default 2).
    func testPausedSpokenSavePlaysBack() async throws {
        let model = try recordingModel(sourcePaused: true)
        defer { model.endMarginMoment(); model.pause() }
        await finish(model)

        XCTAssertNotNil(model.marginMoment, "skipped for: \(skipped(model))")
        XCTAssertEqual(model.diagnostics["hearItLand"], "playBack")
    }

    /// An upgrade marks "first Margin heard" done (#4711), so a returning listener never gets the playback.
    func testReturningNeverPlaysBack() async throws {
        let model = try recordingModel(heardFirstMargin: true)
        defer { model.endMarginMoment(); model.pause() }
        await finish(model)

        XCTAssertNil(model.marginMoment)
        XCTAssertNil(model.diagnostics["hearItLand"])
        XCTAssertNil(HearItLandState.shared.aftermath.playbackEndedAt)
    }

    /// A Margin saved over a held voice (#1672) leaves that voice to play on, so it gets no playback. Setting up a held
    /// voice needs the voice players, so this drives the model's decision and its save-end call with the held flag on.
    func testHeldVoiceGetsNoPlayback() async throws {
        let model = try recordingModel()
        defer { model.endMarginMoment(); model.pause() }
        await finish(model)
        model.endMarginMoment()
        HearItLandState.shared.reset()

        XCTAssertFalse(model.hearItLandWillPlayBack(hadSavedMarginBefore: false, heldVoice: true, saved: nil))
        XCTAssertTrue(model.hearItLandWillPlayBack(hadSavedMarginBefore: false, heldVoice: false, saved: nil), "the same save without a held voice does; skipped for: \(skipped(model))")
        model.hearItLandAfterSpokenSave(willPlayBack: false, saved: nil)
        XCTAssertNil(model.marginMoment, "no playback starts over a held voice")
    }

    // MARK: the save banner (#6812)

    /// The playback and its card say the Margin was saved, so no banner covers them, before or after the voice starts.
    func testAPlaybackShowsNoSuccessBanner() async throws {
        let model = try recordingModel()
        defer { model.endMarginMoment(); model.pause() }
        await finish(model)
        let moment = try XCTUnwrap(model.marginMoment, "skipped for: \(skipped(model))")

        XCTAssertNotEqual(model.feedbackEvent?.message, savedNews)
        XCTAssertEqual(model.statusMessage, savedNews, "the status line and Diagnostics keep it")

        model.marginMomentConductor?.onVoiceHeard?(moment.target.marginId)
        model.endMarginMoment()

        XCTAssertNotEqual(model.feedbackEvent?.message, savedNews, "the listener heard it, so leaving says nothing")
    }

    func testALaterSaveKeepsTheBanner() async throws {
        let model = try recordingModel(heardFirstMargin: true)
        defer { model.endMarginMoment(); model.pause() }
        await finish(model)

        XCTAssertEqual(model.feedbackEvent?.message, savedNews)
    }

    func testASaveWarningStillShowsWithAPlayback() async throws {
        let model = try recordingModel()
        recorder.integrity = FinalizedRecordingIntegrity(reportedMs: 5_000, fileMs: nil)
        defer { model.endMarginMoment(); model.pause() }
        await finish(model)

        XCTAssertNotNil(model.marginMoment, "skipped for: \(skipped(model))")
        XCTAssertEqual(model.feedbackEvent?.kind, .warning)
        XCTAssertEqual(model.feedbackEvent?.message, "Margin saved, but its recording could not be checked. Please play it back.")
    }

    /// The save expects a playback, then finds no recording to play.
    func testAPlaybackThatCannotStartSaysTheMarginWasSaved() async throws {
        let model = try recordingModel()
        recorder.fileURL = root.appending(path: "not-written.wav")
        defer { model.endMarginMoment(); model.pause() }
        await finish(model)

        XCTAssertNil(model.marginMoment)
        XCTAssertEqual(model.diagnostics["hearItLand"], "playBackFailedToStart")
        XCTAssertEqual(model.feedbackEvent?.message, savedNews)
    }

    /// Cut during the lead-in, before the voice: the listener has not heard the Margin, so the banner says it was saved.
    func testAPlaybackCutBeforeItsVoiceSaysTheMarginWasSaved() async throws {
        let model = try recordingModel()
        defer { model.endMarginMoment(); model.pause() }
        await finish(model)
        _ = try XCTUnwrap(model.marginMoment, "skipped for: \(skipped(model))")

        model.endMarginMoment()

        XCTAssertEqual(model.feedbackEvent?.message, savedNews)
    }

    /// The Test Desk's path: the voice has only just started when the listener plays another item.
    func testAnotherItemJustAfterTheVoiceStartsSaysTheMarginWasSaved() async throws {
        let model = try recordingModel()
        defer { model.endMarginMoment(); model.pause() }
        await finish(model)
        let moment = try XCTUnwrap(model.marginMoment, "skipped for: \(skipped(model))")
        model.marginMomentConductor?.onVoiceStarted?(moment.target.marginId)

        try startAnotherItem(model)

        XCTAssertEqual(model.feedbackEvent?.message, savedNews)
    }

    func testAnotherItemDuringTheLeadInSaysTheMarginWasSaved() async throws {
        let model = try recordingModel()
        defer { model.endMarginMoment(); model.pause() }
        await finish(model)
        _ = try XCTUnwrap(model.marginMoment, "skipped for: \(skipped(model))")

        try startAnotherItem(model)

        XCTAssertEqual(model.feedbackEvent?.message, savedNews)
    }

    private func startAnotherItem(_ model: Gate1AppModel) throws {
        let other = Item(id: "item-other", title: "Another article", mediaType: "article",
                         text: "One sentence. Two sentences.", externalReference: nil, status: "ready")
        try XCTUnwrap(model.store).saveItem(other)
        model.openLibrary()
        model.startItem(id: other.id)
        model.tickPlaybackProgress() // a resumed item ends the moment on the next tick
        XCTAssertEqual(model.snapshot.itemId, other.id, "precondition: the other item plays")
        XCTAssertNil(model.marginMoment)
    }

    /// #3793: the held banner must not wipe this Margin's own transcription failure when the playback is cut.
    func testACutPlaybackLeavesTheMarginsTranscriptionRetryUp() async throws {
        let model = try recordingModel()
        defer { model.endMarginMoment(); model.pause() }
        await finish(model)
        _ = try XCTUnwrap(model.marginMoment, "skipped for: \(skipped(model))")
        let sessionId = try XCTUnwrap(model.snapshot.sessionId)
        model.feedbackEvent = transcriptionFailure(sessionId: sessionId)

        model.endMarginMoment()

        XCTAssertNotNil(model.feedbackEvent?.retry)
    }

    /// #3793: an earlier Margin's Retry goes when the next save lands, as the success banner used to cover it.
    func testASaveWithAPlaybackTakesDownAnEarlierTranscriptionRetry() async throws {
        let model = try recordingModel()
        defer { model.endMarginMoment(); model.pause() }
        model.feedbackEvent = transcriptionFailure(sessionId: "earlier")
        await finish(model)

        XCTAssertNil(model.feedbackEvent?.retry)
    }

    private func transcriptionFailure(sessionId: String) -> UserFeedbackEvent {
        UserFeedbackEvent(
            kind: .error, message: "That Margin couldn't be transcribed.",
            retry: .init(key: "transcription") {},
            origin: FeedbackOrigin(itemId: "item-pill", sessionId: sessionId, work: .marginTranscription))
    }

    // MARK: the playback, then the ask

    /// A save while the speech card is owed: the playback runs first, and the card shows when its voice ends. It runs on a
    /// controller of its own, so no earlier save in the process can have armed or answered it.
    func testSaveWhileTheSpeechCardIsOwedPlaysBackThenShowsTheCard() async throws {
        let speech = SpeechAskController.shared
        XCTAssertNil(speech.cardSurface, "precondition: a fresh controller has no card")
        XCTAssertEqual(speech.ask.answer, .unanswered, "precondition: a fresh controller has no answer")
        let model = try recordingModel()
        defer { model.endMarginMoment(); model.pause() }
        await finish(model)

        let moment = try XCTUnwrap(model.marginMoment, "the playback runs first; skipped for: \(skipped(model))")
        XCTAssertNil(speech.cardSurface, "the card waits for the playback; voice unavailable: \(voiceUnavailable(model))")
        XCTAssertTrue(speech.isOutstanding, "but it is owed")

        model.marginMomentVoiceEnded(moment.target, itemId: moment.itemId, reachedEnd: true)

        XCTAssertEqual(speech.cardSurface, .now, "then the card shows")
    }

    /// A second save during the lead-in replaces the first playback. The first is cut short without telling the speech ask,
    /// so the card stays away until the second playback's voice ends, and is let out once.
    func testASecondSaveDuringTheLeadInLetsTheCardOutOnlyAtTheSecondPlaybacksEnd() async throws {
        let speech = SpeechAskController.shared
        let model = try recordingModel()
        defer { model.endMarginMoment(); model.pause() }
        await finish(model)
        _ = try XCTUnwrap(model.marginMoment, "the first playback runs")
        let sessionId = try XCTUnwrap(model.snapshot.sessionId)
        let saved = try XCTUnwrap(try model.store?.loadInterjections(sessionId: sessionId).last)

        model.hearItLandAfterSpokenSave(willPlayBack: true, saved: saved)
        await HearItLandState.shared.pendingStart?.value

        let second = try XCTUnwrap(model.marginMoment, "the second playback replaced it")
        XCTAssertNil(speech.cardSurface, "cutting the first short must not let the card out; voice unavailable: \(voiceUnavailable(model))")
        XCTAssertTrue(HearItLandState.shared.aftermath.isPlaying)

        model.marginMomentVoiceEnded(second.target, itemId: second.itemId, reachedEnd: true)

        XCTAssertEqual(speech.cardSurface, .now, "the card shows when the playback that runs ends")
    }

    /// A playback cancelled before its voice ends lets the card show, and leaves no hear-it-land line for a later
    /// "Play this moment" of that Margin.
    func testACancelledPlaybackLetsTheCardShowAndLeavesNoLine() async throws {
        let model = try recordingModel()
        defer { model.endMarginMoment(); model.pause() }
        await finish(model)
        let moment = try XCTUnwrap(model.marginMoment)
        XCTAssertEqual(model.hearItLandRun(forMomentTarget: moment.target.marginId), .hearItLand)

        model.endMarginMoment()

        XCTAssertEqual(model.hearItLandRun(forMomentTarget: moment.target.marginId), .moment)
        XCTAssertEqual(SpeechAskController.shared.cardSurface, .now, "and the card that waited for the playback shows")
    }
}

@MainActor
private extension Gate1AppModel {
    /// The save's transcription jobs still running: each is "scheduled" until it completes or fails
    /// (`scheduleTranscription(for:)`), and a source-window job is in `pendingSourceContextInterjectionIds` until it ends.
    var transcriptionWorkInFlight: [String] {
        diagnostics.filter { $0.key.hasPrefix("interjectionTranscription:") && $0.value == "scheduled" }.map(\.key).sorted()
            + pendingSourceContextInterjectionIds.sorted()
    }

    /// Nothing the save started can still report to the speech ask.
    var speechAskWorkHasLanded: Bool { transcriptionWorkInFlight.isEmpty }
}
