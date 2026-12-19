import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import SessionKit
@testable import SessionKitFeeds

/// #6441: a refresh keeps a feed's 25 newest entries. When that window moves because dates the parser could not read
/// before #6441 become readable, the old episodes that move into it are not new, and "Add every new item" must not add
/// them all at once. Every other refresh adds every unknown episode, whatever its date, as before.
final class FeedAutoAddWindowTests: XCTestCase {
    override func setUp() {
        super.setUp()
        LongFeedURLProtocol.datesReadable = false
        LongFeedURLProtocol.extraEpisode = nil
        LongFeedURLProtocol.episodeCount = 199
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

    /// #6464: the parser now keeps an oldest-first feed's newest 200 entries instead of its first 200. A feed of 250
    /// episodes kept episodes 176-200 before; the first refresh after the fix keeps 226-250, all unknown and all old.
    /// None is added; a real new episode after that is.
    func testAnOldestFirstFeedOverTheLimitAddsNoBackCatalogueWhenTheWindowMoves() async throws {
        let repository = InMemorySessionRepository()
        let coordinator = coordinator(repository)
        LongFeedURLProtocol.datesReadable = true
        // What the old parser stored for 250 episodes: the newest 25 of the first 200 (176-200).
        LongFeedURLProtocol.episodeCount = 200
        let subscription = try await coordinator.follow(urlString: "https://longfeed.example/feed.xml")
        try await coordinator.setNewItemPolicy(subscriptionId: subscription.id, policy: .addEveryNewItem)
        _ = await coordinator.refreshStale(force: true)

        LongFeedURLProtocol.episodeCount = 250
        let moved = await coordinator.refreshStale(force: true)
        XCTAssertEqual(moved.map(\.title), [], "old episodes that only moved into the window are not new")
        let shown = try repository.loadFeedEntries(subscriptionId: subscription.id).map(\.title)
        XCTAssertTrue(shown.contains("Episode 250"), "the newest episode is in Following")

        LongFeedURLProtocol.extraEpisode = Date().addingTimeInterval(3_600)
        let added = await coordinator.refreshStale(force: true)
        XCTAssertEqual(added.map(\.title), ["Episode 251"], "a new episode at the end of a long oldest-first feed is added")
    }

    /// A long feed whose dates always read: an episode that arrives with an old date (a premium feed a week late, an
    /// archive re-release, a show dated by recording day) is added like any new episode, as on `main`.
    func testALateDatedNewEpisodeOnALongFeedIsStillAdded() async throws {
        let repository = InMemorySessionRepository()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [WeeklyFeedURLProtocol.self]
        let coordinator = FollowedSourceCoordinator(repository: repository, session: URLSession(configuration: configuration), signals: nil)
        WeeklyFeedURLProtocol.extras = []
        let subscription = try await coordinator.follow(urlString: "https://weekly.example/feed.xml")
        try await coordinator.setNewItemPolicy(subscriptionId: subscription.id, policy: .addEveryNewItem)
        _ = await coordinator.refreshStale(force: true)

        let day: TimeInterval = 86_400
        for (n, age) in [(101, 7 * day), (102, 30 * day), (103, 3 * 365 * day)] {
            WeeklyFeedURLProtocol.extras.append((n, Date().addingTimeInterval(-age)))
            let added = await coordinator.refreshStale(force: true)
            XCTAssertEqual(added.map(\.title), ["Episode \(n)"], "dated \(Int(age / day)) days ago")
        }
    }

    // MARK: The rule

    private func entry(_ id: String, published: Date?) -> FeedEntry {
        FeedEntry(id: id, subscriptionId: "s", canonicalURL: "https://e.example/\(id)", title: id, publishedAt: published)
    }

    func testDatesBecameReadableOnlyWhenAStoredUndatedEntryNowHasADate() {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let rows: [(String, [FeedEntry], [String: Date], Bool)] = [
            ("stored undated, now dated", [entry("a", published: nil)], ["a": date], true),
            ("stored undated, still undated", [entry("a", published: nil)], [:], false),
            ("stored dated, now dated", [entry("a", published: date)], ["a": date], false),
            ("stored undated, gone from the feed", [entry("a", published: nil)], ["b": date], false),
            ("nothing stored", [], ["a": date], false),
        ]
        for (label, previous, parsed, expected) in rows {
            XCTAssertEqual(FeedAutoAddWindow.datesBecameReadable(previous: previous, parsedPublishedAt: parsed), expected, label)
        }
    }

    func testOnlyADateChangeRefreshDropsEntriesBeforeTheCutoff() {
        let followed = Date(timeIntervalSince1970: 1_800_000_000)
        let subscription = FeedSubscription(
            id: "s", source: SourceIdentity(id: "src", kind: .podcastFeed, canonicalURL: "https://e.example/feed", host: "e.example", title: "S"),
            lastRefreshAt: followed.addingTimeInterval(30 * 86_400), createdAt: followed
        )
        let entries = [
            entry("before-follow", published: followed.addingTimeInterval(-86_400)),
            entry("long-before-last-refresh", published: followed.addingTimeInterval(10 * 86_400)),
            entry("a-day-before-last-refresh", published: followed.addingTimeInterval(29 * 86_400)),
            entry("after-last-refresh", published: followed.addingTimeInterval(31 * 86_400)),
            entry("undated", published: nil),
        ]
        XCTAssertEqual(FeedAutoAddWindow.entriesToAdd(entries, subscription: subscription, datesBecameReadable: false).map(\.id),
                       entries.map(\.id), "an ordinary refresh adds every unknown entry, whatever its date, as on main")
        XCTAssertEqual(FeedAutoAddWindow.entriesToAdd(entries, subscription: subscription, datesBecameReadable: true).map(\.id),
                       ["a-day-before-last-refresh", "after-last-refresh", "undated"])
        // #6464: only the entries the parser kept over earlier ones are held to the cutoff on an ordinary refresh.
        let keptOver: Set<String> = ["before-follow", "after-last-refresh", "undated"]
        XCTAssertEqual(
            FeedAutoAddWindow.entriesToAdd(entries, subscription: subscription, datesBecameReadable: false, keptOverFileOrder: keptOver).map(\.id),
            ["long-before-last-refresh", "a-day-before-last-refresh", "after-last-refresh", "undated"]
        )
    }
}

/// A long feed (30 episodes from 2021, dates always readable) plus the episodes a test appends.
private final class WeeklyFeedURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var extras: [(Int, Date)] = []

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "weekly.example" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let start = Date(timeIntervalSince1970: 1_609_459_200) // 2021-01-01
        let dated = (1...30).map { ($0, start.addingTimeInterval(Double($0) * 7 * 86_400)) } + Self.extras
        let items = dated.map { n, date in
            "<item><title>Episode \(n)</title><link>https://weekly.example/episodes/\(n)</link><guid>wk-\(n)</guid><pubDate>\(FeedDateFormat.rfc822GMT(date))</pubDate><enclosure url=\"https://weekly.example/\(n).mp3\" type=\"audio/mpeg\"/></item>"
        }.joined()
        let data = Data("<rss version=\"2.0\"><channel><title>Weekly Show</title>\(items)</channel></rss>".utf8)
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

private enum FeedDateFormat {
    static func rfc822GMT(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        return formatter.string(from: date)
    }
}

/// An RSS feed of 199 episodes (or `episodeCount`), oldest first, plus an optional newer one at the end (the parser keeps 200 items).
private final class LongFeedURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var datesReadable = false
    nonisolated(unsafe) static var extraEpisode: Date?
    nonisolated(unsafe) static var episodeCount = 199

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
        let count = Self.episodeCount
        var dated = (1...count).map { ($0, start.addingTimeInterval(Double($0) * 86_400)) }
        if let extra = Self.extraEpisode { dated.append((count + 1, extra)) }
        let items = dated.map { n, date in
            let written = Self.datesReadable || n == count + 1 ? Self.rfc822(date) : "sometime in episode \(n)"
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
