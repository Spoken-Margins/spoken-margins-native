#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import SessionKit
@testable import SessionKitFeeds

/// #6442: following a Blogger blog. `https://<blog>/feeds/posts/default` redirects to `http://feeds.feedburner.com/...`,
/// and FeedBurner's copy names itself `http://www.blogger.com/feeds/<id>/posts/default?redirect=false` in its Atom
/// `rel="self"` link (both read from the real feeds on 2026-12-22). The app has no App Transport Security exception,
/// so every follow request must be https, and the show must be stored under an https address. Real storage behind
/// the coordinator; only the transport is stubbed, and it records every address asked for.
final class FeedHTTPSSelfLinkTests: XCTestCase {
    override func setUp() {
        super.setUp()
        SelfLinkStubProtocol.reset()
    }

    private func coordinator(_ repository: InMemorySessionRepository) -> FollowedSourceCoordinator {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SelfLinkStubProtocol.self]
        return FollowedSourceCoordinator(
            repository: repository,
            session: FollowedSourceCoordinator.boundedSession(configuration: configuration),
            signals: nil
        )
    }

    /// The shape of a Blogger Atom feed: the self link names the blogger.com address with the given scheme.
    private func bloggerAtom(selfScheme: String, blogID: String, entry: String = "one") -> Data {
        Data("""
        <?xml version='1.0' encoding='UTF-8'?><feed xmlns='http://www.w3.org/2005/Atom'>
        <id>tag:blogger.com,1999:blog-\(blogID)</id><title type='text'>Fixture Security Blog</title>
        <link rel='alternate' type='text/html' href='http://fixture.googleblog.example/'/>
        <link rel='self' type='application/atom+xml' href='\(selfScheme)://www.blogger.com/feeds/\(blogID)/posts/default?redirect=false'/>
        <entry><id>tag:blogger.com,1999:blog-\(blogID).post-\(entry)</id><published>2026-12-01T10:00:00.000-08:00</published>
        <title type='text'>Post \(entry)</title><content type='html'>&lt;p&gt;Words of post \(entry).&lt;/p&gt;</content>
        <link rel='alternate' type='text/html' href='http://fixture.googleblog.example/2026/12/post-\(entry).html'/></entry>
        </feed>
        """.utf8)
    }

    private func digest(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: The self link

    func testFollowingFeedBurnersCopyFetchesAndStoresTheHttpsBloggerAddress() async throws {
        let feedburner = "https://feeds.feedburner.com/FixtureSecurityBlog"
        let httpsSelf = "https://www.blogger.com/feeds/1176/posts/default?redirect=false"
        SelfLinkStubProtocol.serve(feedburner, bloggerAtom(selfScheme: "http", blogID: "1176"))
        SelfLinkStubProtocol.serve(httpsSelf, bloggerAtom(selfScheme: "https", blogID: "1176"))
        let repository = InMemorySessionRepository()

        let subscription = try await coordinator(repository).follow(urlString: feedburner)

        XCTAssertEqual(SelfLinkStubProtocol.asked(), [feedburner, httpsSelf], "the self link is fetched again, over https")
        XCTAssertEqual(subscription.source.canonicalURL, httpsSelf)
        XCTAssertEqual(try repository.loadFeedSubscriptions().map(\.source.canonicalURL), [httpsSelf])
        XCTAssertEqual(try repository.loadFeedEntries(subscriptionId: subscription.id).count, 1)
    }

    func testTheCandidateOfferedBeforeFollowingNamesTheHttpsAddress() async throws {
        let feed = "https://fixture-blog.example/feeds/posts/default"
        SelfLinkStubProtocol.serve(feed, bloggerAtom(selfScheme: "http", blogID: "2288"))

        let candidates = try await coordinator(InMemorySessionRepository()).discover(urlString: feed)

        XCTAssertEqual(candidates.map(\.source.canonicalURL), ["https://www.blogger.com/feeds/2288/posts/default?redirect=false"])
        XCTAssertEqual(candidates.map(\.source.host), ["www.blogger.com"])
        XCTAssertTrue(SelfLinkStubProtocol.asked().allSatisfy { $0.hasPrefix("https://") })
    }

    func testAnHttpsSelfLinkAndARelativeOneAreUnchanged() async throws {
        let feed = "https://plain.example/atom.xml"
        SelfLinkStubProtocol.serve(feed, Data("""
        <?xml version='1.0'?><feed xmlns='http://www.w3.org/2005/Atom'><title>Plain</title>
        <link rel='self' href='/atom.xml'/><entry><id>a</id><title>A</title><link href='https://plain.example/a'/></entry></feed>
        """.utf8))

        let subscription = try await coordinator(InMemorySessionRepository()).follow(urlString: feed)

        XCTAssertEqual(subscription.source.canonicalURL, feed)
        XCTAssertEqual(SelfLinkStubProtocol.asked(), [feed, feed])
    }

    // MARK: Discovery from a blog page

    func testAPageThatLinksItsFeedOverHttpIsOfferedTheHttpsFeed() async throws {
        let page = "https://httpfeedlink.example/2026/12/post.html"
        let feed = "https://httpfeedlink.example/feeds/posts/default"
        SelfLinkStubProtocol.serve(page, Data("""
        <html><head><link rel="alternate" type="application/atom+xml" title="Blog - Atom" href="http://httpfeedlink.example/feeds/posts/default"/></head><body>Post</body></html>
        """.utf8), contentType: "text/html")
        SelfLinkStubProtocol.serve(feed, Data("""
        <?xml version='1.0'?><feed xmlns='http://www.w3.org/2005/Atom'><title>Linked</title>
        <link rel='self' href='http://httpfeedlink.example/feeds/posts/default'/>
        <entry><id>p</id><title>Post</title><link rel='alternate' href='https://httpfeedlink.example/2026/12/post.html'/></entry></feed>
        """.utf8))

        let candidates = try await coordinator(InMemorySessionRepository()).discover(urlString: page)

        XCTAssertEqual(candidates.first?.source.canonicalURL, feed)
        XCTAssertTrue(SelfLinkStubProtocol.asked().contains(feed), "the http alternate is asked for over https")
        XCTAssertTrue(SelfLinkStubProtocol.asked().allSatisfy { $0.hasPrefix("https://") }, "\(SelfLinkStubProtocol.asked())")
    }

    // MARK: A show already stored under http

    func testAShowStoredUnderHttpRefreshesOverHttpsAndFollowingAgainKeepsIt() async throws {
        let httpAddress = "http://www.blogger.com/feeds/3399/posts/default?redirect=false"
        let httpsAddress = "https://www.blogger.com/feeds/3399/posts/default?redirect=false"
        let sourceID = "source-\(digest(httpAddress.lowercased()))"
        let repository = InMemorySessionRepository()
        let created = Date(timeIntervalSince1970: 1_800_000_000)
        try repository.saveFeedSubscription(FeedSubscription(
            id: "subscription-\(sourceID)",
            source: SourceIdentity(id: sourceID, kind: .articleFeed, canonicalURL: httpAddress, host: "www.blogger.com", title: "Old follow"),
            createdAt: created
        ))
        SelfLinkStubProtocol.serve(httpsAddress, bloggerAtom(selfScheme: "http", blogID: "3399"))
        let coordinator = coordinator(repository)

        _ = await coordinator.refreshStale(now: created.addingTimeInterval(86_400), force: true)

        XCTAssertEqual(SelfLinkStubProtocol.asked(), [httpsAddress], "the stored http address is fetched over https")
        XCTAssertEqual(try repository.loadFeedEntries(subscriptionId: "subscription-\(sourceID)").count, 1)

        let again = try await coordinator.followFeed(urlString: httpsAddress)

        XCTAssertEqual(again.id, "subscription-\(sourceID)", "following it again finds the show it already has")
        XCTAssertEqual(try repository.loadFeedSubscriptions().count, 1, "no second show")
        XCTAssertEqual(again.createdAt, created)

        // The follow path itself (a candidate the drawer offers, then Follow) maps to the stored show too.
        let followed = try await coordinator.follow(urlString: httpsAddress)

        XCTAssertEqual(followed.id, "subscription-\(sourceID)")
        XCTAssertEqual(followed.source.canonicalURL, httpAddress, "the stored address stays as it was")
        XCTAssertEqual(followed.createdAt, created, "the follow moment is kept, so New entries stay New")
        XCTAssertEqual(try repository.loadFeedSubscriptions().count, 1, "no second show")
        XCTAssertTrue(SelfLinkStubProtocol.asked().allSatisfy { $0.hasPrefix("https://") })
    }

    // MARK: The rule itself

    func testNeighbouringAddresses() {
        let table: [(String, String)] = [
            ("http://feeds.feedburner.com/Blog", "https://feeds.feedburner.com/Blog"),
            ("HTTP://Feeds.Example/a", "https://Feeds.Example/a"),
            ("http://example.com:80/feed", "https://example.com/feed"),
            ("http://example.com:8080/feed", "https://example.com:8080/feed"),
            ("http://www.blogger.com/feeds/1/posts/default?redirect=false&alt=rss", "https://www.blogger.com/feeds/1/posts/default?redirect=false&alt=rss"),
            ("http://example.com/caf%C3%A9.xml#top", "https://example.com/caf%C3%A9.xml#top"),
            ("https://example.com/feed", "https://example.com/feed"),
            ("ftp://example.com/feed", "ftp://example.com/feed"),
            ("/relative/feed", "/relative/feed"),
            ("", ""),
        ]
        for (raw, expected) in table {
            XCTAssertEqual(FeedHTTPSUpgrade.string(raw), expected, raw)
        }
        XCTAssertEqual(FeedHTTPSUpgrade.httpTwin("https://a.example/f?x=1"), "http://a.example/f?x=1")
        XCTAssertNil(FeedHTTPSUpgrade.httpTwin("http://a.example/f"))
        XCTAssertEqual(OPMLImportPlanner.httpsFeedURL("http://opml.example/feed"), "https://opml.example/feed", "OPML import keeps the same rule")
    }
}

private final class SelfLinkStubProtocol: URLProtocol, @unchecked Sendable {
    private struct Reply {
        var contentType: String
        var body: Data
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var replies: [String: Reply] = [:]
    nonisolated(unsafe) private static var requests: [String] = []

    static func serve(_ url: String, _ body: Data, contentType: String = "application/atom+xml") {
        lock.withLock { replies[url] = Reply(contentType: contentType, body: body) }
    }

    static func reset() {
        lock.withLock { requests = []; replies = [:] }
    }

    static func asked() -> [String] {
        lock.withLock { requests }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL)); return
        }
        let reply = Self.lock.withLock { () -> Reply? in
            Self.requests.append(url.absoluteString)
            return Self.replies[url.absoluteString]
        }
        let response = HTTPURLResponse(url: url, statusCode: reply == nil ? 404 : 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": reply?.contentType ?? "text/plain"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply?.body ?? Data())
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
