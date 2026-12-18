import Foundation
import SessionKit
import SessionKitPersistence

/// The live session's call site on the model (#1989, #2481). A finished session becomes an ordinary Library
/// item, so storage doesn't change:
/// - with a transcript and a recording: the recording, imported like an audiobook from Files, with the
///   transcript attached as its text;
/// - with a transcript only: a text item holding the transcript;
/// - with neither: a text item holding the session's notes.
/// Margins are written by `LiveSessionMarginPlacer`. The session's evidence (`LiveSessionRecord`) is kept as a
/// JSON file in Application Support for the Markdown export.
extension Gate1AppModel {
    static var liveSessionDirectory: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
    }

    /// What a saved session became, for `announceSavedLiveSession` once the live session screen has gone.
    struct SavedLiveSession: Equatable {
        let itemId: String
        let title: String
        let marginCount: Int
    }

    /// Writes the session as a Library item. It doesn't open the item: the live session screen is a cover over the
    /// screen this would replace, and replacing it under the cover left the cover up on its setup card (#4168). The
    /// screen calls `announceSavedLiveSession` once it has gone.
    @discardableResult
    func saveLiveSession(
        _ session: LiveSession, transcript: ImportedTranscript?, placed: [LiveSessionAlignment.Placed], recordingURL: URL?
    ) async throws -> SavedLiveSession {
        let store = try requireStore()
        let title = session.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? transcript?.title ?? session.kind.sessionTitle
            : session.title
        let itemId: String
        let finalPlaced: [LiveSessionAlignment.Placed]
        let linked: LiveSessionWrites.Linked
        // The item and Margin writes go off the main thread (#2509), in order and even if this screen is dismissed.
        if let recordingURL {
            let importer = try requireLocalSourceImporter()
            let item = try await importer.importAudiobook(from: recordingURL)
            itemId = item.id
            finalPlaced = placed
            if let transcript {
                await attachSourceTranscriptTimelineOffMain(Self.timeline(for: transcript), itemId: itemId)
            }
            linked = try await StoreReader(store).readInOrder(LiveSessionWrites.orderKey) {
                try LiveSessionMarginPlacer.placeLinked(placed, itemId: itemId, repository: $0)
            }
        } else {
            let built = transcript.map { LiveSessionText.transcript($0, placed: placed) } ?? LiveSessionText.notes(session)
            finalPlaced = built.placed
            itemId = "item-live-\(UUID().uuidString.lowercased())"
            let item = Item(
                id: itemId,
                title: title,
                mediaType: "text",
                text: built.text,
                externalReference: "live-session",
                status: "needs_listening_map",
                externalReferenceType: "manual",
                createdAt: Date()
            )
            if engine == nil { installEngine(try makeEngine(store: store)) }
            linked = try await StoreReader(store).readInOrder(LiveSessionWrites.orderKey) {
                try LiveSessionWrites.saveTextItem(item, placed: finalPlaced, in: $0)
            }
        }
        if let directory = Self.liveSessionDirectory {
            var named = session
            named.title = title
            let record = LiveSessionRecord(
                itemId: itemId, session: named, transcript: transcript, placed: finalPlaced,
                savedMarginIds: Dictionary(linked.map { ($0.liveId, $0.saved.id) }, uniquingKeysWith: { first, _ in first })
            )
            // The write goes off the main thread. A record that failed to save shows no photo, now or after a
            // relaunch (#4180); the session's save still succeeds, as before. A saved one updates the photo lookup
            // from this value before this returns, so the item screen opened next has its photos on the first draw
            // without reading the file back.
            let recordSaved = await Task.detached(priority: .userInitiated) {
                (try? record.save(in: directory)) != nil
            }.value
            if recordSaved { SavedMarginPhotoIndex.shared.add(record) }
        }
        // Kept as saved, so a late Margin copy is known (#2487); the sweep skips it, so the Margin transcription takes any wordless spoken Margin (#4715).
        await LiveSessionFileWorker.shared.markSaved(sessionId: session.id, itemId: itemId)
        for margin in LiveSessionWrites.spokenAwaitingWords(linked) { scheduleTranscription(for: margin) }
        // Nothing below reads the rows back, so the Library and the item are read off the main thread (#2505).
        try await reloadLibraryRowsOffMain(store: store)
        refreshMarginRowsInBackground(forItem: itemId)
        return SavedLiveSession(itemId: itemId, title: title, marginCount: linked.count)
    }

    /// Says a session was saved, on the screen the listener is on, with Open for its item (#5465). The listener stays
    /// where they were: the Library on the + path, or the tab under the Live row's cover. Starting another session
    /// takes their own tap.
    func announceSavedLiveSession(_ saved: SavedLiveSession) {
        reportConfirmation(
            Self.liveSessionSavedLine(saved),
            action: UserFeedbackEvent.Action(
                title: "Open", accessibilityLabel: "Open \(saved.title)", identifier: "liveSession.saved.open",
                perform: { [weak self] in self?.openSavedLiveSession(saved) }
            )
        )
    }

    static func liveSessionSavedLine(_ saved: SavedLiveSession) -> String {
        "Saved \(saved.title) with \(saved.marginCount) Margin\(saved.marginCount == 1 ? "" : "s")."
    }

    /// Opens the item a session was saved as, on its detail screen: the saved banner's Open. The save has already
    /// happened, so a failure here reports that it couldn't open, not that it couldn't save. Tests await the task.
    @discardableResult
    func openSavedLiveSession(_ saved: SavedLiveSession) -> Task<Void, Never> {
        let store: SQLiteSessionStore
        do {
            store = try requireStore()
        } catch {
            reportFailure(error, context: "Saved \(saved.title), but couldn't open it")
            return Task {}
        }
        return Task { [weak self] in
            guard let self else { return }
            do {
                let detail = try await loadItemDetailOffMain(id: saved.itemId, store: store)
                hangTelemetry.labels.scoped("liveSessionSavedItemOpened") {
                    selectedItem = detail
                    activeItemId = saved.itemId
                    screen = .item
                }
            } catch {
                reportFailure(error, context: "Saved \(saved.title), but couldn't open it")
            }
        }
    }

    /// Removes a purged item's session record, which holds the meeting's transcript.
    func removeLiveSessionRecord(itemId: String) {
        // Nothing shows this item's photos again, even before the files below are gone (#4180).
        SavedMarginPhotoIndex.shared.remove(itemId: itemId)
        OutsideBookShelf.shared.remove(itemId: itemId)
        guard let directory = Self.liveSessionDirectory else { return }
        let store = store
        // The record's folder walk and unlink go off the main actor (#2510).
        Task.detached(priority: .utility) {
            // The session's photos go with it (#2708): the record names the session whose folder holds them, and an
            // outside book names every session's (#1989).
            if let record = LiveSessionRecord.load(itemId: itemId, from: directory) {
                for part in OutsideBookAppend.parts(of: record) {
                    LiveSessionPhotoStore(root: directory).removeFolder(sessionId: part.session.id)
                }
            }
            LiveSessionRecord.remove(itemId: itemId, from: directory)
            LiveSessionItemLineUp.Undo.remove(itemId: itemId, from: directory) // its Undo Line Up holds the old text (#6301)
            if let store, OutsideBookIndex.load(from: directory)?.entry(itemId: itemId) != nil {
                OutsideBookShelf.saveEntry(nil, itemId: itemId, in: directory, store: store)
            }
        }
    }

    static func timeline(for transcript: ImportedTranscript) -> TranscriptTimeline {
        let segments = transcript.cues.enumerated().map { index, cue in
            MediaTimelineSegment(
                id: "cue-\(index + 1)",
                startMs: cue.startMs,
                endMs: max(cue.endMs ?? cue.startMs + 1_000, cue.startMs + 1),
                text: cue.speaker.map { "\($0): \(cue.text)" } ?? cue.text
            )
        }
        return TranscriptTimeline(segments: segments, chapters: [], durationMs: transcript.durationMs)
    }
}
