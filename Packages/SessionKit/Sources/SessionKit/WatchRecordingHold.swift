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

    static func check(_ url: URL?, expected: String) -> WatchRecordingHold {
        guard let url, FileManager.default.fileExists(atPath: url.path),
              let digest = try? WatchMarginFolderStore<WatchMarginInbox.Entry>.digest(of: url) else { return .missing }
        guard expected.isEmpty || digest.sha256 == expected.lowercased() else { return .different }
        return .held(sha256: digest.sha256)
    }

    /// `check`, after copying `source` into place when nothing is there yet: a Margin the store holds whose recording
    /// went missing gets it back from the copy that just arrived, so "already filed" stays true. Never overwrites.
    static func ensure(_ destination: URL?, from source: URL?, expected: String) -> WatchRecordingHold {
        let now = check(destination, expected: expected)
        guard now == .missing, let destination, let source else { return now }
        guard case .held = check(source, expected: expected) else { return .missing }
        let fileManager = FileManager.default
        do {
            try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fileManager.copyItem(at: source, to: destination)
        } catch {
            return .missing
        }
        return check(destination, expected: expected)
    }
}
