import SessionKit
import SessionKitPersistence
import XCTest
@testable import SpokenMarginsApp

/// #6777, the Test Desk's route: an article read aloud by the phone's voice, a friend's voice Margin that arrives by
/// itself with auto-play on, then Add a Margin, Write instead, Save or Cancel. The voice plays to its end and the
/// article reads on, with nothing tapped. Real speech and voice players; only the recorder is a stand-in.
@MainActor
final class WriteInsteadOverAHeldVoiceInArticleAppTests: XCTestCase {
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
        SpokenMarginsTerms.recordAcceptance()
    }

    override func tearDownWithError() throws {
        let defaults = UserDefaults.standard
        for key in Self.firstUseVoiceKeys {
            if let value = priorDefaults[key] { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
        }
        try super.tearDownWithError()
    }

    private func friendsVoiceArrivedByItself() async throws -> (Gate1AppModel, () -> Void) {
        let root = FileManager.default.temporaryDirectory.appending(path: "write-instead-article-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let voice = try ReturnFixture.makeWAV(duration: 6)
        let db = root.appending(path: "library.sqlite")
        let model = Gate1AppModel(recordingClient: NoopRecordingClient(), databaseURLOverride: db)
        model.resetAndSeed()
        let store = try SQLiteSessionStore(path: db.path)
        let opening = "When in the course of human events. "
        let text = opening + String(repeating: "It becomes necessary for one people to dissolve the bands. ", count: 30)
        try store.seed(item: Item(id: "article", title: "An article", mediaType: "article", text: text,
                                  externalReference: nil, status: "ready"))
        let layer = ImportedCommentaryLayer(id: "received", itemId: "article", packageDigest: "digest", packageId: "package",
            itemIdentity: SharedItemIdentity(itemType: .other, title: "An article"), displayLabel: "Dee", importedAt: Date(),
            sourceResolutionStatus: .resolved, isEnabled: true, isMuted: false, revealMode: .guided)
        let record = ImportedCommentaryInterjection(id: "note", layerId: layer.id, packageScopedId: "note", createdAt: Date(),
            anchorEvidence: PortableAnchorEvidence(anchorType: .text, startChar: opening.count, endChar: opening.count + 10),
            approvedTranscript: "Reviewed words", audioPath: voice.path, audioDurationMs: 6_000,
            resolution: ImportedAnchorResolution(evidenceClass: .articleTextVerified, localStartChar: opening.count,
                                                 localEndChar: opening.count + 10, confidence: 1))
        _ = try store.importCommentaryLayer(layer, interjections: [record])
        let cleanUp = {
            model.stopImportedCommentaryPlayback(resumeSource: false)
            model.pause()
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: voice)
        }
        model.startItem(id: "article")
        try await pollUntil { model.playingImportedCommentary?.id == record.id && !model.importedCommentaryIsPaused }
        XCTAssertEqual(model.playingImportedCommentary?.id, record.id, "precondition: the voice arrived by itself")
        // Into the voice, as the desk tapped: 2 s of 6.
        try await pollUntil { (model.marginVoicePlayer.currentPlayer?.currentTime().seconds ?? 0) >= 1.5 }
        return (model, cleanUp)
    }

    private func assertVoiceEndsAndTheArticleReadsOn(_ model: Gate1AppModel, file: StaticString = #filePath, line: UInt = #line) async throws {
        try await pollUntil(timeout: .seconds(20)) { model.playingImportedCommentary == nil && model.snapshot.status == .playing }
        let lines = model.diagnostics.filter { $0.key.hasPrefix("marginReply.") || $0.key.hasPrefix("sharedVoice.") }
        XCTAssertNil(model.playingImportedCommentary, "the voice plays to its end: paused=\(model.importedCommentaryIsPaused) phase=\(model.importedCommentaryPhase) \(lines)", file: file, line: line)
        XCTAssertEqual(model.snapshot.status, .playing, "the article reads on: \(lines)", file: file, line: line)
    }

    private func write(_ model: Gate1AppModel, stopReplying: Bool) async throws {
        model.beginInterjection()
        try await pollUntil { model.snapshot.isRecording }
        try await Task.sleep(for: .seconds(2)) // recording, then the "Discard recording and write" question
        model.switchRecordingToWrittenMargin()
        XCTAssertNotNil(model.writtenMarginDraft, "the written Margin opens")
        if stopReplying { model.toggleReplyOfCurrentMargin() }
        try await Task.sleep(for: .seconds(3)) // the listener types
    }

    func testSaveOfAReplyPlaysTheVoiceAndThenTheArticle() async throws {
        let (model, cleanUp) = try await friendsVoiceArrivedByItself()
        defer { cleanUp() }
        try await write(model, stopReplying: false)
        model.saveWrittenMargin(text: "An answer")
        try await assertVoiceEndsAndTheArticleReadsOn(model)
    }

    func testSaveAfterStopReplyingPlaysTheVoiceAndThenTheArticle() async throws {
        let (model, cleanUp) = try await friendsVoiceArrivedByItself()
        defer { cleanUp() }
        try await write(model, stopReplying: true)
        model.saveWrittenMargin(text: "Mine")
        try await assertVoiceEndsAndTheArticleReadsOn(model)
    }

    func testCancelPlaysTheVoiceAndThenTheArticle() async throws {
        let (model, cleanUp) = try await friendsVoiceArrivedByItself()
        defer { cleanUp() }
        try await write(model, stopReplying: false)
        model.cancelWrittenMargin()
        try await assertVoiceEndsAndTheArticleReadsOn(model)
    }
}
