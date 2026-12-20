import Foundation

/// The Watch's recordings folder (#2487): what happens to a recording's file when it stops, and which files the next
/// launch adopts as orphans. Foundation only, so the Watch app compiles this file by path and SessionKit tests it on
/// the host (#6550).
///
/// A Watch recording that stops with no checksum (its closed file can't be read) is one the Watch tells the listener
/// "The recording didn't save." Left in the folder, the next launch's adoption sent it to the phone anyway, with no
/// session and no target: a Margin the listener was told was lost, filed somewhere they didn't choose. So the file is
/// removed when the Watch says so. A recording a crash cut short never reaches Stop, keeps its file, and is still
/// adopted.
public enum WatchRecordingFolder {
    /// Recordings are AAC in an `.m4a`, named by the recording's id.
    public static let recordingExtension = "m4a"

    /// Called at Stop with the closed file's SHA-256, or nil when it couldn't be read. Returns the checksum when the
    /// recording is kept. On nil the file is removed, so a recording the Watch reported as not saved is never adopted
    /// and sent later.
    @discardableResult
    public static func keepIfSaved(_ url: URL, sha256: String?, fileManager: FileManager = .default) -> String? {
        guard let sha256 else {
            try? fileManager.removeItem(at: url)
            return nil
        }
        return sha256
    }

    /// The recordings in `directory` that no held transfer names (`known` holds file names), in name order. These are
    /// the files the launch's adoption sends: a crash's leftovers, or the first Watch build's unsent recordings.
    public static func orphanCandidates(in directory: URL, excluding known: Set<String>, fileManager: FileManager = .default) -> [URL] {
        guard let urls = try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.creationDateKey]) else { return [] }
        return urls
            .filter { $0.pathExtension == recordingExtension && !known.contains($0.lastPathComponent) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
}
