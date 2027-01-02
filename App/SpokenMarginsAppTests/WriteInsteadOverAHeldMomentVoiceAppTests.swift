import SessionKit
import XCTest
@testable import SpokenMarginsApp

/// #6777, Test Desk on 308aa98: a friend's Margin can sound inside a Margin moment (Skim, the Margins list, or a moment
/// that carries on to the next Margin by itself). Add a Margin held that voice, but Write instead kept only a friend's
/// voice that was not in a moment, so Save and Cancel left it paused until Play. A spoken Margin played it on. Your own
/// Margin's voice was left paused the same way.
@MainActor
final class WriteInsteadOverAHeldMomentVoiceAppTests: XCTestCase {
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

    private func friendsMomentVoicePlaying(microphoneAnswer: (() async -> Bool)? = nil) async throws -> ReturnFixture {
        let fixture = try await ReturnFixture.make(sourcePlaying: true, recordingClient: NoopRecordingClient(),
                                                   microphonePermissionRequest: microphoneAnswer)
        let model = fixture.model
        model.playSharedMarginMoment(SharedMarginRow(interjection: fixture.record, layer: fixture.layer, itemTitle: "Real source"))
        try await fixture.waitUntil("the friend's voice plays in the moment") {
            model.marginMomentConductor?.isPlayingVoice == true && model.marginMomentConductor?.isVoicePaused == false
        }
        XCTAssertNil(model.playingImportedCommentary, "precondition: the voice is the moment's, not the card's own player")
        return fixture
    }

    private func assertMomentVoicePlaysOn(_ fixture: ReturnFixture, file: StaticString = #filePath, line: UInt = #line) async throws {
        let model = fixture.model
        XCTAssertNil(model.writtenMarginDraft, "the written Margin is done", file: file, line: line)
        try await fixture.waitUntil("the friend's voice plays on") {
            model.marginMomentConductor?.isPlayingVoice == true && model.marginMomentConductor?.isVoicePaused == false
        }
        XCTAssertEqual(model.snapshot.status, .paused, "the source stays paused under the voice", file: file, line: line)
    }

    func testSaveAfterWriteInsteadPlaysTheMomentsVoiceOn() async throws {
        let fixture = try await friendsMomentVoicePlaying()
        defer { fixture.cleanUp() }
        let model = fixture.model

        model.beginInterjection()
        try await fixture.waitUntil("the Margin records") { model.snapshot.isRecording }
        XCTAssertEqual(model.marginMomentConductor?.isVoicePaused, true, "Add a Margin holds the voice (#1672)")
        XCTAssertEqual(model.diagnostics["marginReply.tapState"]?.hasPrefix("moment"), true, "the line names the moment's voice")
        model.switchRecordingToWrittenMargin()
        XCTAssertNotNil(model.writtenMarginDraft, "the written Margin opens")
        XCTAssertEqual(model.marginMomentConductor?.isVoicePaused, true, "the voice stays paused while the listener writes")
        model.saveWrittenMargin(text: "Mine")

        try await assertMomentVoicePlaysOn(fixture)
    }

    func testCancelAfterWriteInsteadBeforeTheRecordingStartsPlaysTheMomentsVoiceOn() async throws {
        let fixture = try await friendsMomentVoicePlaying(microphoneAnswer: {
            try? await Task.sleep(for: .seconds(30)) // still asking when the listener switches; stale after that
            return false
        })
        defer { fixture.cleanUp() }
        let model = fixture.model

        model.beginInterjection()
        XCTAssertTrue(model.isRequestingRecordingPermission, "precondition: the microphone is still being asked for")
        model.switchPendingVoiceCaptureToWrittenMargin()
        XCTAssertNotNil(model.writtenMarginDraft, "the written Margin opens over the held voice")
        model.cancelWrittenMargin()

        try await assertMomentVoicePlaysOn(fixture)
    }

    /// The same hold, over your own Margin's voice.
    func testSaveAfterWriteInsteadPlaysYourOwnMarginOn() async throws {
        let fixture = try await ReturnFixture.make(sourcePlaying: true, withFriendRecord: false, recordingClient: NoopRecordingClient())
        defer { fixture.cleanUp() }
        let model = fixture.model
        let own = try fixture.addOwnMargin(id: "mine", atMediaTimeMs: 1_000, voiceSeconds: 30)
        model.toggleInterjectionAudioPlayback(own)
        try await fixture.waitUntil("your Margin plays") { model.playingInterjectionAudioId == own.id && !model.ownMarginVoiceIsPaused }

        model.beginInterjection()
        try await fixture.waitUntil("the Margin records") { model.snapshot.isRecording }
        XCTAssertTrue(model.ownMarginVoiceIsPaused, "Add a Margin holds the voice (#1672)")
        model.switchRecordingToWrittenMargin()
        model.saveWrittenMargin(text: "Mine too")

        try await fixture.waitUntil("your Margin plays on") {
            model.playingInterjectionAudioId == own.id && !model.ownMarginVoiceIsPaused
        }
        XCTAssertEqual(model.snapshot.status, .paused, "the source stays paused under the voice")
    }

    /// The lines that explain a held voice stay through Refresh Diagnostics, which is how they are read after a failure.
    func testTheHeldVoiceLinesSurviveRefreshDiagnostics() async throws {
        let fixture = try await friendsMomentVoicePlaying()
        defer { fixture.cleanUp() }
        let model = fixture.model

        model.beginInterjection()
        try await fixture.waitUntil("the Margin records") { model.snapshot.isRecording }
        model.switchRecordingToWrittenMargin()
        model.saveWrittenMargin(text: "Mine")
        try await assertMomentVoicePlaysOn(fixture)
        let tap = try XCTUnwrap(model.diagnostics["marginReply.tapState"])
        let held = try XCTUnwrap(model.diagnostics["marginReply.heldVoice"])

        model.refreshDiagnostics()

        XCTAssertEqual(model.diagnostics["marginReply.tapState"], tap)
        XCTAssertEqual(model.diagnostics["marginReply.heldVoice"], held)
    }
}
