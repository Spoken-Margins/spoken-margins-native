import SwiftUI
import SessionKit

/// The one way an item row is built and what its actions open (#5473): the Library and a collection's screen each own one,
/// build every item row through `row(...)`, and host its sheets, alerts and overlays with `.libraryItemRowFlows(_:)`.
/// Before, the collection screen drew a second, thinner row of its own; one builder means the two can't drift apart.
@MainActor
final class LibraryItemRowFlows: ObservableObject {
    /// Export of a spoken note from its row: its words alone, or its audio and words, through the share sheet (#3660).
    let noteExport = SpokenNoteExportModel()
    /// Play on a spoken note's row plays the whole note (#3662).
    let notePlay = SpokenNoteWholePlayModel()
    /// A spoken note whose name is being changed from its row (#3663).
    @Published var renamingNote: SpokenNoteRenameTarget?
    /// The item whose Add to Collection… sheet is open.
    @Published var collectionItem: LibraryItemRow?

    /// Where the row is, which decides what its ▶ does.
    enum Place {
        /// The Library: ▶ starts or continues the item.
        case library
        /// A collection's screen: ▶ plays from this item, with the collection's unfinished items after it lined up behind
        /// it (`LibraryCollectionPlayPlan.playFrom`), and the row shows its place number.
        case collection(LibraryCollectionProgress, entry: LibraryCollectionProgress.Entry)
    }

    /// - Parameters:
    ///   - mayShowLoaded: the row can be the item loaded in the player: the Library's Continue row, or any row on a
    ///     collection's screen, which has no Continue row.
    ///   - showsFinishedCheck: whether the list shows finished items on purpose, so a finished row carries the check.
    ///   - onOpen: what a tap on the title does. The screen that hosts a spoken note's cover decides (`SpokenNoteRecordingView`).
    ///   - onRemoveFromCollection: a collection's Remove from Collection for this row; nil in the Library.
    func row(
        _ row: LibraryItemRow, in place: Place, model: Gate1AppModel, artworkURL: URL?, queuedItemIds: [String],
        mayShowLoaded: Bool, showsFinishedCheck: Bool, matchedSender: String? = nil, matchedSenderSpoken: String? = nil,
        offer: @escaping (NewMarginsOfferRequest) -> Void, onOpen: @escaping () -> Void,
        onRemoveFromCollection: (() -> Void)? = nil
    ) -> ExperienceLibraryCompactRow {
        let isLoaded = mayShowLoaded && model.activePlaybackItemId == row.id
        let isPlayingNow = isLoaded && model.activePlaybackIsPlaying
        return ExperienceLibraryCompactRow(
            row: row,
            artworkURL: artworkURL,
            isLoadedItem: isLoaded,
            isPlayingNow: isPlayingNow,
            showsFinishedCheck: showsFinishedCheck,
            matchedSender: matchedSender,
            matchedSenderSpoken: matchedSenderSpoken,
            playbackSpeed: model.speechPlaybackRateMultiplier,
            spokenNoteFolders: model.marginOutput.spokenNotes,
            onOpen: onOpen,
            onPlay: { [weak self] in
                self?.play(row, in: place, isPlayingNow: isPlayingNow, model: model, offer: offer)
            },
            onComplete: { model.markItemCompleted(id: row.id) },
            onMarkUnfinished: { model.markItemUnfinished(id: row.id) },
            onMarkMarginsHeard: { model.markItemMarginsHeard(id: row.id) },
            onPrepareOffline: { model.prioritizeOfflinePreparation(id: row.id) },
            onPlayNext: { model.queuePlayNext(itemId: row.id) },
            queueAction: QueueRowAction.action(forItem: row.id, queuedItemIds: queuedItemIds),
            onAddToQueue: { model.toggleQueue(itemId: row.id) },
            onAddToCollection: { [weak self] in self?.collectionItem = row },
            onExport: row.spokenNoteId.map { noteId -> () -> Void in
                { [weak self] in
                    self?.noteExport.export(noteId: noteId, title: row.title, applicationSupport: try? model.applicationSupportDirectory())
                }
            },
            onRename: row.spokenNoteId.map { _ -> () -> Void in
                { [weak self] in self?.renamingNote = SpokenNoteRenameTarget(itemId: row.id, currentTitle: row.title) }
            },
            onSaveToFolder: row.spokenNoteId.flatMap { noteId -> (() -> Void)? in
                guard row.isCompleted else { return nil }
                return { model.saveSpokenNoteToExportFolder(noteId: noteId, title: row.title) }
            },
            onDelete: { model.moveDocumentToTrash(row: row) }, // every draft of a document goes together (#5523)
            place: Self.rowPlace(place),
            playHint: Self.playHint(row, in: place),
            onRemoveFromCollection: onRemoveFromCollection
        )
    }

    private static func rowPlace(_ place: Place) -> LibraryRowPlace? {
        guard case let .collection(progress, entry) = place else { return nil }
        return entry.place(of: progress.itemCount)
    }

    /// "Then plays the rest of Daily Brief in order.", only when ▶ would queue something after this item. In the
    /// Library, a friend's new Margins in words, as the row's blue dot shows them (#5704).
    private static func playHint(_ row: LibraryItemRow, in place: Place) -> String? {
        if case .library = place { return FriendArrivalRowStart.playHint(row.sharedMargins) }
        guard case let .collection(progress, _) = place,
              let plan = LibraryCollectionPlayPlan.playFrom(itemID: row.id, progress), !plan.queuedItemIDs.isEmpty
        else { return nil }
        return "Then plays the rest of \(progress.name) in order."
    }

    /// The item sounding now pauses, as the mini player's button does (#4698). Otherwise a note plays whole, start to
    /// finish, like any item; its own screen is where a sentence is picked. On a collection's screen the plan is read at
    /// tap time, so it follows the collection as it is now.
    private func play(
        _ row: LibraryItemRow, in place: Place, isPlayingNow: Bool, model: Gate1AppModel,
        offer: @escaping (NewMarginsOfferRequest) -> Void
    ) {
        if isPlayingNow {
            model.playPauseTapped()
            return
        }
        switch place {
        case .library:
            if let noteId = row.spokenNoteId {
                notePlay.play(noteId: noteId, app: model)
            } else {
                // A friend's unstarted item opens to the arrival preview when its page would show it (#5704).
                model.startFromRow(itemId: row.id) { model.continueListening(itemId: row.id, offersCatchUp: true, offer: offer) }
            }
        case let .collection(progress, _):
            guard let plan = LibraryCollectionPlayPlan.playFrom(itemID: row.id, progress) else { return }
            if let noteId = row.spokenNoteId {
                // The rest of the collection goes in front of the queue first, as `playCollection` does for an item.
                PlayQueueController.update(model) { $0.playNext(contentsOf: plan.queuedItemIDs) }
                notePlay.play(noteId: noteId, app: model)
                model.reportConfirmation(plan.banner(name: progress.name), naming: progress.name)
            } else {
                model.playCollection(plan, name: progress.name, offer: offer)
            }
        }
    }
}

/// Hosts what a row's actions open: a note's export and rename, the note play's alert and progress, and Add to
/// Collection's sheet. On the screen, not on the row: a list may recycle its cells.
private struct LibraryItemRowFlowsHost: ViewModifier {
    @ObservedObject var flows: LibraryItemRowFlows
    @ObservedObject var noteExport: SpokenNoteExportModel
    @ObservedObject var notePlay: SpokenNoteWholePlayModel
    let model: Gate1AppModel

    func body(content: Content) -> some View {
        content
            .spokenNoteExportFlow(noteExport)
            .spokenNoteRenameAlert($flows.renamingNote)
            .spokenNotePlayFlow(notePlay)
            .overlay {
                if noteExport.isPreparing { SpokenNoteExportProgress() }
                if notePlay.isPreparing { SpokenNotePlayProgress() }
            }
            .trackedSheet(item: $flows.collectionItem) { item in
                ItemCollectionSheet(item: item)
                    .environmentObject(model)
            }
    }
}

extension View {
    func libraryItemRowFlows(_ flows: LibraryItemRowFlows, model: Gate1AppModel) -> some View {
        modifier(LibraryItemRowFlowsHost(flows: flows, noteExport: flows.noteExport, notePlay: flows.notePlay, model: model))
    }
}
