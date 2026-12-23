import SessionKit
import XCTest
@testable import SpokenMarginsApp

/// #6350 audit findings 1 and 2 on 07a3104: a Margin started over a friend's waiting card holds the card (its auto-play
/// or expiry stops). When no Margin comes of the start (the recorder fails, or a compact start is denied the
/// microphone), the card gets its timer back. It used to stay up with no timer, keeping the slot busy, so later friends'
/// Margins were offered only at the end. Real source player, as in `SharedMarginReturnAppTests`.
@MainActor
final class HeldCardOnFailedStartAppTests: XCTestCase {
    private static let firstUseVoiceKeys = [
        "supertonicTTSMigrationV1", "supertonicVoicePendingTermsV1", "ttsMode", "ttsVoiceSelection",
        SpokenMarginsTerms.acceptanceVersionKey, SpokenMarginsTerms.acceptanceDateKey
    ]
    private var priorDefaults: [String: Any] = [:]

    /// A recorder that won't start, as on the AirPlay or Bluetooth route failure behind #3633.
    private struct FailingRecordingClient: RecordingClient {
        struct WontStart: Error {}
        func beginRecording() throws { throw WontStart() }
        func finishRecording(audioRef: String?) throws -> String { throw WontStart() }
        func cancelRecording() throws {}
    }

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

    /// Finding 1: Add a Margin on the screen over a waiting card, and the recorder fails to start.
    func testARecordingThatFailsToStartGivesTheHeldCardItsTimerBack() async throws {
        let fixture = try await ReturnFixture.make(sourcePlaying: true, recordingClient: FailingRecordingClient())
        defer { fixture.cleanUp() }
        let model = fixture.model
        XCTAssertTrue(model.jumpToImportedCommentary(interjectionID: fixture.record.id))
        XCTAssertEqual(model.pendingImportedCommentary?.id, fixture.record.id, "precondition: the card waits")

        model.beginInterjection()
        try await fixture.waitUntil("the failed start is settled") { !model.isRequestingRecordingPermission && !model.snapshot.isRecording }

        XCTAssertFalse(model.snapshot.isRecording, "precondition: no recording came of it")
        XCTAssertNil(model.marginCapture.cardHeldByCapture, "nothing holds the card any more")
        XCTAssertEqual(model.diagnostics["marginReply.heldCard"], "resumed:\(fixture.record.id)", "the card got its own timer back")
        XCTAssertEqual(model.pendingImportedCommentary?.id, fixture.record.id, "and is still up for a tap")
    }

    /// Finding 2: a compact Margin start (Lock Screen, headphones, Live Activity) over a waiting card, and the microphone
    /// is denied.
    func testACompactStartDeniedTheMicrophoneGivesTheHeldCardItsTimerBack() async throws {
        let fixture = try await ReturnFixture.make(sourcePlaying: true, recordingClient: NoopRecordingClient(),
                                                   microphonePermissionRequest: { false })
        defer { fixture.cleanUp() }
        let model = fixture.model
        XCTAssertTrue(model.jumpToImportedCommentary(interjectionID: fixture.record.id))

        model.dispatchGate2CompactCommand(.beginInterjection)
        XCTAssertNotNil(model.marginCapture.cardHeldByCapture, "the compact start holds the card while the microphone is asked for")
        try await fixture.waitUntil("the denial is settled") { model.diagnostics["marginReply.heldCard"] != nil }

        XCTAssertFalse(model.snapshot.isRecording)
        XCTAssertNil(model.marginCapture.cardHeldByCapture)
        XCTAssertEqual(model.diagnostics["marginReply.heldCard"], "resumed:\(fixture.record.id)")
        XCTAssertEqual(model.pendingImportedCommentary?.id, fixture.record.id)
    }
}
