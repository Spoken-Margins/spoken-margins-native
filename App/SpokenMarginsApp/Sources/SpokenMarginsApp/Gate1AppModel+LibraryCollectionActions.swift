import Foundation
import SessionKit

/// What a collection row and the collection screen do (#3769): Play All / Continue / Play Again, play from one item,
/// Add to Queue, Export Margins, Rename and Delete Collection. Where each starts and what it queues is
/// `LibraryCollectionPlayPlan` and `LibraryCollectionQueueing`; these run them.
extension Gate1AppModel {
    /// Puts the plan's following items in front of the queue, then starts its start item the way a row's play does, so a
    /// friend's new Margins can still be offered first.
    func playCollection(_ plan: LibraryCollectionPlayPlan, name: String, offer: (NewMarginsOfferRequest) -> Void) {
        PlayQueueController.update(self) { $0.playNext(contentsOf: plan.queuedItemIDs) }
        continueListening(itemId: plan.startItemID, offer: offer)
        reportConfirmation(plan.banner(name: name), naming: name)
    }

    /// Add to Queue on a whole collection: its unfinished items at the end of the queue (all of them once every one is
    /// finished). Items already queued keep their place and are not counted.
    func queueCollection(_ progress: LibraryCollectionProgress) {
        let ids = LibraryCollectionQueueing.itemsToQueue(progress)
        var added = 0
        PlayQueueController.update(self) { added = $0.append(contentsOf: ids) }
        reportConfirmation(LibraryCollectionQueueing.banner(added: added, name: progress.name), naming: progress.name)
    }

    /// Export Margins with the collection's sessions ticked, through the Library's own export. A Following collection's
    /// saved episodes count as its items (#5583).
    func exportCollectionMargins(collectionID: String) {
        guard let collection = shownCollection(id: collectionID) else { return }
        openBatchExport(scopedTo: ItemCollectionScope(collection))
    }

    /// Rename a collection: both its parts when it also holds shows on Following (#4343). Returns the refusal to show
    /// (an empty or taken name, a name a collection of shows can't have, or a failed save), or nil once renamed.
    func renameCollection(collectionID: String, to name: String) async -> String? {
        // A Following-only collection shown in the Library is its Following part: renaming it renames that (#5583).
        if let listID = LibraryCollectionKind(collectionID: collectionID).followingListID {
            return await renameCollectionPair(collectionID: nil, listID: listID, to: name)
        }
        return await renameCollectionPair(collectionID: collectionID, listID: followingPart(ofCollection: collectionID)?.id, to: name)
    }

    /// Delete Collection: the collection goes, and every item and Margin in it stays in the Library. `quiet` leaves the
    /// confirmation out, for Undo of a link list that already says what it did (#4683).
    @discardableResult
    func deleteCollection(collectionID: String, quiet: Bool = false) async -> Bool {
        // A Following-only collection is deleted on Following, never from the Library (#5583): it offers no Delete.
        if LibraryCollectionKind(collectionID: collectionID).isFollowingOnly { return false }
        // A collection that also holds shows goes on both tabs, Following first (#4343). Its shows stay followed. Undo of
        // a link list's arrival (`quiet`) takes back only the Library collection it made: a Following collection that
        // happens to share its name was the listener's before, and stays.
        if !quiet, !FollowListsState.shared.hasRead { await reloadFollowLists() }
        if !quiet, let list = followingPart(ofCollection: collectionID) {
            if let line = await deleteCollectionPair(collectionID: collectionID, listID: list.id, quiet: quiet) {
                reportFailure(line)
                return false
            }
            return true
        }
        guard let store, let collection = libraryCollections.collections.first(where: { $0.id == collectionID }) else { return false }
        switch await libraryCollections.delete(collection, store: store) {
        case .saved:
            collectionsChanged()
            if !quiet { reportConfirmation("Deleted “\(collection.name)”. Everything in it is still in your Library.", naming: collection.name) }
            return true
        case .failed(let error):
            reportFailure(error, context: "Collection change failed")
            return false
        case .needsName, .nameTaken:
            return false
        }
    }
}
