import Foundation

/// Imports the audio files the share extension left in `SharedAudioHandoffFolder` (#5683), one after another, and decides
/// which ones leave the folder.
///
/// A file leaves only once it has an answer: added, or refused for good (already in the Library, protected, no playable
/// length, a type the import never takes, audio that can't be decoded). Anything else (the store couldn't be written, the
/// disk was full, the copy was interrupted) is not an answer about the file, so the file stays for the next drain and
/// nothing is shown: a failure of the moment must never lose the listener's share. A file still waiting a week after it
/// was shared is given up on with the last error, so a fault that never clears can't keep it forever.
///
/// The app calls this with its importer (`LocalSourceImporter.importAudiobook`) and its rule for which errors are
/// refusals; the order, the keeping and the removal are here, where a host test drives them on a real folder.
public enum SharedAudioHandoffDrain {
    /// How long a file that keeps failing for reasons of the moment waits before it is given up on.
    public static let retryLifetime: TimeInterval = 7 * 86_400

    public struct Refusal: @unchecked Sendable {
        public var fileName: String
        public var error: Error
    }

    public struct Report: @unchecked Sendable {
        /// Item ids added, oldest share first.
        public var added: [String] = []
        /// Files refused for good, or given up on after `retryLifetime`. Their copies are gone.
        public var refusals: [Refusal] = []
        /// Files left for the next drain, with the error that kept each (for Diagnostics only).
        public var kept: [Refusal] = []
    }

    public static func run(
        folder: SharedAudioHandoffFolder,
        now: Date = Date(),
        importFile: (URL) async throws -> String,
        isRefusal: (Error) -> Bool
    ) async throws -> Report {
        var report = Report()
        folder.sweepOrphans(now: now)
        for entry in try folder.pending() {
            do {
                report.added.append(try await importFile(entry.fileURL))
                folder.delete(entry)
            } catch {
                let refusal = Refusal(fileName: entry.fileName, error: error)
                if isRefusal(error) || now.timeIntervalSince(entry.savedAt) > retryLifetime {
                    report.refusals.append(refusal)
                    folder.delete(entry)
                } else {
                    report.kept.append(refusal)
                }
            }
        }
        return report
    }
}
