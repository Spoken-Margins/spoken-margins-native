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

    /// True only for a plain `<name>.m4a` inside the folder. Every removal checks it first: an empty name resolves to the
    /// recordings folder itself, and removing that would delete every held recording (#6527).
    public static func isRecordingName(_ name: String) -> Bool {
        !name.isEmpty && !name.contains("/") && name != "." && name != ".."
            && (name as NSString).pathExtension == recordingExtension && (name as NSString).deletingPathExtension.isEmpty == false
    }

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

// MARK: Sending and adopting (#6526)

/// The two decisions `WatchLink` makes between the ledger and the recordings folder, here so a host test runs the code
/// the Watch app runs (#6526). Before this they were written inline in the Watch app, which has no test target.
extension WatchRecordingFolder {
    /// A recording the launch found that no held Margin names: a crash's leftover, or one the first Watch build kept
    /// after a failed transfer and never sent again.
    public struct Orphan: Equatable, Sendable {
        public var url: URL
        /// When the file was made, which stands in for when the Margin was spoken.
        public var createdAt: Date
        public var duration: TimeInterval
        public var sha256: String

        public init(url: URL, createdAt: Date, duration: TimeInterval, sha256: String) {
            self.url = url
            self.createdAt = createdAt
            self.duration = duration
            self.sha256 = sha256
        }

        /// A recording is named by its Margin's id (`<id>.m4a`), so the id is the file name without its extension.
        public var id: String { url.deletingPathExtension().lastPathComponent }
    }

    /// The due Margins (`ids`, from `WatchMarginLedger.due`) whose recordings are on disk in `directory`, in the same
    /// order, each with its file. A held Margin whose file is missing is left out and left as it is: handing
    /// WatchConnectivity a path with no file sends nothing the phone can file, and the Margin keeps its row on the Watch.
    /// An id the ledger no longer holds is left out too, and so is a Mark (#6527): it has no recording, and goes as a
    /// message (`WatchMarginLedger.dueMarks`).
    public static func sendable(
        _ ids: [String], in ledger: WatchMarginLedger, directory: URL, fileManager: FileManager = .default
    ) -> [(id: String, url: URL)] {
        ids.compactMap { id in
            guard let fileName = ledger.held(id)?.recordingFileName, isRecordingName(fileName) else { return nil }
            let url = directory.appending(path: fileName)
            guard fileManager.fileExists(atPath: url.path) else { return nil }
            return (id, url)
        }
    }

    /// The file names of orphans whose Margin the ledger already let go of (filed by the phone, or deleted here): the
    /// Watch saves its ledger before it removes a recording, so an app ended between the two leaves such a file
    /// (#6521). `adopt` never holds one again; the launch removes it, after saving the ledger.
    public static func spare(_ orphans: [Orphan], in ledger: WatchMarginLedger) -> [String] {
        orphans.filter { ledger.isSettled($0.id) }.map { $0.url.lastPathComponent }
    }

    /// Puts each orphan in the ledger as a saved Margin with no session and no target, so it is sent like any other.
    /// An orphan whose id the ledger already holds is skipped (two files can't make two Margins), and the ledger itself
    /// refuses an id it filed or the listener deleted. Returns the ids it added.
    @discardableResult
    public static func adopt(_ orphans: [Orphan], into ledger: inout WatchMarginLedger, now: Date) -> [String] {
        var added: [String] = []
        for orphan in orphans {
            let id = orphan.id
            guard ledger.held(id) == nil else { continue }
            let transfer = WatchMarginTransfer(
                id: id, wallStart: orphan.createdAt, durationMs: WatchContract.milliseconds(seconds: orphan.duration),
                sha256: orphan.sha256
            )
            ledger.record(transfer, fileName: orphan.url.lastPathComponent, now: now)
            if ledger.held(id) != nil { added.append(id) }
        }
        return added
    }
}
