import Foundation

/// Which unknown entries "Add every new item" may add when a feed lists more items than a refresh keeps (#6441).
///
/// A refresh keeps a feed's newest entries, up to a limit, and `FeedNewItemPolicy.entriesToAdd` adds any entry it did
/// not know before. When the feed lists more items than the limit, an entry can be unknown only because the kept window
/// moved: the feed reordered, or its dates became readable (#6441 made Blogger, `EST` and no-seconds dates readable, so
/// an oldest-first feed's window jumps from its oldest 25 to its newest 25 at the next refresh). Those entries are not
/// new episodes, and adding them would put up to a window's worth of back catalogue in the Library at once.
///
/// So, for such a feed, an unknown entry is added only when it was published on or after the cutoff: the follow moment,
/// or the previous refresh less `lateListingGrace`, whichever is later. The grace keeps an episode a feed lists a little
/// after its publish date. An undated entry can't be placed and is kept, as the New list keeps it (`FollowBaseline`).
/// A feed that fits in the window is left as it was: every unknown entry there really is new to the feed.
public enum FeedAutoAddWindow {
    public static let lateListingGrace: TimeInterval = 2 * 24 * 60 * 60

    public static func cutoff(for subscription: FeedSubscription) -> Date {
        guard let lastRefresh = subscription.lastRefreshAt else { return subscription.createdAt }
        return max(subscription.createdAt, lastRefresh.addingTimeInterval(-lateListingGrace))
    }

    /// `candidates` without the entries that only moved into the kept window. `feedItemCount` is how many items the
    /// feed listed in this refresh, `keptLimit` how many a refresh keeps.
    public static func entriesToAdd(_ candidates: [FeedEntry], subscription: FeedSubscription, feedItemCount: Int, keptLimit: Int) -> [FeedEntry] {
        guard feedItemCount > keptLimit else { return candidates }
        let cutoff = cutoff(for: subscription)
        return candidates.filter { entry in
            guard let published = entry.publishedAt else { return true }
            return published >= cutoff
        }
    }
}
