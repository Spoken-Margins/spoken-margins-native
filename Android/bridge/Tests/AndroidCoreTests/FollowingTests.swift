import Foundation
import SessionKit
import SessionKitFeeds
import SessionKitPersistence
import Testing
@testable import AndroidCore

private actor Asked {
    var urls: [String] = []
    func add(_ url: String) { urls.append(url) }
}

/// Following over a real store. Nothing here reaches the network: shows are seeded as a refresh would have saved them.
/// Part of CoreDispatchTests so it runs one at a time with them: they all share the one open Library.
extension CoreDispatchSuites.CoreDispatchTests {
    private func ok(_ method: String, _ input: [String: Any] = [:]) async throws -> Any {
        let reply = await CoreDispatch.call(method, try JSONSerialization.data(withJSONObject: input))
        let fields = try #require(try JSONSerialization.jsonObject(with: reply) as? [String: Any])
        if let error = fields["error"] as? [String: Any] { throw CoreFailure(error["code"] as? String ?? "", error["message"] as? String ?? "") }
        return try #require(fields["ok"])
    }

    private func object(_ method: String, _ input: [String: Any] = [:]) async throws -> [String: Any] {
        try #require(try await ok(method, input) as? [String: Any])
    }

    private func rows(_ any: Any?) -> [[String: Any]] { any as? [[String: Any]] ?? [] }

    /// A show followed yesterday with one back-catalogue episode and one that arrived an hour ago.
    private func openFollowing(_ root: URL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        async throws -> SQLiteSessionStore {
        _ = try await ok("core.open", ["filesDir": root.path + "/files", "cacheDir": root.path + "/cache"])
        let store = try CoreContext.current().store
        let now = Date()
        try store.saveFeedSubscription(FeedSubscription(
            id: "subscription-salt",
            source: SourceIdentity(id: "salt", kind: .articleFeed, canonicalURL: "https://example.com/feed.xml",
                                   host: "example.com", title: "Salt Letters"),
            createdAt: now.addingTimeInterval(-86_400)))
        try FollowingLookedMarkers(lookedAt: ["subscription-salt": now.addingTimeInterval(-7_200)])
            .save(to: root.appendingPathComponent("files/" + FollowingLookedMarkers.fileName))
        try store.saveFeedEntry(FeedEntry(
            id: "old", subscriptionId: "subscription-salt", canonicalURL: "https://example.com/old", title: "Harbour tides",
            publishedAt: now.addingTimeInterval(-90 * 86_400), firstSeenAt: now.addingTimeInterval(-86_400)))
        try store.saveFeedEntry(FeedEntry(
            id: "new", subscriptionId: "subscription-salt", canonicalURL: "https://example.com/new", title: "Crypto and salt",
            publishedAt: now.addingTimeInterval(-3_600), fullBody: "Salt was once money. It is not now.", publisherPlatform: "substack",
            firstSeenAt: now.addingTimeInterval(-3_600)))
        return store
    }

    private func source() async throws -> [String: Any] {
        try #require(rows(try await object("following.state")["sources"]).first)
    }

    @Test func anEpisodeThatArrivedSinceTheLastLookIsNewUntilTheShowIsOpened() async throws {
        _ = try await openFollowing()
        #expect(try await source()["newCount"] as? Int == 1)
        _ = try await ok("following.looked", ["sourceId": "subscription-salt", "opening": true])
        let shown = try await object("following.show", ["sourceId": "subscription-salt"])
        // The open screen still marks what was new when it was opened.
        #expect(rows(shown["episodes"]).filter { $0["isNew"] as? Bool == true }.map { $0["id"] as? String } == ["new"])
        _ = try await ok("following.looked", ["sourceId": "subscription-salt", "opening": false])
        #expect(try await source()["newCount"] as? Int == 0)
    }

    @Test func addingAPostPutsItInTheLibraryOnceAndTheShowKnowsIt() async throws {
        let store = try await openFollowing()
        // A feed's text is often a preview: the listener's own add reads the page, as on iPhone.
        let asked = try await object("following.add", ["entryId": "new", "listenerStarted": true])
        #expect(asked["needsPage"] as? String == "https://example.com/new" && asked["itemId"] == nil)
        // A Substack post added by "Add every new item" is read from the feed, never its page (#2368).
        let first = try #require(try await object("following.add", ["entryId": "new", "listenerStarted": false])["itemId"] as? String)
        let again = try await object("following.add", ["entryId": "new", "listenerStarted": true])["itemId"] as? String
        #expect(again == first)
        let item = try store.loadItem(id: first)
        #expect(item.text?.contains("Salt was once money") == true)
        #expect(try store.listItemSummaries().count == 1)
        let shown = try await object("following.show", ["sourceId": "subscription-salt"])
        #expect(rows(shown["episodes"]).first { $0["id"] as? String == "new" }?["itemId"] as? String == first)
    }

    @Test func aPostWithNoFeedTextNeedsItsPageOnlyWhenTheListenerAsked() async throws {
        _ = try await openFollowing()
        let asked = try await object("following.add", ["entryId": "old", "listenerStarted": true])
        #expect(asked["needsPage"] as? String == "https://example.com/old")
        let automatic = try await object("following.add", ["entryId": "old", "listenerStarted": false])
        #expect(automatic["needsPage"] == nil && automatic["itemId"] == nil)
    }

    @Test func aPageImportThatSavedNothingLeavesTheEpisodeWaiting() async throws {
        let store = try await openFollowing()
        await #expect(throws: CoreFailure.self) {
            _ = try await object("following.addedElsewhere", ["entryId": "old", "itemId": "item-nowhere"])
        }
        #expect(try store.loadFeedEntries(subscriptionId: nil).first { $0.id == "old" }?.state == .unseen)
    }

    @Test func notThisEpisodeLeavesTheListAndUndoBringsItBack() async throws {
        _ = try await openFollowing()
        let undo = try await object("following.dismiss", ["entryId": "new"])
        #expect(undo["message"] as? String == "Not this episode: Crypto and salt.")
        #expect(rows(try await object("following.show", ["sourceId": "subscription-salt"])["episodes"]).count == 1)
        #expect(rows(try await object("following.rules")["passed"]).count == 1)
        _ = try await ok("following.undoDismiss", undo)
        #expect(rows(try await object("following.show", ["sourceId": "subscription-salt"])["episodes"]).count == 2)
        #expect(rows(try await object("following.rules")["passed"]).isEmpty)
    }

    @Test func bringingBackAnEpisodeLeavesAnotherShowsAlone() async throws {
        let store = try await openFollowing()
        try store.saveFeedSubscription(FeedSubscription(
            id: "subscription-pepper",
            source: SourceIdentity(id: "pepper", kind: .articleFeed, canonicalURL: "https://pepper.example/feed.xml",
                                   host: "pepper.example", title: "Pepper Letters"),
            createdAt: Date()))
        for (id, show) in [("salt-12", "subscription-salt"), ("pepper-12", "subscription-pepper")] {
            try store.saveFeedEntry(FeedEntry(
                id: id, subscriptionId: show, canonicalURL: "https://example.com/\(id)", title: id, episodeGUID: "ep-12"))
            _ = try await ok("following.dismiss", ["entryId": id])
        }
        let passed = rows(try await object("following.rules")["passed"])
        let salt = try #require(passed.first { $0["title"] as? String == "salt-12" })
        _ = try await ok("following.rules.bringBack", ["feedKey": salt["feedKey"]!, "entryKey": salt["entryKey"]!])
        let states = Dictionary(uniqueKeysWithValues: try store.loadFeedEntries(subscriptionId: nil).map { ($0.id, $0.state) })
        #expect(states["salt-12"] == .unseen && states["pepper-12"] == .dismissed)
    }

    @Test func undoAfterUnfollowPutsTheShowBackAsItWasWithoutAskingItsFeed() async throws {
        let store = try await openFollowing()
        _ = try await ok("following.setQuiet", ["sourceId": "subscription-salt", "quiet": true])
        _ = try await ok("following.setAutoAdd", ["sourceId": "subscription-salt", "addEverything": true])
        let before = try #require(try store.loadFeedSubscriptions().first)
        let entries = try store.loadFeedEntries(subscriptionId: nil).map(\.id).sorted()
        for method in ["following.unfollow", "following.noMore"] {
            let undo = try await object(method, ["sourceId": "subscription-salt"])
            #expect(try store.loadFeedSubscriptions().isEmpty)
            // example.com answers no feed, so anything that asked it would fail.
            _ = try await ok("following.restore", undo)
            #expect(try store.loadFeedSubscriptions() == [before])
            #expect(try store.loadFeedEntries(subscriptionId: nil).map(\.id).sorted() == entries)
            #expect(rows(try await object("following.rules")["hidden"]).isEmpty)
        }
        _ = try await ok("following.setQuiet", ["sourceId": "subscription-salt", "quiet": false])
        #expect(try await source()["newCount"] as? Int == 1)
    }

    @Test func aPastedClubInviteIsNeverAskedAsAFeed() async throws {
        _ = try await openFollowing()
        let invite = ClubInvite.random()
        let reply = try await object("following.follow", ["url": "Join our book club (\(invite.url().absoluteString))."])
        #expect(reply["invite"] as? String == invite.url().absoluteString)
        #expect(reply["sourceId"] == nil)
        do {
            _ = try await ok("following.follow", ["url": "https://spokenmargins.proximitytoprogress.com/c/bf2465cad01515ce02beff6821f868f1"])
            Issue.record("followed half an invite")
        } catch let error as CoreFailure {
            #expect(error.message == ClubWords.damagedLink)
        }
    }

    @Test func aClubInviteIsNeverSentToSearch() async throws {
        _ = try await openFollowing()
        // With no guard this asks iTunes, which answers or fails; either way it left the phone.
        let found = try await object("following.search", ["query": ClubInvite.random().url().absoluteString])
        #expect(rows(found["shows"]).isEmpty && rows(found["episodes"]).isEmpty)
    }

    @Test func aPictureRecordedByImportingSurvivesFollowingsNextWrite() async throws {
        let store = try await openFollowing()
        let file = try CoreContext.current().files.appendingPathComponent(ItemArtworkStore.fileName)
        let first = try #require(try await object("library.addText", ["title": "Tides", "text": "The sea."])["id"] as? String)
        let second = try #require(try await object("library.addText", ["title": "Salt", "text": "The pan."])["id"] as? String)
        let coordinator = FollowedSourceCoordinator(repository: store, itemArtworkFile: file, signals: nil)
        _ = await coordinator.itemArtwork() // read once, as a refresh does
        ImportHandlers.recordArtwork(first, itemImageURL: "https://example.com/tides.jpg")
        _ = await coordinator.itemArtwork(importedItems: [
            second: .init(itemImageURL: "https://example.com/salt.jpg", showImageURL: nil)])
        let saved = ItemArtworkStore.load(from: file)
        #expect(saved.items[first]?.itemImageURL == "https://example.com/tides.jpg")
        #expect(saved.items[second]?.itemImageURL == "https://example.com/salt.jpg")
    }

    @Test func thePublishersTranscriptIsSavedFromTheFirstFileThatHasWords() async throws {
        let store = try await openFollowing()
        let id = try #require(try await object("library.addText", ["title": "Tides", "text": "The sea."])["id"] as? String)
        let before = try store.loadItem(id: id).transcriptId
        try #require(before == nil)
        let asked = Asked()
        let fetch: SourceHTTPFetch = { url, _ in
            await asked.add(url.absoluteString)
            let cues = "WEBVTT\n\n00:00:00.000 --> 00:00:04.000\nSalt was once money.\n"
            return url.lastPathComponent == "gone.vtt" ? (404, Data()) : (200, Data(cues.utf8))
        }
        let links = [
            SourceTranscriptLink(url: "file:///etc/hosts.vtt", type: "text/vtt"),
            SourceTranscriptLink(url: "https://example.com/gone.vtt", type: "text/vtt"),
            SourceTranscriptLink(url: "https://example.com/words.vtt", type: "text/vtt"),
        ]
        let core = FollowingCore(context: try CoreContext.current())
        #expect(try await core.attachTranscript(itemId: id, links: links, fetch: fetch))
        #expect(await asked.urls == ["https://example.com/gone.vtt", "https://example.com/words.vtt"])
        let transcript = try #require(try store.loadItem(id: id).transcriptId)
        #expect(try store.loadTranscriptTimeline(id: transcript)?.timeline.segments.map(\.text) == ["Salt was once money."])
        // One that is there is never replaced.
        #expect(try await core.attachTranscript(itemId: id, links: links, fetch: fetch) == false)
        #expect(await asked.urls.count == 2)
    }

    @Test func aWordChipSkipsThatShowsEpisodesAndASecondTapStops() async throws {
        _ = try await openFollowing()
        let choices = try await object("following.hearLess.choices", ["sourceId": "subscription-salt", "entryId": "new"])
        #expect(rows(choices["words"]).contains { $0["word"] as? String == "crypto" })
        _ = try await ok("following.hearLess.toggleWord", ["sourceId": "subscription-salt", "word": "crypto"])
        var shown = try await object("following.show", ["sourceId": "subscription-salt"])
        #expect(rows(shown["episodes"]).first { $0["id"] as? String == "new" }?["isSetAside"] as? Bool == true)
        #expect(try await source()["newCount"] as? Int == 0)
        #expect(shown["hearLessSummary"] as? String == "Skipping “crypto”")
        _ = try await ok("following.hearLess.toggleWord", ["sourceId": "subscription-salt", "word": "crypto"])
        shown = try await object("following.show", ["sourceId": "subscription-salt"])
        #expect(rows(shown["episodes"]).allSatisfy { $0["isSetAside"] as? Bool == false })
    }

    @Test func quietShowsHaveNoNewCountAndUnfollowKeepsLibraryItems() async throws {
        let store = try await openFollowing()
        _ = try await ok("following.add", ["entryId": "new", "listenerStarted": false])
        _ = try await ok("following.setQuiet", ["sourceId": "subscription-salt", "quiet": true])
        #expect(try await source()["quiet"] as? Bool == true)
        let list = try await object("following.lists.create", ["name": "Sea", "sourceId": "subscription-salt"])
        #expect(list["listId"] is String)
        let undo = try await object("following.unfollow", ["sourceId": "subscription-salt"])
        #expect(undo["message"] as? String == "Unfollowed Salt Letters. It also left your collection.")
        #expect(rows(try await object("following.state")["sources"]).isEmpty)
        #expect(try store.listItemSummaries().count == 1)
    }

    @Test func opmlRoundTripsWhatIsFollowed() async throws {
        _ = try await openFollowing()
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".opml").path
        #expect(try await object("following.opml.export", ["path": path])["exported"] as? Int == 1)
        let preview = try await object("following.opml.preview", ["path": path])
        #expect(preview["alreadyFollowed"] as? Int == 1)
        #expect(rows(preview["toFollow"]).isEmpty)
        try Data("not opml".utf8).write(to: URL(fileURLWithPath: path))
        await #expect(throws: CoreFailure.self) { _ = try await object("following.opml.preview", ["path": path]) }
    }

    @Test func theShippedCatalogReadsAndLeavesOutHiddenShows() async throws {
        _ = try await openFollowing()
        let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let bundled = repository.appendingPathComponent("Site/onboarding/catalog/v1/catalog.json").path
        let catalog = try await object("following.catalog", ["bundledPath": bundled, "refresh": false])
        #expect(rows(catalog["entries"]).count > 50)
        #expect(!rows(catalog["subjects"]).isEmpty)
    }

    @Test func aLinkThatIsNotALinkIsSaidPlainly() async throws {
        _ = try await openFollowing()
        do {
            _ = try await ok("following.follow", ["url": "salt"])
            Issue.record("followed a word")
        } catch let error as CoreFailure {
            #expect(error.message == "Enter a valid feed URL.")
        }
    }
}
