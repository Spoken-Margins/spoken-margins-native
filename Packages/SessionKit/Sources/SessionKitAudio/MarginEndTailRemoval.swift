import Foundation
import SessionKit

/// Remove and Undo on the Margin sheet's "Missed tries to end the Margin?" (#5593): the recording and the words lose
/// the tail at one point, all or nothing, and Undo puts both back while the sheet is open.
///
/// Steps, so a failure at any one leaves the Margin as it was:
/// 1. `prepare` cuts a copy of the recording beside it (`MarginEndPhraseTrim.prepare(fileURL:cut:kept:)`, with its
///    length check) and changes nothing.
/// 2. `commit` copies the original to `<audio>.before-trim`, writes the words (`writeWords`, one engine update), and
///    swaps the cut copy in. A failed word write throws the copy away; a failed swap writes the words back.
/// 3. The `Removal` it returns holds what Undo needs until the sheet closes: `undo` puts the words and the backup back;
///    `finish` deletes the backup, and the removal stands. A backup left by an app that was killed is deleted at the
///    next launch (`sweepLeftoverBackups`), so a removal made before the kill stands too.
public enum MarginEndTailRemoval {
    /// The suffix of the original recording kept for Undo.
    public static let backupSuffix = ".before-trim"

    /// The cut copy and the words it goes with, waiting for `commit`.
    public struct Prepared: @unchecked Sendable {
        public let before: MarginEndAttemptTail.Words
        public let after: MarginEndAttemptTail.Words
        let trim: MarginEndPhraseTrim.PreparedEndPhraseTrim
        let audioURL: URL
    }

    /// Cuts a copy of the recording for `tail`, or nil to change nothing (no words to cut, or the cut doesn't verify).
    public static func prepare(tail: MarginEndAttemptTail, before: MarginEndAttemptTail.Words, audioURL: URL) async -> Prepared? {
        guard let after = tail.wordsAfterRemoving(from: before), let kept = after.alignedTranscript else { return nil }
        guard let trim = await MarginEndPhraseTrim.prepare(fileURL: audioURL, cut: tail.cut, kept: kept) else { return nil }
        return Prepared(before: before, after: after, trim: trim, audioURL: audioURL)
    }

    /// Makes the removal: backup, words, swap. `writeWords(before, after)` writes `after` only while the Margin holds
    /// `before` and says whether it did; `putBackWords(before, after)` is its reverse. Nil means nothing changed.
    public static func commit(
        _ prepared: Prepared,
        writeWords: (MarginEndAttemptTail.Words, MarginEndAttemptTail.Words) -> Bool,
        putBackWords: (MarginEndAttemptTail.Words, MarginEndAttemptTail.Words) -> Bool
    ) -> Removal? {
        let backup = backupURL(for: prepared.audioURL)
        let files = FileManager.default
        try? files.removeItem(at: backup)
        guard (try? files.copyItem(at: prepared.audioURL, to: backup)) != nil else {
            prepared.trim.throwAway()
            return nil
        }
        guard writeWords(prepared.before, prepared.after) else {
            prepared.trim.throwAway()
            try? files.removeItem(at: backup)
            return nil
        }
        guard prepared.trim.swapIn() else {
            _ = putBackWords(prepared.before, prepared.after)
            try? files.removeItem(at: backup)
            return nil
        }
        PendingBackups.add(backup)
        return Removal(before: prepared.before, after: prepared.after, audioURL: prepared.audioURL, backupURL: backup)
    }

    /// The backups held for an Undo, by path, so launch deletes exactly those an app that was killed left behind
    /// without walking the recordings.
    enum PendingBackups {
        static let key = "marginEndTailPendingBackups"
        nonisolated(unsafe) static var defaults: UserDefaults = .standard
        private static let lock = NSLock()

        static var all: [String] { lock.withLock { defaults.stringArray(forKey: key) ?? [] } }

        static func add(_ url: URL) {
            lock.withLock {
                var paths = defaults.stringArray(forKey: key) ?? []
                if !paths.contains(url.path) { paths.append(url.path) }
                defaults.set(paths, forKey: key)
            }
        }

        static func remove(_ url: URL) {
            lock.withLock {
                let paths = (defaults.stringArray(forKey: key) ?? []).filter { $0 != url.path }
                defaults.set(paths, forKey: key)
            }
        }
    }

    /// A removal held for Undo until the sheet closes.
    public final class Removal: @unchecked Sendable {
        public let before: MarginEndAttemptTail.Words
        public let after: MarginEndAttemptTail.Words
        public let audioURL: URL
        public let backupURL: URL
        private let lock = NSLock()
        private var settled = false

        init(before: MarginEndAttemptTail.Words, after: MarginEndAttemptTail.Words, audioURL: URL, backupURL: URL) {
            self.before = before
            self.after = after
            self.audioURL = audioURL
            self.backupURL = backupURL
        }

        /// Puts the words and the recording back, once. `putBackWords(before, after)` writes `before` only while the
        /// Margin holds `after`; `writeWords` is its reverse, used when the recording can't be put back. False means
        /// the removal stands (and is kept for another try only when nothing was written).
        public func undo(
            putBackWords: (MarginEndAttemptTail.Words, MarginEndAttemptTail.Words) -> Bool,
            writeWords: (MarginEndAttemptTail.Words, MarginEndAttemptTail.Words) -> Bool
        ) -> Bool {
            guard claim() else { return false }
            guard putBackWords(before, after) else {
                release()
                return false
            }
            do {
                _ = try FileManager.default.replaceItemAt(audioURL, withItemAt: backupURL)
                PendingBackups.remove(backupURL)
                return true
            } catch {
                _ = writeWords(before, after)
                release()
                return false
            }
        }

        /// The sheet closed or the Tidy card was answered: the removal stands and the backup goes. Once.
        public func finish() {
            guard claim() else { return }
            try? FileManager.default.removeItem(at: backupURL)
            PendingBackups.remove(backupURL)
        }

        private func claim() -> Bool {
            lock.withLock {
                if settled { return false }
                settled = true
                return true
            }
        }

        private func release() {
            lock.withLock { settled = false }
        }
    }

    public static func backupURL(for audioURL: URL) -> URL {
        audioURL.deletingLastPathComponent().appending(path: audioURL.lastPathComponent + backupSuffix)
    }

    /// Deletes the backups an app that was killed while a sheet held a removal left behind: the removal stands.
    /// Reads the list of held backups, never walks the recordings, and runs once per launch (a second call while a
    /// sheet holds an Undo would break it). Returns how many went.
    @discardableResult
    public static func sweepLeftoverBackups() -> Int {
        let firstCall = sweepLock.withLock { () -> Bool in
            defer { swept = true }
            return !swept
        }
        guard firstCall else { return 0 }
        var removed = 0
        for path in PendingBackups.all {
            let url = URL(fileURLWithPath: path)
            if url.lastPathComponent.hasSuffix(backupSuffix), (try? FileManager.default.removeItem(at: url)) != nil { removed += 1 }
            PendingBackups.remove(url)
        }
        return removed
    }

    private static let sweepLock = NSLock()
    nonisolated(unsafe) private static var swept = false

    /// Test hook: lets a test run the launch sweep again.
    static func resetSweepForTesting() { sweepLock.withLock { swept = false } }

}
