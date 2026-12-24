import SessionKit
import XCTest
@testable import SpokenMarginsApp

/// #6777, and #6350's Test Desk step 4b: a friend's Margin is playing, the listener taps Add a Margin (the voice is held,
/// #1672), then Write instead. The friend's voice used to be stopped for good there, after the hand-off had marked it
/// announced, so it never played again and the source stayed paused. It now stays paused under the writing and plays on
/// when the written Margin is saved or cancelled, as it does after a spoken Margin. Real source player and a real voice,
/// as in `SharedMarginReturnAppTests`.
@MainActor
final class WriteInsteadOverAHeldVoiceAppTests: XCTestCase {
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

    /// The friend's Margin is playing over the paused source, as after its card's auto-play.
    private func friendsVoicePlaying(microphoneAnswer: (() async -> Bool)? = nil) async throws -> ReturnFixture {
        let fixture = try await ReturnFixture.make(sourcePlaying: true, recordingClient: NoopRecordingClient(),
                                                   microphonePermissionRequest: microphoneAnswer)
        let model = fixture.model
        XCTAssertTrue(model.jumpToImportedCommentary(interjectionID: fixture.record.id))
        model.listenToPendingImportedCommentary()
        try await fixture.waitUntil("the friend's voice plays") {
            model.playingImportedCommentary?.id == fixture.record.id && !model.importedCommentaryIsPaused
        }
        XCTAssertEqual(model.snapshot.status, .paused, "precondition: the source is paused under the voice")
        return fixture
    }

    private func assertVoicePlaysOnAfterTheWriting(_ fixture: ReturnFixture, file: StaticString = #filePath, line: UInt = #line) async throws {
        let model = fixture.model
        XCTAssertNil(model.writtenMarginDraft, "the written Margin is done", file: file, line: line)
        XCTAssertEqual(model.playingImportedCommentary?.id, fixture.record.id, "the friend's Margin is still the one up", file: file, line: line)
        try await fixture.waitUntil("the friend's voice plays on") { !model.importedCommentaryIsPaused }
        XCTAssertEqual(model.diagnostics["marginReply.heldVoice"], "playedOn:\(fixture.record.id)", file: file, line: line)
        XCTAssertEqual(model.snapshot.status, .paused, "the source stays paused under the voice", file: file, line: line)
        XCTAssertTrue(model.sharedMarginReturn.returnsSourceWhenVoiceEnds(resumeSource: true),
                      "the source comes back when the voice ends: the offer paused a playing source", file: file, line: line)
    }

    /// Step 4b exactly: Add a Margin over the voice, Write instead once it records, Stop replying, Save.
    func testWriteInsteadDuringTheRecordingThenStopReplyingAndSavePlaysTheFriendsMarginOn() async throws {
        let fixture = try await friendsVoicePlaying()
        defer { fixture.cleanUp() }
        let model = fixture.model

        model.beginInterjection()
        try await fixture.waitUntil("the Margin records") { model.snapshot.isRecording }
        XCTAssertTrue(model.importedCommentaryIsPaused, "Add a Margin holds the voice (#1672)")

        model.switchRecordingToWrittenMargin()
        XCTAssertNotNil(model.writtenMarginDraft, "the written Margin opens")
        XCTAssertEqual(model.playingImportedCommentary?.id, fixture.record.id, "the friend's voice is kept, not stopped for good")
        XCTAssertTrue(model.importedCommentaryIsPaused, "and stays paused while the listener writes")

        model.toggleReplyOfCurrentMargin() // Stop replying
        XCTAssertNil(model.writtenMarginDraft?.reply, "precondition: an ordinary Margin")
        let heldAt = try XCTUnwrap(model.marginVoicePlayer.currentPlayer?.currentItem?.currentTime().seconds)
        model.saveWrittenMargin(text: "Mine")
        let playsOnFrom = try XCTUnwrap(model.marginVoicePlayer.currentPlayer?.currentItem?.currentTime().seconds)
        XCTAssertLessThan(abs(playsOnFrom - heldAt), 0.3, "the voice plays on from where it was held, not further on")

        try await assertVoicePlaysOnAfterTheWriting(fixture)
    }

    /// Write instead before the recording starts (the microphone is still being asked for), then Cancel.
    func testWriteInsteadBeforeTheRecordingStartsThenCancelPlaysTheFriendsMarginOn() async throws {
        let fixture = try await friendsVoicePlaying(microphoneAnswer: {
            try? await Task.sleep(for: .seconds(30)) // still asking when the listener switches; stale after that
            return false
        })
        defer { fixture.cleanUp() }
        let model = fixture.model

        model.beginInterjection()
        XCTAssertTrue(model.isRequestingRecordingPermission, "precondition: the microphone is still being asked for")
        XCTAssertTrue(model.importedCommentaryIsPaused, "Add a Margin holds the voice (#1672)")

        model.switchPendingVoiceCaptureToWrittenMargin()
        XCTAssertNotNil(model.writtenMarginDraft, "the written Margin opens over the held voice")
        XCTAssertEqual(model.playingImportedCommentary?.id, fixture.record.id, "the friend's voice is kept, not stopped for good")

        model.cancelWrittenMargin()

        try await assertVoicePlaysOnAfterTheWriting(fixture)
    }

    /// Desk step 6 on b6c972d0: a written reply over D1's held voice, with the item's resume handed to the open Margin
    /// (an interruption that ended while it was open, #4831). Save played the item, the item playing stopped D1's voice,
    /// and the card read "Your Margin is saved" while the voice should have played. Now the item waits for the voice.
    func testSaveOfAReplyWithTheItemsResumeHandedToTheMarginLetsTheVoicePlayFirst() async throws {
        let fixture = try await friendsVoicePlaying()
        defer { fixture.cleanUp() }
        let model = fixture.model

        model.beginInterjection()
        try await fixture.waitUntil("the Margin records") { model.snapshot.isRecording }
        model.switchRecordingToWrittenMargin()
        XCTAssertNotNil(model.writtenMarginDraft?.reply, "precondition: a reply to the friend's Margin")
        XCTAssertTrue(try XCTUnwrap(model.engine).deferResumeToWrittenCapture(), "iOS hands the item's resume to the open Margin")

        model.saveWrittenMargin(text: "An answer")

        XCTAssertEqual(model.diagnostics["marginReply.heldVoiceItem"], "returnGivenToVoice")
        let stage = try XCTUnwrap(model.pinnedMarginCard?.stage, "a card is up")
        XCTAssertTrue([.loading, .speaking, .voicePaused].contains(stage), "the card shows the friend's voice, not the saved card: \(stage)")
        try await assertVoicePlaysOnAfterTheWriting(fixture)
    }

    /// Must not break #6157: a written Margin over a friend's Margin answers it, and still does over the held voice.
    func testTheWrittenMarginOverTheHeldVoiceStillAnswersIt() async throws {
        let fixture = try await friendsVoicePlaying()
        defer { fixture.cleanUp() }
        let model = fixture.model

        model.beginInterjection()
        try await fixture.waitUntil("the Margin records") { model.snapshot.isRecording }
        model.switchRecordingToWrittenMargin()

        let parent = try XCTUnwrap(model.writtenMarginDraft?.reply?.link.parent, "the written Margin answers the friend's")
        XCTAssertEqual(parent, MarginPacketIdentity(packageDigest: fixture.layer.packageDigest, packageScopedId: fixture.record.packageScopedId))
        model.saveWrittenMargin(text: "An answer")

        try await assertVoicePlaysOnAfterTheWriting(fixture)
    }
}
