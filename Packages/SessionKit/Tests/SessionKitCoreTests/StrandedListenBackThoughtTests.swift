import Foundation
import XCTest
@testable import SessionKit
import SessionKitPersistence

/// #6410: Listen Back thoughts saved before #6409 were never transcribed, and the launch settle (#942) stored them as
/// failed. One pass, once per install, hands them to transcription again. Real SQLite files, reopened the way a relaunch
/// reopens them, and real (suite) defaults.
final class StrandedListenBackThoughtTests: XCTestCase {
    private var paths: [String] = []
    private var suites: [String] = []

    override func tearDown() {
        for path in paths { try? FileManager.default.removeItem(atPath: path) }
        for suite in suites { UserDefaults().removePersistentDomain(forName: suite) }
        paths = []
        suites = []
        super.tearDown()
    }

    func testAThoughtTheSettleMarkedFailedIsHandedOnOnceAndNeverAgain() throws {
        let path = makePath()
        let store = try makeStore(path: path)
        // The old build saved the thought as pending and never transcribed it; the next launch settled it.
        try store.saveInterjection(margin(id: "ij-thought-A", transcription: "pending"))
        let reopened = try SQLiteSessionStore(path: path)
        XCTAssertEqual(try reopened.settleOrphanedTranscriptions(), 1)
        let defaults = makeDefaults()

        let first = try StrandedListenBackThought.takeOnce(defaults: defaults) { try reopened.strandedListenBackThoughts() }
        XCTAssertEqual(first.map(\.id), ["ij-thought-A"])

        // Its transcription fails again (the Retry path leaves a failed row failed) and the app is relaunched.
        let relaunched = try SQLiteSessionStore(path: path)
        XCTAssertEqual(try relaunched.settleOrphanedTranscriptions(), 0)
        XCTAssertEqual(try relaunched.strandedListenBackThoughts().map(\.id), ["ij-thought-A"], "it still reads as stranded")
        let second = try StrandedListenBackThought.takeOnce(defaults: defaults) { try relaunched.strandedListenBackThoughts() }
        XCTAssertEqual(second, [], "the pass ran once, so a thought that fails again stays failed with Retry")
    }

    func testOnlyStrandedThoughtsAreFoundAndTheReadChangesNoRow() throws {
        let path = makePath()
        let store = try makeStore(path: path)
        var written = margin(id: "ij-thought-written", transcription: "failed", audio: false)
        written.captureKind = .written
        var deleted = margin(id: "ij-thought-deleted", transcription: "failed")
        deleted.status = "deleted"
        var aligned = margin(id: "ij-thought-aligned", transcription: "failed")
        aligned.alignedTranscript = AlignedInterjectionTranscript(text: "Heard", segments: [])
        let rows = [
            margin(id: "ij-thought-B", transcription: "failed", createdAt: 20),
            margin(id: "ij-thought-A", transcription: "failed", createdAt: 10),
            margin(id: "ij-thought-blank", transcription: "failed", words: "  ", createdAt: 30),
            margin(id: "ij-001", transcription: "failed"), // a plain Margin that failed
            margin(id: "ij-thought-heard", transcription: "transcribed", words: "My thought"),
            margin(id: "ij-thought-words", transcription: "failed", words: "Kept words"), // words kept after a failed retry
            margin(id: "ij-thought-noaudio", transcription: "failed", audio: false),
            margin(id: "ij-thought-pending", transcription: "pending"), // this run is transcribing it
            written, deleted, aligned,
        ]
        for row in rows { try store.saveInterjection(row) }
        let before = try store.loadInterjections(sessionId: "session-A").sorted { $0.id < $1.id }

        let found = try StrandedListenBackThought.takeOnce(defaults: makeDefaults()) { try store.strandedListenBackThoughts() }

        XCTAssertEqual(found.map(\.id), ["ij-thought-A", "ij-thought-B", "ij-thought-blank"], "oldest first, thoughts only")
        let after = try SQLiteSessionStore(path: path).loadInterjections(sessionId: "session-A").sorted { $0.id < $1.id }
        XCTAssertEqual(after, before, "finding them writes nothing: no status, words or audio path changes")
    }

    func testAThoughtThatFailedForRealIsLeftAlone() throws {
        let path = makePath()
        let store = try makeStore(path: path)
        // Made on a build with #6409: it went to transcription, which failed, so the row is "failed" with no words.
        let afterFix = StrandedListenBackThought.fixedBuildsReachListeners.timeIntervalSince1970 + 60
        try store.saveInterjection(margin(id: "ij-thought-real", transcription: "failed", createdAt: afterFix))
        try store.saveInterjection(margin(id: "ij-thought-settled", transcription: "failed", createdAt: afterFix - 120))
        try store.saveInterjection(margin(id: "ij-002", transcription: "failed", createdAt: 1)) // a plain Margin

        let found = try StrandedListenBackThought.takeOnce(defaults: makeDefaults()) { try store.strandedListenBackThoughts() }

        XCTAssertEqual(found.map(\.id), ["ij-thought-settled"], "a real failure and a plain Margin are left alone")
    }

    func testASettleThatThrowsLeavesThePassForTheNextLaunch() throws {
        struct SettleFailed: Error {}
        let path = makePath()
        let store = try makeStore(path: path)
        // The last run, on a build without #6409, saved the thought and never transcribed it.
        try store.saveInterjection(margin(id: "ij-thought-A", transcription: "pending"))
        let defaults = makeDefaults()

        let failed = StrandedListenBackThought.settleThenTakeOnce(
            defaults: defaults, settle: { throw SettleFailed() }, read: { try store.strandedListenBackThoughts() }
        )
        XCTAssertThrowsError(try failed.settled.get())
        XCTAssertNil(failed.stranded, "no settle, no pass")
        XCTAssertFalse(defaults.bool(forKey: StrandedListenBackThought.requeuedDefaultsKey))

        let relaunched = try SQLiteSessionStore(path: path)
        let next = StrandedListenBackThought.settleThenTakeOnce(
            defaults: defaults,
            settle: { try relaunched.settleOrphanedTranscriptions() },
            read: { try relaunched.strandedListenBackThoughts() }
        )
        XCTAssertEqual(try next.settled.get(), 1)
        XCTAssertEqual(try next.stranded?.get().map(\.id), ["ij-thought-A"], "the next launch settles it, then hands it on")
    }

    func testAThoughtInAnotherSessionIsFound() throws {
        let store = try makeStore(path: makePath())
        var other = margin(id: "ij-thought-C", transcription: "failed")
        other.sessionId = "session-B"
        try store.saveInterjection(other)
        XCTAssertEqual(try store.strandedListenBackThoughts().map(\.sessionId), ["session-B"])
    }

    func testAReadThatFailsLeavesThePassForTheNextLaunch() throws {
        struct ReadFailed: Error {}
        let defaults = makeDefaults()
        XCTAssertThrowsError(try StrandedListenBackThought.takeOnce(defaults: defaults) { throw ReadFailed() })
        XCTAssertFalse(defaults.bool(forKey: StrandedListenBackThought.requeuedDefaultsKey))
        let later = StrandedListenBackThought.takeOnce(defaults: defaults) { [margin(id: "ij-thought-A", transcription: "failed")] }
        XCTAssertEqual(later.map(\.id), ["ij-thought-A"])
    }

    // MARK: Helpers

    private func makePath() -> String {
        let path = FileManager.default.temporaryDirectory.appending(path: "sessionkit-stranded-thought-\(UUID().uuidString).sqlite").path
        paths.append(path)
        return path
    }

    private func makeDefaults() -> UserDefaults {
        let suite = "sessionkit-stranded-thought-\(UUID().uuidString)"
        suites.append(suite)
        return UserDefaults(suiteName: suite)!
    }

    private func makeStore(path: String) throws -> SQLiteSessionStore {
        let store = try SQLiteSessionStore(path: path)
        let item = Item(id: "item-text", title: "Text", mediaType: "text", text: "Source.", externalReference: nil, status: "ready")
        try store.saveItem(item)
        for id in ["session-A", "session-B"] {
            try store.saveSession(Session(
                id: id, itemId: item.id, status: "in_progress", phase: .itemPlayback, currentTargetType: .itemTextTTS,
                currentTargetId: item.id, position: Position(), completionPercent: 0, playbackRate: 1
            ))
        }
        return store
    }

    private func margin(id: String, transcription: String, words: String? = nil, audio: Bool = true, createdAt: TimeInterval = 1) -> Interjection {
        Interjection(
            id: id, itemId: "item-text", sessionId: "session-A", targetType: .item, targetId: "item-text",
            createdAt: Date(timeIntervalSince1970: createdAt), roughPercent: 0,
            anchor: Anchor(anchorType: .text, startChar: 0, endChar: 7, anchorBefore: "Source.", anchorAfter: ""),
            audioPath: audio ? "interjections/\(id).m4a" : nil, audioStatus: audio ? "saved" : "discarded",
            transcriptionStatus: transcription, transcript: words, cleanedTranscript: nil, displayText: words, status: "active"
        )
    }
}
