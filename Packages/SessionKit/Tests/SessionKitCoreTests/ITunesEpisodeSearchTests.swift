import Foundation
import XCTest
@testable import SessionKit
import SessionKitTestInputs

/// #5449: the drawer's search finds episodes as well as shows. The fixture is Apple's real answer to
/// `search?term=hard fork jensen huang&entity=podcastEpisode&limit=15` on 2026-11-30, trimmed to seven results (one more
/// Hard Fork episode from the "hard fork" answer) with `description` dropped.
final class ITunesEpisodeSearchTests: XCTestCase {
    private static let fixture = TestInputs.packageURL("Tests/SessionKitCoreTests/Fixtures/itunes-episode-search.json")
    private static let jensenEpisode = 1000803695211
    private static let mathsEpisode = 1000804370450

    private func fixtureBody() throws -> Data { try Data(contentsOf: Self.fixture) }

    // MARK: 1. Decoding

    func testTheRecordedAnswerDecodesWithTitlesShowsDatesLengthsAndLinks() throws {
        let results = try ITunesEpisodeSearch.results(query: "hard fork jensen huang", responseBody: fixtureBody())
        XCTAssertEqual(results.count, 7)
        let jensen = try XCTUnwrap(results.first { $0.trackId == Self.jensenEpisode })
        XCTAssertEqual(jensen.title, "Trump's Mission to Get Jensen Huang Back at Nvidia")
        XCTAssertEqual(jensen.showName, "Hard Fork")
        XCTAssertEqual(jensen.durationMs, 1_608_000)
        XCTAssertEqual(jensen.episodeGUID, "08090338-7e87-4299-bb2f-48c0c3571314")
        XCTAssertEqual(jensen.link, "https://podcasts.apple.com/us/podcast/trumps-mission-to-get-jensen-huang-back-at-nvidia/id1528594034?i=1000803695211&uo=4")
        XCTAssertEqual(jensen.feedURL, "https://feeds.simplecast.com/6HKOhNgS")
        XCTAssertNotNil(jensen.episodeURL)
        XCTAssertTrue(jensen.artworkURL?.hasPrefix("https://") == true)
        XCTAssertEqual(jensen.releaseDate, ISO8601DateFormatter().date(from: "2026-11-24T01:10:04Z"))
        XCTAssertEqual(jensen.detailLine(locale: Locale(identifier: "en_US"), timeZone: TimeZone(identifier: "UTC")!),
                       "Hard Fork · Nov 24, 2026 · 27 min")
    }

    func testTheSearchAddressAsksForEpisodes() {
        let url = ITunesEpisodeSearch { _, _ in (200, Data()) }.searchURL(for: "  hard fork ")
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(url.host, "itunes.apple.com")
        XCTAssertEqual(items.first { $0.name == "entity" }?.value, "podcastEpisode")
        XCTAssertEqual(items.first { $0.name == "term" }?.value, "hard fork")
        XCTAssertEqual(items.first { $0.name == "limit" }?.value, "15")
    }

    // MARK: 2. Ranking and section order

    func testTheEpisodeWhoseTitleAndShowHoldEveryWordComesFirst() throws {
        let results = try ITunesEpisodeSearch.results(query: "hard fork jensen huang", responseBody: fixtureBody())
        XCTAssertEqual(results.first?.trackId, Self.jensenEpisode)
        XCTAssertEqual(results.first?.tier, 0)
        // Titles with "Jensen Huang" (two of four words) next, in Apple's order, "Jensen Huang's" among them
        // since #5880; then the rest, in Apple's order. The web's test on this fixture expects the same tiers.
        XCTAssertEqual(results.map(\.tier), [0, 1, 1, 1, 1, 1, 2])
        XCTAssertEqual(results.last?.trackId, Self.mathsEpisode, "a Hard Fork episode about something else is in the last tier")
    }

    func testAShowNameSearchPutsTheShowsEpisodesFirst() throws {
        let results = try ITunesEpisodeSearch.results(query: "hard fork", responseBody: fixtureBody())
        XCTAssertEqual(results.prefix(2).map(\.trackId), [Self.jensenEpisode, Self.mathsEpisode])
        XCTAssertEqual(results.prefix(2).map(\.tier), [0, 0])
    }

    func testShowsComeFirstOnlyWhenTheBestShowMatchesWell() throws {
        let hardFork = Data(#"{"results":[{"collectionId":1528594034,"collectionName":"Hard Fork","artistName":"The New York Times","feedUrl":"https://feeds.simplecast.com/6HKOhNgS"},{"collectionId":2,"collectionName":"TraderMerlin","artistName":"Merlin"}]}"#.utf8)
        XCTAssertEqual(try ITunesSearchSourceResolver.rankedCandidates(query: "hard fork", responseBody: hardFork).topTier, 0)
        XCTAssertTrue(PodcastNameSearch.showsFirst(topTier: 0))
        let long = try ITunesSearchSourceResolver.rankedCandidates(query: "hard fork jensen huang", responseBody: hardFork)
        XCTAssertEqual(long.topTier, 2)
        XCTAssertEqual(long.candidates.first?.title, "Hard Fork", "the show list itself is unchanged")
        XCTAssertFalse(PodcastNameSearch.showsFirst(topTier: 2))
        XCTAssertTrue(PodcastNameSearch.showsFirst(topTier: 1))
        XCTAssertFalse(PodcastNameSearch.showsFirst(topTier: nil))
        XCTAssertEqual(try ITunesSearchSourceResolver.candidates(query: "hard fork", responseBody: hardFork),
                       try ITunesSearchSourceResolver.rankedCandidates(query: "hard fork", responseBody: hardFork).candidates)
    }

    // MARK: 4. Keep and drop

    private static var base: [String: Any] { [
        "trackId": 1, "trackName": "Episode One", "collectionName": "The Show",
        "trackViewUrl": "https://podcasts.apple.com/us/podcast/episode-one/id123?i=1000001&uo=4",
        "feedUrl": "https://example.com/feed.xml", "episodeUrl": "https://example.com/one.mp3",
        "episodeGuid": "guid-1", "releaseDate": "2025-11-14T10:00:00Z", "trackTimeMillis": 3_900_000,
    ] }

    private func results(_ rows: [[String: Any]], query: String = "episode") throws -> [EpisodeSearchResult] {
        let body = try JSONSerialization.data(withJSONObject: ["resultCount": rows.count, "results": rows])
        return try ITunesEpisodeSearch.results(query: query, responseBody: body)
    }

    private func row(_ changes: [String: Any?]) -> [String: Any] {
        var row = Self.base
        for (key, value) in changes { row[key] = value }
        return row
    }

    func testOnlyEpisodesTheLinkPathCanAddAreKept() throws {
        let cases: [(String, [String: Any?], Bool)] = [
            ("a feed and no audio address", ["episodeUrl": nil], true),
            ("an audio address and no feed", ["feedUrl": nil], true),
            ("neither a feed nor an audio address", ["feedUrl": nil, "episodeUrl": nil], false),
            ("an audio address that isn't http", ["feedUrl": nil, "episodeUrl": "ftp://example.com/one.mp3"], false),
            ("no Apple page", ["trackViewUrl": nil], false),
            ("an Apple page without the episode", ["trackViewUrl": "https://podcasts.apple.com/us/podcast/episode-one/id123"], false),
            ("an Apple page without the show", ["trackViewUrl": "https://podcasts.apple.com/us/podcast/episode-one?i=1000001"], false),
            ("another site's page", ["trackViewUrl": "https://example.com/podcast/id123?i=1000001"], false),
            ("no title", ["trackName": "  "], false),
            ("no track id", ["trackId": nil], false),
        ]
        for (name, changes, kept) in cases {
            XCTAssertEqual(try results([row(changes)]).count, kept ? 1 : 0, name)
        }
    }

    func testDuplicatesAreKeptOnceTheFirstInApplesOrder() throws {
        let twiceById = try results([row(["trackName": "First"]), row(["trackName": "Second", "episodeGuid": "guid-2"])])
        XCTAssertEqual(twiceById.map(\.title), ["First"])
        let twiceByEpisode = try results([row(["trackName": "First"]), row(["trackId": 2, "trackName": "Second"])])
        XCTAssertEqual(twiceByEpisode.map(\.title), ["First"], "the same GUID in the same feed under two track ids")
        let sameGuidOtherFeed = try results([row([:]), row(["trackId": 2, "feedUrl": "https://other.example/feed.xml"])])
        XCTAssertEqual(sameGuidOtherFeed.count, 2, "a GUID alone can repeat across shows")
    }

    func testAnEmptyAnswerIsEmptyNotAFailure() throws {
        XCTAssertEqual(try results([]), [])
        XCTAssertThrowsError(try ITunesEpisodeSearch.results(query: "x", responseBody: Data("<html>".utf8)))
    }

    func testCurlyQuotesAndAccentsRankLikeTheirPlainSpellings() throws {
        // A possessive folds to the bare word (#5880), so the plain spelling is "jensen".
        let plain = try results([row(["trackName": "Jensen's Comeback Café"])], query: "jensen comeback cafe")
        let curly = try results([row(["trackName": "Jensen’s Comeback Cafe"])], query: "Jensen's comeback café")
        XCTAssertEqual(plain.first?.tier, 0)
        XCTAssertEqual(curly.first?.tier, 0)
    }

    func testLengthsAndDatesAreWrittenOrLeftOut() throws {
        let lengths: [(Int?, String?)] = [(nil, nil), (0, nil), (30_000, "1 min"), (2_880_000, "48 min"),
                                          (3_570_000, "1 hr"), (3_600_000, "1 hr"), (3_900_000, "1 hr 5 min")]
        for (ms, text) in lengths {
            XCTAssertEqual(try results([row(["trackTimeMillis": ms])]).first?.lengthText, text, "\(String(describing: ms))")
        }
        let us = Locale(identifier: "en_US"), utc = TimeZone(identifier: "UTC")!
        XCTAssertEqual(try results([row(["releaseDate": "2025-11-14T10:00:00.123Z"])]).first?.dateText(locale: us, timeZone: utc), "Nov 14, 2025")
        let undated = try XCTUnwrap(results([row(["releaseDate": "last Tuesday"])]).first)
        XCTAssertNil(undated.releaseDate)
        XCTAssertEqual(undated.detailLine(locale: us, timeZone: utc), "The Show · 1 hr 5 min")
        let bare = try XCTUnwrap(results([row(["releaseDate": nil, "trackTimeMillis": nil, "collectionName": nil])]).first)
        XCTAssertEqual(bare.detailLine(locale: us, timeZone: utc), "")
    }

    // MARK: Sections

    private func show(_ n: Int) -> SourceCandidate {
        SourceCandidate(id: "s\(n)", kind: .podcastFeed, contentKind: .podcast, title: "Show \(n)", author: nil, artworkURL: nil,
                        websiteURL: nil, feed: SourceCandidateFeed(url: "https://example.com/\(n).xml"), confidence: .possible,
                        score: 0, reason: "", resolverId: "test", externalIds: nil)
    }

    private func episode(_ n: Int) -> EpisodeSearchResult {
        EpisodeSearchResult(trackId: n, title: "Episode \(n)", link: "https://podcasts.apple.com/us/podcast/x/id1?i=\(n)")
    }

    func testBothSectionsAreCappedAndCanBeExpanded() {
        let results = PodcastSearchResults(shows: (1...4).map(show), episodes: (1...9).map(episode), showsFirst: true)
        let sections = PodcastSearchSections.sections(results, expanded: [])
        XCTAssertEqual(sections.map(\.kind), [.shows, .episodes])
        XCTAssertEqual(sections.map(\.header), ["Shows", "Episodes"])
        XCTAssertEqual(sections[0].shows.count, 3)
        XCTAssertEqual(sections[0].showAllTitle, "Show all 4 shows")
        XCTAssertEqual(sections[1].episodes.count, 5)
        XCTAssertEqual(sections[1].showAllTitle, "Show all 9 episodes")
        let expanded = PodcastSearchSections.sections(results, expanded: [.episodes])
        XCTAssertEqual(expanded[1].episodes.count, 9)
        XCTAssertNil(expanded[1].showAllTitle)
        XCTAssertEqual(expanded[0].shows.count, 3, "only the expanded section grows")
    }

    func testASectionAloneShowsEverythingAndAnEmptyOneIsLeftOut() {
        let showsOnly = PodcastSearchSections.sections(PodcastSearchResults(shows: (1...15).map(show)), expanded: [])
        XCTAssertEqual(showsOnly.map(\.kind), [.shows])
        XCTAssertEqual(showsOnly[0].shows.count, 15, "a show search with no episode matches looks as it did")
        XCTAssertNil(showsOnly[0].showAllTitle)
        let episodesOnly = PodcastSearchSections.sections(
            PodcastSearchResults(shows: [], episodes: (1...8).map(episode), showsFirst: false), expanded: [])
        XCTAssertEqual(episodesOnly.map(\.kind), [.episodes])
        XCTAssertEqual(episodesOnly[0].episodes.count, 8)
        XCTAssertEqual(PodcastSearchSections.sections(PodcastSearchResults(shows: []), expanded: []), [])
    }

    func testEpisodesComeFirstWhenTheyMatchedBetter() {
        let results = PodcastSearchResults(shows: [show(1)], episodes: [episode(1)], showsFirst: false)
        XCTAssertEqual(PodcastSearchSections.sections(results, expanded: []).map(\.kind), [.episodes, .shows])
        let atCap = PodcastSearchResults(shows: (1...3).map(show), episodes: (1...5).map(episode), showsFirst: true)
        XCTAssertEqual(PodcastSearchSections.sections(atCap, expanded: []).map(\.showAllTitle), [nil, nil], "no Show all at the cap")
    }
}
