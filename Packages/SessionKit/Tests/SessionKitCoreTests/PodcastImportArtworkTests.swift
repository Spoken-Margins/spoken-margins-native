import Foundation
import SessionKit
import SessionKitFeeds
import XCTest

/// #6025: an episode added by an Apple Podcasts, Spotify or feed link showed the Apple Podcasts logo (the icon of
/// podcasts.apple.com) because the resolver dropped the episode's and the show's pictures and the store fell back to
/// the page's site icon. These run the real resolver on stubbed fetches and the real store.
final class PodcastImportArtworkTests: XCTestCase {
    private static let feedURL = "https://feeds.example.com/show.rss"
    private static let showArt = "https://cdn.example.com/show-3000.jpg"
    private static let episodeArt = "https://cdn.example.com/ep2-art.jpg"
    private static let appleArt = "https://is1-ssl.mzstatic.com/image/thumb/show/600x600bb.jpg"
    private static let appleLink = "https://podcasts.apple.com/us/podcast/episode-2/id123456?i=1000002"

    /// `channelImage`: where the show's picture is and in which form. `episodeImage`: the second item's own picture.
    private enum ChannelImage { case none, itunes, rssImageAfterItems }
    private enum EpisodeImage { case none, itunes, mediaThumbnail }

    private static func feed(channel: ChannelImage, episode: EpisodeImage) -> Data {
        let own: String
        switch episode {
        case .none: own = ""
        case .itunes: own = #"<itunes:image href="\#(episodeArt)"/>"#
        case .mediaThumbnail: own = #"<media:thumbnail url="\#(episodeArt)"/>"#
        }
        let items = (1...3).map { n in
            """
            <item><title>Episode \(n)</title><guid>ep-\(n)</guid><link>https://show.example.com/episodes/\(n)</link>
            \(n == 2 ? own : "")<enclosure url="https://cdn.example.com/ep\(n).mp3" type="audio/mpeg" length="1"/></item>
            """
        }.joined()
        let head = channel == .itunes ? #"<itunes:image href="\#(showArt)"/>"# : ""
        let tail = channel == .rssImageAfterItems
            ? "<image><url>\(showArt)</url><title>The Example Show</title><link>https://show.example.com/</link></image>" : ""
        return Data("""
        <?xml version="1.0"?><rss version="2.0" xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd" \
        xmlns:media="http://search.yahoo.com/mrss/"><channel><title>The Example Show</title>\
        <link>https://show.example.com/</link>\(head)\(items)\(tail)</channel></rss>
        """.utf8)
    }

    /// Apple's lookup for show 123456: the show, then episode 1000002 ("Episode 2"), with Apple's artwork.
    private static let appleLookup = Data("""
    {"resultCount":2,"results":[
    {"wrapperType":"track","kind":"podcast","collectionId":123456,"collectionName":"The Example Show",
     "feedUrl":"\(feedURL)","artworkUrl600":"\(appleArt)"},
    {"wrapperType":"podcastEpisode","kind":"podcast-episode","trackId":1000002,"trackName":"Episode 2",
     "collectionName":"The Example Show","feedUrl":"\(feedURL)","episodeUrl":"https://cdn.example.com/ep2.mp3",
     "episodeGuid":"ep-2","artworkUrl600":"\(appleArt)"}]}
    """.utf8)

    private static func resolve(_ link: String, feed: Data, feedFails: Bool = false, enclosure: String? = nil) throws -> LinkResolutionResult {
        let fetch: @Sendable (URL) throws -> Data = { url in
            let s = url.absoluteString
            if s == Self.feedURL { if feedFails { throw URLError(.notConnectedToInternet) }; return feed }
            if s.hasPrefix("https://itunes.apple.com/lookup") { return Self.appleLookup }
            if s.hasPrefix("https://itunes.apple.com/search") { return Self.appleLookup }
            if url.path == "/oembed" { return Data(#"{"title":"Episode 2"}"#.utf8) }
            throw URLError(.fileDoesNotExist)
        }
        let resolver = PublicPodcastLinkResolver(fetch: fetch, asynchronousFetch: { try fetch($0) })
        return try resolver.resolve(LinkResolutionRequest(id: "r", inputURL: link, sourceSurface: "paste", createdAt: Date(),
                                                          preferredEnclosureURL: enclosure))
    }

    // MARK: Resolver: every route names the pictures

    func testAppleLinkTakesTheFeedsPicturesThenApples() throws {
        let rows: [(name: String, channel: ChannelImage, episode: EpisodeImage, item: String?, show: String?)] = [
            ("feed has both", .itunes, .itunes, Self.episodeArt, Self.showArt),
            ("episode picture as media:thumbnail", .itunes, .mediaThumbnail, Self.episodeArt, Self.showArt),
            ("show picture as <image><url> after the items", .rssImageAfterItems, .none, nil, Self.showArt),
            ("feed has none: Apple's artwork is the show's", .none, .none, nil, Self.appleArt),
        ]
        for row in rows {
            let result = try Self.resolve(Self.appleLink, feed: Self.feed(channel: row.channel, episode: row.episode))
            XCTAssertEqual(result.status, .playable, row.name)
            XCTAssertEqual(result.selectedCandidate?.title, "Episode 2", row.name)
            XCTAssertEqual(result.selectedCandidate?.itemImageURL, row.item, row.name)
            XCTAssertEqual(result.selectedCandidate?.showImageURL, row.show, row.name)
        }
    }

    func testAppleLinkWhoseFeedFailsKeepsApplesArtwork() throws {
        let result = try Self.resolve(Self.appleLink, feed: Data(), feedFails: true)
        XCTAssertEqual(result.status, .playable)
        XCTAssertEqual(result.selectedCandidate?.audioURL, "https://cdn.example.com/ep2.mp3")
        XCTAssertEqual(result.selectedCandidate?.showImageURL, Self.appleArt)
    }

    func testFeedLinkNamesTheShowPicture() throws {
        let result = try Self.resolve(Self.feedURL, feed: Self.feed(channel: .itunes, episode: .none))
        XCTAssertEqual(result.status, .playable)
        XCTAssertEqual(result.selectedCandidate?.showImageURL, Self.showArt)
        XCTAssertNil(result.selectedCandidate?.itemImageURL, "episode 1 names no picture of its own")
    }

    func testSpotifyLinkResolvedThroughAppleTakesApplesArtwork() throws {
        let result = try Self.resolve("https://open.spotify.com/episode/abc123", feed: Data())
        XCTAssertEqual(result.status, .playable)
        XCTAssertEqual(result.selectedCandidate?.showImageURL, Self.appleArt)
    }

    func testCandidateKeepsOnlyHttpsPicturesAndDecodesWithoutThem() throws {
        let link = SourceLink(url: Self.feedURL, provider: "rss", title: nil, role: "canonical_feed")
        let plain = LinkResolutionCandidate(sourceLink: link, title: "T", confidence: 1,
                                            itemImageURL: "http://cdn.example.com/a.jpg", showImageURL: "  ")
        XCTAssertNil(plain.itemImageURL)
        XCTAssertNil(plain.showImageURL)
        // An older build's saved candidate has neither field.
        let old = Data(#"{"sourceLink":{"url":"https://a.example/f","provider":"rss","role":"canonical_feed"},"title":"T","confidence":1}"#.utf8)
        let decoded = try JSONDecoder().decode(LinkResolutionCandidate.self, from: old)
        XCTAssertNil(decoded.itemImageURL)
        XCTAssertNil(decoded.showImageURL)
        let withArt = LinkResolutionCandidate(sourceLink: link, title: "T", confidence: 1, showImageURL: Self.showArt)
        XCTAssertEqual(try JSONDecoder().decode(LinkResolutionCandidate.self, from: JSONEncoder().encode(withArt)), withArt)
    }

    // MARK: Store: no site icon for audio, recorded pictures first

    private static let audio = TargetType.transcriptBackedMedia.rawValue

    func testStoreTable() {
        let following = FollowingArtworkCache(bySubscription: ["sub-1": .init(feedURL: "https://cdn.example.com/followed.jpg")])
        let followedEntry = ItemArtworkStore.EntryImage(guid: "ep-2", url: "https://show.example.com/episodes/2", imageURL: nil)
        // kind × followed × recorded → what the row draws.
        let rows: [(name: String, kind: String, page: String, followed: Bool, recorded: String?, expect: String?)] = [
            ("audio, unfollowed, nothing recorded", Self.audio, Self.appleLink, false, nil, nil),
            ("audio, unfollowed, recorded", Self.audio, Self.appleLink, false, Self.showArt, Self.showArt),
            ("audio, followed, nothing recorded", Self.audio, "https://show.example.com/episodes/2", true, nil,
             "https://cdn.example.com/followed.jpg"),
            ("audio, followed, recorded first", Self.audio, "https://show.example.com/episodes/2", true, Self.showArt, Self.showArt),
            ("article, unfollowed, nothing recorded: site icon kept", "text", "https://blog.example.com/post", false, nil,
             "https://blog.example.com/favicon.ico"),
            ("article, followed", "text", "https://show.example.com/episodes/2", true, nil, "https://cdn.example.com/followed.jpg"),
        ]
        for row in rows {
            var store = ItemArtworkStore()
            if row.followed { store.recordEntries([followedEntry], subscriptionID: "sub-1", showTitle: "The Example Show") }
            if let recorded = row.recorded { store.recordItem(id: "i", sourceImageURL: recorded) }
            let key = ItemArtworkStore.ItemKey(id: "i", episodeGUID: "ep-2", showTitle: "The Example Show", pageURL: row.page,
                                               mediaType: row.kind)
            store.reconcile(items: [key], following: following)
            XCTAssertEqual(store.recordedArtworkURL(forItem: "i")?.absoluteString, row.expect, row.name)
            XCTAssertEqual(store.artworkURL(for: key, following: following)?.absoluteString, row.expect, row.name)
            if row.kind == Self.audio { XCTAssertNil(store.items["i"]?.siteIconURL, "\(row.name): no site icon for audio") }
        }
    }

    func testStoredAppleIconIsDroppedAndAnEmptiedRecordRemoved() {
        // What a build before #6025 wrote for an Apple Podcasts episode: only podcasts.apple.com's icon.
        var store = ItemArtworkStore(items: [
            "pod": .init(siteIconURL: "https://podcasts.apple.com/favicon.ico"),
            "pod-with-art": .init(sourceImageURL: Self.showArt, siteIconURL: "https://podcasts.apple.com/favicon.ico"),
            "post": .init(siteIconURL: "https://blog.example.com/favicon.ico"),
        ])
        XCTAssertEqual(store.recordedArtworkURL(forItem: "pod")?.absoluteString, "https://podcasts.apple.com/favicon.ico",
                       "the bug, before reconcile")
        store.reconcile(items: [
            .init(id: "pod", pageURL: Self.appleLink, mediaType: Self.audio),
            .init(id: "pod-with-art", pageURL: Self.appleLink, mediaType: Self.audio),
            .init(id: "post", pageURL: "https://blog.example.com/post", mediaType: "text"),
        ], following: FollowingArtworkCache())
        XCTAssertNil(store.items["pod"], "the record held only the Apple icon, so it goes and the row draws the tile")
        XCTAssertNil(store.recordedArtworkURL(forItem: "pod"))
        XCTAssertEqual(store.recordedArtworkURL(forItem: "pod-with-art")?.absoluteString, Self.showArt)
        XCTAssertNil(store.items["pod-with-art"]?.siteIconURL)
        XCTAssertEqual(store.recordedArtworkURL(forItem: "post")?.absoluteString, "https://blog.example.com/favicon.ico",
                       "articles keep their site icon (#5651)")
    }

    func testCoordinatorRecordsImportedPicturesForAnUnfollowedShow() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let repo = InMemorySessionRepository()
        var item = Item(id: "pod", title: "Episode 2", mediaType: Self.audio, text: nil,
                        externalReference: Self.appleLink, status: "ready", externalReferenceType: "url")
        item.showTitle = "The Example Show"
        try repo.saveItem(item)
        let coordinator = FollowedSourceCoordinator(
            repository: repo, artworkFile: dir.appending(path: FollowingArtworkCache.fileName),
            itemArtworkFile: dir.appending(path: ItemArtworkStore.fileName), signals: nil)
        let store = await coordinator.itemArtwork(importedItems: [
            "pod": .init(itemImageURL: Self.episodeArt, showImageURL: Self.showArt)])
        XCTAssertEqual(store.recordedArtworkURL(forItem: "pod")?.absoluteString, Self.episodeArt)
        XCTAssertNil(store.items["pod"]?.siteIconURL)
        // Written to the side file, so the next launch reads it.
        XCTAssertEqual(ItemArtworkStore.load(from: dir.appending(path: ItemArtworkStore.fileName))
            .recordedArtworkURL(forItem: "pod")?.absoluteString, Self.episodeArt)
    }

    // MARK: Recovery: older rows, once per launch

    private static let episode = ItemArtworkRecovery.Episode(
        id: "old", mediaType: audio, title: "Episode 2", showTitle: "The Example Show", episodeGUID: "ep-2",
        audioURL: "https://cdn.example.com/ep2.mp3", pageURL: appleLink, feedURL: feedURL)

    func testRecoveryLooksUpOnceAndRecordsTheEpisodesPicture() async throws {
        let feed = Self.feed(channel: .itunes, episode: .itunes)
        let counter = Counter()
        let resolve: @Sendable (LinkResolutionRequest) async throws -> LinkResolutionResult = { request in
            counter.add()
            return try Self.resolve(request.inputURL, feed: feed)
        }
        let recovery = ItemArtworkRecovery()
        let store = ItemArtworkStore()
        XCTAssertTrue(recovery.claim(Self.episode, store: store))
        let art = await ItemArtworkRecovery.lookUp(Self.episode, resolve: resolve)
        XCTAssertEqual(art, .init(itemImageURL: Self.episodeArt, showImageURL: Self.showArt))
        XCTAssertEqual(counter.value, 1, "the Apple link answered; the feed is not asked")
        XCTAssertFalse(recovery.claim(Self.episode, store: store), "once per launch")
    }

    func testFailedOrPictureLessLookUpIsNotRetriedThisLaunch() async throws {
        let counter = Counter()
        let failing: @Sendable (LinkResolutionRequest) async throws -> LinkResolutionResult = { _ in
            counter.add()
            throw URLError(.notConnectedToInternet)
        }
        let recovery = ItemArtworkRecovery()
        XCTAssertTrue(recovery.claim(Self.episode, store: ItemArtworkStore()))
        let art = await ItemArtworkRecovery.lookUp(Self.episode, resolve: failing)
        XCTAssertNil(art)
        XCTAssertEqual(counter.value, 2, "page, then feed, each once")
        XCTAssertFalse(recovery.claim(Self.episode, store: ItemArtworkStore()), "offline: wait for the next launch")
        XCTAssertTrue(ItemArtworkRecovery().claim(Self.episode, store: ItemArtworkStore()), "a new launch tries again")
    }

    func testRecoverySkipsItemsWithAPictureAndNonAudio() {
        let recovery = ItemArtworkRecovery()
        var store = ItemArtworkStore()
        store.recordItem(id: "old", sourceImageURL: Self.showArt)
        XCTAssertFalse(recovery.claim(Self.episode, store: store), "already has a picture")
        var article = Self.episode
        article.id = "post"
        article.mediaType = "text"
        XCTAssertFalse(recovery.claim(article, store: ItemArtworkStore()), "articles are #5651's")
        let iconOnly = ItemArtworkStore(items: ["old": .init(siteIconURL: "https://podcasts.apple.com/favicon.ico")])
        XCTAssertTrue(recovery.claim(Self.episode, store: iconOnly), "a site icon is not a picture")
    }

    /// An older item whose only address is its feed: the feed resolves to the item's own episode by its audio file, not
    /// to the newest one, so it gets its episode's picture too.
    func testRecoveryFromAFeedFindsTheEpisodeByItsAudioFile() async {
        let feed = Self.feed(channel: .itunes, episode: .itunes)
        var fromFeed = Self.episode
        fromFeed.pageURL = nil
        fromFeed.title = "Renamed by the listener"
        fromFeed.episodeGUID = nil
        let art = await ItemArtworkRecovery.lookUp(fromFeed) {
            try Self.resolve($0.inputURL, feed: feed, enclosure: $0.preferredEnclosureURL)
        }
        XCTAssertEqual(art, .init(itemImageURL: Self.episodeArt, showImageURL: Self.showArt))
    }

    func testImportedArtFillsFromAFeedEntryWhenTheLinkNamedNone() {
        let link = SourceLink(url: "https://cdn.example.com/ep2.mp3", provider: "direct_audio", title: nil, role: "audio_file")
        let bare = LinkResolutionCandidate(sourceLink: link, title: "ep2", confidence: 1)
        let entry = ItemArtworkStore.ImportedArt(itemImageURL: Self.episodeArt, showImageURL: Self.showArt)
        XCTAssertNil(ItemArtworkStore.ImportedArt(bare))
        XCTAssertEqual(ItemArtworkStore.ImportedArt(bare, fallback: entry), entry)
        let named = LinkResolutionCandidate(sourceLink: link, title: "ep2", confidence: 1, showImageURL: Self.appleArt)
        XCTAssertEqual(ItemArtworkStore.ImportedArt(named, fallback: entry),
                       .init(itemImageURL: Self.episodeArt, showImageURL: Self.appleArt), "the resolved link's own wins")
    }

    func testRecoveryTakesOnlyTheShowPictureFromAnotherEpisodeOfTheSameShow() throws {
        let link = SourceLink(url: Self.feedURL, provider: "rss", title: nil, role: "canonical_feed")
        func result(_ candidate: LinkResolutionCandidate) -> LinkResolutionResult {
            LinkResolutionResult(requestId: "r", status: .playable, originalLink: link, selectedCandidate: candidate, candidates: [candidate])
        }
        let otherEpisode = LinkResolutionCandidate(
            sourceLink: link, title: "Episode 1", showTitle: "The Example Show", episodeGUID: "ep-1",
            audioURL: "https://cdn.example.com/ep1.mp3", confidence: 1, itemImageURL: "https://cdn.example.com/ep1.jpg",
            showImageURL: Self.showArt)
        XCTAssertEqual(ItemArtworkRecovery.art(for: Self.episode, in: result(otherEpisode)),
                       .init(itemImageURL: nil, showImageURL: Self.showArt))
        var otherShow = otherEpisode
        otherShow.showTitle = "Another Show"
        XCTAssertNil(ItemArtworkRecovery.art(for: Self.episode, in: result(otherShow)), "a search that landed elsewhere")
        var sameFile = otherEpisode
        sameFile.episodeGUID = nil
        sameFile.audioURL = "https://cdn.example.com/ep2.mp3?source=feed"
        sameFile.title = "Renamed"
        XCTAssertEqual(ItemArtworkRecovery.art(for: Self.episode, in: result(sameFile))?.itemImageURL,
                       "https://cdn.example.com/ep1.jpg", "same audio file is the same episode")
        var otherGUIDSameFile = sameFile
        otherGUIDSameFile.episodeGUID = "apple-guid-differs"
        XCTAssertEqual(ItemArtworkRecovery.art(for: Self.episode, in: result(otherGUIDSameFile))?.itemImageURL,
                       "https://cdn.example.com/ep1.jpg", "a GUID that differs falls through to the audio file")
    }

    /// Audit on fdbdf0c: a title alone never makes two episodes one when their GUIDs or files disagree. The old
    /// "Episode 2" left the feed and the show posted a new one with the same title: only the show's picture is taken.
    func testATitleMatchIsNotTheSameEpisodeWhenGUIDsOrFilesDisagree() {
        let link = SourceLink(url: Self.feedURL, provider: "rss", title: nil, role: "canonical_feed")
        func result(_ candidate: LinkResolutionCandidate) -> LinkResolutionResult {
            LinkResolutionResult(requestId: "r", status: .playable, originalLink: link, selectedCandidate: candidate, candidates: [candidate])
        }
        let newer = LinkResolutionCandidate(
            sourceLink: link, title: "Episode 2", showTitle: "The Example Show", episodeGUID: "ep-2-new",
            audioURL: "https://cdn.example.com/ep2-new.mp3", confidence: 1, itemImageURL: "https://cdn.example.com/new.jpg",
            showImageURL: Self.showArt)
        let showOnly = ItemArtworkStore.ImportedArt(itemImageURL: nil, showImageURL: Self.showArt)
        XCTAssertEqual(ItemArtworkRecovery.art(for: Self.episode, in: result(newer)), showOnly, "GUIDs and files differ")
        var noGUID = newer
        noGUID.episodeGUID = nil
        XCTAssertEqual(ItemArtworkRecovery.art(for: Self.episode, in: result(noGUID)), showOnly, "the files differ")
        var noFile = newer
        noFile.audioURL = nil
        XCTAssertEqual(ItemArtworkRecovery.art(for: Self.episode, in: result(noFile)), showOnly, "the GUIDs differ")
        var neither = newer
        neither.episodeGUID = nil
        neither.audioURL = nil
        XCTAssertEqual(ItemArtworkRecovery.art(for: Self.episode, in: result(neither))?.itemImageURL,
                       "https://cdn.example.com/new.jpg", "nothing disagrees: the title decides, as before")
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func add() { lock.lock(); count += 1; lock.unlock() }
    var value: Int { lock.lock(); defer { lock.unlock() }; return count }
}
