import Foundation
import SessionKit

/// Reads what the review file for the listener's AI needs from the store (#4050) and builds it: the Library items, their
/// sessions, the listener's own Margins on the items of the last 30 days, friends' Margin counts, the followed shows,
/// collections, rules and Show less marks. Call it off the main thread (the read pool's `StoreReader`).
public enum ListeningReviewLoader {
    public static func input(
        store: SQLiteSessionStore, includeMarginWords: Bool, now: Date = Date(), purpose: ListeningReviewFile.Purpose = .rules
    ) throws -> ListeningReviewInput {
        let items = try store.listItems()
        let sessions = try store.loadSessions()
        var margins: [Interjection] = []
        for itemId in ListeningReviewFile.itemIDsInPeriod(items: items, sessions: sessions, now: now, purpose: purpose) {
            margins += try store.loadInterjections(itemId: itemId)
        }
        // Friends' counts only add to the review: one that keeps failing to read is left out, as before #6386.
        let tallies = try StoreReadRetry.retrying(orIfStillFailing: [:]) { try store.loadSharedMarginTallies() }
        return ListeningReviewInput(
            now: now,
            items: items,
            sessions: sessions,
            margins: margins,
            friendMarginCounts: tallies.mapValues(\.total),
            subscriptions: try store.loadFeedSubscriptions(),
            lists: try store.loadFollowLists(),
            rules: try store.loadListeningRules(),
            marks: try store.loadShowLessMarks(),
            includeMarginWords: includeMarginWords,
            purpose: purpose
        )
    }

    /// `notForMe` and `hiddenShows` are Hear less's refusals (#5875), read by the caller from `NotForMeStore`.
    public static func build(
        store: SQLiteSessionStore, includeMarginWords: Bool, now: Date = Date(), purpose: ListeningReviewFile.Purpose = .rules,
        notForMe: [NotForMeStore.MarkedItem] = [], hiddenShows: [NotForMeStore.HiddenSource] = []
    ) throws -> ListeningReviewFile.Built {
        ListeningReviewFile.make(
            try input(store: store, includeMarginWords: includeMarginWords, now: now, purpose: purpose)
                .addingHearLess(notForMe: notForMe, hiddenShows: hiddenShows))
    }
}
