import XCTest
@testable import SessionKit
import SessionKitPersistence

/// A transcript that lands after the listener fixed or tidied the words changes nothing (#7241).
final class LateTranscriptTests: XCTestCase {
    private let heard = "I think the orthur is wrong here"
    private let fixed = "I think the author is wrong here"
    private var path = ""
    private var store: SQLiteSessionStore!
    private var engine: SessionEngine!
    private var sessionId = ""
    private var marginId = ""

    override func setUpWithError() throws {
        path = FileManager.default.temporaryDirectory.appending(path: "sessionkit-late-transcript-\(UUID().uuidString).sqlite").path
        store = try SQLiteSessionStore(path: path)
        let item = Item(id: "article-late", title: "Essay", mediaType: "text", text: "A sentence to listen to.", externalReference: nil, status: "ready")
        try store.saveItem(item)
        let profile = RuntimeCapabilityProfile(id: "phone-tablet-online", displayName: "Phone / Tablet Online", capabilities: [
            "playback": ["realtime_tts"], "interjection": ["record_audio", "capture_text_anchor"], "sync": ["canonical_persistence"],
        ])
        engine = SessionEngine(profile: profile, repository: store)
        _ = try engine.startSession(itemId: item.id)
        sessionId = try XCTUnwrap(engine.currentSession?.id)
        _ = try engine.beginInterjection()
        _ = try engine.finishInterjection(audioRef: nil)
        marginId = try XCTUnwrap(engine.lastStoredMargin).id
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(atPath: path)
    }

    private func margin() throws -> Interjection { try XCTUnwrap(store.loadInterjections(sessionId: sessionId).first) }

    private func land(_ transcript: String, basedOn: MarginWordsBasis? = nil) throws {
        _ = try engine.transcriptionCompleted(interjectionId: marginId, sessionId: sessionId, transcript: transcript, basedOn: basedOn)
    }

    private func landAligned(_ transcript: String, basedOn: MarginWordsBasis?) throws {
        _ = try engine.transcriptionCompleted(
            interjectionId: marginId, sessionId: sessionId,
            alignedTranscript: AlignedInterjectionTranscript(text: transcript, segments: []), basedOn: basedOn)
    }

    private func fixWords() throws {
        XCTAssertTrue(try engine.fixMarginWords(
            interjectionId: marginId, sessionId: sessionId, text: fixed, basedOn: MarginCommentPlan.commentWords(of: margin())))
    }

    func testFixedWordsSurviveALateTranscript() throws {
        try land(heard)
        try fixWords()
        try land(heard)
        XCTAssertEqual(try margin().displayText, fixed)
        XCTAssertEqual(try margin().cleanedTranscript, fixed)
    }

    func testFixedWordsSurviveALateTranscriptFromEitherOverloadWithItsBasis() throws {
        let firstSave = MarginWordsBasis(try margin())
        try land(heard)
        try fixWords()
        try land("another reading", basedOn: firstSave)
        try landAligned("another reading", basedOn: firstSave)
        XCTAssertEqual(try margin().displayText, fixed)
        XCTAssertEqual(try margin().transcript, heard)
        XCTAssertTrue(engine.lastTranscriptionWasLate)
    }

    func testAnApprovedTidyVersionSurvivesALateTranscript() throws {
        let firstSave = MarginWordsBasis(try margin())
        try land(heard)
        _ = try engine.useTidy(interjectionId: marginId, sessionId: sessionId, text: fixed, basedOn: heard, source: .fillers)
        for basis in [firstSave, nil] {
            try land(heard, basedOn: basis)
            XCTAssertEqual(try margin().displayText, fixed)
            XCTAssertEqual(try margin().cleanedTranscript, fixed)
            XCTAssertEqual(try margin().tidyDecision?.choice, .usedTidy)
        }
    }

    func testASecondJobDoesNotReplaceTheFirstTranscript() throws {
        let firstSave = MarginWordsBasis(try margin())
        try land(heard, basedOn: firstSave)
        XCTAssertEqual(try margin().displayText, heard)
        try land("a different reading", basedOn: firstSave)
        XCTAssertEqual(try margin().displayText, heard)
    }

    func testARetryAskedForAfterTheWordsLandedReplacesThem() throws {
        try land(heard, basedOn: MarginWordsBasis(try margin()))
        try landAligned("a better reading", basedOn: MarginWordsBasis(try margin()))
        XCTAssertEqual(try margin().displayText, "a better reading")
        XCTAssertFalse(engine.lastTranscriptionWasLate)
    }

    func testAFailureThatLandsAfterTheWordsLeavesThemTranscribed() throws {
        try land(heard)
        _ = try engine.transcriptionFailed(interjectionId: marginId, sessionId: sessionId, error: "late")
        XCTAssertEqual(try margin().transcriptionStatus, "transcribed")
    }

    func testRetryWaitsForEveryRunningJob() {
        var running = RunningMarginTranscriptions()
        running.started("a")
        running.started("a")
        running.ended("a")
        XCTAssertTrue(running.isRunning("a"))
        XCTAssertFalse(running.isRunning("b"))
        running.ended("a")
        running.ended("a")
        XCTAssertFalse(running.isRunning("a"))
        running.started("a")
        XCTAssertTrue(running.isRunning("a"))
    }
}
