import Foundation
import XCTest
@testable import SessionKit

/// #5630: a Margin made while the week plays is saved as a thought on the source, at the Margin being heard, through the
/// engine's redirect. The week's own session keeps no Margin, and the answered Margin is not changed.
final class ListenBackThoughtEngineTests: XCTestCase {
    func testAWrittenMarginOnTheWeekIsSavedOnTheSourceItself() throws {
        // Read as text here, so the seam is tested without a media player; the app's week plays its file.
        let week = Item(id: "listen-back-2026-12-02", title: "Your week", mediaType: "text",
                        text: "Your week. Three Margins.", externalReference: nil, status: "ready")
        let repository = InMemorySessionRepository(items: [week.id: week])
        let answered = Interjection(
            id: "ij-answered", itemId: "pod", sessionId: "pod-session", targetType: .item, targetId: "pod",
            createdAt: Date(timeIntervalSince1970: 1_000), roughPercent: 42,
            anchor: Anchor(anchorType: .media, startChar: 0, endChar: 0, anchorBefore: "before", anchorAfter: "after", mediaTimeMs: 900_000),
            audioPath: "Margins/a.m4a", audioStatus: "saved", transcriptionStatus: "transcribed", transcript: "Original",
            cleanedTranscript: nil, displayText: "Original", status: "active", isStarredForSharing: true)
        try repository.saveInterjection(answered)
        let engine = SessionEngine(
            profile: RuntimeCapabilityProfile(
                id: "phone-tablet-online", displayName: "Phone/Tablet Online",
                capabilities: ["sync": ["canonical_persistence"], "playback": ["realtime_tts"]]),
            repository: repository, audio: QuietSpeech())
        engine.marginRedirect = { draft in
            guard draft.itemId == week.id else { return nil }
            return ListenBackThought.make(answering: answered, captureId: draft.id, kind: draft.captureKind == .written ? .written : .audio,
                                          audioPath: draft.audioPath, text: draft.displayText, now: Date(timeIntervalSince1970: 2_000))
        }
        _ = try engine.startSession(itemId: week.id)
        let weekSession = try XCTUnwrap(engine.currentSession?.id)
        let capture = try engine.beginWrittenInterjection()
        _ = try engine.saveWrittenInterjection(captureId: capture.id, text: "Still true a week on.")

        XCTAssertTrue(try repository.loadInterjections(sessionId: weekSession).isEmpty, "the week keeps no Margin")
        let onSource = try repository.loadInterjections(sessionId: "pod-session")
        let thought = try XCTUnwrap(onSource.first { $0.id != answered.id })
        XCTAssertEqual(thought.itemId, "pod")
        XCTAssertEqual(thought.anchor, answered.anchor)
        XCTAssertEqual(thought.displayText, "Still true a week on.")
        XCTAssertTrue(ListenBackItem.isThought(marginId: thought.id))
        XCTAssertEqual(onSource.first { $0.id == answered.id }, answered, "the answered Margin is read, never rewritten")
    }

    /// The audit on bf1e0e2: the Add Voice Margin Shortcut's save skipped the redirect and stored its voice on the week.
    func testAVoiceHandedInWhileTheWeekPlaysIsSavedOnTheSource() throws {
        let week = Item(id: "listen-back-2026-12-02", title: "Your week", mediaType: "text",
                        text: "Your week. Three Margins.", externalReference: nil, status: "ready")
        let repository = InMemorySessionRepository(items: [week.id: week])
        let answered = Interjection(
            id: "ij-answered", itemId: "pod", sessionId: "pod-session", targetType: .item, targetId: "pod",
            createdAt: Date(timeIntervalSince1970: 1_000), roughPercent: 42,
            anchor: Anchor(anchorType: .media, startChar: 0, endChar: 0, anchorBefore: "before", anchorAfter: "after", mediaTimeMs: 900_000),
            audioPath: "Margins/a.m4a", audioStatus: "saved", transcriptionStatus: "transcribed", transcript: "Original",
            cleanedTranscript: nil, displayText: "Original", status: "active")
        try repository.saveInterjection(answered)
        let engine = SessionEngine(
            profile: RuntimeCapabilityProfile(
                id: "phone-tablet-online", displayName: "Phone/Tablet Online",
                capabilities: ["sync": ["canonical_persistence"], "playback": ["realtime_tts"]]),
            repository: repository, audio: QuietSpeech())
        engine.marginRedirect = { draft in
            guard draft.itemId == week.id else { return nil }
            return ListenBackThought.make(answering: answered, captureId: draft.id, kind: draft.captureKind == .written ? .written : .audio,
                                          audioPath: draft.audioPath, text: draft.displayText, now: Date(timeIntervalSince1970: 2_000))
        }
        _ = try engine.startSession(itemId: week.id)
        let weekSession = try XCTUnwrap(engine.currentSession?.id)
        let capture = try engine.beginWrittenInterjection()
        _ = try engine.saveSpokenInterjection(captureId: capture.id, audioRef: "Margins/handed-in.m4a")

        XCTAssertTrue(try repository.loadInterjections(sessionId: weekSession).isEmpty, "the week keeps no Margin")
        let thought = try XCTUnwrap(try repository.loadInterjections(sessionId: "pod-session").first { $0.id != answered.id })
        XCTAssertEqual(thought.itemId, "pod")
        XCTAssertEqual(thought.audioPath, "Margins/handed-in.m4a")
        XCTAssertTrue(ListenBackItem.isThought(marginId: thought.id))
        XCTAssertEqual(engine.lastSavedSpokenInterjection?.id, thought.id)
    }
}

private final class QuietSpeech: AudioPlaybackClient {
    private var offset: Int?
    func prepareSpeechText(_ text: String) throws -> String { text }
    func play(targetId: String) throws { offset = 0 }
    func play(targetId: String, from charOffset: Int) throws { offset = charOffset }
    func pause() throws {}
    func currentPlaybackPosition() -> PlaybackPosition? {
        offset.map { PlaybackPosition(targetId: "target", textStart: $0, textEnd: $0 + 1, anchorConfidence: .textRange) }
    }
}
