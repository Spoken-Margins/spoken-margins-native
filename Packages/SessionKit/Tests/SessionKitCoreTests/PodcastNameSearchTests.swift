import Foundation
import XCTest
@testable import SessionKit

final class PodcastNameSearchTests: XCTestCase {
    private static func body(_ titles: [String]) -> Data {
        let results = titles.enumerated().map { index, title in
            #"{"collectionId":\#(index + 1),"collectionName":"\#(title)","artistName":"Studio","feedUrl":"https://example.com/\#(index + 1).xml"}"#
        }.joined(separator: ",")
        return Data(#"{"resultCount":\#(titles.count),"results":[\#(results)]}"#.utf8)
    }

    private actor Log {
        var terms: [String] = []
        func record(_ url: URL) {
            let term = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "term" }?.value
            terms.append(term ?? "")
        }
    }

    private func searcher(
        pause: Duration = .milliseconds(30),
        log: Log = Log(),
        sleep: (@Sendable (Duration) async throws -> Void)? = nil,
        answer: @escaping @Sendable (String) async throws -> Data
    ) -> PodcastNameSearch {
        let resolver = ITunesSearchSourceResolver { url, _ in
            await log.record(url)
            let term = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "term" }?.value ?? ""
            return (200, try await answer(term))
        }
        if let sleep { return PodcastNameSearch(resolver: resolver, pause: pause, sleep: sleep) }
        return PodcastNameSearch(resolver: resolver, pause: pause)
    }

    func testAMatchingShowComesFirst() async throws {
        let search = searcher { _ in Self.body(["Hard Fork", "Fork Lore"]) }
        let outcome = await search.search("hard fork")
        guard case .results(let found)? = outcome else { return XCTFail("expected results, got \(String(describing: outcome))") }
        let shows = found.shows
        XCTAssertEqual(shows.first?.title, "Hard Fork")
        XCTAssertEqual(shows.first?.feed?.url, "https://example.com/1.xml")
    }

    func testAShowWithNoFeedIsListedWithItsReason() async throws {
        let data = Data(#"{"resultCount":1,"results":[{"collectionId":9,"collectionName":"Exclusive Show","artistName":"Studio"}]}"#.utf8)
        let outcome = await searcher { _ in data }.search("exclusive show")
        guard case .results(let found)? = outcome else { return XCTFail("expected results") }
        let shows = found.shows
        XCTAssertNil(shows.first?.feed)
        XCTAssertEqual(shows.first?.reason, "No public feed: this show is exclusive to another app")
    }

    func testTooShortAQueryIsNotSearched() async {
        let log = Log()
        let search = searcher(log: log) { _ in Self.body(["X"]) }
        let one = await search.search("h")
        let blank = await search.search("   ")
        XCTAssertNil(one)
        XCTAssertNil(blank)
        let terms = await log.terms
        XCTAssertEqual(terms, [])
        XCTAssertFalse(PodcastNameSearch.isSearchable(" a "))
        XCTAssertTrue(PodcastNameSearch.isSearchable("ab"))
    }

    func testTypingOnDuringThePauseSearchesOnlyTheLastQuery() async throws {
        let log = Log()
        let firstPaused = expectation(description: "first query is paused")
        let secondPaused = expectation(description: "second query is paused")
        let gate = PauseGate(first: firstPaused, second: secondPaused)
        let search = searcher(log: log, sleep: { try await gate.sleep($0) }) { term in Self.body([term]) }
        async let first = search.search("hard")
        await fulfillment(of: [firstPaused], timeout: 5)
        async let second = search.search("hard fork")
        await fulfillment(of: [secondPaused], timeout: 5)
        await gate.release()
        let (a, b) = await (first, second)
        XCTAssertNil(a, "the superseded search returns nothing")
        guard case .results(let found)? = b else { return XCTFail("expected results") }
        let shows = found.shows
        XCTAssertEqual(shows.first?.title, "hard fork")
        let terms = await log.terms
        XCTAssertEqual(terms, ["hard fork"], "one request, for the last query")
    }

    func testASlowAnswerForAnOlderQueryIsDropped() async throws {
        let log = Log()
        let search = searcher(pause: .milliseconds(10), log: log) { term in
            if term == "hard" { try await Task.sleep(for: .milliseconds(400)) }
            return Self.body([term])
        }
        async let older = search.search("hard")
        try await Task.sleep(for: .milliseconds(100))   // the request for "hard" is now out
        let newer = await search.search("hard fork")
        let stale = await older
        XCTAssertNil(stale, "the older answer arrived after a newer search and is dropped")
        guard case .results(let found)? = newer else { return XCTFail("expected results") }
        let shows = found.shows
        XCTAssertEqual(shows.first?.title, "hard fork")
    }

    func testAFailureIsReportedInWordsAndTheNextSearchStillWorks() async throws {
        let failing = FlakyAnswer()
        let search = searcher { term in
            if await failing.shouldFail() { throw URLError(.notConnectedToInternet) }
            return Self.body([term])
        }
        let failed = await search.search("hard fork")
        XCTAssertEqual(failed, .failed(PodcastNameSearch.networkFailureMessage))
        let retried = await search.search("hard fork")
        guard case .results(let found)? = retried else { return XCTFail("expected results") }
        let shows = found.shows
        XCTAssertEqual(shows.count, 1)
    }

    func testCancelDropsASearchThatIsWaiting() async throws {
        let log = Log()
        let paused = expectation(description: "query is paused")
        let gate = PauseGate(first: paused)
        let search = searcher(log: log, sleep: { try await gate.sleep($0) }) { term in Self.body([term]) }
        async let waiting = search.search("hard fork")
        await fulfillment(of: [paused], timeout: 5)
        await search.cancel()
        await gate.release()
        let result = await waiting
        XCTAssertNil(result)
        let terms = await log.terms
        XCTAssertEqual(terms, [])
    }

    // MARK: Episodes beside shows (#5449)

    private static func episodeBody(_ titles: [String]) -> Data {
        let results = titles.enumerated().map { index, title in
            #"{"trackId":\#(index + 1),"trackName":"\#(title)","collectionName":"Studio Show","trackViewUrl":"https://podcasts.apple.com/us/podcast/x/id9?i=\#(index + 1)","feedUrl":"https://example.com/feed.xml","episodeGuid":"g\#(index + 1)"}"#
        }.joined(separator: ",")
        return Data(#"{"resultCount":\#(titles.count),"results":[\#(results)]}"#.utf8)
    }

    /// One fetch for both searches, told apart by Apple's `entity` parameter.
    private func bothSearcher(
        pause: Duration = .milliseconds(10),
        shows: @escaping @Sendable (String) async throws -> (Int, Data),
        episodes: @escaping @Sendable (String) async throws -> (Int, Data)
    ) -> PodcastNameSearch {
        let fetch: SourceHTTPFetch = { url, _ in
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let term = items.first { $0.name == "term" }?.value ?? ""
            let answer = items.first { $0.name == "entity" }?.value == "podcastEpisode" ? try await episodes(term) : try await shows(term)
            return (status: answer.0, body: answer.1)
        }
        return PodcastNameSearch(resolver: ITunesSearchSourceResolver(fetch: fetch), episodes: ITunesEpisodeSearch(fetch: fetch), pause: pause)
    }

    func testShowsAndEpisodesArriveTogether() async throws {
        let search = bothSearcher(shows: { _ in (200, Self.body(["Hard Fork"])) }, episodes: { _ in (200, Self.episodeBody(["Hard Fork Jensen"])) })
        guard case .results(let found)? = await search.search("hard fork") else { return XCTFail("expected results") }
        XCTAssertEqual(found.shows.map(\.title), ["Hard Fork"])
        XCTAssertEqual(found.episodes.map(\.title), ["Hard Fork Jensen"])
        XCTAssertTrue(found.showsFirst)
    }

    func testARateLimitedEpisodeSearchLeavesShowsAndSaysNothing() async throws {
        let search = bothSearcher(shows: { _ in (200, Self.body(["Hard Fork"])) }, episodes: { _ in (403, Data()) })
        let outcome = await search.search("hard fork")
        XCTAssertEqual(outcome, .results(PodcastSearchResults(shows: try ITunesSearchSourceResolver.candidates(query: "hard fork", responseBody: Self.body(["Hard Fork"])), episodes: [], showsFirst: true)))
        let garbled = bothSearcher(shows: { _ in (200, Self.body(["Hard Fork"])) }, episodes: { _ in (200, Data("<html>".utf8)) })
        guard case .results(let found)? = await garbled.search("hard fork") else { return XCTFail("bad JSON is not a failure either") }
        XCTAssertEqual(found.shows.count, 1)
        XCTAssertEqual(found.episodes, [])
    }

    func testAFailedShowSearchStillListsEpisodes() async throws {
        let search = bothSearcher(shows: { _ in (500, Data()) }, episodes: { _ in (200, Self.episodeBody(["Hard Fork Jensen"])) })
        guard case .results(let found)? = await search.search("hard fork jensen") else { return XCTFail("expected results") }
        XCTAssertEqual(found.shows, [])
        XCTAssertEqual(found.episodes.map(\.title), ["Hard Fork Jensen"])
        XCTAssertFalse(found.showsFirst)
    }

    func testOnlyBothFailingIsAFailure() async throws {
        let both = bothSearcher(shows: { _ in throw URLError(.notConnectedToInternet) }, episodes: { _ in throw URLError(.notConnectedToInternet) })
        let outcome = await both.search("hard fork")
        XCTAssertEqual(outcome, .failed(PodcastNameSearch.networkFailureMessage))
        let noEpisodes = bothSearcher(shows: { _ in (500, Data()) }, episodes: { _ in (200, Self.episodeBody([])) })
        let failedShows = await noEpisodes.search("hard fork")
        XCTAssertEqual(failedShows, .failed(PodcastNameSearch.networkFailureMessage), "no shows and nothing found says why")
    }

    func testASlowEpisodeAnswerForAnOlderQueryIsDropped() async throws {
        let olderEpisodesOut = expectation(description: "the older query's episode request is out")
        let gate = AnswerGate()
        let search = bothSearcher(
            shows: { term in (200, Self.body([term])) },
            episodes: { term in
                if term == "hard" { olderEpisodesOut.fulfill(); await gate.wait() }
                return (200, Self.episodeBody(["\(term) episode"]))
            })
        async let older = search.search("hard")
        await fulfillment(of: [olderEpisodesOut], timeout: 5)
        let newer = await search.search("hard fork")
        await gate.open()
        let stale = await older
        XCTAssertNil(stale, "the older answer's episodes arrived after a newer search and are dropped")
        guard case .results(let found)? = newer else { return XCTFail("expected results") }
        XCTAssertEqual(found.episodes.map(\.title), ["hard fork episode"])
    }

    private actor AnswerGate {
        private var waiters: [CheckedContinuation<Void, Never>] = []
        private var isOpen = false
        func wait() async {
            guard !isOpen else { return }
            await withCheckedContinuation { waiters.append($0) }
        }
        func open() {
            isOpen = true
            waiters.forEach { $0.resume() }
            waiters.removeAll()
        }
    }

    private actor FlakyAnswer {
        private var calls = 0
        func shouldFail() -> Bool { calls += 1; return calls == 1 }
    }

    /// Establishes that the calls really overlap within the pause, without a wall-clock race.
    private actor PauseGate {
        private let first: XCTestExpectation
        private let second: XCTestExpectation?
        private var waiters: [CheckedContinuation<Void, Error>] = []
        private var released = false

        init(first: XCTestExpectation, second: XCTestExpectation? = nil) {
            self.first = first
            self.second = second
        }

        func sleep(_ duration: Duration) async throws {
            guard !released else { return }
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                waiters.append(continuation)
                if waiters.count == 1 { first.fulfill() }
                if waiters.count == 2 { second?.fulfill() }
            }
        }

        func release() {
            released = true
            let pending = waiters
            waiters.removeAll()
            for waiter in pending { waiter.resume() }
        }
    }
}
