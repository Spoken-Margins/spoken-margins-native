import Foundation
import SessionKit

/// What ▶ Listen plays for a show the listener doesn't follow (#6005): the feed's newest item with audio. Nothing is
/// followed; the item goes through the same unfollowed-episode import as a friend's episode recovery
/// (`SharedEpisodeFeedEntry`).
public enum UnfollowedListenChoice {
    /// The newest item that carries audio. Items with a date come before items without one; equal dates, and items
    /// with none, keep the feed's order. Nil when no item has audio ("No episodes to play yet").
    public static func newest(in feed: ParsedFeed) -> ParsedFeedItem? {
        let playable = feed.items.enumerated().filter { hasAudio($0.element) }
        return playable.min { lhs, rhs in
            switch (lhs.element.publishedAt, rhs.element.publishedAt) {
            case let (left?, right?): return left == right ? lhs.offset < rhs.offset : left > right
            case (.some, nil): return true
            case (nil, .some): return false
            case (nil, nil): return lhs.offset < rhs.offset
            }
        }?.element
    }

    /// The item a podcast taster names (#6491): the one with audio whose GUID is `guid`, compared with surrounding
    /// spaces trimmed and nothing else changed (GUIDs are case sensitive). Nil when the feed no longer has it.
    public static func item(guid: String, in feed: ParsedFeed) -> ParsedFeedItem? {
        let wanted = guid.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !wanted.isEmpty else { return nil }
        return feed.items.first { item in
            hasAudio(item) && item.guid?.trimmingCharacters(in: .whitespacesAndNewlines) == wanted
        }
    }

    static func hasAudio(_ item: ParsedFeedItem) -> Bool {
        !(item.audioURL?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "").isEmpty
    }
}

/// How an import from the drawer ends (#6005): with something to play. The result's button plays the newest episode of
/// the first followed show as the result lists it (`OPMLImportOrder`), so it names a show the listener can see first.
public enum ImportEnding {
    /// The followed shows' subscription source ids, in the order the result lists the shows. A show whose feed no
    /// subscription matches (a feed that settled on another address) is left out; each source id appears once.
    public static func firstSourceIds(followed: [SourceCandidate], subscriptions: [FeedSubscription]) -> [String] {
        var sourceIdByKey: [String: String] = [:]
        for subscription in subscriptions {
            guard let key = FeedURLKey.make(subscription.source.canonicalURL), sourceIdByKey[key] == nil else { continue }
            sourceIdByKey[key] = subscription.source.id
        }
        var seen = Set<String>()
        return OPMLImportOrder.sorted(followed, title: \.title, feedURL: { $0.feed?.url }).compactMap { candidate in
            guard let url = candidate.feed?.url, let key = FeedURLKey.make(url),
                  let sourceId = sourceIdByKey[key], seen.insert(sourceId).inserted else { return nil }
            return sourceId
        }
    }

    /// The first followed show as the result lists it, for the button's words and artwork.
    public static func firstShow(followed: [SourceCandidate]) -> SourceCandidate? {
        OPMLImportOrder.sorted(followed, title: \.title, feedURL: { $0.feed?.url }).first
    }
}
