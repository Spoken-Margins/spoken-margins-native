import Foundation
import SessionKit

extension LibraryReadSnapshot {
    /// One pass over the store, in the order the Library has always read it.
    ///
    /// The items are the Library: their read is retried on a step error and then throws, because the launch's folder
    /// clean-up decides what to delete from them (#6386). Everything else only adds to the rows (sessions for the place
    /// to resume, preparation and download state, counts and marks): each is retried, and one that still fails on a step
    /// error is left empty, as a short read left it before, and named in `unreadParts`, so a passing lock or a disk hiccup
    /// never tells the listener their Library can't be opened. A prepare or decode error still throws as before.
    public static func read(store: SQLiteSessionStore, hiddenSenders: HiddenSenders = HiddenSenders()) throws -> Self {
        var unread: [String] = []
        func part<T>(_ name: String, _ empty: T, _ read: () throws -> T) throws -> T {
            try StoreReadRetry.retrying(orIfStillFailing: empty, onFallback: { _ in unread.append(name) }, read)
        }
        let items = try StoreReadRetry.retrying { try store.listItemSummaries(includeDeleted: true) }
        var snapshot = Self(
            items: items,
            sessions: try part("sessions", []) { try store.loadSessions() },
            manifests: try part("manifests", []) { try store.loadPreparedAudioManifestSummaries() },
            jobs: try part("jobs", []) { try store.loadAudioPreparationJobs() },
            downloads: try part("downloads", []) { try store.loadPodcastDownloads() },
            structuredDocumentItemIds: try part("structuredDocuments", []) { try store.loadStructuredDocumentItemIds() },
            sharedMarginsByItemId: try part("sharedMargins", [:]) { try store.loadSharedMarginTallies(hiding: hiddenSenders) },
            marginCountsByItemId: try part("marginCounts", [:]) { try store.loadActiveMarginCountsByItem() },
            friendMarginsArrivedAtByItemId: try part("friendArrivals", [:]) { try store.loadFriendMarginsArrivals(hiding: hiddenSenders) })
        // A collection or folder record that can't be read leaves the chips and folder rows as they were; it never takes the
        // Library's rows with it, and never makes a folder's items appear flat.
        snapshot.collections = try? StoreReadRetry.retrying { try store.loadItemCollections() }
        snapshot.libraryFolders = try? StoreReadRetry.retrying { try store.loadLibraryFolders() }
        snapshot.collectionEntryWhys = try? StoreReadRetry.retrying { try store.loadCollectionEntryWhys() }
        snapshot.draftLinks = (try? StoreReadRetry.retrying { try store.loadDraftLinks() }) ?? []
        snapshot.unreadParts = unread
        return snapshot
    }
}
