import Foundation
import SessionKitPersistence

/// The open Library. Kotlin calls `core.open` once at launch, before any other method.
final class CoreContext: Sendable {
    let store: SQLiteSessionStore
    /// Private files that stay: recordings, originals, downloads.
    let files: URL
    /// Private files Android may delete at any time.
    let cache: URL

    init(store: SQLiteSessionStore, files: URL, cache: URL) { self.store = store; self.files = files; self.cache = cache }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var opened: CoreContext?

    static func current() throws -> CoreContext {
        guard let context = lock.withLock({ opened }) else { throw CoreFailure("not_open", "The Library isn't open yet.") }
        return context
    }

    static func open(files: URL, cache: URL) throws {
        try lock.withLock {
            if let opened, opened.files == files { return }
            try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
            let store = try SQLiteSessionStore(path: files.appendingPathComponent("library.sqlite").path)
            try store.migrate()
            opened = CoreContext(store: store, files: files, cache: cache)
        }
    }
}
