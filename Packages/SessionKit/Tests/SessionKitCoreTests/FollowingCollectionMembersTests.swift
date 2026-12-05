import Foundation
import XCTest
@testable import SessionKit

/// #5583: a Following collection's saved episodes are a collection in the Library, computed on every read, never stored.
final class FollowingCollectionMembersTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_790_000_000)

    // MARK: Fixtures

    private func feed(_ show: String) -> String { "https://\(show).example.com/feed" }
    private func key(_ show: String) -> String { FeedURLKey.make(feed(show))! }

    private func list(_ id: String, _ name: String, shows: [String]) -> FollowList {
        FollowList(id: id, name: name, createdAt: base, members: shows.map { ListMember(feedKey: key($0)) })
    }

    private func collection(_ id: String, _ name: String, _ items: [String] = []) -> ItemCollection {
        ItemCollection(id: id, name: name, itemIDs: items, createdAt: base)
    }

    /// Item id → (show, publish offset in seconds).
    private func feeds(_ pairs: [String: (String, Double)]) -> [String: FollowedItemFeed] {
        pairs.mapValues { FollowedItemFeed(feedKey: key($0.0), publishedAt: base.addingTimeInterval($0.1)) }
    }

    private func row(_ id: String, finished: Bool = false, percent: Int? = nil) -> LibraryItemRow {
        LibraryItemRow(
            id: id, title: "Title \(id)", status: "ready", canDelete: true, hasContinuationSession: percent != nil,
            continuationProgressPercent: percent, isCompleted: finished, mediaType: "audio",
            addedAt: base, storageRecencyRank: .max)
    }

    private func shownIDs(_ shown: FollowingCollectionMembers.Shown, _ id: String) -> [String]? {
        shown.collections.first { $0.id == id }?.itemIDs
    }

    // MARK: 1. Membership

    func testEpisodesFromACollectionsShowsAreInItAndAnUnrelatedEpisodeIsNot() {
        let shown = FollowingCollectionMembers.shown(
            stored: [], lists: [list("L", "Space news", shows: ["moon", "mars"])],
            itemFeeds: feeds(["m1": ("moon", 10), "r1": ("mars", 20), "x": ("cooking", 30)]))
        let id = LibraryCollectionKind.followingID(listID: "L")
        XCTAssertEqual(shownIDs(shown, id), ["r1", "m1"], "newest published first; the cooking episode is not in it")
        XCTAssertEqual(shown.collections.first { $0.id == id }?.name, "Space news")
        XCTAssertEqual(shown.listIDs[id], "L")
        XCTAssertTrue(shown.isDerived(itemID: "m1", in: id))
        XCTAssertFalse(shown.isDerived(itemID: "x", in: id))
    }

    func testACollectionWithNothingSavedHasNoRowAndALibraryOnlyCollectionIsUnchanged() {
        let course = collection("c1", "HIST 210", ["a", "b"])
        let shown = FollowingCollectionMembers.shown(
            stored: [course], lists: [list("L", "Space news", shows: ["moon"])], itemFeeds: feeds(["x": ("cooking", 0)]))
        XCTAssertEqual(shown.collections, [course])
        XCTAssertTrue(shown.derivedItemIDs.isEmpty)
    }

    // MARK: 2. New and renamed

    func testANewlySavedEpisodeJoinsAndARenameKeepsTheMembersAndFollowsThePairing() {
        var lists = [list("L", "Space news", shows: ["moon"])]
        var items = feeds(["m1": ("moon", 10)])
        let id = LibraryCollectionKind.followingID(listID: "L")
        XCTAssertEqual(shownIDs(FollowingCollectionMembers.shown(stored: [], lists: lists, itemFeeds: items), id), ["m1"])

        items["m2"] = FollowedItemFeed(feedKey: key("moon"), publishedAt: base.addingTimeInterval(20))
        XCTAssertEqual(shownIDs(FollowingCollectionMembers.shown(stored: [], lists: lists, itemFeeds: items), id), ["m2", "m1"])

        lists[0].name = "Moon"
        let renamed = FollowingCollectionMembers.shown(stored: [], lists: lists, itemFeeds: items)
        XCTAssertEqual(shownIDs(renamed, id), ["m2", "m1"])
        XCTAssertEqual(renamed.collections.first { $0.id == id }?.name, "Moon")

        // Renamed onto a hand-made collection's name, it pairs with it: one collection, no Following-only copy.
        let paired = FollowingCollectionMembers.shown(stored: [collection("c1", "moon", ["a"])], lists: lists, itemFeeds: items)
        XCTAssertEqual(paired.collections.map(\.id), ["c1"])
        XCTAssertEqual(shownIDs(paired, "c1"), ["a", "m2", "m1"])
    }

    // MARK: 3. Show removed or collection deleted

    func testRemovingAShowOrDeletingTheCollectionChangesOnlyWhatIsComputed() {
        let handMade = collection("c1", "Commute", ["m1"])
        var lists = [list("L", "Space news", shows: ["moon", "mars"])]
        let items = feeds(["m1": ("moon", 10), "r1": ("mars", 20)])
        let id = LibraryCollectionKind.followingID(listID: "L")

        lists[0].remove(feedKey: key("mars"))
        let removed = FollowingCollectionMembers.shown(stored: [handMade], lists: lists, itemFeeds: items)
        XCTAssertEqual(shownIDs(removed, id), ["m1"], "the mars episode leaves the row")
        XCTAssertEqual(removed.collections.first { $0.id == "c1" }, handMade, "the hand-made collection is untouched")

        let deleted = FollowingCollectionMembers.shown(stored: [handMade], lists: [], itemFeeds: items)
        XCTAssertEqual(deleted.collections, [handMade])
        XCTAssertNil(shownIDs(deleted, id))
    }

    // MARK: 4. Overlap

    func testOneItemInTwoFollowingCollectionsAndOneHandMadeIsInAllThreeAndListedOnceInAllItems() {
        let lists = [list("A", "AI", shows: ["moon"]), list("B", "Brief", shows: ["moon"])]
        let shown = FollowingCollectionMembers.shown(
            stored: [collection("c1", "Commute", ["m1"])], lists: lists, itemFeeds: feeds(["m1": ("moon", 10)]))
        let containing = shown.collections.filter { $0.itemIDs.contains("m1") }.map(\.name).sorted()
        XCTAssertEqual(containing, ["AI", "Brief", "Commute"])
        XCTAssertEqual(shown.collectionIDs(derivingItemID: "m1"),
                       [LibraryCollectionKind.followingID(listID: "A"), LibraryCollectionKind.followingID(listID: "B")])

        let all = LibraryCollectionListEngine.listing(
            rows: [row("m1")], collections: shown.collections, query: LibraryQuery(), mode: .allItems, currentItemID: nil)
        XCTAssertEqual(all.map(\.id), ["m1"])
        XCTAssertEqual(all.first?.itemRow?.collectionNames.sorted(), ["AI", "Brief", "Commute"])

        let collections = LibraryCollectionListEngine.listing(
            rows: [row("m1")], collections: shown.collections, query: LibraryQuery(), mode: .collections, currentItemID: nil)
        XCTAssertEqual(collections.compactMap(\.itemRow).count, 0, "in Collections view the episode is only in its rows")
        XCTAssertEqual(collections.count, 3)
    }

    // MARK: 5. Same name

    func testAHandMadeAndAFollowingCollectionOfOneNameAreOneRowHandFiledFirstWithNoRepeats() {
        let shown = FollowingCollectionMembers.shown(
            stored: [collection("c1", "Space News", ["a", "m1"])],
            lists: [list("L", "space news", shows: ["moon"])],
            itemFeeds: feeds(["m1": ("moon", 10), "m2": ("moon", 30)]))
        XCTAssertEqual(shown.collections.map(\.id), ["c1"])
        XCTAssertEqual(shownIDs(shown, "c1"), ["a", "m1", "m2"], "hand-filed in order, then the new episode")
        XCTAssertEqual(shown.derivedItemIDs["c1"], ["m1", "m2"], "m1 is filed by hand but comes from a show too: Remove would leave it")
        XCTAssertFalse(shown.isDerived(itemID: "a", in: "c1"))
        XCTAssertEqual(shown.listIDs["c1"], "L")
    }

    // MARK: 6. Filters and play

    func testUnderUnfinishedAnAllFinishedFollowingCollectionHasNoRowAndPlayStartsAtTheNewestUnfinished() {
        let lists = [list("D", "Done", shows: ["old"]), list("L", "Space news", shows: ["moon"])]
        let shown = FollowingCollectionMembers.shown(
            stored: [], lists: lists,
            itemFeeds: feeds(["o1": ("old", 0), "m1": ("moon", 10), "m2": ("moon", 20), "m3": ("moon", 30)]))
        let rows = [row("o1", finished: true), row("m1"), row("m2"), row("m3", finished: true)]
        let listing = LibraryCollectionListEngine.listing(
            rows: rows, collections: shown.collections, query: LibraryQuery(listeningState: .unfinished), mode: .collections,
            currentItemID: nil)
        XCTAssertEqual(listing.map(\.id), [LibraryCollectionRow.rowID(collectionID: LibraryCollectionKind.followingID(listID: "L"))])

        guard case .collection(let space, _)? = listing.first else { return XCTFail("no row") }
        XCTAssertEqual(space.progress.itemIDs, ["m3", "m2", "m1"])
        XCTAssertEqual(space.playPlan?.startItemID, "m2", "the newest unfinished in the collection's order")
    }

    // MARK: 7. Returning listener

    func testItemFeedsMatchByStoredEntryAndByAudioAddressAndAnUnmatchedItemStaysLoose() {
        let subscription = FeedSubscription(id: "S", source: SourceIdentity(
            id: "src", kind: .podcastFeed, canonicalURL: feed("moon"), host: "moon.example.com"))
        let entries = [
            FeedEntry(id: "e1", subscriptionId: "S", canonicalURL: "https://moon.example.com/1", title: "1",
                      publishedAt: base, state: .imported),
            FeedEntry(id: "e2", subscriptionId: "S", canonicalURL: "https://moon.example.com/2",
                      audioURL: "https://cdn.example.com/2.mp3", title: "2", publishedAt: base.addingTimeInterval(5), state: .imported),
            FeedEntry(id: "e3", subscriptionId: "gone", canonicalURL: "https://gone.example.com/3", title: "3", state: .imported),
        ]
        let items = [
            LibraryItemSummary(id: "byEntry", title: "1", mediaType: "audio", status: "ready", hasListenableText: false, textCharacterCount: 0),
            LibraryItemSummary(id: "byAudio", title: "2", mediaType: "audio", status: "ready",
                               media: ItemMedia(sourceType: .remoteStream, url: "https://cdn.example.com/2.mp3"),
                               hasListenableText: false, textCharacterCount: 0),
            LibraryItemSummary(id: "loose", title: "4", mediaType: "audio", status: "ready", externalReference: "https://elsewhere.example.com/4",
                               hasListenableText: false, textCharacterCount: 0),
            LibraryItemSummary(id: "unfollowed", title: "3", mediaType: "audio", status: "ready",
                               externalReference: "https://gone.example.com/3", hasListenableText: false, textCharacterCount: 0),
        ]
        let episodes = FollowingLibraryEpisodes.resolve(
            entries: entries, items: items, sessions: [],
            importedEntryIds: [ListeningSignalImportedEntries.itemKey("byEntry"): "e1"])
        let itemFeeds = FollowingCollectionMembers.itemFeeds(entries: entries, libraryEpisodes: episodes, subscriptions: [subscription])
        XCTAssertEqual(Set(itemFeeds.keys), ["byEntry", "byAudio"], "an unmatched item and an unfollowed show's item stay loose")
        XCTAssertEqual(itemFeeds["byAudio"], FollowedItemFeed(feedKey: key("moon"), publishedAt: base.addingTimeInterval(5)))

        let shown = FollowingCollectionMembers.shown(stored: [], lists: [list("L", "Moon", shows: ["moon"])], itemFeeds: itemFeeds)
        XCTAssertEqual(shownIDs(shown, LibraryCollectionKind.followingID(listID: "L")), ["byAudio", "byEntry"])
    }

    // MARK: 8. Many collections

    func testTwelveCollectionsWithThreeHoldingSavedEpisodesGiveThreeRows() {
        let lists = (0..<12).map { list("L\($0)", "List \($0)", shows: ["show\($0)"]) }
        let shown = FollowingCollectionMembers.shown(
            stored: [], lists: lists, itemFeeds: feeds(["a": ("show1", 0), "b": ("show4", 0), "c": ("show9", 0), "d": ("show9", 1)]))
        XCTAssertEqual(shown.collections.map(\.name).sorted(), ["List 1", "List 4", "List 9"])
    }

    func testNoFollowingCollectionsOrNoSavedEpisodesReturnTheStoredCollectionsAsTheyAre() {
        let stored = [collection("c1", "HIST 210", ["a"])]
        XCTAssertEqual(FollowingCollectionMembers.shown(stored: stored, lists: [], itemFeeds: feeds(["m": ("moon", 0)])).collections, stored)
        XCTAssertEqual(FollowingCollectionMembers.shown(stored: stored, lists: [list("L", "X", shows: ["moon"])], itemFeeds: [:]).collections, stored)
    }

    // MARK: 9. Routes and the Margins scope

    func testTheKindOfACollectionIDAndTheMarginsScopeOfAFollowingCollection() {
        XCTAssertEqual(LibraryCollectionKind(collectionID: "follow:abc"), .following(listID: "abc"))
        XCTAssertEqual(LibraryCollectionKind(collectionID: "collection-1"), .library("collection-1"))
        XCTAssertTrue(LibraryCollectionKind(collectionID: LibraryCollectionKind.followingID(listID: "x")).isFollowingOnly)
        XCTAssertNil(LibraryCollectionKind(collectionID: "collection-1").followingListID)

        let shown = FollowingCollectionMembers.shown(
            stored: [], lists: [list("L", "Space news", shows: ["moon"])], itemFeeds: feeds(["m1": ("moon", 0)]))
        var query = MarginCollectionQuery()
        let tag = MarginCollectionQuery.collectionTagPrefix + LibraryCollectionKind.followingID(listID: "L")
        XCTAssertTrue(MarginCollectionQuery.scopeChoices(collections: shown.collections).contains { $0.tag == tag })
        query.selectScope(tag: tag, collections: shown.collections)
        XCTAssertEqual(query.collection?.contains(itemID: "m1"), true)
        XCTAssertEqual(query.collection?.contains(itemID: "other"), false)
    }

    func testTheLibraryHoldsItsLoadingStateOnlyWhileAsked() {
        XCTAssertEqual(LibraryScreenState.resolve(accessError: nil, itemCount: 3, isCaughtUp: false, visibleCount: 3,
                                                  collectionsLoading: true), .loading)
        XCTAssertEqual(LibraryScreenState.resolve(accessError: nil, itemCount: 0, isCaughtUp: false, visibleCount: 0,
                                                  collectionsLoading: true), .empty, "an empty Library never waits")
        XCTAssertEqual(LibraryScreenState.resolve(accessError: nil, itemCount: 3, isCaughtUp: false, visibleCount: 3), .list)
    }
}
