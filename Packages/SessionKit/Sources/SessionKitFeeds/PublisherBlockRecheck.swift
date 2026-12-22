import Foundation
import SessionKit

/// A fresh read of an episode's own feed, asked by the sender's "Check the feed again" on the share screen (#6109).
///
/// `AutomaticSourceAccess` withholds an episode's audio link when its feed carried `<itunes:block>Yes</itunes:block>`
/// (#5340). The flag was only ever set, so a feed that dropped the tag (a self-hosted feed blocked only to stay out of
/// directories) kept the episode's audio out of every share for good. This reads what the feed says now about that one
/// episode. It makes no request: the caller fetches the feed and hands over what `FeedParser` read.
public enum PublisherBlockRecheck {
    public enum Outcome: Equatable, Sendable {
        /// The feed lists the episode and no longer blocks it, or its show.
        case cleared
        /// The feed still asks directories not to list the episode or its show.
        case stillBlocked
        /// This read doesn't list the episode (it left, or sits past the entries a read keeps), so it says nothing.
        case episodeGone
    }

    /// What the feed says now about `item`. The episode is found by its GUID, or else by its audio address.
    public static func outcome(for item: Item, in feed: ParsedFeed) -> Outcome {
        if feed.publisherBlocked { return .stillBlocked }
        guard let entry = episode(of: item, in: feed) else { return .episodeGone }
        return entry.publisherBlocked ? .stillBlocked : .cleared
    }

    /// The item to save and the line to show for a feed read. "Fixed" only when nothing else keeps the audio back.
    public static func repair(_ item: Item, with feed: ParsedFeed) -> (item: Item, result: ShareLinkRepair.Result) {
        let outcome = outcome(for: item, in: feed)
        let repaired = applying(outcome, to: item)
        return (repaired, ShareLinkRepair.result(cleared: outcome == .cleared, stillBlocked: outcome == .stillBlocked, repaired: repaired))
    }

    /// `item` with the block taken off when the outcome is `.cleared`; otherwise `item` unchanged.
    public static func applying(_ outcome: Outcome, to item: Item) -> Item {
        guard outcome == .cleared else { return item }
        var cleared = item
        cleared.publisherBlocked = nil
        return cleared
    }

    /// The stored entries for `item`'s episode under a followed show whose feed is the item's own, each marked as no
    /// longer blocked, once a recheck has lifted the item's block. Without this a show's entries keep the block they were
    /// saved with until the next refresh that reads the feed again, and adding the episode from the show's list
    /// (`FeedEntry.fillEpisodeIdentity`) puts it back on the item (audit on #6649). Only entries saved as blocked change.
    public static func entriesLifted(
        for item: Item, subscriptions: [FeedSubscription], entries: [FeedEntry]
    ) -> [FeedEntry] {
        guard let feed = item.sourceURL.flatMap(FeedURLKey.make) else { return [] }
        let own = Set(subscriptions.filter { FeedURLKey.make($0.source.canonicalURL) == feed }.map(\.id))
        guard !own.isEmpty else { return [] }
        let guid = trimmed(item.episodeGUID)
        let audio = audioKey(item.media?.url)
        return entries.compactMap { entry in
            guard own.contains(entry.subscriptionId), entry.publisherBlocked == true else { return nil }
            let sameEpisode: Bool
            if let guid, let entryGUID = trimmed(entry.episodeGUID) {
                sameEpisode = entryGUID == guid
            } else {
                sameEpisode = audio != nil && audioKey(entry.audioURL) == audio
            }
            guard sameEpisode else { return nil }
            var lifted = entry
            lifted.publisherBlocked = false
            return lifted
        }
    }

    /// Saves `entriesLifted` in `repository` and returns how many entries changed.
    @discardableResult
    public static func liftStoredEntries(for item: Item, in repository: FollowedSourceRepository) throws -> Int {
        let subscriptions = try repository.loadFeedSubscriptions()
        let feed = item.sourceURL.flatMap(FeedURLKey.make)
        var lifted: [FeedEntry] = []
        for subscription in subscriptions where feed != nil && FeedURLKey.make(subscription.source.canonicalURL) == feed {
            let entries = try repository.loadFeedEntries(subscriptionId: subscription.id)
            lifted += entriesLifted(for: item, subscriptions: [subscription], entries: entries)
        }
        for entry in lifted { try repository.saveFeedEntry(entry) }
        return lifted.count
    }

    static func episode(of item: Item, in feed: ParsedFeed) -> ParsedFeedItem? {
        if let guid = trimmed(item.episodeGUID), let match = feed.items.first(where: { trimmed($0.guid) == guid }) {
            return match
        }
        guard let audio = audioKey(item.media?.url) else { return nil }
        return feed.items.first { audioKey($0.audioURL) == audio || audioKey($0.enclosureURL) == audio }
    }

    private static func trimmed(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }

    /// One spelling of an audio address: scheme and host in any case, http or https, no fragment.
    private static func audioKey(_ value: String?) -> String? {
        guard let value = trimmed(value), var components = URLComponents(string: value) else { return nil }
        components.scheme = "https"
        components.host = components.host?.lowercased()
        components.fragment = nil
        return components.string
    }
}
