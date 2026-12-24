import Foundation
import SessionKit
import SessionKitFeeds
import XCTest

/// An episode page known only by its schema.org `PodcastEpisode` data (80,000 Hours' WordPress pages, #6800 desk): no
/// player metadata, and its only linked feed is the blog's. Pasting it made an "Article" of its few visible lines.
/// The page here is made up; it has the same shape. Every case runs through both entry points.
final class StructuredEpisodePageTests: XCTestCase {
    private static let audio = "https://media.example-host.fm/abc123/ep261.mp3"
    private static let page = "https://example.org/podcast/episodes/two-bills/"

    private static func html(audio: String = audio, apple: Bool = true, image: String = "", ogImage: String? = nil) -> String {
        """
        <html><head><title>Two bills | Example Podcast</title>
        \(ogImage.map { #"<meta property="og:image" content="\#($0)">"# } ?? "")
        <link rel="alternate" type="application/rss+xml" title="Blog" href="https://example.org/feed/">
        <script type="application/ld+json" class="yoast-schema-graph">{"@context":"https://schema.org","@graph":[
          {"@type":"WebPage","@id":"\(page)"},
          {"@type":"PodcastEpisode","name":"#261 – Two bills","datePublished":"2026-12-18",\(image)
           "partOfSeries":{"@type":"PodcastSeries","name":"Example Podcast"},
           "associatedMedia":{"@type":"AudioObject","contentUrl":"\(audio.replacingOccurrences(of: "/", with: "\\/"))"}}]}
        </script></head><body><p>A short teaser.</p>
        \(apple ? #"<a href="https://podcasts.apple.com/gb/podcast/two-bills/id1245002988?i=1000808719211">Apple</a>"# : "")
        </body></html>
        """
    }

    private func resolve(html: String, lookup: String? = nil) async throws -> [LinkResolutionResult] {
        let blogFeed = #"<?xml version="1.0"?><rss version="2.0"><channel><title>Blog</title><item><title>Other post</title><link>https://example.org/other/</link></item></channel></rss>"#
        let fetch: @Sendable (URL) throws -> Data = { url in
            switch url.host {
            case "itunes.apple.com":
                guard let lookup else { throw URLError(.cannotFindHost) }
                return Data(lookup.utf8)
            case "example.org" where url.path == "/feed/": return Data(blogFeed.utf8)
            case "example.org": return Data(html.utf8)
            default: throw URLError(.cannotFindHost)
            }
        }
        let resolver = PublicPodcastLinkResolver(fetch: fetch, asynchronousFetch: { try fetch($0) })
        let request = LinkResolutionRequest(id: "r", inputURL: Self.page, sourceSurface: "paste",
                                            createdAt: Date(timeIntervalSince1970: 1), declaredAudio: false)
        return [try resolver.resolve(request), try await resolver.resolveAsync(request)]
    }

    private static func lookup(episodeUrl: String) -> String {
        #"{"results":[{"wrapperType":"track","kind":"podcast","collectionName":"Example Podcast"},"#
            + ##"{"wrapperType":"podcastEpisode","kind":"podcast-episode","trackId":1000808719211,"trackName":"#261 – Two bills","##
            + #""collectionName":"Example Podcast","episodeUrl":"\#(episodeUrl)"}]}"#
    }

    func testThePagesOwnAudioMakesAnEpisodeNotAnArticle() async throws {
        for result in try await resolve(html: Self.html(apple: false)) {
            XCTAssertEqual(result.status, .playable)
            XCTAssertEqual(result.selectedCandidate?.audioURL, Self.audio)
            XCTAssertEqual(result.selectedCandidate?.title, "#261 – Two bills")
            XCTAssertEqual(result.selectedCandidate?.showTitle, "Example Podcast")
        }
    }

    /// #6025, audit on fdbdf0c: the page names a picture, so the episode is recorded with it; with none the audio row
    /// draws the tile, since a site icon never stands in for audio.
    func testThePagesPictureIsTheEpisodesPicture() async throws {
        let cases: [(image: String, og: String?, expected: String?, why: String)] = [
            (#""image":{"@type":"ImageObject","url":"https://cdn.example.org/ep261.jpg"},"#, "https://example.org/og.jpg",
             "https://cdn.example.org/ep261.jpg", "the episode's own image wins"),
            (#""image":"/wp-content/ep261.png","#, nil, "https://example.org/wp-content/ep261.png", "a relative image, resolved"),
            (#""image":["https://cdn.example.org/a.jpg","https://cdn.example.org/b.jpg"],"#, nil,
             "https://cdn.example.org/a.jpg", "the first of a list"),
            ("", "https://example.org/og.jpg", "https://example.org/og.jpg", "no image: the page's og:image"),
            (#""image":"http://insecure.example.org/a.jpg","#, nil, nil, "only https pictures are kept"),
            ("", nil, nil, "no picture named"),
        ]
        for row in cases {
            for result in try await resolve(html: Self.html(apple: false, image: row.image, ogImage: row.og)) {
                XCTAssertEqual(result.selectedCandidate?.sourceLink.provider, "episode_page", row.why)
                XCTAssertEqual(result.selectedCandidate?.itemImageURL, row.expected, row.why)
            }
        }
    }

    func testTheApplePathIsKeptOnlyForTheSameFile() async throws {
        for result in try await resolve(html: Self.html(), lookup: Self.lookup(episodeUrl: Self.audio)) {
            XCTAssertEqual(result.status, .playable)
            XCTAssertEqual(result.selectedCandidate?.sourceLink.provider, "apple_podcasts")
            XCTAssertEqual(result.selectedCandidate?.audioURL, Self.audio)
        }
        for result in try await resolve(html: Self.html(), lookup: Self.lookup(episodeUrl: "https://other.example/another.mp3")) {
            XCTAssertEqual(result.selectedCandidate?.sourceLink.provider, "episode_page", "another file is never taken for this page")
            XCTAssertEqual(result.selectedCandidate?.audioURL, Self.audio)
        }
        for result in try await resolve(html: Self.html()) {
            XCTAssertEqual(result.selectedCandidate?.audioURL, Self.audio, "Apple unreachable: the page's own file")
        }
    }

    func testNeighbouringPageShapes() {
        let url = URL(string: Self.page)!
        XCTAssertNil(StructuredEpisode(html: "<html><body>Just an article</body></html>", pageURL: url))
        XCTAssertNil(StructuredEpisode(html: #"<script type="application/ld+json">{"@type":"Article","name":"x"}</script>"#, pageURL: url))
        XCTAssertNil(StructuredEpisode(html: #"<script type="application/ld+json">{"@type":"PodcastEpisode","name":"no audio"}</script>"#, pageURL: url))
        XCTAssertNil(StructuredEpisode(html: #"<script type="application/ld+json">{not json</script>"#, pageURL: url))
        let typeList = StructuredEpisode(html: #"<SCRIPT TYPE='application/ld+json'>[{"@type":["PodcastEpisode","CreativeWork"],"name":" Ep ","audio":{"contentUrl":"/a.mp3"}}]</SCRIPT>"#, pageURL: url)
        XCTAssertEqual(typeList?.audioURL, "https://example.org/a.mp3")
        XCTAssertEqual(typeList?.title, "Ep")
        XCTAssertNil(StructuredEpisode(html: #"<script type="application/ld+json">{"@type":"PodcastEpisode","audio":"javascript:alert(1)"}</script>"#, pageURL: url))
    }
}
