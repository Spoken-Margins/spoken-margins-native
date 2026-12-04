import Foundation
import SessionKit

/// A waiting collection from the listener's AI (#5474, Design 2026-11-29 section 2e) as the follow preview reads it: an
/// `OPMLDocument` whose every feed carries the collection's name as its one category, so the existing planner gives one
/// planned collection and its same-name merge, and whose skipped entries are the unusable rows. Not folders: the planner
/// drops an outermost folder named "feeds" or "playlists" as Overcast's own, so a collection named "Feeds" would vanish.
public enum AIFollowListDocument {
    /// - Parameters:
    ///   - existingLists: the listener's collections.
    ///   - linkedListIDs: ids of the collections that came from a web address (each has its own `ListLink`). A waiting
    ///     collection never merges into one of those, because that address's next check could propose removing the shows:
    ///     it is named "Space news (2)" instead.
    public static func make(
        _ list: AIFollowLists.WaitingList, existingLists: [FollowList], linkedListIDs: Set<String> = []
    ) -> OPMLDocument {
        let name = plannedName(list.name, existingLists: existingLists, linkedListIDs: linkedListIDs)
        let feeds = list.shows.map { show in
            // The entry's title until the show is followed; the feed link stands in when there is none.
            OPMLFeed(title: show.title ?? show.url, feedURL: show.url, websiteURL: nil, folders: [], categories: [name])
        }
        return OPMLDocument(
            title: name, feeds: feeds, unusableOutlineCount: list.skipped.count, unusableNames: list.skipped.map(\.line))
    }

    /// The name the collection is planned under: its own, unless the listener's collection of that name came from a web
    /// address, and then the next free "Name (2)".
    public static func plannedName(_ name: String, existingLists: [FollowList], linkedListIDs: Set<String>) -> String {
        guard let clash = existingLists.first(where: { FollowListName.sameName($0.name, name) }),
              linkedListIDs.contains(clash.id) else { return name }
        return ListLinkNaming.name(forTitle: name, existing: existingLists)
    }
}
