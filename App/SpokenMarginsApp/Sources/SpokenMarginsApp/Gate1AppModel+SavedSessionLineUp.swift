import Foundation
import SessionKit
import SessionKitPersistence

/// Line Up on a saved live session's item (#6301): what the item page offers, and the calls through to
/// `LiveSessionItemLineUp`, which holds the rules and the writes. Files and rows are read and written off the main
/// thread; the model only publishes the result.
extension Gate1AppModel {
    /// What the item page needs to offer Line Up on a saved session's item.
    struct SavedSessionLineUpOffer: Equatable, Identifiable {
        let itemId: String
        /// The record's session, with only the Margins still on the item.
        let session: LiveSession
        let record: LiveSessionRecord
        /// Whether Undo Line Up has something to put back.
        let canUndo: Bool
        /// Whether the item plays a recording (its text is left alone) rather than text.
        let hasRecording: Bool
        /// The item's own recording, for Hear on each row, when it is a file on this iPhone.
        let hearURL: URL?

        var id: String { itemId }
    }

    enum SavedSessionLineUpFailure: LocalizedError {
        case notAvailable

        var errorDescription: String? { "This session can't be lined up any more." }
    }

    /// Nil when the item isn't one saved live session with Margins on it.
    func savedSessionLineUpOffer(itemId: String) async -> SavedSessionLineUpOffer? {
        guard !itemId.isEmpty, let directory = Self.liveSessionDirectory, let store else { return nil }
        return await Task.detached(priority: .userInitiated) { () -> SavedSessionLineUpOffer? in
            guard let record = LiveSessionRecord.load(itemId: itemId, from: directory), LiveSessionItemLineUp.offers(record),
                  let item = try? store.loadItem(id: itemId), item.deletedAt == nil else { return nil }
            let sessions = (try? store.loadSessions(itemId: itemId)) ?? []
            let active = Set(sessions.flatMap { (try? store.loadInterjections(sessionId: $0.id)) ?? [] }
                .filter { $0.status == "active" }.map(\.sessionScopedId))
            let session = LiveSessionItemLineUp.session(of: record, activeMarginIds: active)
            guard !session.margins.isEmpty else { return nil }
            let hasRecording = LiveSessionItemLineUp.hasRecording(item)
            let recording = hasRecording ? item.media?.url.flatMap(URL.init(string:)) : nil
            let hear = recording.flatMap { $0.isFileURL && FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
            return SavedSessionLineUpOffer(
                itemId: itemId, session: session, record: record,
                canUndo: LiveSessionItemLineUp.Undo.load(itemId: itemId, from: directory) != nil,
                hasRecording: hasRecording, hearURL: hear
            )
        }.value
    }

    /// Moves the item's Margins to `placed` and keeps what Undo Line Up puts back. Returns how many Margins moved.
    @discardableResult
    func lineUpSavedSession(
        _ offer: SavedSessionLineUpOffer, transcript: ImportedTranscript, placed: [LiveSessionAlignment.Placed]
    ) async throws -> Int {
        let store = try requireStore()
        guard let directory = Self.liveSessionDirectory else { throw SavedSessionLineUpFailure.notAvailable }
        releaseSavedSessionFromPlayer(itemId: offer.itemId)
        let record = offer.record
        let itemId = offer.itemId
        // The Undo is written inside the line-up's transaction, before its first write: a line-up is never on the item
        // without it. If the line-up then fails, the Undo that was there before (or none) is put back.
        let previous = await Task.detached(priority: .userInitiated) { LiveSessionItemLineUp.Undo.load(itemId: itemId, from: directory) }.value
        let applied: LiveSessionItemLineUp.Applied
        do {
            applied = try await StoreReader(store).readInOrder(LiveSessionWrites.orderKey) {
                try LiveSessionItemLineUp.apply(
                    transcript: transcript, placed: placed, record: record, repository: $0,
                    saveUndo: { try $0.save(in: directory) }
                )
            }
        } catch {
            await Task.detached(priority: .userInitiated) {
                if let previous { try? previous.save(in: directory) } else { LiveSessionItemLineUp.Undo.remove(itemId: itemId, from: directory) }
            }.value
            throw error
        }
        // The record is the export's evidence; a record that didn't save leaves the Margins where they now are.
        let saved = await Task.detached(priority: .userInitiated) { (try? applied.record.save(in: directory)) != nil }.value
        if saved { SavedMarginPhotoIndex.shared.add(applied.record) }
        await refreshLinedUpItem(offer.itemId, store: store)
        return applied.linedUp
    }

    /// Puts the item back as it was before its last line-up. The caller lets the player go of the item first
    /// (`releaseSavedSessionFromPlayer`), under its own hang label.
    func undoSavedSessionLineUp(itemId: String) async throws {
        let store = try requireStore()
        guard let directory = Self.liveSessionDirectory else { throw SavedSessionLineUpFailure.notAvailable }
        let kept = await Task.detached(priority: .userInitiated) { () -> (LiveSessionItemLineUp.Undo, LiveSessionRecord)? in
            guard let undo = LiveSessionItemLineUp.Undo.load(itemId: itemId, from: directory),
                  let record = LiveSessionRecord.load(itemId: itemId, from: directory) else { return nil }
            return (undo, record)
        }.value
        guard let kept else { throw SavedSessionLineUpFailure.notAvailable }
        let (undo, record) = kept
        let restored = try await StoreReader(store).readInOrder(LiveSessionWrites.orderKey) {
            try LiveSessionItemLineUp.undo(undo, record: record, repository: $0)
        }
        await Task.detached(priority: .userInitiated) {
            if (try? restored.save(in: directory)) != nil { LiveSessionItemLineUp.Undo.remove(itemId: itemId, from: directory) }
        }.value
        SavedMarginPhotoIndex.shared.add(restored)
        await refreshLinedUpItem(itemId, store: store)
    }

    static func savedSessionLinedUpLine(count: Int, transcriptName: String?) -> String {
        let margins = "\(count) Margin\(count == 1 ? "" : "s")"
        guard let transcriptName, !transcriptName.isEmpty else { return "Lined up \(margins)." }
        return "Lined up \(margins) with \(transcriptName)."
    }

    static let savedSessionLineUpUndoneLine = "Your Margins are back where they were."

    /// The player can't keep an item open while its Margins (and, for a text item, its text) change under it: the
    /// session ends, as Delete does, and the listener presses Play again.
    func releaseSavedSessionFromPlayer(itemId: String) {
        guard let engine, engine.currentSession?.itemId == itemId else { return }
        if let ended = try? endEngineSession(engine, reason: .itemLinedUp) { snapshot = ended }
    }

    private func refreshLinedUpItem(_ itemId: String, store: SQLiteSessionStore) async {
        _ = try? await reloadLibraryRowsOffMain(store: store)
        refreshMarginRowsInBackground(forItem: itemId)
        guard selectedItem.id == itemId, let detail = try? await loadItemDetailOffMain(id: itemId, store: store),
              selectedItem.id == itemId else { return }
        hangTelemetry.labels.scoped("savedSessionLinedUp") { selectedItem = detail }
    }
}
