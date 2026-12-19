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
/// way, so a refresh whose parse kept later entries over earlier ones (`ParsedFeed.keptNewestOverFileOrder`) is treated
/// as one too. A feed listed newest first never is.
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

    /// `candidates` as they are, except on a date-change refresh, where entries published before the cutoff are left out.
    public static func entriesToAdd(_ candidates: [FeedEntry], subscription: FeedSubscription, datesBecameReadable: Bool) -> [FeedEntry] {
        guard datesBecameReadable else { return candidates }
        let cutoff = cutoff(for: subscription)
        return candidates.filter { entry in
            guard let published = entry.publishedAt else { return true }
            return published >= cutoff
        }
    }
}
