import Foundation

/// Sweeps what an interrupted share left in the App Group folder, which counts against "Spoken Margins" in iPhone Storage
/// and that nothing else ever lists (#6530). Its siblings for audio and transcript files are
/// `SharedAudioHandoffFolder.sweepOrphans` and `TranscriptHandoffFolder.sweepOrphans`.
///
/// - PDFs: the share extension copies a PDF into its own folder (`SharedPDFHandoffs/<uuid>/`) before it writes the
///   hand-off record that names it. A kill between the two, or a record write that throws, leaves a PDF of up to 50 MB
///   that no record points to. A record the app dropped without importing (a sign-in link, an invalid one) leaves the
///   same.
/// - Packets: the extension copies a packet to a hidden `.<id>.staged` file and renames it; a kill during the copy of a
///   packet of up to 100 MB leaves the hidden file, which the inbox listing skips.
///
/// Foundation only, so a host test runs it on real temporary folders.
public enum ShareHandoffLeftovers {
    /// How old a leftover must be before it is swept, as for the audio and transcript folders: far longer than any copy
    /// plus record write takes, so a share under way is never touched.
    public static let lifetime: TimeInterval = SharedAudioHandoffFolder.orphanLifetime

    /// Removes each folder in `pdfRoot` that is older than `lifetime` and whose name appears in no hand-off record in
    /// `recordFolders` (pending and failed, read as plain text so a record that won't decode still keeps its PDF).
    /// Sweeps nothing when a record folder exists but can't be listed, or a record can't be read: a PDF whose import is
    /// still pending must never go. Returns how many folders it removed.
    @discardableResult
    public static func sweepUnnamedPDFFolders(
        in pdfRoot: URL,
        namedIn recordFolders: [URL],
        now: Date = Date(),
        fileManager: FileManager = .default
    ) -> Int {
        guard let names = try? fileManager.contentsOfDirectory(atPath: pdfRoot.path), !names.isEmpty else { return 0 }
        guard let records = recordTexts(in: recordFolders, fileManager: fileManager) else { return 0 }
        var removed = 0
        for name in names {
            let url = pdfRoot.appendingPathComponent(name)
            guard isOlderThanLifetime(url, now: now, fileManager: fileManager) else { continue }
            guard !records.contains(where: { $0.contains(name) }) else { continue }
            if (try? fileManager.removeItem(at: url)) != nil { removed += 1 }
        }
        return removed
    }

    /// Removes the hidden `.<id>.staged` files a killed packet copy left in `packageFolder`, once they are older than
    /// `lifetime`. A finished `.spokenmargins` file is never touched. Returns how many it removed.
    @discardableResult
    public static func sweepStagedPackets(
        in packageFolder: URL,
        now: Date = Date(),
        fileManager: FileManager = .default
    ) -> Int {
        guard let names = try? fileManager.contentsOfDirectory(atPath: packageFolder.path) else { return 0 }
        var removed = 0
        for name in names where isStagedPacketName(name) {
            let url = packageFolder.appendingPathComponent(name)
            guard isOlderThanLifetime(url, now: now, fileManager: fileManager) else { continue }
            if (try? fileManager.removeItem(at: url)) != nil { removed += 1 }
        }
        return removed
    }

    /// The name `SpokenMarginsPackageHandoffStore.savePackage` stages a copy under: `.<id>.staged`.
    static func isStagedPacketName(_ name: String) -> Bool {
        name.hasPrefix(".") && name.hasSuffix(".staged") && name.count > ".staged".count + 1
    }

    /// Every `.json` record's text in the folders, or nil when one can't be listed or read. A folder that doesn't exist
    /// holds no records.
    private static func recordTexts(in folders: [URL], fileManager: FileManager) -> [String]? {
        var texts: [String] = []
        for folder in folders {
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: folder.path, isDirectory: &isDirectory) else { continue }
            guard isDirectory.boolValue,
                  let names = try? fileManager.contentsOfDirectory(atPath: folder.path) else { return nil }
            for name in names where name.hasSuffix(".json") {
                guard let data = fileManager.contents(atPath: folder.appendingPathComponent(name).path) else { return nil }
                texts.append(String(decoding: data, as: UTF8.self))
            }
        }
        return texts
    }

    /// True when the item and, for a folder, everything directly in it were last changed more than `lifetime` ago. A
    /// date that can't be read counts as new, so the item stays.
    private static func isOlderThanLifetime(_ url: URL, now: Date, fileManager: FileManager) -> Bool {
        var urls = [url]
        if let children = try? fileManager.contentsOfDirectory(atPath: url.path) {
            urls += children.map { url.appendingPathComponent($0) }
        }
        for item in urls {
            guard let modified = (try? fileManager.attributesOfItem(atPath: item.path))?[.modificationDate] as? Date,
                  now.timeIntervalSince(modified) > lifetime else { return false }
        }
        return true
    }
}
