#if canImport(Android)
import Android
#endif
import Foundation

/// Whether the phone holds a Watch Margin's recording where spoken Margins live, with the bytes the Watch sent (#6532).
///
/// The Watch deletes its only copy on "filed" or "already filed", so the phone says either only when this reads
/// `.held`. An inbox record saying a capture was dealt with is not proof: a refused recording is recorded the same way
/// and its audio thrown away, and before #6532 a retry of it was answered "already filed" and the Watch deleted the
/// last copy.
enum WatchRecordingHold: Equatable {
    /// The file is there with the expected bytes (any bytes, when no checksum was ever kept). Carries its checksum.
    case held(sha256: String)
    /// A file is there with other bytes.
    case different
    /// No file, or it can't be read.
    case missing

    /// How a copy is made; a test passes one that fails part-way.
    typealias Copy = (_ from: URL, _ to: URL) throws -> Void

    static func check(_ url: URL?, expected: String) -> WatchRecordingHold {
        guard let url, FileManager.default.fileExists(atPath: url.path),
              let digest = try? WatchMarginFolderStore<WatchMarginInbox.Entry>.digest(of: url) else { return .missing }
        guard expected.isEmpty || digest.sha256 == expected.lowercased() else { return .different }
        return .held(sha256: digest.sha256)
    }

    /// `check`, after putting `source` in place when that makes the answer true: a Margin the store holds whose
    /// recording went missing gets it back from the copy that just arrived.
    ///
    /// A file already there with other bytes (half a copy from before the copy was atomic, or anything else) is
    /// replaced only when `source` has exactly the bytes the Watch itself vouched for (`watchSent`, its own checksum),
    /// and the file it replaces is kept beside it, never overwritten. With no checksum from the Watch nothing proves
    /// which copy is right, so the answer stays `.different` and nothing moves.
    static func ensure(
        _ destination: URL?, from source: URL?, expected: String, watchSent: String = "",
        copy: Copy = { try FileManager.default.copyItem(at: $0, to: $1) }
    ) -> WatchRecordingHold {
        let now = check(destination, expected: expected)
        guard let destination, let source else { return now }
        switch now {
        case .held:
            return now
        case .missing:
            guard case .held = check(source, expected: expected) else { return .missing }
        case .different:
            let vouched = watchSent.lowercased()
            guard !vouched.isEmpty, expected.isEmpty || expected.lowercased() == vouched,
                  check(source, expected: vouched) == .held(sha256: vouched) else { return .different }
        }
        // A failed install leaves what was there (or nothing), and the check below says so.
        try? install(source, at: destination, copy: copy)
        return check(destination, expected: expected)
    }

    /// Puts a copy of `source` at `destination` in one step: the copy goes to a temporary name in the same folder and
    /// is renamed into place, so a crash or a full disk mid-copy never leaves half a recording under the real name. A
    /// file already there with other bytes is moved aside first (`<name>.replaced-<checksum>.m4a`), never overwritten.
    static func install(
        _ source: URL, at destination: URL, copy: Copy = { try FileManager.default.copyItem(at: $0, to: $1) }
    ) throws {
        let fileManager = FileManager.default
        let folder = destination.deletingLastPathComponent()
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        // One temporary name per recording, so a copy cut short last time is cleared by the next, not piled up.
        let temporary = folder.appendingPathComponent(".\(destination.lastPathComponent).partial")
        try? fileManager.removeItem(at: temporary)
        do {
            try copy(source, temporary)
            let incoming = try WatchMarginFolderStore<WatchMarginInbox.Entry>.digest(of: temporary).sha256
            if fileManager.fileExists(atPath: destination.path) {
                let existing = (try? WatchMarginFolderStore<WatchMarginInbox.Entry>.digest(of: destination).sha256) ?? "unreadable"
                if existing != incoming {
                    let stem = destination.deletingPathExtension().lastPathComponent
                    let aside = folder.appendingPathComponent("\(stem).replaced-\(existing.prefix(12)).\(destination.pathExtension)")
                    // The same name means the same bytes are already kept.
                    if fileManager.fileExists(atPath: aside.path) {
                        try fileManager.removeItem(at: destination)
                    } else {
                        try fileManager.moveItem(at: destination, to: aside)
                    }
                }
            }
            guard rename(temporary.path, destination.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        } catch {
            try? fileManager.removeItem(at: temporary)
            throw error
        }
    }
}
