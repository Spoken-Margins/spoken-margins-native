import Foundation
import SessionKit
import SessionKitPersistence

/// Builds the Markdown notes for "Save Margins to Notes Folder" away from the main actor (#161).
///
/// Each note re-reads its item, transcript and Margins from SQLite. With ~200 sessions and ~465 notes that took
/// about 1.4 s, and it ran on the main actor every 15 s, freezing the UI. The store is thread-safe, and the export
/// engine is private to the background task, so nothing is shared with the playback engine. `MarginNoteComposer`
/// does the reading; `sessionIds` limits a pass to the sessions that changed (#1192), and `content` is the destination's
/// choice of Margins and note contents (#492).
enum AutomaticMarginNoteGatherer {
    struct Result: Sendable {
        var notes: [AutomaticMarginWriter.Note]
        var sessionCount: Int
        var elapsedMs: Int
        /// The notes the status line counts (#4727): all of them, except source, publisher and person notes written
        /// beside Margin notes.
        var countedIDs: [String]
        /// The people a linked full pass found, to keep for the next partial pass (#4727).
        var people: VaultPeople? = nil
    }

    static func gather(
        store: SQLiteSessionStore, sessionIds: Set<String>? = nil, content: MarginNoteContent = .standard,
        link: MarginNoteComposer.LinkInput? = nil
    ) async throws -> Result {
        try await Task.detached(priority: .utility) {
            let started = ProcessInfo.processInfo.systemUptime
            let composed = try MarginNoteComposer.compose(store: store, sessionIds: sessionIds, content: content, link: link)
            return Result(
                notes: composed.notes.map {
                    .init(id: $0.id, markdown: $0.markdown, fileName: $0.fileName, nameStyle: $0.nameStyle, clash: $0.clash)
                },
                sessionCount: composed.sessionCount,
                elapsedMs: Int((ProcessInfo.processInfo.systemUptime - started) * 1000),
                countedIDs: composed.notes.filter(\.counts).map(\.id),
                people: composed.people
            )
        }.value
    }
}
