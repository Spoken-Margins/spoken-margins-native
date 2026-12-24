import Foundation

/// Several files shared to Spoken Margins at once (#6406): an assignment sheet and two readings picked in Files, say, or a
/// mail's attachments. Before, the share extension handed off the first file and dropped the rest.
///
/// The extension can't import a document itself (it doesn't link SessionKit's importers and has a small memory limit), so
/// when a share carries two or more files it copies each one, unread, into one batch in the App Group, and the app imports
/// the batch the next time it comes forward through the same import as a several-file pick from Files. A pick of two or
/// more documents is offered #6007's "Keep these together?" sheet, so a shared batch is too.
///
/// `SharedFileShare` decides, from what each attachment says about itself, whether a share is such a batch and what each
/// file is. `SharedFileBatchFolder` is the folder the two processes share. The share extension compiles this file
/// directly (project.yml), as it does `TranscriptHandoffFolder.swift`, so it stays Foundation-only; the host tests write
/// and drain it the way the two processes do.
public enum SharedFileShare {
    /// What the share sheet says about one attachment, before anything is loaded.
    public struct Attachment: Equatable, Sendable {
        /// The provider's `suggestedName`, which may lack an extension ("Week 3 reading" for `Week 3 reading.pdf`).
        public var suggestedName: String?
        /// The preferred file name extension of each registered type, in the provider's order (`pdf` for `com.adobe.pdf`).
        public var typeExtensions: [String]
        /// Whether any registered type conforms to `public.audio`.
        public var isAudioType: Bool
        /// Whether any registered type is the file's own data, not only its address (`public.url`, `public.file-url`)
        /// or a page's property list. A link whose suggested name ends in `.pdf` has none, and stays a link.
        public var hasFileData: Bool

        public init(suggestedName: String?, typeExtensions: [String], isAudioType: Bool = false, hasFileData: Bool = true) {
            self.suggestedName = suggestedName
            self.typeExtensions = typeExtensions
            self.isAudioType = isAudioType
            self.hasFileData = hasFileData
        }
    }

    public enum Kind: Equatable, Sendable {
        /// A PDF, Word, Markdown, text or meeting transcript file: goes into the batch under `fileName`.
        case document(fileName: String)
        /// An MP3, M4A or M4B: goes to the shared audio folder, as one audio file shared alone does (#5683).
        case audio
        /// A `.spokenmargins` packet: goes to the packet hand-off, as one packet shared alone does.
        case packet
        /// A link, a page, text with no file name, a picture: not a file this share hands off.
        case other
    }

    /// The document files a batch takes: what a pick from Files sends to its document import, less EPUB (which the share
    /// sheet doesn't offer and the pick takes only alone).
    public static let documentExtensions: Set<String> = ["pdf", "docx", "doc", "md", "markdown", "txt", "vtt", "srt"]
    /// Text files count only when the share names them so; plain text with no file name stays shared text (#662).
    static let namedOnlyExtensions: Set<String> = ["md", "markdown", "txt"]
    public static let audioExtensions: Set<String> = ["mp3", "m4a", "m4b", "mp4"]
    public static let packetExtension = "spokenmargins"

    /// What one attachment is.
    public static func kind(of attachment: Attachment, index: Int = 0) -> Kind {
        // Only data can be copied: an attachment that is only an address goes the one-item walk, which reads addresses.
        guard attachment.hasFileData else { return .other }
        let name = sanitized(attachment.suggestedName ?? "")
        let nameExtension = (name as NSString).pathExtension.lowercased()
        let typeExtensions = attachment.typeExtensions.map { $0.lowercased() }
        if nameExtension == packetExtension || typeExtensions.contains(packetExtension) { return .packet }
        if audioExtensions.contains(nameExtension) { return .audio }
        if documentExtensions.contains(nameExtension) { return .document(fileName: name) }
        // By type only when it is audio the app takes: a video's `mp4` or a `.wav` is not.
        if attachment.isAudioType, typeExtensions.contains(where: audioExtensions.contains) { return .audio }
        guard let typeExtension = typeExtensions.first(where: {
            documentExtensions.contains($0) && !namedOnlyExtensions.contains($0)
        }) else { return .other }
        // The share's own name with the type's extension; a share with no name at all is called by its place in the share.
        let stem = name.isEmpty ? "Shared file \(index + 1)" : name
        return .document(fileName: "\(stem).\(typeExtension)")
    }

    /// The name a shared document is kept by once its file has loaded: the share's own name when it gave one, else the
    /// loaded file's own name, else `planned` ("Shared file 2.docx"). Files shares several files with no suggested name
    /// but hands each over under its real name, so without this every item was "Shared file N" (Test Desk on #6807).
    /// The loaded name keeps its extension when it is a document's; otherwise the type's extension in `planned` is used.
    public static func documentFileName(planned: String, attachment: Attachment, loadedFileName: String?) -> String {
        guard sanitized(attachment.suggestedName ?? "").isEmpty else { return planned }
        // A name that is only an extension (".pdf") or dots names nothing.
        let raw = (loadedFileName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let beforeExtension = raw.range(of: ".", options: .backwards).map { String(raw[..<$0.lowerBound]) } ?? raw
        guard !beforeExtension.trimmingCharacters(in: CharacterSet(charactersIn: ". ")).isEmpty else { return planned }
        let loaded = sanitized(raw)
        let stem = (loaded as NSString).deletingPathExtension.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !stem.isEmpty else { return planned }
        if documentExtensions.contains((loaded as NSString).pathExtension.lowercased()) { return loaded }
        let plannedExtension = (planned as NSString).pathExtension
        return plannedExtension.isEmpty ? planned : "\(stem).\(plannedExtension)"
    }

    /// Whether a share hands off several files: two or more of its attachments are files the app takes. A share of one
    /// file, a link, or a page with its text keeps the one-item walk it always had.
    public static func isSeveralFiles(_ attachments: [Attachment]) -> Bool {
        attachments.enumerated().filter { kind(of: $0.element, index: $0.offset) != .other }.count >= 2
    }

    /// The share card's sentence once every file has been tried: how many went, which couldn't be copied, and what else
    /// the share held that isn't a file (a link beside the attachments, say). Nil `sent` names are counted, not shown.
    /// Returns nil when nothing went, for the card's error words instead.
    public static func sentText(sent: Int, failedNames: [String], others: Int) -> String? {
        guard sent > 0 else { return nil }
        var words = sent == 1 ? "Sent 1 file to Spoken Margins." : "Sent \(sent) files to Spoken Margins."
        if let first = failedNames.first {
            let more = failedNames.count > 1 ? " and \(failedNames.count - 1) more" : ""
            words += " \(first)\(more) couldn't be copied."
        }
        if others > 0 {
            words += others == 1 ? " 1 other thing in the share wasn't added." : " \(others) other things in the share weren't added."
        }
        return words
    }

    /// What the card calls a file that couldn't be copied: its name without the extension, as the app titles the item
    /// ("Week 4 reading", not "Week 4 reading.docx"); the whole name when that leaves nothing.
    public static func shownName(_ fileName: String) -> String {
        let stem = (fileName as NSString).deletingPathExtension.trimmingCharacters(in: .whitespaces)
        return TranscriptImportMessage.displayName(for: stem.isEmpty ? fileName : stem)
    }

    /// Whether the import's banner for a shared batch offers Keep together: two or more items were added, as a pick from
    /// Files needs for #6007's sheet (Design update on #6406).
    public static func offersKeepTogether(addedCount: Int) -> Bool { addedCount >= 2 }

    /// The import's banner for a shared batch, in the Design update's words (#6406): its opening "Imported N (source)
    /// file(s)." becomes "Added N file(s) you shared.", counting what was added, and the rest (already in the Library,
    /// what failed and which files) stays as the import wrote it. The transcript path's own number also counts files
    /// the Library already had, so the number is `addedCount` when given. Words with no such opening, or with nothing
    /// newly added (nothing added, all already
    /// here, one file's own banner) come back unchanged.
    public static func bannerWords(importWords: String, addedCount: Int? = nil) -> String {
        let pattern = #"^Imported (\d+) (?:source )?files?\."#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: importWords, range: NSRange(importWords.startIndex..., in: importWords)),
              let countRange = Range(match.range(at: 1), in: importWords),
              let whole = Range(match.range, in: importWords),
              let written = Int(importWords[countRange]),
              addedCount != 0 else { return importWords }
        let count = addedCount ?? written
        let opening = count == 1 ? "Added 1 file you shared." : "Added \(count) files you shared."
        return opening + importWords[whole.upperBound...]
    }

    /// The card's words when no file of several could be copied.
    public static let nothingSentText = "Nothing was added: these files couldn't be copied. Try sharing them again, or add them from Files in Spoken Margins."

    /// A name that is one ordinary file in its folder: no path separators or leading dots, at most 200 bytes.
    static func sanitized(_ name: String) -> String {
        var cleaned = name
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .replacingOccurrences(of: "\0", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasPrefix(".") { cleaned.removeFirst() }
        if cleaned.utf8.count > 200 {
            let ext = (cleaned as NSString).pathExtension
            var stem = (cleaned as NSString).deletingPathExtension
            while stem.utf8.count > 190 { stem.removeLast() }
            cleaned = ext.isEmpty ? stem : "\(stem).\(ext)"
        }
        return cleaned
    }
}

/// Where the share extension leaves a batch of documents shared together, for the app (#6406).
///
/// Layout, inside `<App Group>/SharedFileBatches/`:
/// - `<uuid>/<n>/<name>`: each file's exact bytes under the name it was shared with, `n` being its place in the share, so
///   two files with one name both keep it and the import titles each from its name;
/// - `<uuid>.json`: the names in share order, written last, so a batch exists only once every file is complete. A batch
///   the extension was killed while writing has no `.json`, is never drained, and is swept an hour later.
public struct SharedFileBatchFolder: @unchecked Sendable {
    public static let directoryName = "SharedFileBatches"

    /// The most one file may be. A copy is never read into memory, so this only keeps a share from filling the phone.
    public static let maximumFileBytes = 200_000_000

    /// How long a batch with no `.json`, or one still being written, stays before it is swept.
    public static let orphanLifetime: TimeInterval = 3_600

    public enum SaveError: Error, Equatable {
        case unsupportedType
        case couldNotCopy
        case emptyFile
        case tooLarge
    }

    /// One batch waiting for the app.
    public struct Batch: Equatable, Sendable {
        public var id: String
        /// The files, in the order they were shared.
        public var fileURLs: [URL]
        public var savedAt: Date
    }

    private struct Record: Codable {
        var id: String
        var fileNames: [String]
        var savedAt: Date
    }

    private let baseDirectory: URL
    private let fileManager: FileManager

    public init(baseDirectory: URL, fileManager: FileManager = .default) {
        self.baseDirectory = baseDirectory
        self.fileManager = fileManager
    }

    private var directory: URL { baseDirectory.appendingPathComponent(Self.directoryName, isDirectory: true) }

    private func batchDirectory(id: String) -> URL { directory.appendingPathComponent(id, isDirectory: true) }

    private func recordURL(id: String) -> URL { directory.appendingPathComponent(id).appendingPathExtension("json") }

    // MARK: The extension's side

    /// Starts a batch. Add each file with `add`, then `commit`; a batch that is never committed is swept.
    public func begin() -> Writer { Writer(folder: self, id: UUID().uuidString.lowercased()) }

    /// One batch being written, by one share. Not for use from two threads at once.
    public final class Writer: @unchecked Sendable {
        private let folder: SharedFileBatchFolder
        public let id: String
        public private(set) var fileNames: [String] = []

        init(folder: SharedFileBatchFolder, id: String) {
            self.folder = folder
            self.id = id
        }

        private var staged: URL { folder.directory.appendingPathComponent(".\(id).staged", isDirectory: true) }

        /// Copies one shared file in, unread, under `fileName` (from `SharedFileShare.kind`). Nothing is left behind for
        /// this file on a failure, and the files added before it stay.
        public func add(from sourceURL: URL, fileName: String) throws {
            let name = SharedFileShare.sanitized((fileName as NSString).lastPathComponent)
            guard SharedFileShare.documentExtensions.contains((name as NSString).pathExtension.lowercased()) else {
                throw SaveError.unsupportedType
            }
            // Security-scoped access exists only on Apple platforms; the host tests on Linux read plain files.
            #if canImport(Darwin)
            let didAccess = sourceURL.startAccessingSecurityScopedResource()
            defer { if didAccess { sourceURL.stopAccessingSecurityScopedResource() } }
            #endif
            let values = try? sourceURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values?.isRegularFile == true else { throw SaveError.couldNotCopy }
            guard values?.fileSize != 0 else { throw SaveError.emptyFile }
            if let size = values?.fileSize, size > SharedFileBatchFolder.maximumFileBytes { throw SaveError.tooLarge }
            let fileManager = folder.fileManager
            let slot = staged.appendingPathComponent("\(fileNames.count)", isDirectory: true)
            do {
                try fileManager.createDirectory(at: slot, withIntermediateDirectories: true)
                // A copy, never a read into memory: the extension's limit is far below a long PDF.
                try fileManager.copyItem(at: sourceURL, to: slot.appendingPathComponent(name))
                // A copy keeps the source's date, and an old file would look abandoned to the sweep, which reads the
                // batch folder's date: that is set to now.
                try? fileManager.setAttributes([.modificationDate: Date()], ofItemAtPath: staged.path)
            } catch {
                try? fileManager.removeItem(at: slot)
                throw SaveError.couldNotCopy
            }
            fileNames.append(name)
        }

        /// Makes the batch visible to the app and returns its id, or nil when no file was added (nothing is left behind).
        @discardableResult
        public func commit() throws -> String? {
            let fileManager = folder.fileManager
            guard !fileNames.isEmpty else {
                try? fileManager.removeItem(at: staged)
                return nil
            }
            let destination = folder.batchDirectory(id: id)
            do {
                try fileManager.moveItem(at: staged, to: destination)
                try? fileManager.setAttributes([.modificationDate: Date()], ofItemAtPath: destination.path)
                try JSONEncoder().encode(Record(id: id, fileNames: fileNames, savedAt: Date()))
                    .write(to: folder.recordURL(id: id), options: [.atomic])
            } catch {
                try? fileManager.removeItem(at: staged)
                try? fileManager.removeItem(at: destination)
                throw SaveError.couldNotCopy
            }
            return id
        }
    }

    // MARK: The app's side

    /// The complete batches, oldest first. A file whose bytes are gone is left out; a batch with none left is removed.
    /// A `.json` this build can't read is left alone for a later build.
    public func pending() throws -> [Batch] {
        guard fileManager.fileExists(atPath: directory.path) else { return [] }
        let decoder = JSONDecoder()
        let urls = try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        var batches: [Batch] = []
        for url in urls where url.pathExtension == "json" {
            guard let data = try? Data(contentsOf: url), let record = try? decoder.decode(Record.self, from: data),
                  record.id == url.deletingPathExtension().lastPathComponent else { continue }
            let files = record.fileNames.enumerated().compactMap { index, name -> URL? in
                guard name == (name as NSString).lastPathComponent, !name.hasPrefix(".") else { return nil }
                let fileURL = batchDirectory(id: record.id).appendingPathComponent("\(index)").appendingPathComponent(name)
                return fileManager.fileExists(atPath: fileURL.path) ? fileURL : nil
            }
            guard !files.isEmpty else {
                try? fileManager.removeItem(at: batchDirectory(id: record.id))
                try? fileManager.removeItem(at: url)
                continue
            }
            batches.append(Batch(id: record.id, fileURLs: files, savedAt: record.savedAt))
        }
        return batches.sorted { ($0.savedAt, $0.id) < ($1.savedAt, $1.id) }
    }

    /// Removes a batch's files and its record. Safe to call twice.
    public func delete(_ batch: Batch) {
        try? fileManager.removeItem(at: recordURL(id: batch.id))
        try? fileManager.removeItem(at: batchDirectory(id: batch.id))
    }

    /// Removes what a killed share left: batch folders with no `.json`, and `.staged` folders, once older than
    /// `orphanLifetime`. A complete batch is never touched. Returns how many it removed.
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
