import Foundation
import SessionKit
import SessionKitEPUB
import SessionKitPersistence

/// Exports, Markdown notes, Readwise, Zotero and AI round trips.
enum NotesHandlers {
    static let table: [String: CoreHandler] = [exportTable, folderTable, serviceTable, commentTable, aiTable]
        .reduce(into: [:]) { $0.merge($1) { _, _ in preconditionFailure("two notes handlers share a name") } }

    static func engine(_ store: SQLiteSessionStore) -> SessionEngine {
        SessionEngine(profile: RuntimeCapabilityProfile(id: "android-notes", displayName: "Android", capabilities: [:]), repository: store)
    }

    /// Where this area keeps its own files (journals, ledgers, waiting rules). The database is not changed.
    static func directory(_ context: CoreContext) throws -> URL {
        let url = context.files.appendingPathComponent("notes", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    struct TextFile: Encodable { let fileName: String; let text: String }
}

// MARK: Markdown and JSON export

extension NotesHandlers {
    struct ItemID: Decodable { let itemId: String }
    struct MarginID: Decodable { let marginId: String }
    struct MarginFiles: Encodable { let audioPath: String?; let markdownPath: String? }
    struct SessionRow: Encodable { let id: String; let date: Date?; let percent: Int; let marginCount: Int; let label: String }
    struct ExportChoices: Encodable {
        let title: String, sourceTextAvailable: Bool
        let sessions: [SessionRow]
    }
    struct Export: Decodable {
        let sessionId: String
        let format: String
        let includeMargins: Bool, includeReflections: Bool, includeReference: Bool, includeListeningMap: Bool, includeSourceText: Bool
    }

    static let exportTable: [String: CoreHandler] = [
        "notes.export.choices": method { (input: ItemID) in
            let store = try CoreContext.current().store
            let item = try store.loadItem(id: input.itemId)
            let now = Date()
            // Newest first, as the iPhone's Session menu lists them.
            let sessions = try store.loadSessions(itemId: input.itemId)
                .sorted { ($0.createdAt ?? .distantPast, $0.id) > ($1.createdAt ?? .distantPast, $1.id) }
                .map { session in
                    let count = try store.loadInterjections(sessionId: session.id).filter { $0.status == "active" }.count
                    return SessionRow(
                        id: session.id, date: session.createdAt ?? session.updatedAt, percent: session.completionPercent, marginCount: count,
                        label: ExportSessionLabel.short(
                            date: session.createdAt ?? session.updatedAt, marginCount: count, now: now, calendar: .current, locale: .current))
                }
            // A recording's export carries only bounded context, as on the iPhone (`exportSourceTextAvailable`).
            return ExportChoices(title: item.title, sourceTextAvailable: item.media?.url == nil, sessions: sessions)
        },
        "notes.export.session": method { (input: Export) in
            let store = try CoreContext.current().store
            let stored = ExportInclusion.write(margins: input.includeMargins, reflections: input.includeReflections)
            let export = try engine(store).buildExport(options: ExportOptions(
                sessionId: input.sessionId, includeFullText: input.includeSourceText, includeReference: input.includeReference,
                includeListeningMap: input.includeListeningMap, includeInterjections: stored.margins, includeTurns: stored.reflections,
                scope: stored.scope))
            let session = try store.loadSession(id: input.sessionId)
            let folder = try CoreContext.current().cache.appendingPathComponent("notes-export/\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let json = ExportFormatChoice(storedFormat: input.format) == .json
            let text: String
            if json {
                let encoder = CoreJSON.encoder
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                text = String(decoding: try encoder.encode(export), as: UTF8.self)
            } else {
                text = SessionExportMarkdownRenderer.render(export)
            }
            // The Markdown writer names the file as the iPhone does; JSON takes the same name.
            let url = try SessionMarkdownFileWriter().write(
                markdown: text, itemTitle: export.item.title, sessionDate: session?.createdAt ?? session?.updatedAt,
                sessionId: input.sessionId, to: folder)
            let name = url.lastPathComponent
            try FileManager.default.removeItem(at: folder)
            return TextFile(fileName: json ? (name as NSString).deletingPathExtension + ".json" : name, text: text)
        },
        "notes.export.margin": method { (input: MarginID) in
            let store = try CoreContext.current().store
            let context = try CoreContext.current()
            var found: Interjection?
            for session in try store.loadSessions() where found == nil {
                found = try store.loadInterjections(sessionId: session.id).first { $0.id == input.marginId && $0.status == "active" }
            }
            guard let margin = found else { throw CoreFailure("not_found", "That Margin isn't in your Library any more.") }
            // A recording is kept by full path, or by a path under the app's files.
            var recording: URL?
            if margin.captureKind != .written, let path = margin.audioPath, !path.isEmpty {
                let url = path.hasPrefix("/") ? URL(fileURLWithPath: path) : context.files.appendingPathComponent(path)
                if FileManager.default.fileExists(atPath: url.path) { recording = url }
            }
            let title = try store.loadItem(id: margin.itemId).title
            do {
                let files = try MarginExport.prepare(
                    markdown: try MarginMarkdownShare.file(for: margin, engine: engine(store)), recording: recording,
                    audioBaseName: MarginExport.audioBaseName(itemTitle: title, margin: margin),
                    into: context.cache.appendingPathComponent("notes-share", isDirectory: true))
                return MarginFiles(audioPath: files.audioURL?.path, markdownPath: files.markdownURL?.path)
            } catch MarginExportError.nothingToExport {
                throw CoreFailure("nothing_to_export", "This Margin has no words or recording on this phone to export yet.")
            }
        },
        "notes.export.all": method { (_: Nothing) in
            let store = try CoreContext.current().store
            var margins: [Interjection] = []
            for session in try store.loadSessions() {
                margins += try store.loadInterjections(sessionId: session.id).filter { $0.status == "active" }
            }
            let byItem = Dictionary(grouping: margins, by: \.itemId)
            let entries = margins.map { MarginGroupOrdering.Entry(itemID: $0.itemId, createdAt: $0.createdAt) }
            let ordered = MarginGroupOrdering.groups(from: entries).compactMap { byItem[$0.itemID] }
            guard let file = try MarginMarkdownShare.file(forAllMargins: ordered, engine: engine(store)) else {
                throw CoreFailure("nothing_to_export", "There's no written or transcribed Margin to export yet.")
            }
            return TextFile(fileName: file.fileName, text: file.markdown)
        },
    ]
}

// MARK: Automatic notes in a folder, and meeting transcripts

extension NotesHandlers {
    struct Destination: Codable {
        let id: String
        var name: String
        /// The Android folder's tree URI.
        var folder: String
        var starredOnly: Bool
        var includesContext: Bool
        var originalTranscript: Bool
        var onePerSource: Bool
        var linksNotes: Bool
        var enabled: Bool
    }
    struct DestinationID: Decodable { let id: String }
    struct Deliver: Decodable { let id: String; let folder: String }
    struct Delivered: Encodable { let saved: Int; let keptEdits: Int; let message: String; let failed: Bool }
    struct Transcript: Decodable { let path: String; let name: String }
    struct Imported: Encodable { let outcome: String; let itemId: String?; let title: String?; let message: String? }

    static func destinationStore(_ context: CoreContext) throws -> MarginOutputDestinationStore {
        MarginOutputDestinationStore(fileURL: try directory(context).appendingPathComponent("destinations.json"))
    }

    static func view(_ d: MarginOutputDestination) -> Destination {
        Destination(
            id: d.id, name: d.name, folder: String(decoding: d.bookmark, as: UTF8.self), starredOnly: d.scope == .starred,
            includesContext: d.includesContext, originalTranscript: d.text == .original, onePerSource: d.shape == .itemOnCompletion,
            linksNotes: d.linksNotes, enabled: d.isEnabled)
    }

    static let folderTable: [String: CoreHandler] = [
        "notes.folder.list": method { (_: Nothing) in
            try (try destinationStore(CoreContext.current()).load() ?? []).map(view)
        },
        "notes.folder.save": method { (input: Destination) in
            let store = try destinationStore(CoreContext.current())
            var all = try store.load() ?? []
            let old = all.first { $0.id == input.id }
            let shape: MarginNotesShape = input.onePerSource ? .itemOnCompletion : .eachMargin
            var saved = old ?? MarginOutputDestination(
                id: input.id, name: input.name, bookmark: Data(input.folder.utf8), scope: .all, includesContext: true, text: .cleaned,
                isEnabled: true)
            let trimmed = input.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { saved.name = trimmed }
            saved.bookmark = Data(input.folder.utf8)
            saved.scope = input.starredOnly ? .starred : .all
            saved.includesContext = input.includesContext
            saved.text = input.originalTranscript ? .original : .cleaned
            // One note per source only covers items finished from now on, so a whole Library isn't written at once.
            if shape == .itemOnCompletion, saved.shape != .itemOnCompletion || saved.itemNotesSince == nil { saved.itemNotesSince = Date() }
            saved.shape = shape
            saved.linksNotes = input.linksNotes
            saved.isEnabled = input.enabled
            all = old == nil ? all + [saved] : all.map { $0.id == saved.id ? saved : $0 }
            try store.save(all)
            return all.map(view)
        },
        "notes.folder.remove": method { (input: DestinationID) in
            // Removing never deletes written notes.
            let store = try destinationStore(CoreContext.current())
            let all = (try store.load() ?? []).filter { $0.id != input.id }
            try store.save(all)
            return all.map(view)
        },
        // `folder` is a local mirror of the chosen Android folder. Kotlin copies the folder in, calls this, and copies
        // the changes back, so the iPhone's writer decides everything, a listener's edits included.
        "notes.folder.deliver": method { (input: Deliver) async throws -> Delivered in
            let context = try CoreContext.current()
            guard let destination = try destinationStore(context).load()?.first(where: { $0.id == input.id }) else {
                throw CoreFailure("no_destination", "That notes folder was removed.")
            }
            let folder = URL(fileURLWithPath: input.folder, isDirectory: true)
            let writer = AutomaticMarginWriter(journalURL: try directory(context).appendingPathComponent("journal.json"))
            var link: MarginNoteComposer.LinkInput?
            if destination.linksNotes {
                let state = try await writer.linkState(folder: folder, destinationID: destination.id, scanFolder: true)
                link = .init(state: state, index: state.index ?? VaultNoteIndex.scan(folder: folder, excluding: state.reserved))
            }
            let composed = try MarginNoteComposer.compose(store: context.store, content: destination.content, link: link)
            let notes = composed.notes.map {
                AutomaticMarginWriter.Note(
                    id: $0.id, markdown: $0.markdown, fileName: $0.fileName, nameStyle: $0.nameStyle, clash: $0.clash)
            }
            do {
                let result = try await writer.deliverReportingKeptEdits(notes, to: folder, destinationID: destination.id)
                let line = MarginNoteDelivery.statusLine(result.summary, checkedAt: clock())
                return Delivered(saved: result.summary.saved, keptEdits: result.summary.keptEdits, message: line, failed: false)
            } catch let error as EditionError {
                return Delivered(saved: 0, keptEdits: 0, message: error.localizedDescription, failed: true)
            }
        },
        "notes.transcript.import": method { (input: Transcript) async throws -> Imported in
            let store = try CoreContext.current().store
            let url = URL(fileURLWithPath: input.path)
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= TranscriptImport.maximumBytes * 4 else {
                throw CoreFailure("too_large", "That file is too large to read as a transcript.")
            }
            let outcome = try await TranscriptLibraryImport.importFile(
                name: input.name, data: Data(contentsOf: url), store: store, docxText: { try DocxPlainText.text(from: $0) })
            switch outcome {
            case .added(let itemId, let title, let readded):
                return Imported(outcome: readded ? "readded" : "added", itemId: itemId, title: title, message: nil)
            case .notTranscript:
                return Imported(outcome: "notTranscript", itemId: nil, title: nil,
                                message: "That file doesn't read as a meeting transcript. Use Add to bring it in as text.")
            case .failed(let failure):
                return Imported(outcome: "failed", itemId: nil, title: nil, message: failure.errorDescription)
            }
        },
    ]

    static func clock() -> String {
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        formatter.dateStyle = .none
        return formatter.string(from: Date())
    }
}
