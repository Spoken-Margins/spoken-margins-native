import Foundation
import SessionKit

/// #784: "Added <title> to Library." gets a Play now button when nothing is in Now Playing.
/// Nothing plays by itself: only the tap starts the item, and only if Now Playing is still empty then.
extension Gate1AppModel {
    var nowPlayingIsEmpty: Bool {
        AddedToLibraryConfirmation.nowPlayingIsEmpty(sessionId: snapshot.sessionId, phase: snapshot.phase)
    }

    func reportAddedToLibrary(title: String, itemId: String) {
        if let capture = libraryCollections.importCapture { // a collection import says it once, at the end (#3769)
            capture.recordAdded(itemId)
            startPublicSourceCheck(itemId: itemId)
            return
        }
        // Says, in Diagnostics, whether the Library lists what this confirmation says was added, and if not, why (#4178):
        // in the Collections view an item inside a collection is listed in its collection's row (#3769).
        diagnostics["addedToLibraryVisibility"] = LibraryCollectionListEngine.addedItemVisibility(
            itemId: itemId, rows: libraryItems, collections: libraryCollectionsShown.collections, query: libraryQuery,
            mode: libraryCollections.viewMode)
        startPublicSourceCheck(itemId: itemId) // the listener added this item: the one moment to look at its public copy (#3449)
        let confirmation = AddedToLibraryConfirmation(title: title, nowPlayingIsEmpty: nowPlayingIsEmpty)
        let playNow = confirmation.offersPlayNow ? UserFeedbackEvent.Action(
            title: "Play now",
            accessibilityLabel: AddedToLibraryConfirmation.playNowAccessibilityLabel(title: title),
            identifier: "app.feedback.playNow",
            perform: { [weak self] in self?.playNowAfterAdding(itemId: itemId) }
        ) : nil
        reportConfirmation(confirmation.message, action: playNow)
    }

    /// #828: Safari shares imported at launch or foreground. One item gets the usual confirmation with Play now;
    /// several share one message with no button. Nothing plays by itself.
    /// `outcomes` names the shared files that were a new draft, the same text again or asked about (#5523): one of those
    /// on its own gets its own banner; in a batch it counts as added, and the same text again is counted apart.
    func reportPendingHandoffsAdded(itemIds: [String], outcomes: [String: ImportOutcome] = [:]) {
        // The same page shared twice before foreground saves one item twice.
        var seen = Set<String>()
        let itemIds = itemIds.filter { seen.insert($0).inserted }
        guard !itemIds.isEmpty else { return }
        settleSafariOfferAfterShare(addedItemCount: itemIds.count) // the share back from Safari closes the stale offer (#5892)
        // A share that drains while a folder or link list arrives keeps its own item and its own banner: left to the
        // import's capture, it would be counted as one of the list's links and its banner held (#4683).
        reportPastImportCapture {
            switch AddedToLibraryConfirmation.batchBanner(outcomes: itemIds.map { outcomes[$0] ?? .added }) {
            case .single(let index, let outcome):
                let itemId = itemIds[index]
                let title = libraryItems.first { $0.id == itemId }?.title ?? "Shared source"
                reportImportOutcome(outcome, title: title, itemId: itemId)
            case .counted(let added, let alreadyHere):
                reportConfirmation(AddedToLibraryConfirmation.message(
                    addedCount: added, alreadyHere: alreadyHere, nowPlayingIsEmpty: nowPlayingIsEmpty))
            }
        }
    }

    /// Starts the added item through the normal start path, which opens the playback screen. If
    /// something started in the meantime, the tap does nothing: imports never replace what's playing.
    func playNowAfterAdding(itemId: String) {
        guard nowPlayingIsEmpty else { return }
        startItem(id: itemId)
    }
}
