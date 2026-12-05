import Foundation

/// The show a saved Library episode came from, and when that episode was published (#5583).
public struct FollowedItemFeed: Equatable, Sendable {
    /// `FeedURLKey.make` of the followed show's feed link, the key a `ListMember` matches.
    public var feedKey: String
    public var publishedAt: Date?

    public init(feedKey: String, publishedAt: Date? = nil) {
        self.feedKey = feedKey
        self.publishedAt = publishedAt
    }
}

/// A Following collection's saved episodes, shown as a collection in the Library (#5583, Design 2026-12-03).
///
/// A Following collection (`FollowList`) names shows; the Library lists items. An episode the listener saved from one of
/// a collection's shows belongs to that collection in the Library too, with no step from the listener. Membership is
/// computed on every read and never stored, so nothing migrates and an older build reads nothing new:
///
/// - A Following collection with a Library part of the same name (`CollectionNames.pairs`) keeps its stored id. Its
///   items are the hand-filed ones, in their order, then the saved episodes, newest published first, with no repeats.
/// - A Following-only collection holding at least one saved episode becomes a collection value built here, id
///   `follow:<FollowList.id>`, never saved. One holding none is left out, so empty collections don't bury the Library.
/// - A Library-only collection is unchanged.
///
/// Removing a show from a collection, or deleting the collection on Following, only changes what is computed here: no
/// item is deleted, and no stored collection's items change.
public enum FollowingCollectionMembers {
    /// Every Library item that is a saved episode of a followed show, with that show's feed key.
    ///
    /// - Parameters:
    ///   - entries: every stored feed entry.
    ///   - libraryEpisodes: `FollowingLibraryEpisodes.resolve`'s answer: entry id to the item it became.
    ///   - subscriptions: the followed shows; an entry whose show is no longer followed has no feed key and is left out.
    public static func itemFeeds(
        entries: [FeedEntry],
        libraryEpisodes: [String: FollowingLibraryEpisode],
        subscriptions: [FeedSubscription]
    ) -> [String: FollowedItemFeed] {
        guard !libraryEpisodes.isEmpty else { return [:] }
        let keyBySubscription = Dictionary(
            subscriptions.compactMap { subscription in
                FeedURLKey.make(subscription.source.canonicalURL).map { (subscription.id, $0) }
            },
            uniquingKeysWith: { first, _ in first })
        var result: [String: FollowedItemFeed] = [:]
        for entry in entries {
            guard let episode = libraryEpisodes[entry.id], let key = keyBySubscription[entry.subscriptionId] else { continue }
            // Two entries naming one item (a show that re-posted an episode) keep the newer publish date.
            if let existing = result[episode.itemID], (existing.publishedAt ?? .distantPast) >= (entry.publishedAt ?? .distantPast) {
                continue
            }
            result[episode.itemID] = FollowedItemFeed(feedKey: key, publishedAt: entry.publishedAt)
        }
        return result
    }

    /// The collections the Library shows, and which of their items belong only through a show.
    public struct Shown: Equatable, Sendable {
        /// The stored collections, with a paired collection's saved episodes added, then the Following-only ones.
        public var collections: [ItemCollection]
        /// Collection id to the items that belong only through one of its shows (not hand-filed).
        public var derivedItemIDs: [String: Set<String>]
        /// Collection id to its Following part's id, for every collection with a Following part that holds a saved episode.
        public var listIDs: [String: String]

        public init(collections: [ItemCollection], derivedItemIDs: [String: Set<String>] = [:], listIDs: [String: String] = [:]) {
            self.collections = collections
            self.derivedItemIDs = derivedItemIDs
            self.listIDs = listIDs
        }

        /// Whether the item is in the collection only through one of its shows, so "Remove from Collection" would
        /// bring it straight back.
        public func isDerived(itemID: String, in collectionID: String) -> Bool {
            derivedItemIDs[collectionID]?.contains(itemID) ?? false
        }

        /// The collections the item belongs to through a show.
        public func collectionIDs(derivingItemID itemID: String) -> Set<String> {
            Set(derivedItemIDs.compactMap { $0.value.contains(itemID) ? $0.key : nil })
        }
    }

    /// - Parameters:
    ///   - stored: the Library's collections as the store has them.
    ///   - lists: the Following collections.
    ///   - itemFeeds: `itemFeeds(...)`, built off the main thread; only live Library items are in it.
    public static func shown(
        stored: [ItemCollection],
        lists: [FollowList],
        itemFeeds: [String: FollowedItemFeed]
    ) -> Shown {
        guard !lists.isEmpty, !itemFeeds.isEmpty else { return Shown(collections: stored) }
        // One pass over the items: feed key to its episodes, newest published first (ties by id, so the order is stable).
        var byFeed: [String: [Episode]] = [:]
        for (itemID, feed) in itemFeeds {
            byFeed[feed.feedKey, default: []].append(Episode(id: itemID, publishedAt: feed.publishedAt ?? .distantPast))
        }
        func episodes(of list: FollowList) -> [String] {
            var found: [Episode] = []
            for member in list.members { found += byFeed[member.feedKey] ?? [] }
            found.sort(by: Episode.isNewer)
            return found.map(\.id)
        }

        var replaced: [String: ItemCollection] = [:]
        var followingOnly: [ItemCollection] = []
        var derived: [String: Set<String>] = [:]
        var listIDs: [String: String] = [:]
        for pair in CollectionNames.pairs(collections: stored, lists: lists) {
            guard let list = pair.list else { continue }
            let saved = episodes(of: list)
            guard !saved.isEmpty else { continue }
            if var collection = pair.collection {
                let handFiled = Set(collection.itemIDs)
                let added = saved.filter { !handFiled.contains($0) }
                guard !added.isEmpty else { continue }
                collection.itemIDs += added
                replaced[collection.id] = collection
                derived[collection.id] = Set(added)
                listIDs[collection.id] = list.id
            } else {
                let id = LibraryCollectionKind.followingID(listID: list.id)
                followingOnly.append(ItemCollection(id: id, name: list.name, itemIDs: saved, createdAt: list.createdAt))
                derived[id] = Set(saved)
                listIDs[id] = list.id
            }
        }
        return Shown(
            collections: stored.map { replaced[$0.id] ?? $0 } + followingOnly,
            derivedItemIDs: derived,
            listIDs: listIDs)
    }
}

/// A saved episode as `FollowingCollectionMembers` orders it.
private struct Episode {
    var id: String
    var publishedAt: Date

    /// Newest published first; ties by id, so the order is stable.
    static func isNewer(_ a: Episode, _ b: Episode) -> Bool {
        if a.publishedAt != b.publishedAt { return a.publishedAt > b.publishedAt }
        return a.id < b.id
    }
}

/// Where a Library collection id leads (#5583): a stored collection, or a Following-only collection built at read time
/// (`follow:<FollowList.id>`). Every action that looks a collection up in the store asks this first.
public enum LibraryCollectionKind: Equatable, Sendable {
    case library(String)
    case following(listID: String)

    public static let followingPrefix = "follow:"

    public static func followingID(listID: String) -> String { followingPrefix + listID }

    public init(collectionID: String) {
        if collectionID.hasPrefix(Self.followingPrefix) {
            self = .following(listID: String(collectionID.dropFirst(Self.followingPrefix.count)))
        } else {
            self = .library(collectionID)
        }
    }

    /// The Following collection's id, for a Following-only collection.
    public var followingListID: String? {
        if case .following(let id) = self { return id }
        return nil
    }

    public var isFollowingOnly: Bool { followingListID != nil }
}
