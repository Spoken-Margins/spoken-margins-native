import Foundation
import XCTest
@testable import SessionKit
@testable import SessionKitFeeds
import SessionKitTestInputs

/// Pack tasters (#6005): the catalog's optional `taster`, which ones the listener is offered, and the other pure
/// choices the drawer's Listen and an import's ending make.
final class CatalogTastersTests: XCTestCase {
    // MARK: Decoding and validation

    private static var validTaster: [String: Any] { [
        "url": "https://writer.example.com/p/a-good-part",
        "title": "A good part",
        "source": "The Weekly Essay",
        "quote": "This is the passage the taster opens at, long enough to find.",
        "note": "Why this passage is the one to hear first.",
        "minutes": 20,
        "startPercent": 49,
    ] }

    private static func packJSON(taster: Any?) -> [String: Any] {
        var pack: [String: Any] = [
            "id": "curious", "title": "Curious", "summary": "Big ideas.",
            "entryIds": ["show-1", "show-2", "show-3", "writer-1"],
        ]
        if let taster { pack["taster"] = taster }
        return pack
    }

    private static func catalogData(taster: Any?) throws -> Data {
        let entries: [[String: Any]] = [
            entryJSON("show-1"), entryJSON("show-2"), entryJSON("show-3"),
            [
                "id": "writer-1", "kind": "article_feed", "contentKind": "newsletter", "title": "The Weekly Essay",
                "feedURL": "https://writer.example.com/feed", "websiteURL": "https://www.writer.example.com",
                "subjects": ["science"], "provenanceIds": ["p"],
            ],
        ]
        let catalog: [String: Any] = [
            "schemaVersion": "source-catalog.v1", "catalogId": "test", "contentVersion": 1, "title": "Test",
            "generatedAt": "2026-11-14T12:00:00Z",
            "provenance": [["id": "p", "kind": "hand_curated", "fetchedAt": "2026-11-14T12:00:00Z"]],
            "subjects": [["id": "science", "title": "Science"]],
            "packs": [packJSON(taster: taster)],
            "entries": entries,
        ]
        return try JSONSerialization.data(withJSONObject: catalog)
    }

    private static func entryJSON(_ id: String) -> [String: Any] {
        ["id": id, "kind": "podcast_feed", "contentKind": "podcast", "title": "Show \(id)",
         "feedURL": "https://feeds.example.com/\(id).xml", "subjects": ["science"], "provenanceIds": ["p"]]
    }

    private static func validatedPack(taster: Any?) throws -> SourceCatalogPack {
        let catalog = try JSONDecoder().decode(SourceCatalog.self, from: catalogData(taster: taster))
        return try XCTUnwrap(SourceCatalogValidator.validated(catalog).packs?.first)
    }

    private static func with(_ key: String, _ value: Any) -> [String: Any] {
        var taster = validTaster
        taster[key] = value
        return taster
    }

    func testAValidTasterDecodesAndSurvivesValidation() throws {
        let taster = try XCTUnwrap(Self.validatedPack(taster: Self.validTaster).taster)
        XCTAssertEqual(taster.title, "A good part")
        XCTAssertEqual(taster.source, "The Weekly Essay")
        XCTAssertEqual(taster.minutes, 20)
        XCTAssertEqual(taster.startPercent, 49)
    }

    func testAPackWithNoTasterKeepsNone() throws {
        let pack = try Self.validatedPack(taster: nil)
        XCTAssertNil(pack.taster)
        XCTAssertEqual(pack.entryIds.count, 4)
    }

    /// Every way a taster can be wrong loses only the taster: the pack, its sources and the catalog stay.
    func testAnInvalidTasterIsDroppedAndItsPackKept() throws {
        var missingNote = Self.validTaster
        missingNote.removeValue(forKey: "note")
        let cases: [(String, Any)] = [
            ("http page", Self.with("url", "http://writer.example.com/p/a")),
            ("not a link", Self.with("url", "a good part")),
            ("no host", Self.with("url", "https://")),
            ("quote too short", Self.with("quote", String(repeating: "a", count: 23))),
            ("quote too long", Self.with("quote", String(repeating: "a", count: 1001))),
            ("note too long", Self.with("note", String(repeating: "a", count: 121))),
            ("empty note", Self.with("note", "   ")),
            ("title too long", Self.with("title", String(repeating: "a", count: 121))),
            ("empty title", Self.with("title", "")),
            ("empty source", Self.with("source", "")),
            ("no minutes", Self.with("minutes", 0)),
            ("start past the end", Self.with("startPercent", 101)),
            ("minutes as text", Self.with("minutes", "ten")),
            ("missing note", missingNote),
            ("not an object", "a taster"),
        ]
        for (name, taster) in cases {
            let pack = try Self.validatedPack(taster: taster)
            XCTAssertNil(pack.taster, name)
            XCTAssertEqual(pack.id, "curious", name)
            XCTAssertEqual(pack.entryIds.count, 4, name)
        }
    }

    func testTheEdgesOfEachBoundAreKept() throws {
        let cases: [(String, Any)] = [
            ("24-character quote", String(repeating: "a", count: 24)),
            ("1000-character quote", String(repeating: "a", count: 1000)),
        ]
        for (name, quote) in cases {
            XCTAssertNotNil(try Self.validatedPack(taster: Self.with("quote", quote)).taster, name)
        }
        XCTAssertNotNil(try Self.validatedPack(taster: Self.with("note", String(repeating: "é", count: 120))).taster)
        XCTAssertNotNil(try Self.validatedPack(taster: Self.with("startPercent", 0)).taster)
        XCTAssertNotNil(try Self.validatedPack(taster: Self.with("startPercent", 100)).taster)
    }

    /// #6008: the first screen's good parts were built from `listings`, which holds no episodes, so no row showed.
    func testTheFirstScreensGoodPartsLeadWithTheCatalogsEpisodes() throws {
        let published = try JSONDecoder().decode(SourceCatalog.self, from: Data(contentsOf: TestInputs.url(.site, "onboarding/catalog/v1/catalog.json")))
        let validated = try SourceCatalogValidator.validated(published)
        let rows = CatalogTasters.firstRunListings(in: validated, notForMe: .empty)
        XCTAssertEqual(rows.prefix(2).map(\.isEpisode), [true, true], "the two rows shown before See all")
        XCTAssertEqual(rows.filter(\.isEpisode).count, validated.packs?.filter { $0.podcastTaster != nil }.count)
        XCTAssertEqual(rows.filter { !$0.isEpisode }.map(\.id), CatalogTasters.listings(in: validated, notForMe: .empty).map(\.id))
    }

    func testTheFixtureAndTheBundledCatalogCarryTasters() throws {
        let fixture = try JSONDecoder().decode(SourceCatalog.self, from: Data(contentsOf: TestInputs.url(.contracts, "fixtures/source-catalog/packs-small.json")))
        XCTAssertNotNil(try SourceCatalogValidator.validated(fixture).packs?.first?.taster)
        let published = try JSONDecoder().decode(SourceCatalog.self, from: Data(contentsOf: TestInputs.url(.site, "onboarding/catalog/v1/catalog.json")))
        let validated = try SourceCatalogValidator.validated(published)
        let packs = try XCTUnwrap(validated.packs)
        XCTAssertEqual(packs.compactMap(\.taster).count, 8, "every pack keeps its taster")
        let listings = CatalogTasters.listings(in: validated, notForMe: .empty)
        XCTAssertEqual(listings.map(\.id), packs.map(\.id))
        for listing in listings {
            XCTAssertEqual(listing.source?.kind, .articleFeed, "\(listing.id): its taster comes from one of its pack's article sources")
        }
    }

    func testMinutesCountFromTheStop() {
        func taster(_ minutes: Int, _ start: Int) -> SourceCatalogTaster {
            SourceCatalogTaster(url: "https://a.example/p", title: "T", source: "S", quote: String(repeating: "q", count: 30), note: "N", minutes: minutes, startPercent: start)
        }
        XCTAssertEqual(taster(20, 49).minutesFromStop, 10)
        XCTAssertEqual(taster(14, 49).minutesFromStop, 7)
        XCTAssertEqual(taster(11, 59).minutesFromStop, 5)
        XCTAssertEqual(taster(15, 42).minutesFromStop, 9)
        XCTAssertEqual(taster(3, 100).minutesFromStop, 1, "never zero")
        XCTAssertEqual(taster(8, 0).minutesFromStop, 8)
    }

    // MARK: Which tasters are offered

    private static func catalog(packs: [SourceCatalogPack], entries: [SourceCatalogEntry]) -> SourceCatalog {
        SourceCatalog(
            schemaVersion: SourceCatalog.currentSchemaVersion, catalogId: "test", contentVersion: 1, title: "Test",
            generatedAt: "2026-11-14T12:00:00Z", locale: nil,
            provenance: [SourceCatalogProvenance(id: "p", kind: "hand_curated", url: nil, country: nil, appleGenreId: nil, chartUpdatedAt: nil, fetchedAt: "2026-11-14T12:00:00Z", note: nil)],
            subjects: [SourceCatalogSubject(id: "science", title: "Science")], starterRows: nil, packs: packs, entries: entries
        )
    }

    private static func show(_ id: String) -> SourceCatalogEntry {
        SourceCatalogEntry(id: id, kind: .podcastFeed, contentKind: .podcast, title: "Show \(id)", feedURL: "https://feeds.example.com/\(id).xml",
                           subjects: ["science"], provenanceIds: ["p"])
    }

    private static func writer(_ id: String, title: String, host: String) -> SourceCatalogEntry {
        SourceCatalogEntry(id: id, kind: .articleFeed, contentKind: .newsletter, title: title, feedURL: "https://\(host)/feed",
                           websiteURL: "https://\(host)", subjects: ["science"], provenanceIds: ["p"])
    }

    private static func taster(host: String, source: String) -> SourceCatalogTaster {
        SourceCatalogTaster(url: "https://\(host)/p/good", title: "Good from \(source)", source: source,
                            quote: "A passage long enough to be a quote.", note: "A note.", minutes: 10, startPercent: 50)
    }

    /// Three packs: A and B with tasters, C without. Pack A shares nothing with B.
    private static func threePacks() -> SourceCatalog {
        let entries = (1...8).map { show("s\($0)") } + [
            writer("w-a", title: "Alpha Letters", host: "alpha.example.com"),
            writer("w-b", title: "Beta Weekly: notes from Beta", host: "beta.substack.com"),
        ]
        let packs = [
            SourceCatalogPack(id: "a", title: "A", summary: "A.", entryIds: ["s1", "s2", "s3", "w-a"], taster: taster(host: "www.alpha.example.com", source: "Alpha Letters")),
            SourceCatalogPack(id: "b", title: "B", summary: "B.", entryIds: ["s4", "s5", "s6", "w-b"], taster: taster(host: "elsewhere.example.org", source: "Beta Weekly")),
            SourceCatalogPack(id: "c", title: "C", summary: "C.", entryIds: ["s7", "s8", "s1", "s2"]),
        ]
        return catalog(packs: packs, entries: entries)
    }

    func testTastersAreListedInPackOrderAndAPackWithoutOneIsSkipped() {
        let listings = CatalogTasters.listings(in: Self.threePacks(), notForMe: .empty)
        XCTAssertEqual(listings.map(\.id), ["a", "b"])
        XCTAssertEqual(listings[0].source?.id, "w-a", "matched by the page's host, www. ignored")
        XCTAssertEqual(listings[1].source?.id, "w-b", "matched by title when the host is another")
    }

    func testPackOrderHoldsEvenWhenTheDrawerSortsAPushedAwayPackLater() {
        // Marks on pack A's shows push it after B in the drawer; the taster list keeps the catalog's order.
        let notForMe = NotForMeSnapshot(marksByFeedKey: [SourceCatalog.feedKey("https://feeds.example.com/s1.xml")!: 3])
        let catalog = Self.threePacks()
        XCTAssertEqual(CatalogPackRanking.visiblePacks(in: catalog, notForMe: notForMe).first?.id, "b")
        XCTAssertEqual(CatalogTasters.listings(in: catalog, notForMe: notForMe).map(\.id), ["a", "b"])
    }

    func testAHiddenPackHidesItsTaster() {
        let notForMe = NotForMeSnapshot(hiddenEntryIds: ["s4", "s5", "s6", "w-b"])
        XCTAssertEqual(CatalogTasters.listings(in: Self.threePacks(), notForMe: notForMe).map(\.id), ["a"])
    }

    func testAHiddenTasterSourceHidesItsTasterButNotItsPack() {
        let notForMe = NotForMeSnapshot(hiddenFeedKeys: [SourceCatalog.feedKey("https://alpha.example.com/feed")!])
        let catalog = Self.threePacks()
        XCTAssertTrue(CatalogPackRanking.visiblePacks(in: catalog, notForMe: notForMe).contains { $0.id == "a" })
        XCTAssertEqual(CatalogTasters.listings(in: catalog, notForMe: notForMe).map(\.id), ["b"])
        XCTAssertNil(CatalogTasters.listing(for: catalog.packs![0], in: catalog, notForMe: notForMe))
    }

    func testACatalogWithNoTastersOffersNone() {
        var catalog = Self.threePacks()
        catalog.packs = catalog.packs?.map { var pack = $0; pack.taster = nil; return pack }
        XCTAssertEqual(CatalogTasters.listings(in: catalog, notForMe: .empty), [])
        catalog.packs = nil
        XCTAssertEqual(CatalogTasters.listings(in: catalog, notForMe: .empty), [])
    }

    func testATasterWhoseSourceMatchesNothingStillShowsWithoutArtwork() {
        var catalog = Self.threePacks()
        catalog.packs?[0].taster = Self.taster(host: "unrelated.example.net", source: "Someone Else")
        let listing = CatalogTasters.listings(in: catalog, notForMe: .empty).first
        XCTAssertEqual(listing?.id, "a")
        XCTAssertNil(listing?.source)
    }

    // MARK: Listen without follow

    private static func item(_ id: String, audio: String?, published: TimeInterval?) -> ParsedFeedItem {
        ParsedFeedItem(id: id, title: id, url: "https://show.example.com/\(id)", publishedAt: published.map(Date.init(timeIntervalSince1970:)), audioURL: audio)
    }

    func testListenChoosesTheNewestItemWithAudio() {
        let feed = ParsedFeed(format: .rss, title: "Show", items: [
            Self.item("older", audio: "https://cdn.example.com/older.mp3", published: 100),
            Self.item("newest-no-audio", audio: nil, published: 500),
            Self.item("blank-audio", audio: "  ", published: 400),
            Self.item("newest", audio: "https://cdn.example.com/newest.mp3", published: 300),
            Self.item("undated", audio: "https://cdn.example.com/undated.mp3", published: nil),
        ])
        XCTAssertEqual(UnfollowedListenChoice.newest(in: feed)?.id, "newest")
    }

    func testListenKeepsFeedOrderForTiesAndUndatedItems() {
        let tie = ParsedFeed(format: .rss, title: "Show", items: [
            Self.item("first", audio: "https://cdn.example.com/1.mp3", published: 100),
            Self.item("second", audio: "https://cdn.example.com/2.mp3", published: 100),
        ])
        XCTAssertEqual(UnfollowedListenChoice.newest(in: tie)?.id, "first")
        let undated = ParsedFeed(format: .rss, title: "Show", items: [
            Self.item("top", audio: "https://cdn.example.com/1.mp3", published: nil),
            Self.item("next", audio: "https://cdn.example.com/2.mp3", published: nil),
        ])
        XCTAssertEqual(UnfollowedListenChoice.newest(in: undated)?.id, "top")
    }

    func testAFeedWithNothingToPlayGivesNothing() {
        XCTAssertNil(UnfollowedListenChoice.newest(in: ParsedFeed(format: .rss, title: "Empty", items: [])))
        let posts = ParsedFeed(format: .rss, title: "Posts", items: [Self.item("post", audio: nil, published: 100)])
        XCTAssertNil(UnfollowedListenChoice.newest(in: posts))
    }

    // MARK: Import's ending

    private static func candidate(_ title: String, feed: String?) -> SourceCandidate {
        SourceCandidate(id: "candidate-\(title)", kind: .podcastFeed, contentKind: .podcast, title: title,
                        feed: feed.map { SourceCandidateFeed(url: $0) }, confidence: .exact, reason: "opml", resolverId: "opml")
    }

    private static func subscription(_ sourceId: String, feed: String) -> FeedSubscription {
        FeedSubscription(id: "sub-\(sourceId)", source: SourceIdentity(id: sourceId, kind: .podcastFeed, canonicalURL: feed, host: URLComponents(string: feed)?.host ?? ""))
    }

    func testImportEndsOnTheFirstShowAsTheResultListsIt() {
        let followed = [
            Self.candidate("Planet Money", feed: "https://feeds.npr.org/510289/podcast.xml"),
            Self.candidate("99% Invisible", feed: "https://feeds.simplecast.com/BqbsxVfO"),
            Self.candidate("Cautionary Tales", feed: "HTTP://www.omnycontent.com/cautionary/"),
        ]
        let subscriptions = [
            Self.subscription("source-pm", feed: "https://feeds.npr.org/510289/podcast.xml"),
            Self.subscription("source-ct", feed: "https://www.omnycontent.com/cautionary"),
            Self.subscription("source-99", feed: "https://feeds.simplecast.com/BqbsxVfO"),
        ]
        XCTAssertEqual(ImportEnding.firstSourceIds(followed: followed, subscriptions: subscriptions), ["source-99", "source-ct", "source-pm"])
        XCTAssertEqual(ImportEnding.firstShow(followed: followed)?.title, "99% Invisible")
    }

    func testAFollowedShowWithNoMatchingSubscriptionIsSkipped() {
        let followed = [
            Self.candidate("Alpha", feed: "https://alpha.example.com/feed"),
            Self.candidate("Beta", feed: "https://beta.example.com/feed"),
            Self.candidate("Gamma", feed: nil),
        ]
        let subscriptions = [Self.subscription("source-beta", feed: "https://beta.example.com/feed/")]
        XCTAssertEqual(ImportEnding.firstSourceIds(followed: followed, subscriptions: subscriptions), ["source-beta"])
        XCTAssertEqual(ImportEnding.firstSourceIds(followed: [], subscriptions: subscriptions), [])
    }

    // MARK: Follow afterwards

    func testTheSeededOfferNamesTheKnownFeedAndDropsOnceItIsFollowed() throws {
        let evidence = try XCTUnwrap(CatalogFollowSeed.evidence(feedURL: " https://www.experimental-history.com/feed ", title: "Experimental History", kind: .articleFeed))
        XCTAssertEqual(evidence.displayName, "Experimental History")
        XCTAssertEqual(evidence.source.canonicalURL, "https://www.experimental-history.com/feed")
        XCTAssertEqual(evidence.source.host, "www.experimental-history.com")
        let offer = try XCTUnwrap(ManualFollowPolicy.offer(itemId: "item", mediaType: "text", candidates: [evidence]))
        XCTAssertEqual(offer.title, "Follow Experimental History")
        XCTAssertEqual(FollowedSourceMatching.uniqueUnfollowedCandidates([evidence], subscriptions: []).count, 1)
        let followed = Self.subscription("source-real", feed: "https://www.experimental-history.com/feed")
        XCTAssertEqual(FollowedSourceMatching.uniqueUnfollowedCandidates([evidence], subscriptions: [followed]), [],
                       "once followed, by its own id, the seeded offer is gone")
        XCTAssertEqual(CatalogFollowSeed.evidence(feedURL: "https://a.example/feed", title: "A", kind: .podcastFeed)?.source.id,
                       CatalogFollowSeed.evidence(feedURL: "https://A.example/feed/", title: "A", kind: .podcastFeed)?.source.id)
    }

    func testNoSeedWithoutAFeedAddress() {
        XCTAssertNil(CatalogFollowSeed.evidence(feedURL: "", title: "A", kind: .podcastFeed))
        XCTAssertNil(CatalogFollowSeed.evidence(feedURL: "not a link", title: "A", kind: .podcastFeed))
        XCTAssertEqual(CatalogFollowSeed.evidence(feedURL: "https://a.example/feed", title: "  ", kind: .podcastFeed)?.displayName, "a.example")
    }

    // MARK: Episode tasters (#6491)

    private static var validPodcastTaster: [String: Any] {
        var taster = validTaster
        taster["url"] = "https://feeds.example.com/show-1/episodes/42"
        taster["title"] = "Episode 42"
        taster["source"] = "Show show-1"
        taster["episode"] = ["feedURL": "https://feeds.example.com/show-1.xml", "guid": "guid-42", "adsShiftTimes": true]
        return taster
    }

    private static func catalogData(taster: Any?, podcastTaster: Any?) throws -> Data {
        var catalog = try XCTUnwrap(JSONSerialization.jsonObject(with: catalogData(taster: taster)) as? [String: Any])
        var pack = try XCTUnwrap((catalog["packs"] as? [[String: Any]])?.first)
        if let podcastTaster { pack["podcastTaster"] = podcastTaster }
        catalog["packs"] = [pack]
        return try JSONSerialization.data(withJSONObject: catalog)
    }

    private static func validatedPack(podcastTaster: Any?) throws -> SourceCatalogPack {
        let data = try catalogData(taster: validTaster, podcastTaster: podcastTaster)
        let catalog = try JSONDecoder().decode(SourceCatalog.self, from: data)
        return try XCTUnwrap(SourceCatalogValidator.validated(catalog).packs?.first)
    }

    func testAnEpisodeTasterDecodesWithItsEpisode() throws {
        let pack = try Self.validatedPack(podcastTaster: Self.validPodcastTaster)
        let episode = try XCTUnwrap(pack.podcastTaster?.episode)
        XCTAssertEqual(episode, SourceCatalogTasterEpisode(feedURL: "https://feeds.example.com/show-1.xml", guid: "guid-42", adsShiftTimes: true))
        XCTAssertNotNil(pack.taster, "the article taster stays beside it")
    }

    func testAnInvalidEpisodeTasterIsDroppedAndItsPackAndArticleKept() throws {
        var noEpisode = Self.validPodcastTaster
        noEpisode["episode"] = nil
        var httpFeed = Self.validPodcastTaster
        httpFeed["episode"] = ["feedURL": "http://feeds.example.com/show-1.xml", "guid": "guid-42", "adsShiftTimes": false]
        var emptyGuid = Self.validPodcastTaster
        emptyGuid["episode"] = ["feedURL": "https://feeds.example.com/show-1.xml", "guid": "  ", "adsShiftTimes": false]
        var shortQuote = Self.validPodcastTaster
        shortQuote["quote"] = "too short"
        for (why, bad) in [("no episode", noEpisode), ("http feed", httpFeed), ("empty guid", emptyGuid), ("short quote", shortQuote),
                           ("not an object", "nope" as Any)] {
            let pack = try Self.validatedPack(podcastTaster: bad)
            XCTAssertNil(pack.podcastTaster, why)
            XCTAssertNotNil(pack.taster, why)
            XCTAssertEqual(pack.entryIds.count, 4, why)
        }
    }

    func testAMissingAdsFlagReadsAsNoAds() throws {
        var taster = Self.validPodcastTaster
        taster["episode"] = ["feedURL": "https://feeds.example.com/show-1.xml", "guid": "guid-42"]
        XCTAssertEqual(try Self.validatedPack(podcastTaster: taster).podcastTaster?.episode?.adsShiftTimes, false)
    }

    func testAPackListsItsEpisodeThenItsArticleWithTheirOwnIds() throws {
        let data = try Self.catalogData(taster: Self.validTaster, podcastTaster: Self.validPodcastTaster)
        let catalog = try SourceCatalogValidator.validated(JSONDecoder().decode(SourceCatalog.self, from: data))
        let pack = try XCTUnwrap(catalog.packs?.first)
        let rows = CatalogTasters.packListings(for: pack, in: catalog, notForMe: .empty)
        XCTAssertEqual(rows.map(\.id), ["curious.episode", "curious"])
        XCTAssertEqual(rows.map(\.isEpisode), [true, false])
        XCTAssertEqual(rows.first?.source?.id, "show-1", "the episode's show is the pack show with its feed")
        XCTAssertEqual(CatalogTasters.listings(in: catalog, notForMe: .empty).map(\.id), ["curious"], "first run's article sheet lists articles only")
    }

    func testHidingTheShowHidesItsEpisodeTasterOnly() throws {
        let data = try Self.catalogData(taster: Self.validTaster, podcastTaster: Self.validPodcastTaster)
        let catalog = try SourceCatalogValidator.validated(JSONDecoder().decode(SourceCatalog.self, from: data))
        let pack = try XCTUnwrap(catalog.packs?.first)
        let notForMe = NotForMeSnapshot(hiddenEntryIds: ["show-1"])
        XCTAssertEqual(CatalogTasters.packListings(for: pack, in: catalog, notForMe: notForMe).map(\.id), ["curious"])
    }

    func testAnArticleTasterThatNamesAnEpisodeIsNotOfferedAsAnArticle() {
        var catalog = Self.threePacks()
        catalog.packs?[0].taster?.episode = SourceCatalogTasterEpisode(feedURL: "https://feeds.example.com/s1.xml", guid: "g")
        XCTAssertNil(CatalogTasters.listing(for: catalog.packs![0], in: catalog, notForMe: .empty))
    }

    func testThePublishedCatalogHasFourEpisodeTastersFromTheirOwnPacks() throws {
        let published = try JSONDecoder().decode(SourceCatalog.self, from: Data(contentsOf: TestInputs.url(.site, "onboarding/catalog/v1/catalog.json")))
        let validated = try SourceCatalogValidator.validated(published)
        let packs = try XCTUnwrap(validated.packs)
        XCTAssertEqual(packs.compactMap(\.taster).count, 8, "every pack keeps its article taster")
        let episodes = packs.compactMap { CatalogTasters.episodeListing(for: $0, in: validated, notForMe: .empty) }
        XCTAssertGreaterThanOrEqual(episodes.count, 4, "Done when 2: at least four packs have an episode taster")
        for listing in episodes {
            XCTAssertEqual(listing.source?.kind, .podcastFeed, "\(listing.id): its episode is from one of its pack's shows")
            XCTAssertTrue(listing.isEpisode)
            XCTAssertGreaterThanOrEqual(PodcastTasterPlacement.tokens(listing.taster.quote).count, PodcastTasterPlacement.minimumTokenCount)
        }
    }

    func testAnEpisodeIsFoundByItsExactGuid() {
        func item(_ id: String, guid: String?, audio: String? = "https://a.example/a.mp3") -> ParsedFeedItem {
            var item = Self.item(id, audio: audio, published: nil)
            item.guid = guid
            return item
        }
        let feed = ParsedFeed(format: .rss, title: "Show", items: [
            item("newest", guid: "other"), item("silent", guid: "GUID-1", audio: nil), item("wanted", guid: " GUID-1 "),
        ])
        XCTAssertEqual(UnfollowedListenChoice.item(guid: "GUID-1", in: feed)?.id, "wanted", "spaces trimmed; an item with no audio skipped")
        XCTAssertNil(UnfollowedListenChoice.item(guid: "guid-1", in: feed), "GUIDs are case sensitive")
        XCTAssertNil(UnfollowedListenChoice.item(guid: "gone", in: feed))
        XCTAssertNil(UnfollowedListenChoice.item(guid: "  ", in: feed))
    }

    /// Audits on 0b9ecc1 and 536c7c1: an import's own longer sentence showed cut off on the row's one line.
    func testEveryTasterFailureReadsAsItsKindsOneLine() throws {
        struct Refused: Error {}
        let longer = SourceLinkNotPlayableError("I found the page or feed, but not a playable podcast/audio file.")
        for isEpisode in [false, true] {
            let wording = CatalogTasterFailure.wording(isEpisode: isEpisode)
            XCTAssertTrue(wording.hasSuffix("Try again."))
            for error in [longer, Refused(), URLError(.timedOut)] as [Error] {
                XCTAssertEqual(CatalogTasterFailure.replacement(for: error, isEpisode: isEpisode)?.message, wording)
            }
            XCTAssertNil(CatalogTasterFailure.replacement(for: SourceLinkNotPlayableError(wording), isEpisode: isEpisode))
            XCTAssertNil(CatalogTasterFailure.replacement(for: CancellationError(), isEpisode: isEpisode))
        }
        XCTAssertEqual(CatalogTasterFailure.replacement(
            for: SourceLinkNotPlayableError(CatalogTasterFailure.article), isEpisode: true)?.message, CatalogTasterFailure.episode)
    }
}
