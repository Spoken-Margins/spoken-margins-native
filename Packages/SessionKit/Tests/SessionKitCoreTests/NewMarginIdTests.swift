import Foundation
import SQLite3
import XCTest
@testable import SessionKit
import SessionKitPersistence

/// #6182: a new Margin's id was "Margins loaded + 1", and the save is an upsert. A row set aside in quarantine, or a
/// moved Margin removed by Undo, dropped the count, so the next Margin took an id a live Margin held and replaced its
/// record; that Margin's recording stayed on disk with nothing pointing at it. These tests use a real SQLite file, real
/// recording files and the real engine and draft recovery.
final class NewMarginIdTests: XCTestCase {
    private let profile = RuntimeCapabilityProfile(
        id: "phone-tablet-online",
        displayName: "Phone/Tablet Online",
        capabilities: [
            "sync": ["canonical_persistence"],
            "playback": ["realtime_tts"],
            "interjection": ["record_audio", "capture_text_anchor"]
        ]
    )

    private let article = Item(
        id: "item-article", title: "Article", mediaType: "text",
        text: "First sentence. Second sentence carries the thought on. Third sentence.",
        externalReference: nil, status: "ready"
    )

    private var directory: URL!
    private var journal: RecordingDraftJournal!
    private var store: SQLiteSessionStore!
    private var engine: SessionEngine!
    private var recorder: FileRecorder!
    private var sessionId: String!
    private var databasePath: String { directory.appending(path: "library.sqlite").path }

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appending(path: "new-margin-id-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        journal = RecordingDraftJournal(directory: RecordingDraftJournal.standardDirectory(applicationSupport: directory))
        store = try SQLiteSessionStore(path: databasePath)
        try store.saveItem(article)
        recorder = FileRecorder(directory: directory)
        engine = SessionEngine(profile: profile, repository: store, audio: NoopAudioPlaybackClient(), recorder: recorder)
        engine.recordingDraftJournal = journal
        _ = try engine.startSession(itemId: article.id)
        sessionId = try XCTUnwrap(engine.currentSession?.id)
    }

    override func tearDownWithError() throws {
        engine = nil
        store = nil
        try? FileManager.default.removeItem(at: directory)
    }

    /// Writes a real file per recording, each under a name of its own.
    private final class FileRecorder: RecordingClient {
        let directory: URL
        private(set) var recordings: [String] = []
        private var active: String?

        init(directory: URL) { self.directory = directory }

        func beginRecording() throws {
            let relative = "SpokenMargins/interjections/margin-\(recordings.count + 1).m4a"
            let file = directory.appending(path: relative)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("audio for \(relative)".utf8).write(to: file)
            recordings.append(relative)
            active = relative
        }

        func restartCapture() throws { try beginRecording() }
        func recordingInProgressRef() -> String? { active }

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

    // MARK: - Helpers

    /// Records one spoken Margin through the engine and returns the file it was recorded to.
    @discardableResult
    private func record() throws -> String {
        _ = try engine.beginInterjection()
        let file = try XCTUnwrap(recorder.recordingInProgressRef())
        _ = try engine.finishInterjection(audioRef: nil)
        return file
    }

    /// Each Margin of the session by id, with the file it plays.
    private func audioById() throws -> [String: String] {
        Dictionary(uniqueKeysWithValues: try store.loadInterjections(sessionId: sessionId).map { ($0.id, $0.audioPath ?? "") })
    }

    /// Writes bytes this build can't decode into a Margin's row, the way a newer build's row looks to an older one.
    private func damage(_ marginId: String) throws {
        try execute("UPDATE records SET payload = '{\"id\":\"\(marginId)\",\"newerShape\":true}' WHERE kind = 'interjection' AND id = '\(sessionId!)::\(marginId)';")
    }

    private func execute(_ sql: String) throws {
        var database: OpaquePointer?
        guard sqlite3_open_v2(databasePath, &database, SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            throw SessionKitError.persistenceFailed("test_open")
        }
        defer { sqlite3_close(database) }
        guard sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK else { throw SessionKitError.persistenceFailed("test_exec") }
    }

    private func payload(of marginId: String) throws -> String {
        var database: OpaquePointer?
        var statement: OpaquePointer?
        guard sqlite3_open_v2(databasePath, &database, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            throw SessionKitError.persistenceFailed("test_open")
        }
        defer { sqlite3_finalize(statement); sqlite3_close(database) }
        sqlite3_prepare_v2(database, "SELECT payload FROM records WHERE kind = 'interjection' AND id = '\(sessionId!)::\(marginId)';", -1, &statement, nil)
        guard sqlite3_step(statement) == SQLITE_ROW, let raw = sqlite3_column_text(statement, 0) else {
            throw SessionKitError.persistenceFailed("test_payload")
        }
        return String(cString: raw)
    }

    /// Puts a quarantined Margin's original bytes back, as a build that reads them would see them, and reopens the store,
    /// which restores every row it can read (#1052).
    private func restoreFromQuarantine(_ marginId: String, original: String) throws {
        let escaped = original.replacingOccurrences(of: "'", with: "''")
        try execute("UPDATE quarantined_records SET payload = '\(escaped)' WHERE kind = 'interjection' AND id = '\(sessionId!)::\(marginId)';")
        store = nil
        store = try SQLiteSessionStore(path: databasePath)
    }

    // MARK: - The pick

    func testWithNoGapsTheIdIsTheOldCountPlusOne() {
        XCTAssertEqual(NewMarginId.pick(targetType: .item, liveIds: [], setAsideIds: []), "ij-001")
        XCTAssertEqual(NewMarginId.pick(targetType: .item, liveIds: ["ij-001", "ij-002"], setAsideIds: []), "ij-003")
        XCTAssertEqual(NewMarginId.pick(targetType: .item, liveIds: ["ij-001", "ij-written-a"], setAsideIds: []), "ij-003",
                       "a written Margin still counts, as before")
        XCTAssertEqual(NewMarginId.pick(targetType: .assistantTurn, liveIds: ["ij-001"], setAsideIds: []), "ij-ai-002")
    }

    func testTheIdIsPastEveryNumberHeldLiveOrSetAside() {
        XCTAssertEqual(NewMarginId.pick(targetType: .item, liveIds: ["ij-001", "ij-003"], setAsideIds: ["ij-002"]), "ij-004")
        XCTAssertEqual(NewMarginId.pick(targetType: .item, liveIds: ["ij-001", "ij-002"], setAsideIds: ["ij-003"]), "ij-004")
        XCTAssertEqual(NewMarginId.pick(targetType: .item, liveIds: ["ij-001", "ij-007"], setAsideIds: []), "ij-008")
        XCTAssertEqual(NewMarginId.pick(targetType: .assistantTurn, liveIds: ["ij-ai-001", "ij-005"], setAsideIds: ["ij-ai-004"]),
                       "ij-ai-005", "each prefix counts its own numbers")
        XCTAssertEqual(NewMarginId.pick(targetType: .item, liveIds: ["ij-1000"], setAsideIds: []), "ij-1001")
    }

    // MARK: - Real store, real engine

    func testAMiddleRowInQuarantineLeavesTheLaterMarginAndItsRecordingAlone() throws {
        try record(); try record(); try record()
        let before = try audioById()
        XCTAssertEqual(before.keys.sorted(), ["ij-001", "ij-002", "ij-003"])
        let original = try payload(of: "ij-002")
        try damage("ij-002")
        XCTAssertEqual(try audioById().keys.sorted(), ["ij-001", "ij-003"], "the read sets ij-002 aside")
        XCTAssertEqual(try store.quarantinedRecordCount(), 1)

        let fourth = try record()

        let after = try audioById()
        XCTAssertEqual(after.keys.sorted(), ["ij-001", "ij-003", "ij-004"])
        XCTAssertEqual(after["ij-003"], before["ij-003"], "ij-003 still plays its own recording")
        XCTAssertEqual(after["ij-004"], fourth)

        try restoreFromQuarantine("ij-002", original: original)
        let restored = try audioById()
        XCTAssertEqual(restored.keys.sorted(), ["ij-001", "ij-002", "ij-003", "ij-004"])
        XCTAssertEqual(try store.quarantinedRecordCount(), 0)
        for id in ["ij-001", "ij-002", "ij-003"] { XCTAssertEqual(restored[id], before[id], id) }
        XCTAssertEqual(Set(restored.values).count, 4, "four Margins, four recordings")
    }

    func testTheLastRowInQuarantineKeepsItsIdForItsRestore() throws {
        try record(); try record(); try record()
        let before = try audioById()
        let original = try payload(of: "ij-003")
        try damage("ij-003")
        _ = try audioById()

        let fourth = try record()
        XCTAssertEqual(try audioById()["ij-004"], fourth, "not ij-003, which the row in quarantine still holds")

        try restoreFromQuarantine("ij-003", original: original)
        let restored = try audioById()
        XCTAssertEqual(restored.keys.sorted(), ["ij-001", "ij-002", "ij-003", "ij-004"])
        XCTAssertEqual(restored["ij-003"], before["ij-003"])
        XCTAssertEqual(try store.quarantinedRecordCount(), 0)
    }

    func testAMovedMarginRemovedByUndoLeavesTheLaterMarginAlone() throws {
        try record(); try record()
        var moved = try XCTUnwrap(try store.loadInterjections(sessionId: sessionId).first)
        moved.id = LiveMarginMove.movedMarginId(liveMarginId: "live-1")
        moved.audioPath = "SpokenMargins/interjections/moved.m4a"
        try store.saveInterjection(moved)
        let third = try record()
        XCTAssertEqual(try audioById()["ij-004"], third, "three Margins held, so the next is ij-004")

        // Undo of the Move hard-deletes its row (`deleteMovedMargin`, which also needs the origin this test leaves out).
        try execute("DELETE FROM records WHERE kind = 'interjection' AND id = '\(sessionId!)::\(moved.id)';")
        let fifth = try record()

        let after = try audioById()
        XCTAssertEqual(after.keys.sorted(), ["ij-001", "ij-002", "ij-004", "ij-005"])
        XCTAssertEqual(after["ij-004"], third, "ij-004 keeps its recording")
        XCTAssertEqual(after["ij-005"], fifth)
    }

    func testARecoveredRecordingAfterAQuarantineTakesAFreshIdAndARetryAddsNothing() throws {
        try record(); try record(); try record()
        let before = try audioById()
        try damage("ij-002")
        _ = try audioById()

        // Killed while recording: the launch recovers the file as a Margin.
        _ = try engine.beginInterjection()
        let file = try XCTUnwrap(recorder.recordingInProgressRef())
        let note = try XCTUnwrap(try journal.load().drafts.first)
        engine = nil
        let reconciler = RecordingDraftReconciler(
            journal: journal, repository: store, applicationSupport: directory, isDecodable: { _ in true })
        let outcomes = try reconciler.reconcile(savedAudioPaths: { try self.store.allMarginAudioPaths() }).map(\.outcome)
        XCTAssertEqual(outcomes, [.recovered(interjectionId: "ij-004")])
        XCTAssertEqual(try audioById()["ij-003"], before["ij-003"], "ij-003 keeps its recording")
        XCTAssertEqual(try audioById()["ij-004"], file)

        // Killed again before the note was removed: the next launch knows the recording and adds nothing.
        try journal.write(note)
        XCTAssertEqual(try reconciler.reconcile(savedAudioPaths: { try self.store.allMarginAudioPaths() }).map(\.outcome),
                       [.alreadySaved])
        XCTAssertEqual(try audioById().count, 3)
    }

    func testTheStorePicksTheIdWhateverIdTheMarginCameWith() throws {
        try record()
        let held = try XCTUnwrap(try store.loadInterjections(sessionId: sessionId).first)
        var copy = held
        copy.audioPath = "SpokenMargins/interjections/other.m4a"
        let stored = try store.saveNewInterjection(copy)
        XCTAssertEqual(stored.id, "ij-002", "the id it came with (ij-001) is never used to replace a row")
        XCTAssertEqual(try audioById(), ["ij-001": held.audioPath ?? "", "ij-002": "SpokenMargins/interjections/other.m4a"])
    }
}
