import Foundation

/// Where the share extension leaves an audio file (an MP3, an M4A or an M4B audiobook) for the app (#5683).
///
/// The extension can't import audio itself: it doesn't link SessionKit's importer, and decoding a long file would blow its
/// small memory limit. So it copies the file, unread, into the App Group, and the app imports it the next time it comes
/// forward, through the same import as a pick from Files. This is that folder: the extension writes it with `save`, and
/// the app lists it with `pending` and clears an entry with `delete`.
///
/// The share extension compiles this file directly (project.yml), as it does `TranscriptHandoffFolder.swift`, so it
/// stays Foundation-only. Because the layout is SessionKit's, a host test writes and drains it the way the two processes do.
///
/// Layout, inside `<App Group>/SharedAudioHandoffs/`:
/// - `<uuid>/<name>`: the file's exact bytes under the name it was shared with, so the import titles an untagged file
///   from that name and not from `<uuid>.mp3`;
/// - `<uuid>.json`: that name, written last, so an entry exists only once its bytes are complete. A half-written entry
///   (a kill between the two writes) has no `.json`, is never drained, and is swept an hour later.
public struct SharedAudioHandoffFolder: @unchecked Sendable {
    public static let directoryName = "SharedAudioHandoffs"

    /// The files the app's audio import takes, as a pick from Files sorts them (`AddFromFilesPlan.audioExtensions`). A host
    /// test keeps the two equal, because the extension can't read that file.
    public static let fileExtensions: Set<String> = ["mp3", "m4a", "m4b", "mp4"]

    /// How long a folder with no `.json` beside it, or a half-copied one, stays before it is swept.
    public static let orphanLifetime: TimeInterval = 3_600

    public enum SaveError: Error, Equatable {
        /// Not one of `fileExtensions`.
        case unsupportedType
        /// The provider's file couldn't be copied (gone, a folder).
        case couldNotCopy
        /// The copy failed because the device is out of storage (#6562).
        case noSpace
        /// The file has no bytes.
        case emptyFile
    }

    /// One file waiting for the app.
    public struct Entry: Equatable, Sendable {
        public var id: String
        /// The name the file had when it was shared.
        public var fileName: String
        /// The bytes, at `<uuid>/<fileName>`.
        public var fileURL: URL
        public var savedAt: Date
    }

    private struct Record: Codable {
        var id: String
        var fileName: String
        var savedAt: Date
    }

    private let baseDirectory: URL
    private let fileManager: FileManager

    public init(baseDirectory: URL, fileManager: FileManager = .default) {
        self.baseDirectory = baseDirectory
        self.fileManager = fileManager
    }

    /// Whether a file name is one the extension hands off as audio.
    public static func isAudioFile(named name: String?) -> Bool {
        guard let name else { return false }
        return fileExtensions.contains((name as NSString).pathExtension.lowercased())
    }

    /// The name to keep for a shared audio file. A share's suggested name often has no extension ("Episode 12" for
    /// `Episode 12.mp3`), and the file the provider hands over can be a temporary copy with a made-up name, so: the
    /// suggested name when it already ends in an audio extension; else the suggested name with the provider file's
    /// extension (or `fallbackExtension`, the extension of the share's type); else the provider file's own name. Nil
    /// when none of these is an audio file. Path separators and leading dots are taken out, so the name is one
    /// ordinary file inside its folder.
    public static func fileName(suggestedName: String?, providerFileURL: URL?, fallbackExtension: String? = nil) -> String? {
        let suggested = suggestedName.map(sanitized) ?? ""
        if isAudioFile(named: suggested) { return suggested }
        let providerName = providerFileURL.map { sanitized($0.lastPathComponent) } ?? ""
        let providerExtension = (providerName as NSString).pathExtension.lowercased()
        let candidates = [providerExtension, fallbackExtension?.lowercased() ?? ""]
        if !suggested.isEmpty, let ext = candidates.first(where: fileExtensions.contains) {
            return "\(suggested).\(ext)"
        }
        if isAudioFile(named: providerName) { return providerName }
        return nil
    }

    private static func sanitized(_ name: String) -> String {
        var cleaned = name
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .replacingOccurrences(of: "\0", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasPrefix(".") { cleaned.removeFirst() }
        // A file name over 255 bytes can't be written. Keep the extension and shorten the stem.
        if cleaned.utf8.count > 200 {
            let ext = (cleaned as NSString).pathExtension
            var stem = (cleaned as NSString).deletingPathExtension
            while stem.utf8.count > 190 { stem.removeLast() }
            cleaned = ext.isEmpty ? stem : "\(stem).\(ext)"
        }
        return cleaned
    }

    private var directory: URL { baseDirectory.appendingPathComponent(Self.directoryName, isDirectory: true) }

    private func entryDirectory(id: String) -> URL {
        directory.appendingPathComponent(id, isDirectory: true)
    }

    private func recordURL(id: String) -> URL {
        directory.appendingPathComponent(id).appendingPathExtension("json")
    }

    // MARK: The extension's side

    /// Copies a shared file in, unread, under `fileName` (from `fileName(suggestedName:providerFileURL:)`), and returns
    /// the entry's id. Nothing is left behind on a failure.
    @discardableResult
    public func save(from sourceURL: URL, fileName: String) throws -> String {
        let name = Self.sanitized((fileName as NSString).lastPathComponent)
        guard Self.isAudioFile(named: name) else { throw SaveError.unsupportedType }
        // Security-scoped access exists only on Apple platforms; the host tests on Linux read plain files.
        #if canImport(Darwin)
        let didAccess = sourceURL.startAccessingSecurityScopedResource()
        defer { if didAccess { sourceURL.stopAccessingSecurityScopedResource() } }
        #endif
        let values = try? sourceURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values?.isRegularFile == true else { throw SaveError.couldNotCopy }
        // An empty file can never import, and the app would read it as an interrupted copy and keep retrying it.
        guard values?.fileSize != 0 else { throw SaveError.emptyFile }

        let id = UUID().uuidString.lowercased()
        let staged = directory.appendingPathComponent(".\(id).staged", isDirectory: true)
        let destination = entryDirectory(id: id)
        do {
            try fileManager.createDirectory(at: staged, withIntermediateDirectories: true)
            // A copy, never a read into memory: an audiobook can be hundreds of megabytes and the extension has far less.
            try fileManager.copyItem(at: sourceURL, to: staged.appendingPathComponent(name))
            // A copy keeps the source's modification date, and last month's file would look abandoned to the sweep the
            // moment it landed. The sweep reads age from the folder's date, so both are set to now.
            try? fileManager.setAttributes([.modificationDate: Date()], ofItemAtPath: staged.appendingPathComponent(name).path)
            try? fileManager.setAttributes([.modificationDate: Date()], ofItemAtPath: staged.path)
            try fileManager.moveItem(at: staged, to: destination)
        } catch {
            try? fileManager.removeItem(at: staged)
            throw Self.copyError(error)
        }
        do {
            try JSONEncoder().encode(Record(id: id, fileName: name, savedAt: Date())).write(to: recordURL(id: id), options: [.atomic])
        } catch {
            try? fileManager.removeItem(at: destination)
            throw Self.copyError(error)
        }
        return id
    }

    /// A failed copy says whether the disk was full, so the share can say so (#6562).
    private static func copyError(_ error: Error) -> SaveError {
        ShareAttemptFailure.isOutOfSpace(error) ? .noSpace : .couldNotCopy
    }

    // MARK: The app's side

    /// The complete entries, oldest first. An entry whose bytes are gone is dropped here (it can never import), and a
    /// `.json` this build can't read is left alone for a later build.
    public func pending() throws -> [Entry] {
        guard fileManager.fileExists(atPath: directory.path) else { return [] }
        let decoder = JSONDecoder()
        let urls = try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        var entries: [Entry] = []
        for url in urls where url.pathExtension == "json" {
            guard let data = try? Data(contentsOf: url), let record = try? decoder.decode(Record.self, from: data),
                  record.id == url.deletingPathExtension().lastPathComponent else { continue }
            let fileURL = entryDirectory(id: record.id).appendingPathComponent(record.fileName)
            guard Self.isAudioFile(named: record.fileName), record.fileName == (record.fileName as NSString).lastPathComponent,
                  fileManager.fileExists(atPath: fileURL.path) else {
                try? fileManager.removeItem(at: entryDirectory(id: record.id))
                try? fileManager.removeItem(at: url)
                continue
            }
            entries.append(Entry(id: record.id, fileName: record.fileName, fileURL: fileURL, savedAt: record.savedAt))
        }
        return entries.sorted { ($0.savedAt, $0.id) < ($1.savedAt, $1.id) }
    }

    /// Removes an entry's bytes and its record. Safe to call twice.
    public func delete(_ entry: Entry) {
        try? fileManager.removeItem(at: recordURL(id: entry.id))
        try? fileManager.removeItem(at: entryDirectory(id: entry.id))
    }

    /// Removes what a killed share left: entry folders with no `.json`, and half-copied `.staged` folders, once they are
    /// older than `orphanLifetime`. A complete entry is never touched. Returns how many it removed.
    @discardableResult
    public func sweepOrphans(now: Date = Date()) -> Int {
        guard let names = try? fileManager.contentsOfDirectory(atPath: directory.path) else { return 0 }
        let records = Set(names.filter { $0.hasSuffix(".json") }.map { String($0.dropLast(".json".count)) })
        var removed = 0
        for name in names where !name.hasSuffix(".json") {
            guard name.hasSuffix(".staged") || !records.contains(name) else { continue }
            let url = directory.appendingPathComponent(name)
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            guard now.timeIntervalSince(modified) > Self.orphanLifetime else { continue }
            if (try? fileManager.removeItem(at: url)) != nil { removed += 1 }
        }
        return removed
    }
}
