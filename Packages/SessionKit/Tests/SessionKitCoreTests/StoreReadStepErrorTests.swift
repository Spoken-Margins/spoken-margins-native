import Foundation
import XCTest
import SQLite3
@testable import SessionKit
@testable import SessionKitPersistence

/// A read whose step fails part way must throw, never hand back the rows it got so far as if they were all (#6386).
/// The store's main read path stopped at the first step that wasn't a row, so an error looked like the end of the
/// table: the Listen Back purge then read "no Margins" on a failed read and deleted the item with its Margins.
///
/// The faults are real SQLite errors on the store's own connection: a progress handler interrupts the running
/// statement (`SQLITE_INTERRUPT`), or a second connection holds the database in exclusive mode (`SQLITE_BUSY`).
final class StoreReadStepErrorTests: XCTestCase {
    private var path = ""

    override func setUpWithError() throws {
        path = FileManager.default.temporaryDirectory.appending(path: "read-step-error-\(UUID().uuidString).sqlite").path
    }

    override func tearDown() {
        for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + suffix) }
    }

    private func week(_ id: String = "listen-back-2026-12-02") -> Item {
        Item(id: id, title: "Your week · Dec 2–8", mediaType: ListenBackItem.mediaType, text: "Your week.", externalReference: id,
             status: "ready", externalReferenceType: ListenBackItem.referenceType,
             media: ItemMedia(sourceType: .nativeMediaFile, url: "file:///tmp/ListenBack/week.m4a", durationMs: 60_000))
    }

    private func margin(_ id: String, on itemId: String) -> Interjection {
        Interjection(
            id: id, itemId: itemId, sessionId: "s", targetType: .item, targetId: itemId, createdAt: Date(), roughPercent: 0,
            anchor: Anchor(anchorType: .media, startChar: 0, endChar: 0, anchorBefore: "", anchorAfter: "", mediaTimeMs: 1_000),
            audioPath: nil, audioStatus: "discarded", transcriptionStatus: "transcribed", transcript: "x", cleanedTranscript: nil,
            displayText: "x", status: "active")
    }

    /// Interrupts the running statement whose SQL contains `marker`, once it has used `budget` progress callbacks.
    final class StepFault {
        let connection: OpaquePointer
        let marker: String
        var budget = Int.max
        var calls = 0
        var interrupts = 0

        init(connection: OpaquePointer, marker: String) {
            self.connection = connection
            self.marker = marker
        }

        fileprivate func shouldInterrupt() -> Bool {
            var statement = sqlite3_next_stmt(connection, nil)
            while let current = statement {
                if sqlite3_stmt_busy(current) != 0, let sql = sqlite3_sql(current), String(cString: sql).contains(marker) {
                    calls += 1
                    if calls > budget { interrupts += 1; return true }
                    return false
                }
                statement = sqlite3_next_stmt(connection, current)
            }
            return false
        }
    }

    /// Puts `fault` on the pooled reader the store's next read will take: the pool hands back the last one checked in.
    private func install(_ fault: (OpaquePointer) -> StepFault, on store: SQLiteSessionStore) throws -> StepFault {
        let pool = try XCTUnwrap(store.readConnections, "the store must read on pooled WAL connections")
        let reader = try XCTUnwrap(pool.checkOut())
        let installed = fault(reader)
        sqlite3_progress_handler(reader, 1, { context in
            Unmanaged<StepFault>.fromOpaque(context!).takeUnretainedValue().shouldInterrupt() ? 1 : 0
        }, Unmanaged.passUnretained(installed).toOpaque())
        pool.checkIn(reader)
        return installed
    }

    private static let marginRowsMarker = "kind IN (?, ?) AND item_id = ?"

    /// The purge's guard: a Margin read that fails must keep the week and its Margins, not read as "none" and delete.
    func testAFailedMarginReadNeverLetsThePurgeDeleteMargins() throws {
        let store = try SQLiteSessionStore(path: path)
        let item = week()
        try store.saveItem(item)
        for id in ["ij-1", "ij-2", "ij-3"] { try store.saveInterjection(margin(id, on: item.id)) }
        XCTAssertEqual(try store.loadInterjections(itemId: item.id).count, 3)

        let fault = try install({ StepFault(connection: $0, marker: Self.marginRowsMarker) }, on: store)
        fault.budget = 0
        XCTAssertThrowsError(try store.purgeGeneratedItem(id: item.id), "a failed Margin read must stop the purge")
        XCTAssertGreaterThan(fault.interrupts, 0, "the fault must have fired on the purge's Margin read")
        withExtendedLifetime(fault) {}

        fault.budget = .max
        XCTAssertNotNil(try store.loadItemSummary(id: item.id), "the week is kept")
        XCTAssertEqual(try store.loadInterjections(itemId: item.id).count, 3, "its Margins are kept")
    }

    /// The generic read: a step that fails after some rows throws instead of returning a short list.
    func testAStepErrorPartWayThroughARowReadThrows() throws {
        let store = try SQLiteSessionStore(path: path)
        try store.saveItem(week())
        for index in 0..<40 { try store.saveInterjection(margin("ij-\(index)", on: week().id)) }

        let fault = try install({ StepFault(connection: $0, marker: Self.marginRowsMarker) }, on: store)
        XCTAssertEqual(try store.loadInterjections(itemId: week().id).count, 40)
        let fullRead = fault.calls
        XCTAssertGreaterThan(fullRead, 4, "the read must take enough progress callbacks to stop it part way")

        fault.calls = 0
        fault.budget = fullRead / 2
        XCTAssertThrowsError(try store.loadInterjections(itemId: week().id), "a read cut short must throw, not return part")
        XCTAssertEqual(fault.interrupts, 1)
        withExtendedLifetime(fault) {}
    }

    /// The episode-map clean-up removes a job's whole folder when it has no map and only the transient files when it
    /// has one. A map read that fails must keep the job for the next pass, never read as "no map".
    func testAFailedMapReadKeepsTheExpiredJobsFolder() throws {
        let store = try SQLiteSessionStore(path: path)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        try store.saveEpisodeMapPreparationJob(EpisodeMapPreparationJob(
            id: AutomaticEpisodeMapJobs.jobId(itemId: "mapped"), itemId: "mapped", policy: .whileCharging,
            requestedAt: now.addingTimeInterval(-8 * 24 * 3600), isCancelled: false))
        try store.saveEditionFingerprintSpine(EditionFingerprintSpineArtifact(id: "spine-mapped", itemId: "mapped", landmarks: []))
        XCTAssertEqual(EpisodeMapJobCleanup.expiredJobs(now: now, store: store).map(\.hasMap), [true])

        let fault = try install({ StepFault(connection: $0, marker: "kind = 'edition_fingerprint_spine' AND item_id") }, on: store)
        fault.budget = 0
        XCTAssertEqual(EpisodeMapJobCleanup.expiredJobs(now: now, store: store), [], "an unread map state is not a missing map")
        let first = EpisodeMapJobCleanup.ExpiredJob(jobId: AutomaticEpisodeMapJobs.jobId(itemId: "mapped"), itemId: "mapped", hasMap: true)
        XCTAssertEqual(EpisodeMapJobCleanup.stillExpired([first], now: now, store: store), [])
        XCTAssertGreaterThan(fault.interrupts, 0)
        withExtendedLifetime(fault) {}
    }

    /// The auditor's case: another connection holds the database in exclusive mode, so the reader's first step is BUSY.
    func testAReadBlockedByAnExclusiveLockThrows() throws {
        let store = try SQLiteSessionStore(path: path)
        let item = week()
        try store.saveItem(item)
        try store.saveInterjection(margin("ij-1", on: item.id))
        XCTAssertEqual(try store.loadInterjections(itemId: item.id).count, 1)

        var other: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(path, &other, SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
        defer { sqlite3_close(other) }
        XCTAssertEqual(sqlite3_exec(other, "PRAGMA locking_mode=EXCLUSIVE;", nil, nil, nil), SQLITE_OK)
        let locked = sqlite3_exec(other, "BEGIN EXCLUSIVE; UPDATE records SET updated_at = updated_at WHERE id = 'ij-1';", nil, nil, nil)
        try XCTSkipIf(locked != SQLITE_OK, "the second connection could not take the exclusive lock (\(locked)); the interrupt tests cover the class")

        // A fresh reader, so no page cache or open snapshot answers without touching the file.
        store.readConnections?.close()
        store.readConnections = ReadConnectionPool(path: path, limit: 2)
        XCTAssertThrowsError(try store.loadInterjections(itemId: item.id), "a BUSY read must throw, not read as no Margins")
        sqlite3_exec(other, "ROLLBACK;", nil, nil, nil)
    }
}
