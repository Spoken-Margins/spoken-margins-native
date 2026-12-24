import Foundation

/// Everything the Library rows are built from, read from the store in one pass (#980).
/// `SessionKitPersistence` adds `read(store:)`; the row builder takes the snapshot as a value.
public struct LibraryReadSnapshot: Sendable {
    public let items: [LibraryItemSummary]
    public let sessions: [Session]
    public let manifests: [PreparedAudioManifestSummary]
    public let jobs: [AudioPreparationJob]
    public let downloads: [PodcastDownloadRecord]
    public var structuredDocumentItemIds: Set<String> = []
    /// Margins other people shared, counted per item (#1792). Items with none are absent.
    public var sharedMarginsByItemId: [String: SharedMarginTally] = [:]
    /// Per item, when a friend's Margins that count last arrived (#4101). Items with none are absent.
    public var friendMarginsArrivedAtByItemId: [String: Date] = [:]
    /// The listener's own active Margins, counted per item (#2394). Items with none are absent.
    public var marginCountsByItemId: [String: Int] = [:]
    /// The listener's collections, read in the same pass so the Library's chip row draws with the rows and never
    /// snaps in after them (#4343). Nil when they were not read; a caller then keeps the collections it has.
    public var collections: [ItemCollection]?
    /// The records of the collections that are Library folders (#3769), imported from a folder or a titled link list, read
    /// in the same pass so a folder's row is drawn with its items (never a first frame with them flat) and shows
    /// "Adding 3 of 24…" while it imports. Empty until a folder is imported. Nil when they were not read (the read failed);
    /// a caller then keeps the folders it has, because an empty list would draw every folder's items flat.
    public var libraryFolders: [LibraryFolderRecord]?
    /// The AI's `why` lines for each collection's entries (#6467), read in the same pass so a collection's rows draw with
    /// them. Nil when they were not read (the read failed); a caller then keeps the lines it has.
    public var collectionEntryWhys: [CollectionEntryWhys]?
    /// Revised drafts' links (#5523), read in the same pass as the rows, so a snapshot never lists two drafts of one
    /// document because the links came later. Empty when there are none or they could not be read.
    public var draftLinks: [DraftLink] = []
    /// The parts that only add to the rows (counts, marks, preparation and download state) that still failed to read
    /// after their retries and were left empty, by name, for Diagnostics (#6386). Empty when everything was read.
    public var unreadParts: [String] = []

    /// The items not in Recently Deleted, in the snapshot's order: what `listItemSummaries()` returns. A caller that
    /// already holds the snapshot asks this instead of reading the item table again (#2507).
    public var liveItems: [LibraryItemSummary] { items.filter { $0.deletedAt == nil } }

    public init(
        items: [LibraryItemSummary],
        sessions: [Session],
        manifests: [PreparedAudioManifestSummary],
        jobs: [AudioPreparationJob],
        downloads: [PodcastDownloadRecord],
        structuredDocumentItemIds: Set<String> = [],
        sharedMarginsByItemId: [String: SharedMarginTally] = [:],
        marginCountsByItemId: [String: Int] = [:],
        friendMarginsArrivedAtByItemId: [String: Date] = [:]
    ) {
        self.friendMarginsArrivedAtByItemId = friendMarginsArrivedAtByItemId
        self.items = items
        self.sessions = sessions
        self.manifests = manifests
        self.jobs = jobs
        self.downloads = downloads
        self.structuredDocumentItemIds = structuredDocumentItemIds
        self.sharedMarginsByItemId = sharedMarginsByItemId
        self.marginCountsByItemId = marginCountsByItemId
    }

    public init(
        items: [Item],
        sessions: [Session],
        manifests: [PreparedAudioManifestSummary],
        jobs: [AudioPreparationJob],
        downloads: [PodcastDownloadRecord],
        structuredDocumentItemIds: Set<String> = [],
        sharedMarginsByItemId: [String: SharedMarginTally] = [:],
        marginCountsByItemId: [String: Int] = [:],
        friendMarginsArrivedAtByItemId: [String: Date] = [:]
    ) {
        self.init(
            items: items.map(LibraryItemSummary.init), sessions: sessions, manifests: manifests, jobs: jobs,
            downloads: downloads, structuredDocumentItemIds: structuredDocumentItemIds,
            sharedMarginsByItemId: sharedMarginsByItemId, marginCountsByItemId: marginCountsByItemId,
            friendMarginsArrivedAtByItemId: friendMarginsArrivedAtByItemId)
    }
}
