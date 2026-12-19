import Foundation

/// What "Add every new item" adds on the one refresh where a feed's dates first become readable (#6441).
///
/// A refresh keeps a feed's newest entries, up to a limit, and `FeedNewItemPolicy.entriesToAdd` adds any entry it did
/// not know before. #6441 made dates readable that were lost before (Blogger milliseconds, `EST`, no seconds). On a
/// feed that lists more items than the limit, oldest first, the kept window then jumps from the oldest items to the
/// newest at the first refresh after the update, and every episode that moved in is unknown: up to a window's worth of
/// back catalogue would go into the Library at once.
///
/// So the suppression is keyed to that event, not to age. A refresh is a date-change refresh when an entry stored
/// without a date now has one in the feed. On that refresh only, an unknown entry is added only when it was published
/// on or after the cutoff: the follow moment, or the previous refresh less `lateListingGrace`, whichever is later. An
/// undated entry can't be placed and is kept. Every other refresh adds every unknown entry whatever its date, as
/// before: a premium feed released a week late with its original date, an archive re-release, or a show dated by
/// recording day is still added.
///
/// The parser keeping a long oldest-first feed's newest entries instead of its first (#6464) moves the window the same
/// way for the entries it kept over earlier ones (`ParsedFeed.itemIDsKeptOverFileOrder`), so those entries get the
/// cutoff on every refresh, and only those: the old first-200 rule never kept them, so none of them was ever added
/// before. Every entry the old rule kept is added as before. A feed listed newest first has none.
public enum FeedAutoAddWindow {
    public static let lateListingGrace: TimeInterval = 2 * 24 * 60 * 60

    public static func cutoff(for subscription: FeedSubscription) -> Date {
        guard let lastRefresh = subscription.lastRefreshAt else { return subscription.createdAt }
        return max(subscription.createdAt, lastRefresh.addingTimeInterval(-lateListingGrace))
    }

    /// Whether an entry stored without a publish date (`previous`) has one in this refresh. `parsedPublishedAt` maps
    /// the stored entry id of each item the feed listed to its date, for the items that have one.
    public static func datesBecameReadable(previous: [FeedEntry], parsedPublishedAt: [String: Date]) -> Bool {
        previous.contains { $0.publishedAt == nil && parsedPublishedAt[$0.id] != nil }
    }

    /// `candidates` as they are, except that entries published before the cutoff are left out on a date-change refresh,
    /// and, on any refresh, among `keptOverFileOrder` (stored entry ids the parser kept over earlier items, #6464).
    public static func entriesToAdd(
        _ candidates: [FeedEntry], subscription: FeedSubscription, datesBecameReadable: Bool, keptOverFileOrder: Set<String> = []
    ) -> [FeedEntry] {
        guard datesBecameReadable || !keptOverFileOrder.isEmpty else { return candidates }
        let cutoff = cutoff(for: subscription)
        return candidates.filter { entry in
            guard datesBecameReadable || keptOverFileOrder.contains(entry.id) else { return true }
            guard let published = entry.publishedAt else { return true }
            return published >= cutoff
        }
    }
}
