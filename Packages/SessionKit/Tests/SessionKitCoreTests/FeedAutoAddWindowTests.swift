import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import SessionKit
@testable import SessionKitFeeds

/// #6441: a refresh keeps a feed's 25 newest entries. When that window moves for a reason other than new episodes
/// (here: dates the parser could not read before #6441 become readable), the old episodes that move into it are not
/// new, and "Add every new item" must not add them all at once.
final class FeedAutoAddWindowTests: XCTestCase {
    override func setUp() {
        super.setUp()
        LongFeedURLProtocol.datesReadable = false
        LongFeedURLProtocol.extraEpisode = nil
    }

    private func coordinator(_ repository: InMemorySessionRepository) -> FollowedSourceCoordinator {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LongFeedURLProtocol.self]
        return FollowedSourceCoordinator(repository: repository, session: URLSession(configuration: configuration), signals: nil)
    }

    func testAnOldestFirstFeedWhoseDatesBecomeReadableAddsNoBackCatalogue() async throws {
        let repository = InMemorySessionRepository()
        let coordinator = coordinator(repository)
        // 199 episodes, oldest first, dated in 2025, with dates the parser can't read: the kept 25 are the first 25.
        let subscription = try await coordinator.follow(urlString: "https://longfeed.example/feed.xml")
        try await coordinator.setNewItemPolicy(subscriptionId: subscription.id, policy: .addEveryNewItem)
        let first = await coordinator.refreshStale(force: true)
        XCTAssertEqual(first, [])

        // The same 199 episodes, now with readable dates: the kept 25 become the newest 25.
        LongFeedURLProtocol.datesReadable = true
        let swapped = await coordinator.refreshStale(force: true)
        XCTAssertEqual(swapped.map(\.title), [], "old episodes that only moved into the window are not new")

        // A real new episode is still added.
        LongFeedURLProtocol.extraEpisode = Date().addingTimeInterval(3_600)
        let added = await coordinator.refreshStale(force: true)
        XCTAssertEqual(added.map(\.title), ["Episode 200"])
    }

    // MARK: The rule

    private func entry(_ id: String, published: Date?) -> FeedEntry {
        FeedEntry(id: id, subscriptionId: "s", canonicalURL: "https://e.example/\(id)", title: id, publishedAt: published)
    }

    func testTheRuleAppliesOnlyWhenTheFeedHasMoreItemsThanItKeeps() {
        let followed = Date(timeIntervalSince1970: 1_800_000_000)
        let subscription = FeedSubscription(
            id: "s", source: SourceIdentity(id: "src", kind: .podcastFeed, canonicalURL: "https://e.example/feed", host: "e.example", title: "S"),
            lastRefreshAt: followed.addingTimeInterval(30 * 86_400), createdAt: followed
        )
        let entries = [
            entry("before-follow", published: followed.addingTimeInterval(-86_400)),
            entry("long-before-last-refresh", published: followed.addingTimeInterval(10 * 86_400)),
            entry("a-day-before-last-refresh", published: followed.addingTimeInterval(29 * 86_400)), // late listing: kept
            entry("after-last-refresh", published: followed.addingTimeInterval(31 * 86_400)),
            entry("undated", published: nil), // can't be placed: kept, as New keeps it
        ]
        XCTAssertEqual(FeedAutoAddWindow.entriesToAdd(entries, subscription: subscription, feedItemCount: 30, keptLimit: 25).map(\.id),
                       ["a-day-before-last-refresh", "after-last-refresh", "undated"])
        XCTAssertEqual(FeedAutoAddWindow.entriesToAdd(entries, subscription: subscription, feedItemCount: 25, keptLimit: 25).map(\.id),
                       entries.map(\.id), "a feed that fits the window keeps every unknown entry, as before")
    }
}

/// An RSS feed of 199 episodes, oldest first, plus an optional newer one at the end (the parser keeps 200 items).
private final class LongFeedURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var datesReadable = false
    nonisolated(unsafe) static var extraEpisode: Date?

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "longfeed.example" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    private static func rfc822(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "America/New_York")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss"
        // Written with a US zone name, as many feeds do; only the #6441 parser reads it.
        return formatter.string(from: date) + " EST"
    }

    override func startLoading() {
        let start = Date(timeIntervalSince1970: 1_735_740_000) // 2025-01-01
        var dated = (1...199).map { ($0, start.addingTimeInterval(Double($0) * 86_400)) }
        if let extra = Self.extraEpisode { dated.append((200, extra)) }
        let items = dated.map { n, date in
            let written = Self.datesReadable || n == 200 ? Self.rfc822(date) : "sometime in episode \(n)"
            return "<item><title>Episode \(n)</title><link>https://longfeed.example/episodes/\(n)</link><guid>ep-\(n)</guid><pubDate>\(written)</pubDate><enclosure url=\"https://longfeed.example/\(n).mp3\" type=\"audio/mpeg\"/></item>"
        }.joined()
        let data = Data("<rss version=\"2.0\"><channel><title>Long Show</title>\(items)</channel></rss>".utf8)
        guard let url = request.url, let response = HTTPURLResponse(
            url: url, statusCode: 200, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/rss+xml", "Content-Length": "\(data.count)"]
        ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse)); return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
