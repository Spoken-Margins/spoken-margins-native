import Foundation
import SessionKit
import ZIPFoundation

/// The web listener's "Back up all Margins" file (#3012) opened on the iPhone (#4719). The web writes one
/// `.spokenmargins` packet per episode (more past 50 Margins) and puts them in one stored `.zip`
/// (`Web/src/app/logic/backup.ts`). This takes the packets out of that `.zip`, one file each, so the app's own packet
/// import reads every one of them as it reads a packet opened by itself.
///
/// The `.zip` is held to the packet reader's zip-bomb limits (#946): each packet entry to the size a packet may be
/// (`SpokenMarginsPackageArchive.maximumPackageBytes`) and the same compression ratio check, and every byte written is
/// counted (`ArchiveEntryByteLimit`, the rule the packet reader follows too), so an entry whose header lies about its size
/// is stopped at the limit rather than trusted. Anything that is not
/// a packet, such as an older backup's loose audio, is skipped without being read, as the web's reader does.
public enum MarginsBackupArchive {
    public static let fileExtension = "zip"
    /// The whole backup, as the web's reader caps it (`packetsInBackup` in `backup.ts`).
    static let maximumBackupBytes: UInt64 = 1_024 * 1_024 * 1_024
    /// More packets than any real backup holds (50 Margins each); a bound so a crafted file can't make thousands of imports.
    static let maximumPackets = 2_000

    public enum Failure: Error, Equatable, LocalizedError {
        /// Not a `.zip` the app can read.
        case unreadable
        /// A readable `.zip` with no Margins file in it.
        case noPackets
        /// Bigger than any backup, or a packet in it bigger than any packet.
        case tooLarge
        /// A packet entry squeezed past the ratio the packet reader refuses.
        case excessiveCompression(String)

        public var errorDescription: String? {
            switch self {
            case .unreadable: "This file can’t be opened as a Margins backup."
            case .noPackets: "This file has no Margins in it."
            case .tooLarge: "This backup is larger than Spoken Margins can open."
            case .excessiveCompression: "This backup holds a file that isn’t a real Margins file."
            }
        }
    }

    /// One packet taken out of the backup.
    public struct Packet: Equatable, Sendable {
        /// The packet's own file name in the backup (the web names it after the episode), for the summary.
        public let name: String
        /// Where it was written, under the caller's directory.
        public let url: URL
    }

    /// Whether a file the system handed over is a `.zip`, so it may be a Margins backup.
    public static func isCandidate(_ url: URL) -> Bool {
        url.pathExtension.lowercased() == fileExtension
    }

    /// Writes each packet in the backup at `zipURL` into `directory` (created if needed), in archive order. The caller
    /// owns `directory` and removes it when the packets have been imported. A failure leaves whatever was written there.
    public static func extractPackets(from zipURL: URL, into directory: URL) throws -> [Packet] {
        let fileSize = (try? zipURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard UInt64(max(0, fileSize)) <= maximumBackupBytes else { throw Failure.tooLarge }
        let archive: Archive
        do {
            archive = try Archive(url: zipURL, accessMode: .read)
        } catch {
            throw Failure.unreadable
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let packetSuffix = "." + SpokenMarginsPackageArchive.fileExtension
        var packets: [Packet] = []
        var total: UInt64 = 0
        for entry in archive {
            guard entry.type == .file, isPacketEntry(entry.path) else { continue }
            guard packets.count < maximumPackets else { throw Failure.tooLarge }
            let limit = SpokenMarginsPackageArchive.maximumPackageBytes
            guard entry.uncompressedSize <= limit else { throw Failure.tooLarge }
            if SpokenMarginsPackageArchive.exceedsCompressionRatioLimit(
                uncompressedSize: entry.uncompressedSize, compressedSize: entry.compressedSize
            ) {
                throw Failure.excessiveCompression(entry.path)
            }
            // The entry's path is never used as a path: a `../` in it names nothing on disk.
            let name = displayName(forEntryPath: entry.path)
            let destination = directory.appending(path: "\(packets.count)-\(UUID().uuidString)\(packetSuffix)")
            guard FileManager.default.createFile(atPath: destination.path, contents: nil),
                  let handle = try? FileHandle(forWritingTo: destination) else { throw Failure.unreadable }
            var entryLimit = ArchiveEntryByteLimit(declaredSize: entry.uncompressedSize, cap: limit)
            var overLimit = false
            do {
                defer { try? handle.close() }
                _ = try archive.extract(entry) { chunk in
                    total += UInt64(chunk.count)
                    guard entryLimit.admit(chunk.count), total <= maximumBackupBytes else {
                        overLimit = true
                        throw Failure.tooLarge
                    }
                    try handle.write(contentsOf: chunk)
                }
            } catch {
                throw overLimit ? Failure.tooLarge : Failure.unreadable
            }
            packets.append(Packet(name: name, url: destination))
        }
        guard !packets.isEmpty else { throw Failure.noPackets }
        return packets
    }

    /// A packet's entry, not a folder's or another file's. The `._` copies and `__MACOSX` folder that a Mac adds when it
    /// zips a folder again carry the same name but no packet, so they are skipped rather than reported as failures.
    static func isPacketEntry(_ path: String) -> Bool {
        let components = path.split(separator: "/")
        guard let last = components.last, !components.contains("__MACOSX"), !last.hasPrefix("._") else { return false }
        return last.lowercased().hasSuffix("." + SpokenMarginsPackageArchive.fileExtension)
    }

    /// What the listener is told when the backup can't be opened at all.
    public static func listenerMessage(for error: Error) -> String {
        (error as? Failure)?.errorDescription
            ?? "This backup couldn’t be read. If it’s in iCloud Drive, let it download, then open it again."
    }

    /// The packet's file name without its folder or extension, with the web's hyphens read as spaces
    /// (`Episode-1-example-episode.spokenmargins` reads "Episode 1 example episode").
    static func displayName(forEntryPath path: String) -> String {
        let last = path.split(separator: "/").last.map(String.init) ?? path
        let packetSuffix = "." + SpokenMarginsPackageArchive.fileExtension
        let stem = last.lowercased().hasSuffix(packetSuffix) ? String(last.dropLast(packetSuffix.count)) : last
        let spaced = stem.replacingOccurrences(of: "-", with: " ").trimmingCharacters(in: .whitespaces)
        return spaced.isEmpty ? "A Margins file" : spaced
    }
}

/// What one packet from a backup did, and the one line the listener is told about the whole backup (#4719).
public enum MarginsBackupImportOutcome: Equatable, Sendable {
    /// Imported onto the Library item `itemId`: `newMarginCount` Margins added. An episode with more than 50 Margins
    /// comes in two or more packets, so the summary counts items, not packets.
    case added(itemId: String, newMarginCount: Int)
    /// Already in the Library item `itemId` from an earlier import; nothing added.
    case alreadyIn(itemId: String)
    /// Opened by itself after the others: the listener picks its source or sees a Listening Map in the usual sheet, or
    /// an audiobook's Margins are placed on their own audio again.
    case needsReview
    /// The listener chose not to add its unnamed Margins.
    case leftOut
    /// Couldn't be imported: `title` is the episode, `reason` is what went wrong in the listener's words.
    case failed(title: String, reason: String)
}

/// What the listener says about the Margins in a backup that name no sender (#7233).
public enum MarginsBackupOwner: Sendable {
    case mine, friends, leaveOut
}

public enum MarginsBackupImportSummary {
    /// One line for the whole backup: what was added, what was already there, what is shown next, and each failure by name.
    public static func text(for outcomes: [MarginsBackupImportOutcome]) -> String {
        var addedItems: [String] = [], seenItems: [String] = []
        var addedMargins = 0, needsReview = 0, leftOut = 0
        var failures: [(title: String, reason: String)] = []
        for outcome in outcomes {
            switch outcome {
            case .added(let itemId, let count):
                if !seenItems.contains(itemId) { seenItems.append(itemId) }
                if count > 0, !addedItems.contains(itemId) { addedItems.append(itemId) }
                addedMargins += count
            case .alreadyIn(let itemId):
                if !seenItems.contains(itemId) { seenItems.append(itemId) }
            case .needsReview: needsReview += 1
            case .leftOut: leftOut += 1
            case .failed(let title, let reason): failures.append((title, reason))
            }
        }
        // An item that gained a Margin from any of its packets counts as added, never also as already there.
        let alreadyIn = seenItems.count - addedItems.count
        var parts: [String] = []
        if !addedItems.isEmpty {
            parts.append("Added \(count(addedMargins, "Margin", "Margins")) on \(count(addedItems.count, "episode", "episodes")) from your backup.")
        }
        if alreadyIn > 0 {
            parts.append(alreadyIn == 1 ? "1 episode was already in your Library." : "\(alreadyIn) episodes were already in your Library.")
        }
        if needsReview > 0 {
            parts.append(needsReview == 1 ? "1 more opens next." : "\(needsReview) more open next, one at a time.")
        }
        for failure in failures {
            parts.append("“\(failure.title)” couldn’t be added. \(failure.reason)")
        }
        // The listener's own answer, so it is said and is no failure.
        if leftOut > 0 { parts.append("Margins with no name were left out.") }
        if parts.isEmpty { return "Nothing in this backup could be added." }
        return parts.joined(separator: " ")
    }

    private static func count(_ n: Int, _ one: String, _ many: String) -> String {
        n == 1 ? "1 \(one)" : "\(n) \(many)"
    }
}
