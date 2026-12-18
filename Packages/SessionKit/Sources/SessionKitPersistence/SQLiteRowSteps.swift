import Foundation
import SessionKit
import SQLite3

/// Steps a prepared statement to its end, calling `row` for each row. Any step result other than a row or the end
/// (BUSY, IOERR, CORRUPT, NOMEM, INTERRUPT) throws `persistenceFailed("step_<name>:<code>")`, so a read that fails
/// part way never looks like a shorter table (#6386). A bare `while sqlite3_step(...) == SQLITE_ROW` loop took
/// every error for the end of the rows: the Listen Back purge read "no Margins" on a failed read and deleted them.
/// `scripts/swift_scan_tests.py` refuses that loop in the persistence sources; read rows through this instead.
func forEachSQLiteRow(_ statement: OpaquePointer?, name: String, _ row: () throws -> Void) throws {
    while true {
        let step = sqlite3_step(statement)
        if step == SQLITE_DONE { return }
        guard step == SQLITE_ROW else { throw SessionKitError.persistenceFailed("step_\(name):\(step)") }
        try row()
    }
}

/// Steps a prepared statement once: true when it gave a row, false when it had none. Any other result throws, so a
/// failed lookup never reads as "no such row" (an existence check, a metadata value, one item's row).
func stepToFirstSQLiteRow(_ statement: OpaquePointer?, name: String) throws -> Bool {
    let step = sqlite3_step(statement)
    if step == SQLITE_ROW { return true }
    if step == SQLITE_DONE { return false }
    throw SessionKitError.persistenceFailed("step_\(name):\(step)")
}
