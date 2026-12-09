import Foundation
import SQLite3
import XCTest
@testable import SessionKit
@testable import SessionKitPersistence

/// #4389: iOS flagged the app for 17 GB of disk writes in a day, and the heaviest stack was a read: the whole offline
/// ledger, sorted by `updated_at`, from `OfflineStorageLedger.presentationSnapshot`. SQLite sorted it in a temporary
/// B-tree that spilled to a temporary file, so every run wrote about 1.2 times the ledger. The whole-ledger reads now
/// walk the primary key, one item's read keeps its index, and every connection keeps whatever it still sorts in memory.
/// Real temporary SQLite throughout.
final class SQLiteTempStoreTests: XCTestCase {
    private func temporaryStorePath() -> String {
        FileManager.default.temporaryDirectory.appendingPathComponent("temp-store-\(UUID().uuidString).sqlite").path
    }

    private func removeStore(at path: String) {
        for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + suffix) }
    }

    private func plan(_ sql: String, in store: SQLiteSessionStore) -> [String] {
        store.withReadConnection { connection in
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(connection, "EXPLAIN QUERY PLAN " + sql, -1, &statement, nil) == SQLITE_OK else { return ["prepare failed"] }
            defer { sqlite3_finalize(statement) }
            var details: [String] = []
            while sqlite3_step(statement) == SQLITE_ROW { details.append(String(cString: sqlite3_column_text(statement, 3))) }
            return details
        }
    }

    private func tempStore(on connection: OpaquePointer?) -> Int32 {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(connection, "PRAGMA temp_store;", -1, &statement, nil) == SQLITE_OK else { return -1 }
        defer { sqlite3_finalize(statement) }
        return sqlite3_step(statement) == SQLITE_ROW ? sqlite3_column_int(statement, 0) : -1
    }

    /// The SQL the store runs: the two whole-ledger reads build no temporary B-tree, and one item's read still goes
    /// through the `item_id` index (#2507) rather than walking every row on the key to skip its small sort.
    func testLedgerReadsSortNothingAndTheItemReadKeepsItsIndex() throws {
        let path = temporaryStorePath()
        defer { removeStore(at: path) }
        let store = try SQLiteSessionStore(path: path)
        for (name, sql) in [
            ("whole", SQLiteSessionStore.ownedOfflineAssetsSQL), ("matching", SQLiteSessionStore.ownedOfflineAssetsMatchingSQL),
        ] {
            let steps = plan(sql, in: store)
            XCTAssertFalse(steps.isEmpty, name)
            XCTAssertFalse(steps.contains { $0.contains("TEMP B-TREE") }, "\(name) read sorts: \(steps)")
        }
        XCTAssertTrue(
            plan("SELECT kind, id, payload FROM records WHERE kind = ? ORDER BY updated_at, id;", in: store)
                .contains { $0.contains("TEMP B-TREE") },
            "the old order needs a temporary B-tree, so the check above can fail"
        )
        let byItem = plan(SQLiteSessionStore.ownedOfflineAssetsByItemSQL, in: store)
        XCTAssertTrue(byItem.contains { $0.contains("records_item_idx") }, "one item's read: \(byItem)")
    }

    func testEveryConnectionKeepsTemporaryDataInMemory() throws {
        let path = temporaryStorePath()
        defer { removeStore(at: path) }
        let store = try SQLiteSessionStore(path: path)
        // 2 is MEMORY. Outside a transaction a read runs on a pooled reader; inside one, on the writer.
        XCTAssertEqual(store.withReadConnection { tempStore(on: $0) }, 2, "pooled reader")
        XCTAssertEqual(try store.withSessionTransaction { store.withReadConnection { tempStore(on: $0) } }, 2, "writer")
    }

    #if canImport(Darwin)
    /// The bytes this process has written to files, counted as they are written rather than when the system flushes
    /// them, so the fixture's own writes don't land in a later window.
    private func bytesWritten() throws -> UInt64 {
        var info = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
        }
        guard result == 0 else { throw NSError(domain: "proc_pid_rusage", code: Int(result)) }
        return info.ri_logical_writes
    }

    /// 50,000 ledger rows, 25 MB with these paths: before the fix the snapshot's read wrote 27 MB to a temporary file on every
    /// run, and a sorted read on any connection did the same.
    func testReadingALargeLedgerWritesNothing() async throws {
        let path = temporaryStorePath()
        defer { removeStore(at: path) }
        let store = try SQLiteSessionStore(path: path)
        let checksum = String(repeating: "ab", count: 32)
        try store.withSessionTransaction {
            for index in 0..<50_000 {
                let item = "item-\(index % 618)"
                try store.saveOwnedOfflineAsset(OwnedOfflineAsset(
                    id: "prepared-chunk-\(UUID().uuidString)", itemId: item, category: .preparedChunk,
                    relativePath: "PreparedAudio/\(item)/chunk-\(index)-\(UUID().uuidString).caf",
                    byteCount: 30_000, checksumSHA256: checksum, isReproducible: true
                ))
            }
        }
        let ledger = OfflineStorageLedger(repository: store, rootDirectory: FileManager.default.temporaryDirectory)

        let beforeSnapshot = try bytesWritten()
        let snapshot = try await ledger.presentationSnapshot()
        let snapshotWrote = try bytesWritten() - beforeSnapshot
        XCTAssertEqual(snapshot.usedBytes, 50_000 * 30_000)
        XCTAssertLessThan(snapshotWrote, 1_000_000, "the snapshot's ledger read wrote \(snapshotWrote) bytes")

        let beforeSort = try bytesWritten()
        let sortedRows: Int = store.withReadConnection { connection in
            var statement: OpaquePointer?
            let sql = "SELECT payload FROM records WHERE kind = 'owned_offline_asset' ORDER BY updated_at, id;"
            guard sqlite3_prepare_v2(connection, sql, -1, &statement, nil) == SQLITE_OK else { return -1 }
            defer { sqlite3_finalize(statement) }
            var rows = 0
            while sqlite3_step(statement) == SQLITE_ROW { rows += 1 }
            return rows
        }
        let sortWrote = try bytesWritten() - beforeSort
        XCTAssertEqual(sortedRows, 50_000)
        XCTAssertLessThan(sortWrote, 1_000_000, "a sorted read on a pooled reader wrote \(sortWrote) bytes")
    }
    #endif
}
