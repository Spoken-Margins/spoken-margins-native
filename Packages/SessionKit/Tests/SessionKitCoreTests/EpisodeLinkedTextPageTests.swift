import Foundation
import XCTest
@testable import SessionKit

/// #5712: which pages might hold an episode's words.
final class EpisodeLinkedTextPageTests: XCTestCase {
    /// ForeCast's description of the narration the owner was listening to, as the feed writes it (2026-12-02).
    static let forecastDescription = """
    <p>This is a narration of  <a href="https://www.forethought.org/research/ai-enabled-coups-how-a-small-group-could-use-ai-to-seize-power">‘AI-Enabled Coups: How a Small Group Could Use AI to Seize Power’</a>  by Tom Davidson, Lukas Finnveden, and Rose Hadshar; published  16th April 2025. </p><p>Narration by Perrin Walker ( <a href="https://x.com/perrinjwalker">@perrinjwalker</a> ).</p>
    """

    func testANarrationKeepsItsArticleAndDropsTheNarratorsSocialLink() {
        let links = EpisodeLinkedTextPage.links(inDescriptionHTML: Self.forecastDescription)
        XCTAssertEqual(links, [
            "https://www.forethought.org/research/ai-enabled-coups-how-a-small-group-could-use-ai-to-seize-power",
            "https://x.com/perrinjwalker",
        ])
        XCTAssertEqual(EpisodeLinkedTextPage.candidates(links: links).map(\.absoluteString), [
            "https://www.forethought.org/research/ai-enabled-coups-how-a-small-group-could-use-ai-to-seize-power",
        ])
    }

    func testAPostAddedByItsOwnAddressIsItsOwnText() {
        var item = Item(id: "dw", title: "Anthropic & OpenAI should release their secret internal models", mediaType: "audio", text: nil, externalReference: nil, status: "ready")
        item.externalReference = "https://www.dwarkesh.com/p/no-internal-external-gap"
        XCTAssertEqual(EpisodeLinkedTextPage.candidates(for: item).map(\.absoluteString),
                       ["https://www.dwarkesh.com/p/no-internal-external-gap"])
    }

    func testTheEpisodePageComesFirstThenTheDescriptionsLinks() {
        let links = EpisodeLinkedTextPage.episodeLinks(
            pageLink: " https://example.substack.com/p/episode-12 ",
            descriptionHTML: #"<a href='https://example.substack.com/p/episode-12'>same</a> <a href="https://blog.example.org/post?a=1&amp;b=2">notes</a>"#
        )
        XCTAssertEqual(links, ["https://example.substack.com/p/episode-12", "https://blog.example.org/post?a=1&b=2"])
        XCTAssertNil(EpisodeLinkedTextPage.episodeLinks(pageLink: nil, descriptionHTML: "<p>No links here.</p>"))
        XCTAssertNil(EpisodeLinkedTextPage.episodeLinks(pageLink: "", descriptionHTML: nil))
    }

    /// Neighbouring inputs: directories, players, social sites, audio, feeds, home pages, http, lookalikes, repeats.
    func testOnlyPagesThatCouldHoldTextAreProposed() {
        let rows: [(String, Bool)] = [
            ("https://www.forethought.org/research/some-article", true),
            ("https://blog.example.org/2025/04/transcript", true),
            ("https://open.spotify.com/episode/abc", false),
            ("https://podcasts.apple.com/us/podcast/forecast/id1", false),
            ("https://www.youtube.com/watch?v=abc", false),
            ("https://youtu.be/abc", false),
            ("https://twitter.com/someone", false),
            ("https://docs.google.com/document/d/abc/edit", false),
            ("https://www.patreon.com/show", false),
            ("https://pinecast.com/listen/abc.mp3", false),
            ("https://cdn.example.org/audio/episode.mp3", false),
            ("https://example.org/feed", false),
            ("https://example.org/", false),
            ("https://example.org", false),
            ("http://example.org/insecure-article", false),
            ("https://notspotify.com/article", true),
            ("https://spotify.com.evil.example/article", true),
            ("https://user@example.org/article", false),
            ("mailto:host@example.org", false),
        ]
        for (raw, expected) in rows {
            XCTAssertEqual(EpisodeLinkedTextPage.candidates(links: [raw]).isEmpty, !expected, raw)
        }
    }

    func testRepeatsAndTheCandidateLimit() {
        let links = [
            "https://example.org/a", "https://www.example.org/a/", "https://example.org/a?utm_source=rss",
            "https://example.org/b", "https://example.org/c", "https://example.org/d",
        ]
        XCTAssertEqual(EpisodeLinkedTextPage.candidates(links: links).map(\.path), ["/a", "/b", "/c"])
    }

    func testAFollowedEpisodeKeepsItsLinks() {
        let entry = FeedEntry(
            id: "e1", subscriptionId: "s1", canonicalURL: "https://example.substack.com/p/episode-12",
            audioURL: "https://cdn.example.org/e12.mp3", title: "Episode 12",
            summary: #"<p>Transcript: <a href="https://example.org/transcripts/12">here</a></p>"#
        )
        var item = Item(id: "i1", title: "Episode 12", mediaType: "audio", text: nil, externalReference: nil, status: "ready")
        entry.fillEpisodeIdentity(of: &item, showTitle: "Show")
        XCTAssertEqual(item.episodeLinks, ["https://example.substack.com/p/episode-12", "https://example.org/transcripts/12"])

        // An episode with no link of its own carries its audio address as its link (#179): that isn't a page.
        let audioOnly = FeedEntry(id: "e2", subscriptionId: "s1", canonicalURL: "https://cdn.example.org/e13.mp3",
                                  audioURL: "https://cdn.example.org/e13.mp3", title: "Episode 13", summary: "<p>No links.</p>")
        var other = Item(id: "i2", title: "Episode 13", mediaType: "audio", text: nil, externalReference: nil, status: "ready")
        audioOnly.fillEpisodeIdentity(of: &other, showTitle: "Show")
        XCTAssertNil(other.episodeLinks)
    }

    func testAnOlderItemWithoutLinksStillDecodes() throws {
        let item = Item(id: "i3", title: "Old", mediaType: "audio", text: nil, externalReference: nil, status: "ready")
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(item)) as? [String: Any])
        json.removeValue(forKey: "episodeLinks")
        let decoded = try JSONDecoder().decode(Item.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(decoded.episodeLinks)
    }
}
