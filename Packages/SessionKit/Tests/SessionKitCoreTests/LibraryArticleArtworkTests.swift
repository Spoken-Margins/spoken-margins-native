import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import SessionKit
@testable import SessionKitFeeds

/// Articles in the Library show a picture (#5651): their own (the feed entry's image, or the page's `og:image`), else
/// the followed source's artwork, else the site's icon, and only then the document icon.
///
/// The #3864 tests built post items with the page address in `Item.sourceURL`. The real importer
/// (`BrowserTextImporter`) keeps it in `externalReference` and leaves `sourceURL` empty, and a followed episode's
/// `sourceURL` is the feed's own address, so no article ever matched its entry. These tests make the article with
/// the real importer, so they fail if the two sides drift apart again.
final class LibraryArticleArtworkTests: XCTestCase {
    private static let postURL = "https://www.writingruxandrabio.com/p/building-an-unpopular-world"
    private static let postImage = "https://substack-post-media.s3.amazonaws.com/public/images/e025144d_926x1448.png"
    private static let showImage = "https://substackcdn.com/image/fetch/w_256/ruxandra-show.png"

    private func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "article-artwork-\(UUID().uuidString)")
    }

    /// The article exactly as a Following tap, the Link field or the Safari extension saves it.
    private func importArticle(url: String, title: String, into repository: InMemorySessionRepository) throws -> Item {
        let handoff = BrowserTextHandoff(
            captureMode: .readablePage, source: BrowserTextSource(url: url, title: title),
            text: "# \(title)\n\nThe first paragraph of the post, long enough to listen to.\n\nA second paragraph.",
            contentFormat: .markdown)
        let importer = BrowserTextImporter(repository: repository, openItemIds: [], isPlaybackActive: false, publisherPlayback: [:])
        guard case .records(let item, _, _, _) = try importer.outcomeAndPersist(handoff, structuredDocument: nil, upgrade: .skip) else {
            throw XCTSkip("the importer did not save the article")
        }
        return item
    }

    private func coordinator(_ repository: InMemorySessionRepository, directory: URL) -> FollowedSourceCoordinator {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SubstackFeedURLProtocol.self]
        return FollowedSourceCoordinator(
            repository: repository, session: URLSession(configuration: configuration),
            artworkFile: directory.appending(path: FollowingArtworkCache.fileName),
            itemArtworkFile: directory.appending(path: ItemArtworkStore.fileName), signals: nil)
    }

    // MARK: Followed Substack, end to end

    func testAFollowedPostSavedAsAnArticleShowsThePostsOwnImage() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let repository = InMemorySessionRepository()
        let coordinator = coordinator(repository, directory: directory)
        _ = try await coordinator.follow(urlString: "https://www.writingruxandrabio.com/feed")
        let article = try importArticle(url: Self.postURL, title: "Building an unpopular world", into: repository)
        XCTAssertNil(article.sourceURL, "the importer keeps the page address in externalReference, not sourceURL")
        XCTAssertEqual(article.externalReference, Self.postURL)

        let store = await coordinator.itemArtwork()
        XCTAssertEqual(store.recordedArtworkURL(forItem: article.id)?.absoluteString, Self.postImage)
    }

    func testAnOlderPostFromAFollowedSiteThatTheFeedNoLongerListsShowsTheSourcesArtwork() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let repository = InMemorySessionRepository()
        let coordinator = coordinator(repository, directory: directory)
        _ = try await coordinator.follow(urlString: "https://www.writingruxandrabio.com/feed")
        // The site without "www.", and a post the feed's last 20 items no longer carry.
        let older = try importArticle(url: "https://writingruxandrabio.com/p/an-older-post", title: "An older post", into: repository)

        let store = await coordinator.itemArtwork()
        XCTAssertEqual(store.recordedArtworkURL(forItem: older.id)?.absoluteString, Self.showImage)
    }

    func testAnArticleFromASiteNobodyFollowsShowsTheSitesIconAndThePagesOwnImageWhenItHadOne() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let repository = InMemorySessionRepository()
        let coordinator = coordinator(repository, directory: directory)
        let plain = try importArticle(url: "https://deepmind.google/blog/antigravity/", title: "Google Antigravity", into: repository)
        let withImage = try importArticle(url: "https://example.org/essay?utm_source=x", title: "An essay", into: repository)

        // The page read for the second import named its og:image under the address it was asked for.
        let store = await coordinator.itemArtwork(pageImages: ["https://example.org/essay?utm_source=x": "https://cdn.example.org/essay.jpg"])
        XCTAssertEqual(store.recordedArtworkURL(forItem: plain.id)?.absoluteString, "https://deepmind.google/favicon.ico")
        XCTAssertNil(store.recordedArtworkURL(forItem: plain.id, includingSiteIcon: false), "the Lock Screen never blows up a site icon")
        XCTAssertEqual(store.recordedArtworkURL(forItem: withImage.id)?.absoluteString, "https://cdn.example.org/essay.jpg")
        XCTAssertTrue(store.pages.isEmpty, "a page picture an item took is not kept twice")
    }

    // MARK: The rule

    func testPrecedenceItemImageThenSourceArtworkThenSiteIconThenNothing() {
        var following = FollowingArtworkCache()
        following.record(feedURL: "https://cdn.example.com/show.png", for: "sub")
        let sites = ["example.com": "sub"]
        var store = ItemArtworkStore()
        store.recordEntries([.init(guid: nil, url: "https://example.com/p/one", imageURL: "https://cdn.example.com/one.png"),
                             .init(guid: nil, url: "https://example.com/p/two", imageURL: nil)],
                            subscriptionID: "sub", showTitle: "Show")
        store.recordPageImage(pageURL: "https://example.com/p/one", imageURL: "https://cdn.example.com/og-one.png")
        let items = [
            ItemArtworkStore.ItemKey(id: "own-page", pageURL: "https://example.com/p/one"),
            ItemArtworkStore.ItemKey(id: "entry-no-image", pageURL: "https://example.com/p/two"),
            ItemArtworkStore.ItemKey(id: "same-site", pageURL: "https://www.example.com/p/three"),
            ItemArtworkStore.ItemKey(id: "elsewhere", pageURL: "https://elsewhere.net/x"),
            ItemArtworkStore.ItemKey(id: "plain-http", pageURL: "http://plain.example/x"),
            ItemArtworkStore.ItemKey(id: "no-page"),
        ]
        store.reconcile(items: items, following: following, sites: sites)
        XCTAssertEqual(store.recordedArtworkURL(forItem: "own-page")?.absoluteString, "https://cdn.example.com/og-one.png", "the page's own image first")
        XCTAssertEqual(store.recordedArtworkURL(forItem: "entry-no-image")?.absoluteString, "https://cdn.example.com/show.png")
        XCTAssertEqual(store.recordedArtworkURL(forItem: "same-site")?.absoluteString, "https://cdn.example.com/show.png")
        XCTAssertEqual(store.recordedArtworkURL(forItem: "elsewhere")?.absoluteString, "https://elsewhere.net/favicon.ico")
        XCTAssertNil(store.recordedArtworkURL(forItem: "plain-http"), "https only, so the icon stays")
        XCTAssertNil(store.recordedArtworkURL(forItem: "no-page"), "nothing to go on: today's icon")
        XCTAssertNil(store.items["no-page"])
    }

    func testAFeedEntrysOwnImageBeatsTheSitesIcon() {
        var store = ItemArtworkStore()
        store.recordEntries([.init(guid: nil, url: "https://example.com/p/one", imageURL: "https://cdn.example.com/one.png")],
                            subscriptionID: "sub", showTitle: "Show")
        store.reconcile(items: [.init(id: "a", pageURL: "https://example.com/p/one/")], following: FollowingArtworkCache())
        XCTAssertEqual(store.recordedArtworkURL(forItem: "a")?.absoluteString, "https://cdn.example.com/one.png")
        XCTAssertEqual(store.items["a"]?.siteIconURL, "https://example.com/favicon.ico")
    }

    func testAFileTheListenerPickedHasNoWebPage() {
        let file = Item(id: "f", title: "Notes", mediaType: "text", text: "x", externalReference: "https://example.com/notes.md",
                        status: "ready", externalReferenceType: "file")
        XCTAssertNil(ItemArtworkStore.ItemKey(file).pageURL)
        let local = Item(id: "l", title: "Paper", mediaType: "pdf", text: "x", externalReference: "shared-file://share-sheet/Paper.pdf", status: "ready")
        XCTAssertNil(ItemArtworkStore.ItemKey(local).pageURL)
        let web = Item(id: "w", title: "Post", mediaType: "text", text: "x", externalReference: " https://example.com/p ", status: "ready",
                       externalReferenceType: "url")
        XCTAssertEqual(ItemArtworkStore.ItemKey(web).pageURL, "https://example.com/p")
    }

    // MARK: Sites

    func testSiteHostsTable() {
        let rows: [(String?, String?)] = [
            ("https://www.Example.com/p/x", "example.com"),
            ("https://example.com", "example.com"),
            ("http://blog.example.com:8080/a", "blog.example.com"),
            ("https://www.", nil),
            ("ftp://example.com/x", nil),
            ("shared-file://share-sheet/a.pdf", nil),
            ("", nil),
            (nil, nil),
            ("not a url", nil),
        ]
        for (input, expected) in rows { XCTAssertEqual(ItemArtworkStore.siteHost(input), expected, String(describing: input)) }
    }

    func testAHostTwoShowsShareNamesNeither() {
        let sites = ItemArtworkStore.sites([
            "a": ["blog.example.com", "www.buzzsprout.com"],
            "b": ["other.example", "www.buzzsprout.com"],
        ])
        XCTAssertEqual(sites, ["blog.example.com": "a", "other.example": "b"])
    }

    // MARK: Page pictures

    func testAPagePictureNoItemTakesIsDroppedAfterAWeek() {
        var store = ItemArtworkStore()
        let then = Date(timeIntervalSince1970: 1_800_000_000)
        store.recordPageImage(pageURL: "https://example.com/a", imageURL: "https://cdn.example.com/a.jpg", at: then)
        store.recordPageImage(pageURL: "https://example.com/b", imageURL: "http://cdn.example.com/b.jpg", at: then)
        XCTAssertEqual(Array(store.pages.keys), ["https://example.com/a"], "https only")
        store.reconcile(items: [], following: FollowingArtworkCache(), now: then.addingTimeInterval(3600))
        XCTAssertEqual(store.pages.count, 1)
        store.reconcile(items: [], following: FollowingArtworkCache(), now: then.addingTimeInterval(ItemArtworkStore.pageImageLifetime + 1))
        XCTAssertTrue(store.pages.isEmpty)
    }

    func testThePagesAndSiteIconSurviveARelaunchAndAFileFromTheLastBuildStillOpens() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appending(path: ItemArtworkStore.fileName)
        var store = ItemArtworkStore()
        store.recordPageImage(pageURL: "https://example.com/a", imageURL: "https://cdn.example.com/a.jpg")
        store.reconcile(items: [.init(id: "x", pageURL: "https://example.org/x")], following: FollowingArtworkCache())
        try store.save(to: file)
        XCTAssertEqual(ItemArtworkStore.load(from: file), store)

        // What the last shipped build wrote: no pages, no site icons.
        let earlier = Data("""
        {"schema_version":"item-artwork.v1","items":{"ep":{"feed_source_image_url":"https://example.com/show.jpg"}},"entries":{}}
        """.utf8)
        try earlier.write(to: file)
        let loaded = ItemArtworkStore.load(from: file)
        XCTAssertEqual(loaded.recordedArtworkURL(forItem: "ep")?.absoluteString, "https://example.com/show.jpg")
        XCTAssertTrue(loaded.pages.isEmpty)

        // The last build decodes what this one writes (its ItemArt has no site icon key, and it ignores "pages").
        let written = try JSONEncoder().encode(store)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: written) as? [String: Any])
        XCTAssertNotNil(object["items"])
        XCTAssertNotNil(object["entries"])
    }
}

/// Ruxandra's Substack feed in the shape it had on 2026-12-02 (fetched from the real site): the show image in
/// `<image><url>`, each post's own picture as an `image/jpeg` enclosure, and the post address as link and GUID.
private final class SubstackFeedURLProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "www.writingruxandrabio.com" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let data = Data("""
        <?xml version="1.0" encoding="UTF-8"?><rss xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:content="http://purl.org/rss/1.0/modules/content/" xmlns:atom="http://www.w3.org/2005/Atom" version="2.0"><channel><title><![CDATA[Ruxandra's Substack]]></title><description><![CDATA[Commentary from a Genomics PhD.]]></description><link>https://www.writingruxandrabio.com</link><image><url>https://substackcdn.com/image/fetch/w_256/ruxandra-show.png</url><title>Ruxandra's Substack</title><link>https://www.writingruxandrabio.com</link></image><generator>Substack</generator><atom:link href="https://www.writingruxandrabio.com/feed" rel="self" type="application/rss+xml"/>
        <item><title><![CDATA[Building an unpopular world ]]></title><description><![CDATA[A post.]]></description><link>https://www.writingruxandrabio.com/p/building-an-unpopular-world</link><guid isPermaLink="false">https://www.writingruxandrabio.com/p/building-an-unpopular-world</guid><dc:creator><![CDATA[Ruxandra Teslo]]></dc:creator><pubDate>Fri, 28 Nov 2026 14:02:11 GMT</pubDate><enclosure url="https://substack-post-media.s3.amazonaws.com/public/images/e025144d_926x1448.png" length="0" type="image/jpeg"/></item>
        <item><title><![CDATA[Handing over humanity]]></title><description><![CDATA[Another post.]]></description><link>https://www.writingruxandrabio.com/p/handing-over-humanity</link><guid isPermaLink="false">https://www.writingruxandrabio.com/p/handing-over-humanity</guid><pubDate>Fri, 21 Nov 2026 14:02:11 GMT</pubDate><enclosure url="https://substack-post-media.s3.amazonaws.com/public/images/492f99bd_2770x1472.png" length="0" type="image/jpeg"/></item>
        </channel></rss>
        """.utf8)
        guard let url = request.url, let response = HTTPURLResponse(
            url: url, statusCode: 200, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/rss+xml; charset=utf-8", "Content-Length": "\(data.count)"]
        ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse)); return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

extension LibraryArticleArtworkTests {
    /// Review finding: every host an entry links to was claimed, so a link blog or a show linking to YouTube gave its
    /// artwork to unrelated articles. Only the feed's host and a host most entries are on name the show.
    func testOnlyAShowsOwnSiteNamesItNotEveryHostItsEntriesLinkTo() {
        let linkBlog = ItemArtworkStore.ownSites(feedURL: "https://links.example/feed", entryPages: [
            "https://nytimes.com/a", "https://www.theverge.com/b", "https://example.org/c", "https://another.example/d"])
        XCTAssertEqual(linkBlog, ["links.example"])
        let podcast = ItemArtworkStore.ownSites(feedURL: "https://feeds.megaphone.fm/abc", entryPages: [
            "https://show.example/ep1", "https://show.example/ep2", "https://www.youtube.com/watch?v=1"])
        XCTAssertEqual(podcast, ["feeds.megaphone.fm", "show.example"])
        let substack = ItemArtworkStore.ownSites(feedURL: "https://www.writingruxandrabio.com/feed", entryPages: [
            "https://www.writingruxandrabio.com/p/a", "https://www.writingruxandrabio.com/p/b"])
        XCTAssertEqual(substack, ["writingruxandrabio.com"])
        XCTAssertEqual(ItemArtworkStore.ownSites(feedURL: nil, entryPages: []), [])

        let sites = ItemArtworkStore.sites(["pod": podcast, "medium-author": ["medium.com"]])
        XCTAssertEqual(sites, ["show.example": "pod"], "platform hosts name nobody")
    }
}
