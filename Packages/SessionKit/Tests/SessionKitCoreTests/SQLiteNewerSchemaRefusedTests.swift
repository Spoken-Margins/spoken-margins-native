import Foundation
import XCTest
import SessionKit
import SessionKitPersistence

/// A Library written by a later build (a higher `schema_version`) must be refused, and left exactly as it is.
/// The guard in `SQLiteSessionStore.migrate()` had no test that ran it: StoreReadStepErrorTests only throws the
/// error's text by hand, so removing the guard passed every test. Without it this build opens the newer Library,
/// reads rows it may not understand and writes its own, lower version number over the newer one.
final class SQLiteNewerSchemaRefusedTests: XCTestCase {
    private var path = ""

    override func setUpWithError() throws {
        path = FileManager.default.temporaryDirectory.appending(path: "sessionkit-newer-\(UUID().uuidString).sqlite").path
    }

    override func tearDown() {
        for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + suffix) }
    }

    private func seedLibrary(schemaVersion: String) throws {
        try StoreRawSQL.execute([
            "CREATE TABLE metadata (key TEXT PRIMARY KEY, value TEXT NOT NULL);",
            "INSERT INTO metadata(key,value) VALUES('schema_version','\(schemaVersion)');",
            "CREATE TABLE records (kind TEXT NOT NULL, id TEXT NOT NULL, session_id TEXT, item_id TEXT, payload TEXT NOT NULL, updated_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP, PRIMARY KEY(kind,id));",
            "CREATE TABLE quarantined_records (kind TEXT NOT NULL, id TEXT NOT NULL, payload TEXT NOT NULL, decode_error TEXT NOT NULL, quarantined_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP, PRIMARY KEY(kind,id));",
            #"INSERT INTO records(kind,id,item_id,payload) VALUES('item','item-future','item-future','{"id":"item-future","title":"From a later build","mediaType":"text","text":"Still here.","status":"ready"}');"#
        ], at: path)
    }

    func testALibraryFromALaterBuildIsRefusedAndItsVersionIsLeftAlone() throws {
        let newer = SQLiteSessionStore.currentSchemaVersion + 1
        try seedLibrary(schemaVersion: "\(newer)")
        let rowsBefore = try StoreRawSQL.rows("SELECT kind, id, payload FROM records ORDER BY kind, id;", at: path)

        XCTAssertThrowsError(try SQLiteSessionStore(path: path), "a Library from a later build must not open") {
            XCTAssertEqual($0 as? SessionKitError, .persistenceFailed("unsupported_schema_version:\(newer)"))
        }

        XCTAssertEqual(SQLiteSessionStore.schemaVersion(atPath: path), newer, "the later build's version must not be written over")
        XCTAssertEqual(try StoreRawSQL.rows("SELECT kind, id, payload FROM records ORDER BY kind, id;", at: path), rowsBefore)
    }

    func testAVersionThisBuildNeverWroteIsRefused() throws {
        try seedLibrary(schemaVersion: "0")
        XCTAssertThrowsError(try SQLiteSessionStore(path: path)) {
            XCTAssertEqual($0 as? SessionKitError, .persistenceFailed("unsupported_schema_version:0"))
        }
    }
}
