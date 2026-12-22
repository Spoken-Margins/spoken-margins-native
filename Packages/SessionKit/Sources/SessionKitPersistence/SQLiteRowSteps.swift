import Foundation
import SessionKit
import SQLite3

/// Steps a prepared statement to its end, calling `row` for each row. Any step result other than a row or the end
/// (BUSY, IOERR, CORRUPT, NOMEM, INTERRUPT) throws `persistenceFailed("step_<name>:<code>")`, so a read that fails
/// part way never looks like a shorter table (#6386). A bare `while sqlite3_step(...) == SQLITE_ROW` loop took
/// every error for the end of the rows: the Listen Back purge read "no Margins" on a failed read and deleted them.
/// `scripts/swift_scan_tests.py` refuses that loop in the persistence sources; read rows through this instead.
///
/// A step that fails before any row was handed over (a reader that met a lock as it began, an interrupt) is tried
/// again from the start, up to `StoreReadRetry.attempts` times in all: nothing was given out, so nothing repeats.
/// One that fails after a row throws at once; `StoreReadRetry.retrying` runs a whole read again for that.
///
/// Inside a transaction nothing is tried again (#6422 audit): an IOERR or NOMEM makes SQLite roll the whole transaction
/// back, and a retry that then succeeded would let the caller's later writes commit one by one. The read throws, so
/// `withTransaction` rolls back and its caller learns the transaction failed.
func forEachSQLiteRow(_ statement: OpaquePointer?, name: String, _ row: () throws -> Void) throws {
    let mayRetry = sqliteStepMayRetry(statement)
    var delivered = false
    var failures = 0
    while true {
        let step = sqlite3_step(statement)
        if step == SQLITE_DONE { return }
        guard step == SQLITE_ROW else {
            failures += 1
            if mayRetry, !delivered, failures < StoreReadRetry.attempts {
                sqlite3_reset(statement)
                continue
            }
            throw SessionKitError.persistenceFailed("step_\(name):\(step)")
        }
        delivered = true
        try row()
    }
}

/// Steps a prepared statement once: true when it gave a row, false when it had none. Any other result is tried again
/// from the start (`StoreReadRetry.attempts` in all) and then throws, so a failed lookup never reads as "no such row"
/// (an existence check, a metadata value, one item's row). Inside a transaction it throws at once, as
/// `forEachSQLiteRow` does.
func stepToFirstSQLiteRow(_ statement: OpaquePointer?, name: String) throws -> Bool {
    let mayRetry = sqliteStepMayRetry(statement)
    var failures = 0
    while true {
        let step = sqlite3_step(statement)
        if step == SQLITE_ROW { return true }
        if step == SQLITE_DONE { return false }
        failures += 1
        guard mayRetry, failures < StoreReadRetry.attempts else { throw SessionKitError.persistenceFailed("step_\(name):\(step)") }
        sqlite3_reset(statement)
    }
}

/// Whether a failed step on `statement` may be tried again: only when its connection has no transaction open, read
/// before the first step. A failed step inside one may have rolled it back (IOERR, NOMEM), and only the caller's
/// `withTransaction` can tell the caller so.
private func sqliteStepMayRetry(_ statement: OpaquePointer?) -> Bool {
    guard let connection = sqlite3_db_handle(statement) else { return false }
    return sqlite3_get_autocommit(connection) != 0
}

/// Runs a whole read again when it failed on a step error (#6386), for reads whose failure part way can't be retried
/// row by row. Only step errors are retried: a statement that can't be prepared, or a row that can't be decoded, fails
/// the same way every time.
public enum StoreReadRetry {
    /// Tries in all, the first included.
    public static let attempts = 3

    /// Whether `error` is a read's step failing (BUSY, IOERR, CORRUPT, NOMEM, INTERRUPT), not a statement or a row
    /// this build can't handle.
    public static func isStepError(_ error: Error) -> Bool {
        guard case .persistenceFailed(let reason)? = error as? SessionKitError else { return false }
        return reason.hasPrefix("step_")
    }

    /// `read`'s answer, run up to `attempts` times while it fails on a step error. Its last error is thrown.
    public static func retrying<T>(attempts: Int = attempts, _ read: () throws -> T) throws -> T {
        var tries = 0
        while true {
            tries += 1
            do {
                return try read()
            } catch let error where isStepError(error) && tries < attempts {
                continue
            }
        }
    }

    /// For a read that only adds to what is shown (a count, a mark): `fallback`, the answer it gave before #6386,
    /// when it still fails on a step error after `attempts` tries, and `onFallback` is told. Any other error is thrown
    /// as before. Never use it for a read a delete, a purge or a clean-up decides on: those must fail.
    public static func retrying<T>(
        attempts: Int = attempts, orIfStillFailing fallback: T, onFallback: (Error) -> Void = { _ in }, _ read: () throws -> T
    ) throws -> T {
        do {
            return try retrying(attempts: attempts, read)
        } catch let error where isStepError(error) {
            onFallback(error)
            return fallback
        }
    }
}

/// What the Library says when it could not be opened at launch.
public enum LibraryOpenFailureText {
    /// A read that kept failing (a lock, a disk error) is not a build that can't read this Library: it says so, and that
    /// relaunching tries again. Anything else keeps the incompatible-build wording.
    public static func message(for error: Error) -> String {
        let details = error.localizedDescription // what a bug report needs when the library will not open
        if StoreReadRetry.isStepError(error) {
            return "Spoken Margins couldn't read your library just now. Nothing was changed or reset. "
                + "Close the app and open it again to try again. Details: \(details)"
        }
        return "This build could not open your existing library. This attempt did not reset it. Do not use Reset Library "
            + "or delete the app; install a compatible build and try again. Details: \(details)"
    }
}
