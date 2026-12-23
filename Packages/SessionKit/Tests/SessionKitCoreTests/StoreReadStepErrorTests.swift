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
/// statement (`SQLITE_INTERRUPT`). A second connection holding the database in exclusive mode, the audit's sketch, can't
/// take that lock while the store is open (it gets SQLITE_BUSY itself), so it can't force a reader's step to fail.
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
        /// How many statements it stops in all; a passing fault stops one and lets the retry through.
        var maxInterrupts = Int.max

        init(connection: OpaquePointer, marker: String) {
            self.connection = connection
            self.marker = marker
        }

        fileprivate func shouldInterrupt() -> Bool {
            var statement = sqlite3_next_stmt(connection, nil)
            while let current = statement {
                if sqlite3_stmt_busy(current) != 0, let sql = sqlite3_sql(current), String(cString: sql).contains(marker) {
                    calls += 1
                    if calls > budget, interrupts < maxInterrupts { interrupts += 1; return true }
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

        // Late in the read, so rows were already handed over: SQLite sorts (ORDER BY) before the first row, and a failure
        // there is retried from the start instead. One after a row can't be, so it throws at once.
        fault.calls = 0
        fault.budget = fullRead - 2
        XCTAssertThrowsError(try store.loadInterjections(itemId: week().id), "a read cut short must throw, not return part")
        XCTAssertEqual(fault.interrupts, 1, "a failure after rows is not retried row by row")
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

    /// A step that fails before any row is handed over (a reader meeting a lock as it begins) is tried again, so a
    /// passing failure never reaches the caller as an error.
    func testAFirstStepThatFailsOnceIsReadAgain() throws {
        let store = try SQLiteSessionStore(path: path)
        let item = week()
        try store.saveItem(item)
        for id in ["ij-1", "ij-2", "ij-3"] { try store.saveInterjection(margin(id, on: item.id)) }

        let fault = try install({ StepFault(connection: $0, marker: Self.marginRowsMarker) }, on: store)
        fault.budget = 0
        fault.maxInterrupts = 1
        XCTAssertEqual(try store.loadInterjections(itemId: item.id).count, 3, "the retried read gives every row")
        XCTAssertEqual(fault.interrupts, 1)
        withExtendedLifetime(fault) {}
    }

    private static let itemRowsMarker = "length(CAST(i.payload AS BLOB)), d.payload"
    private static let sharedTalliesMarker = "SELECT layer.item_id, COUNT(note.id)"

    /// The launch's Library read: a count that keeps failing is left empty and named, and the rows still come back,
    /// so a passing lock never tells the listener their Library can't be opened (#6386 review).
    func testTheLibraryReadKeepsItsRowsWhenATallyKeepsFailing() throws {
        let store = try SQLiteSessionStore(path: path)
        try store.saveItem(week())
        try store.saveInterjection(margin("ij-1", on: week().id))

        let fault = try install({ StepFault(connection: $0, marker: Self.sharedTalliesMarker) }, on: store)
        fault.budget = 0
        let read = try LibraryReadSnapshot.read(store: store)
        XCTAssertEqual(read.items.map(\.id), [week().id], "the rows are read")
        XCTAssertEqual(read.marginCountsByItemId[week().id], 1, "the other counts are read")
        XCTAssertTrue(read.sharedMarginsByItemId.isEmpty)
        XCTAssertEqual(read.unreadParts, ["sharedMargins"])
        XCTAssertGreaterThanOrEqual(fault.interrupts, StoreReadRetry.attempts, "it was retried before it was left empty")
        withExtendedLifetime(fault) {}
    }

    /// The items are the Library, and the launch's folder clean-up deletes on them: a passing failure is retried, and
    /// one that keeps failing throws, with the "couldn't read" wording, not the incompatible-build one.
    func testTheLibraryReadRetriesItsItemsAndThrowsOnlyWhenTheyKeepFailing() throws {
        let store = try SQLiteSessionStore(path: path)
        try store.saveItem(week())

        let fault = try install({ StepFault(connection: $0, marker: Self.itemRowsMarker) }, on: store)
        fault.budget = 0
        fault.maxInterrupts = 1
        XCTAssertEqual(try LibraryReadSnapshot.read(store: store).items.map(\.id), [week().id], "one failure is retried")

        fault.interrupts = 0
        fault.maxInterrupts = .max
        XCTAssertThrowsError(try LibraryReadSnapshot.read(store: store)) { error in
            XCTAssertTrue(StoreReadRetry.isStepError(error), "\(error)")
            XCTAssertTrue(LibraryOpenFailureText.message(for: error).hasPrefix("Spoken Margins couldn't read your library just now."))
        }
        withExtendedLifetime(fault) {}
    }

    /// Puts `fault` on the store's writer connection, the one a read inside `withSessionTransaction` uses.
    private func installOnWriter(_ store: SQLiteSessionStore, marker: String) throws -> StepFault {
        let writer = try XCTUnwrap(store.db)
        let installed = StepFault(connection: writer, marker: marker)
        sqlite3_progress_handler(writer, 1, { context in
            Unmanaged<StepFault>.fromOpaque(context!).takeUnretainedValue().shouldInterrupt() ? 1 : 0
        }, Unmanaged.passUnretained(installed).toOpaque())
        return installed
    }

    private static let hasItemRowMarker = "UNION ALL SELECT 1 FROM quarantined_records WHERE kind = ?1 AND id = ?2"

    /// Inside a transaction a failed step is never tried again (#6422 audit). An IOERR or NOMEM there makes SQLite roll
    /// the whole transaction back; a retry that then succeeds would let the caller's later writes commit one by one, and
    /// `LiveMarginMove`'s "if anything throws, nothing is left written" would break. The read throws, the transaction
    /// rolls back, and nothing it wrote is kept. (An interrupt leaves a read-only transaction open, so the test can't
    /// show the rollback itself; it shows the retry that would carry on past one doesn't happen.)
    func testAFailedExistenceCheckInsideATransactionIsNotRetriedAndNothingIsKept() throws {
        let store = try SQLiteSessionStore(path: path)
        let item = week()
        try store.saveItem(item)

        let fault = try installOnWriter(store, marker: Self.hasItemRowMarker)
        fault.budget = 0
        fault.maxInterrupts = 1
        XCTAssertThrowsError(try store.withSessionTransaction {
            try store.saveInterjection(margin("moved-1", on: item.id))
            guard try store.hasItemRow(id: item.id) else { return }
            try store.saveInterjection(margin("moved-2", on: item.id))
        }, "a step that fails inside a transaction must fail the transaction")
        XCTAssertEqual(fault.interrupts, 1, "the fault must have fired on the check")
        withExtendedLifetime(fault) {}

        XCTAssertEqual(try store.loadInterjections(itemId: item.id).count, 0, "nothing the transaction wrote is kept")
        XCTAssertTrue(try store.hasItemRow(id: item.id), "outside a transaction the store reads as before")
    }

    /// The row loop's first-step retry follows the same rule inside a transaction.
    func testAFailedRowReadInsideATransactionIsNotRetriedAndNothingIsKept() throws {
        let store = try SQLiteSessionStore(path: path)
        let item = week()
        try store.saveItem(item)
        try store.saveInterjection(margin("ij-1", on: item.id))

        let fault = try installOnWriter(store, marker: Self.marginRowsMarker)
        fault.budget = 0
        fault.maxInterrupts = 1
        XCTAssertThrowsError(try store.withSessionTransaction {
            try store.saveInterjection(margin("ij-2", on: item.id))
            _ = try store.loadInterjections(itemId: item.id)
            try store.saveInterjection(margin("ij-3", on: item.id))
        }, "a row read that fails inside a transaction must fail the transaction")
        XCTAssertEqual(fault.interrupts, 1)
        withExtendedLifetime(fault) {}

        XCTAssertEqual(try store.loadInterjections(itemId: item.id).map(\.id), ["ij-1"], "nothing the transaction wrote is kept")
    }

    /// The guided tour's refresh reads the saved tour inside its transaction and falls back to the bundled copy when
    /// there is none. A read that fails is not "none": the listener's saved tour must not be overwritten by the bundled
    /// copy (and after an IOERR's rollback, that write would commit on its own).
    func testAFailedTourReadNeverOverwritesTheSavedTourWithTheBundledCopy() throws {
        let store = try SQLiteSessionStore(path: path)
        var saved = week("guided-tour")
        saved.text = "Text from an earlier download."
        try store.saveItem(saved)
        var bundled = week("guided-tour")
        bundled.text = "Bundled text."

        let fault = try installOnWriter(store, marker: "SELECT kind, id, payload FROM records WHERE kind = ? AND id = ?")
        fault.budget = 0
        fault.maxInterrupts = 1
        XCTAssertThrowsError(try OnboardingAndOfflineAssetWrites.applyGuidedTour(
            itemId: saved.id, fallback: bundled, edit: { $0.title = "Fresh tour" },
            asset: AudioAsset(id: "tour-audio", itemId: saved.id, audioSourceType: .nativeMediaFile,
                              availability: .localPhone, url: "u", title: "Tour"),
            timeline: SourceTranscriptTimeline(id: "tour-timeline", itemId: saved.id, createdAt: Date(),
                                               timeline: TranscriptTimeline(segments: [], chapters: [])),
            in: store), "a failed read of the saved tour must fail the refresh")
        XCTAssertEqual(fault.interrupts, 1)
        withExtendedLifetime(fault) {}

        XCTAssertEqual(try store.loadItem(id: saved.id).text, "Text from an earlier download.", "the saved tour is kept")
    }

    func testRetryingRunsAStepErrorAgainAndNothingElse() throws {
        var tries = 0
        XCTAssertEqual(try StoreReadRetry.retrying { () throws -> Int in
            tries += 1
            if tries < 3 { throw SessionKitError.persistenceFailed("step_query:5") }
            return 7
        }, 7)
        XCTAssertEqual(tries, 3)

        tries = 0
        XCTAssertThrowsError(try StoreReadRetry.retrying { () throws -> Int in
            tries += 1
            throw SessionKitError.persistenceFailed("prepare_query")
        })
        XCTAssertEqual(tries, 1, "a statement that can't be prepared fails the same way every time")

        tries = 0
        var told = 0
        let fallback = try StoreReadRetry.retrying(orIfStillFailing: false, onFallback: { _ in told += 1 }) { () throws -> Bool in
            tries += 1
            throw SessionKitError.persistenceFailed("step_has_active_interjection:4")
        }
        XCTAssertFalse(fallback)
        XCTAssertEqual(tries, StoreReadRetry.attempts)
        XCTAssertEqual(told, 1)
        XCTAssertThrowsError(try StoreReadRetry.retrying(orIfStillFailing: false) { () throws -> Bool in
            throw SessionKitError.persistenceFailed("unsupported_schema_version:9")
        }, "only a step error falls back")
    }

    func testTheOpenFailureWordingKeepsTheIncompatibleBuildLineForAnythingButAReadError() {
        let incompatible = LibraryOpenFailureText.message(for: SessionKitError.persistenceFailed("unsupported_schema_version:9"))
        XCTAssertTrue(incompatible.hasPrefix("This build could not open your existing library. This attempt did not reset it. "
            + "Do not use Reset Library or delete the app; install a compatible build and try again. Details: "))
        let readError = LibraryOpenFailureText.message(for: SessionKitError.persistenceFailed("step_query:10"))
        XCTAssertTrue(readError.hasPrefix("Spoken Margins couldn't read your library just now. Nothing was changed or reset."))
        XCTAssertFalse(readError.contains("compatible build"))
    }
}
