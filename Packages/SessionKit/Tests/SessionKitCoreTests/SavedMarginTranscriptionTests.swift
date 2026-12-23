import Foundation
import XCTest
@testable import SessionKit
import SessionKitPersistence

/// A save hands transcription the Margin it stored, never "the newest pending Margin of the playing session". A spoken
/// thought made while the weekly Listen Back plays is stored on its source's session (#5630); the guess looked only in
/// the week's session, so the thought never got its words and a phrase-ended one kept "stop margin" (audit 09, finding 1).
/// Real SQLite, the real engine and its real week redirect.
final class SavedMarginTranscriptionTests: XCTestCase {
    private let profile = RuntimeCapabilityProfile(
        id: "phone-tablet-online", displayName: "Phone/Tablet Online",
        capabilities: [
            "sync": ["canonical_persistence"],
            "playback": ["realtime_tts"],
            "interjection": ["record_audio", "capture_text_anchor"],
        ])
    private let source = Item(id: "item-source", title: "Source", mediaType: "text",
                              text: "First sentence. Second sentence carries the thought on. Third sentence.",
                              externalReference: nil, status: "ready")
    private let week = Item(id: ListenBackItem.idPrefix + "2026-12-14", title: "Your week", mediaType: "text",
                            text: "Your week. Three Margins.", externalReference: nil, status: "ready")

    private var directory: URL!
    private var store: SQLiteSessionStore!
    private var engine: SessionEngine!
    private var recorder: CountingRecorder!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appending(path: "saved-margin-transcription-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        store = try SQLiteSessionStore(path: directory.appending(path: "library.sqlite").path)
        try store.saveItem(source)
        try store.saveItem(week)
        recorder = CountingRecorder()
        engine = SessionEngine(profile: profile, repository: store, audio: NoopAudioPlaybackClient(), recorder: recorder)
    }

    override func tearDownWithError() throws {
        engine = nil
        store = nil
        try? FileManager.default.removeItem(at: directory)
    }

    private func load(_ sessionId: String) throws -> [Interjection] { try store.loadInterjections(sessionId: sessionId) }

    private func recordSpoken() throws {
        _ = try engine.beginInterjection()
        _ = try engine.finishInterjection(audioRef: nil)
    }

    /// A transcribed Margin on the source, as the week would play it back.
    private func seedAnsweredMarginOnSource() throws -> Interjection {
        _ = try engine.startSession(itemId: source.id)
        try recordSpoken()
        let sourceSession = try XCTUnwrap(engine.currentSession?.id)
        var answered = try XCTUnwrap(try load(sourceSession).first)
        answered.transcriptionStatus = "transcribed"
        answered.transcript = "Original"
        answered.displayText = "Original"
        try store.saveInterjection(answered)
        return answered
    }

    private func installWeekRedirect(answering answered: Interjection) {
        engine.marginRedirect = { [week] draft in
            guard draft.itemId == week.id else { return nil }
            return ListenBackThought.make(answering: answered, captureId: UUID().uuidString.lowercased(),
                                          kind: draft.captureKind == .written ? .written : .audio,
                                          audioPath: draft.audioPath, text: draft.displayText, now: Date())
        }
    }

    func testASpokenThoughtOnTheWeekIsTheMarginHandedToTranscription() throws {
        let answered = try seedAnsweredMarginOnSource()
        installWeekRedirect(answering: answered)
        _ = try engine.startSession(itemId: week.id)
        let weekSession = try XCTUnwrap(engine.currentSession?.id)
        try recordSpoken()

        XCTAssertTrue(try load(weekSession).isEmpty, "the week keeps no Margin")
        let thought = try XCTUnwrap(try load(answered.sessionId).first { ListenBackItem.isThought(marginId: $0.id) })
        let picked = try XCTUnwrap(SavedMarginTranscription.margin(saved: engine.lastStoredMargin, loadSession: load),
                                   "the thought the save stored waits for its words")
        XCTAssertEqual(picked.id, thought.id)
        XCTAssertEqual(picked.sessionId, answered.sessionId, "read from the source's session, not the week's")
        XCTAssertEqual(SavedMarginTranscription.stored(engine.lastStoredMargin, loadSession: load)?.id, thought.id)
    }

    /// Hear it land read the saved Margin from the playing session too (#6409, the review of #6411). The stored Margin
    /// names its own item and session: a plain Margin is found there and plays back in place; a week thought is filed
    /// under its source, so it is not played on the week's clock and the speech ask is not left waiting for it.
    func testHearItLandFindsAPlainMarginByItsStoredSessionAndSkipsAWeekThought() throws {
        _ = try engine.startSession(itemId: source.id)
        try recordSpoken()
        let plain = try XCTUnwrap(engine.lastStoredMargin)
        XCTAssertEqual(plain.itemId, source.id, "filed under the playing item")
        XCTAssertTrue(try load(plain.sessionId).contains { $0.id == plain.id }, "found in the session the save names")
        XCTAssertTrue(HearItLand.order(kind: .spoken, heardFirstMargin: false, hadSavedMarginBefore: false, savedOverHeldVoice: false,
                                       sourcePlaysAfterSave: true, savedOnPlayingItem: plain.itemId == source.id).playsBack)

        var answered = plain
        answered.transcriptionStatus = "transcribed"
        try store.saveInterjection(answered)
        installWeekRedirect(answering: answered)
        _ = try engine.startSession(itemId: week.id)
        let weekSession = try XCTUnwrap(engine.currentSession?.id)
        try recordSpoken()
        let thought = try XCTUnwrap(engine.lastStoredMargin)
        XCTAssertNotEqual(thought.sessionId, weekSession)
        XCTAssertNotEqual(thought.itemId, week.id, "the save filed it under another item than the one playing")
        XCTAssertFalse(HearItLand.order(kind: .spoken, heardFirstMargin: false, hadSavedMarginBefore: true, savedOverHeldVoice: false,
                                        sourcePlaysAfterSave: true, savedOnPlayingItem: thought.itemId == week.id).playsBack)
    }

    /// The guess picked an older pending Margin of the week's own session and could cut "stop margin" from it.
    func testAnOlderPendingMarginOfThePlayingSessionIsNeverPicked() throws {
        let answered = try seedAnsweredMarginOnSource()
        _ = try engine.startSession(itemId: week.id)
        let weekSession = try XCTUnwrap(engine.currentSession?.id)
        try recordSpoken() // no redirect yet: an older pending Margin stays on the week
        let older = try XCTUnwrap(try load(weekSession).first)
        XCTAssertTrue(SavedMarginTranscription.needsWords(older))
        installWeekRedirect(answering: answered)
        try recordSpoken()

        let picked = try XCTUnwrap(SavedMarginTranscription.margin(saved: engine.lastStoredMargin, loadSession: load))
        XCTAssertNotEqual(picked.id, older.id)
        XCTAssertTrue(ListenBackItem.isThought(marginId: picked.id))
    }

    func testAPlainSpokenMarginIsStillHandedToTranscription() throws {
        _ = try engine.startSession(itemId: source.id)
        try recordSpoken()
        try recordSpoken()
        let sessionId = try XCTUnwrap(engine.currentSession?.id)
        let picked = try XCTUnwrap(SavedMarginTranscription.margin(saved: engine.lastStoredMargin, loadSession: load))
        XCTAssertEqual(picked.sessionId, sessionId)
        XCTAssertEqual(picked.audioPath, "SpokenMargins/interjections/margin-2.m4a", "the second recording, the one just saved")
    }

    /// A finish that stores nothing must not leave the last save's Margin to be transcribed or marked again.
    func testAFinishThatStoresNothingLeavesNoMargin() throws {
        _ = try engine.startSession(itemId: source.id)
        try recordSpoken()
        XCTAssertNotNil(engine.lastStoredMargin)
        XCTAssertThrowsError(try engine.finishInterjection(audioRef: nil)) // not recording
        XCTAssertNil(engine.lastStoredMargin)
        XCTAssertNil(SavedMarginTranscription.margin(saved: engine.lastStoredMargin, loadSession: load))
    }

    func testAMarginAlreadyTranscribedOrGoneIsNotPicked() throws {
        _ = try engine.startSession(itemId: source.id)
        try recordSpoken()
        var saved = try XCTUnwrap(engine.lastStoredMargin)
        saved.transcriptionStatus = "transcribed"
        try store.saveInterjection(saved)
        XCTAssertNil(SavedMarginTranscription.margin(saved: engine.lastStoredMargin, loadSession: load))
        XCTAssertNil(SavedMarginTranscription.margin(saved: engine.lastStoredMargin, loadSession: { _ in [] }))
        struct Unreadable: Error {}
        let pending = Interjection(
            id: "ij-1", itemId: source.id, sessionId: "s", targetType: .item, targetId: source.id, createdAt: Date(),
            roughPercent: 0, anchor: saved.anchor, audioPath: "a.m4a", audioStatus: "saved", transcriptionStatus: "pending",
            transcript: nil, cleanedTranscript: nil, displayText: nil, status: "active")
        XCTAssertEqual(SavedMarginTranscription.margin(saved: pending, loadSession: { _ in throw Unreadable() })?.id, "ij-1",
                       "a failed read never drops the Margin the save just stored")
    }
}

private final class CountingRecorder: RecordingClient {
    private var count = 0
    private var active: String?
    func beginRecording() throws { count += 1; active = "SpokenMargins/interjections/margin-\(count).m4a" }
    func finishRecording(audioRef: String?) throws -> String {
        guard let active else {
            if let audioRef { return audioRef }
            throw SessionKitError.invalidCommandForState("finishRecording")
        }
        self.active = nil
        return active
    }
    func cancelRecording() throws { active = nil }
}
