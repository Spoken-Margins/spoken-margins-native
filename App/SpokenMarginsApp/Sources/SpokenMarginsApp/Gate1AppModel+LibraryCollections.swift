import Foundation
import SessionKit

/// The Library's lists with collections (#3769). The collections and the Collections | All Items choice live in
/// `LibraryCollectionModel`; the rules are `LibraryCollectionListEngine`. These are the model's reads of them.
extension Gate1AppModel {
    /// Every item row the Library's filter, sort and search keep, flat (the All Items view's rows).
    var visibleLibraryItems: [LibraryItemRow] {
        LibraryQueryEngine.visibleLibraryItems(libraryItems, query: libraryQuery)
    }

    /// What the Library lists in the current view: collection rows and item rows, the Continue row first.
    func libraryListing(currentItemID: String?) -> [LibraryCollectionEntry] {
        LibraryCollectionListEngine.listing(
            rows: libraryItems, collections: libraryCollectionsShown.collections, imported: libraryCollections.folders,
            query: libraryQuery, mode: libraryCollections.viewMode, currentItemID: currentItemID)
    }

    /// Every collection as a row, alphabetical: the collection screen and Add to Collection read these.
    var libraryCollectionRows: [LibraryCollectionRow] {
        LibraryCollectionListEngine.collectionRows(
            rows: libraryItems, collections: libraryCollectionsShown.collections, imported: libraryCollections.folders)
    }

    /// How many finished items the listening filter hides, for the line at the end of the Library (#4698).
    var libraryCompletedHiddenCount: Int {
        LibraryQueryEngine.completedHiddenCount(libraryItems, query: libraryQuery)
    }

    /// Whether the default view has nothing left to do, with a collection counted as one row in the Collections view.
    var libraryIsCaughtUp: Bool {
        LibraryCollectionListEngine.isCaughtUp(
            rows: libraryItems, collections: libraryCollectionsShown.collections, imported: libraryCollections.folders,
            query: libraryQuery, mode: libraryCollections.viewMode)
    }

    /// The collections the Library shows (#5583): the stored ones, a Following collection's saved episodes added to its
    /// Library part, and each Following-only collection that holds a saved episode. Never saved: editing reads the store.
    var libraryCollectionsShown: FollowingCollectionMembers.Shown {
        FollowingCollectionMembers.shown(
            stored: libraryCollections.collections, lists: FollowListsState.shared.lists,
            itemFeeds: libraryCollections.followedItemFeeds)
    }

    /// The same for collections a screen read from the store itself (the Margins tab's scope).
    func shownCollections(from stored: [ItemCollection]) -> [ItemCollection] {
        FollowingCollectionMembers.shown(
            stored: stored, lists: FollowListsState.shared.lists, itemFeeds: libraryCollections.followedItemFeeds
        ).collections
    }

    /// A collection the Library shows, stored or built from a Following collection.
    func shownCollection(id: String) -> ItemCollection? {
        libraryCollectionsShown.collections.first { $0.id == id }
    }

    /// The Collections view holds its loading state until the saved episodes of followed shows have been read once, so
    /// they never draw loose and then snap into their collection's row (#5583, device condition `store`).
    /// A listener with no Following collection never waits.
    var libraryCollectionsLoading: Bool {
        let lists = FollowListsState.shared
        return libraryCollections.viewMode == .collections && !libraryCollections.hasReadFollowedItemFeeds
            && (!lists.hasRead || !lists.lists.isEmpty)
    }

    /// Reads which Library items are saved episodes of followed shows, off the main thread, and publishes it (#5583).
    /// Runs when the Library appears and again when its items or the followed shows change. A failed read publishes
    /// what it has, so the Collections view never waits for ever.
    func refreshFollowingCollectionMembers() async {
        // No store, or no Following collection: nothing to group, no read.
        guard let store, !(FollowListsState.shared.hasRead && FollowListsState.shared.lists.isEmpty) else {
            libraryCollections.publishFollowedItemFeeds([:])
            collectionsChanged()
            return
        }
        let importedEntryIds = listeningSignals.importedEntries.entryIds()
        let feeds = await Task.detached(priority: .userInitiated) { () -> [String: FollowedItemFeed] in
            guard let entries = try? store.loadFeedEntries(subscriptionId: nil),
                  entries.contains(where: { $0.state == .imported }),
                  let subscriptions = try? store.loadFeedSubscriptions(), !subscriptions.isEmpty,
                  let items = try? store.listItemSummaries(), let sessions = try? store.loadSessions()
            else { return [:] }
            let episodes = FollowingLibraryEpisodes.resolve(
                entries: entries, items: items, sessions: sessions, importedEntryIds: importedEntryIds)
            return FollowingCollectionMembers.itemFeeds(entries: entries, libraryEpisodes: episodes, subscriptions: subscriptions)
        }.value
        libraryCollections.publishFollowedItemFeeds(feeds)
        collectionsChanged() // an open Margins scope on a Following collection gains its episodes
    }

    /// Connects the collections to the model at launch, so its views redraw when they or the view choice change.
    func wireLibraryCollections() {
        libraryCollections.forwardWillChange(to: objectWillChange)
        // A save or delete here stales any Library read already in flight, which carries the collections as they were.
        libraryCollections.onLocalWrite = { [weak self] in self?.libraryPresentationRevision += 1 }
    }
}
