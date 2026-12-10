import Foundation
import SessionKit
import SessionKitFeeds
import XCTest

/// #5876: a copied show's link adds the newest episode and offers Follow; an episode's link adds that episode and
/// offers none. Each row resolves through the real resolver on a stubbed fetch, so a resolver change that routes a show
/// as an episode (or back) fails here.
final class ShowLinkRuleTests: XCTestCase {
    private static let feedURL = "https://feeds.example.com/show.rss"

    private static func feed(items: Int) -> Data {
        let entries = (1...items).map { n in
            """
            <item><title>Episode \(n)</title><guid>ep-\(n)</guid><link>https://show.example.com/episodes/\(n)</link>
            <enclosure url="https://cdn.example.com/ep\(n).mp3" type="audio/mpeg" length="1"/></item>
            """
        }.joined()
        return Data("""
        <?xml version="1.0"?><rss version="2.0" xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd"><channel>
        <title>The Example Show</title><link>https://show.example.com/</link>\(entries)</channel></rss>
        """.utf8)
    }

    private static let applePage = Data("""
    <html><head><title>The Example Show - Apple Podcasts</title></head>
    <body><script>{"feedUrl":"\(feedURL)"}</script></body></html>
    """.utf8)

    private static let episodePage = Data("""
    <html><head><title>Episode 2</title><link rel="alternate" type="application/rss+xml" href="\(feedURL)"></head>
    <body><a href="https://show.example.com/episodes/2">Episode 2</a></body></html>
    """.utf8)

    private func resolve(_ link: String, feedItems: Int = 3) throws -> LinkResolutionResult {
        let feed = Self.feed(items: feedItems)
        let fetch: @Sendable (URL) throws -> Data = { url in
            switch url.absoluteString {
            case Self.feedURL: return feed
            case let s where s.contains("podcasts.apple.com"): return Self.applePage
            case let s where s.contains("show.example.com"): return Self.episodePage
            case "https://example.com/paper.pdf": return Data("%PDF-1.7\n1 0 obj\n<<>>\nendobj\n".utf8)
            case "https://example.com/post": return Data("<html><head><title>Birds</title></head><body><p>Words.</p></body></html>".utf8)
            default: throw URLError(.fileDoesNotExist)
            }
        }
        let resolver = PublicPodcastLinkResolver(fetch: fetch, asynchronousFetch: { try fetch($0) })
        return try resolver.resolve(LinkResolutionRequest(id: "r", inputURL: link, sourceSurface: "paste", createdAt: Date()))
    }

    func testShowVersusEpisodeTable() throws {
        let show = ShowOffer(feedURL: URL(string: Self.feedURL)!, title: "The Example Show")
        // `episode` is the title the add plays; nil means nothing plays on its own and the candidate review opens.
        let rows: [(name: String, link: String, items: Int, offer: ShowOffer?, episode: String?)] = [
            ("feed URL", Self.feedURL, 3, show, "Episode 1"),
            ("one-item feed", Self.feedURL, 1, show, "Episode 1"),
            ("Apple show page", "https://podcasts.apple.com/us/podcast/the-example-show/id123456", 3, show, "Episode 1"),
            // The stub's feed has no item with this Apple id, so the listener picks the episode.
            ("Apple episode (?i=)", "https://podcasts.apple.com/us/podcast/episode-2/id123456?i=1000999", 3, nil, nil),
            ("audio file", "https://cdn.example.com/ep2.mp3", 3, nil, "ep2"),
        ]
        for row in rows {
            let result = try resolve(row.link, feedItems: row.items)
            XCTAssertEqual(ShowLinkRule.offer(copiedURL: row.link, result: result), row.offer, row.name)
            if let episode = row.episode {
                XCTAssertEqual(result.status, .playable, row.name)
                XCTAssertEqual(result.selectedCandidate?.title.hasPrefix(episode), true,
                               "\(row.name): got \(String(describing: result.selectedCandidate?.title))")
            } else {
                XCTAssertEqual(result.status, .needsReview, row.name)
                XCTAssertFalse(result.candidates.isEmpty, "\(row.name): the review has the show's episodes to pick from")
            }
        }
    }

    /// The whole paste table for #5876's Done when 3, one row per kind: what the bar's paste reads the clipboard as
    /// (`ClipboardLinkOffer.pasteResult`), then, for a link, where the resolved link goes (`CopiedLinkRoute`, which
    /// `importSourceLinkAsync` follows). A row fails if its kind routes anywhere else.
    func testCopiedLinkRouteTable() throws {
        enum Kind: Equatable { case show, episode, article, pdf, review, linkList, text }
        let marked = #"{"schemaVersion":"\#(LinkListFile.schemaVersion)","entries":[{"url":"https://example.com/a"}]}"#
        let rows: [(name: String, paste: String, kind: Kind)] = [
            ("show feed", Self.feedURL, .show),
            ("Apple show page", "https://podcasts.apple.com/us/podcast/the-example-show/id123456", .show),
            ("episode page naming its feed", "https://show.example.com/episodes/2", .episode),
            ("episode audio file", "https://cdn.example.com/ep2.mp3", .episode),
            ("Apple episode with no match", "https://podcasts.apple.com/us/podcast/episode-2/id123456?i=1000999", .review),
            ("article", "https://example.com/post", .article),
            ("PDF", "https://example.com/paper.pdf", .pdf),
            ("link list", marked, .linkList),
            ("text", "Paragraph one about birds.\n\nParagraph two about bees.", .text),
        ]
        for row in rows {
            let got: Kind
            switch ClipboardLinkOffer.pasteResult(for: row.paste, surface: .bar, origin: .pasted) {
            case .linkList: got = .linkList
            case .text: got = .text
            case .link(let url):
                let link = url.absoluteString
                switch CopiedLinkRoute.of(copiedURL: link, result: try resolve(link)) {
                case .show: got = .show
                case .episode: got = .episode
                case .article: got = .article
                case .pdf: got = .pdf
                case .notAdded: got = .review
                }
            case let other:
                XCTFail("\(row.name): the paste read as \(other)")
                continue
            }
            XCTAssertEqual(got, row.kind, row.name)
        }
    }

    /// An episode page and a generic page that names a feed both resolve through the feed; neither is the show's link.
    func testAPageThatNamesAFeedIsAnEpisode() throws {
        let link = "https://show.example.com/episodes/2"
        let result = try resolve(link)
        XCTAssertEqual(result.status, .playable, "the page should resolve through the feed it names")
        XCTAssertNil(ShowLinkRule.offer(copiedURL: link, result: result))
        // The same feed read for a page is still not a show's link, even when the page's result names the feed.
        let feedRead = try resolve(Self.feedURL)
        XCTAssertNotNil(ShowLinkRule.offer(copiedURL: Self.feedURL, result: feedRead), "the feed itself is the show's link")
        XCTAssertNil(ShowLinkRule.offer(copiedURL: link, result: feedRead), "the copied page is not the feed")
    }

    /// An Apple `?i=` link names one episode: it is never the show's link, even when its resolution read the show's feed.
    func testAnAppleEpisodeLinkIsNeverTheShow() throws {
        let feedRead = try resolve(Self.feedURL)
        XCTAssertEqual(feedRead.status, .playable)
        let episode = "https://podcasts.apple.com/us/podcast/episode-2/id123456?i=1000999"
        XCTAssertNil(ShowLinkRule.offer(copiedURL: episode, result: feedRead))
        XCTAssertNotNil(ShowLinkRule.offer(copiedURL: "https://podcasts.apple.com/us/podcast/episode-2/id123456", result: feedRead))
    }

    /// The rest of the paste table's rows after `.link`: a PDF link goes to the PDF import and an article link to the
    /// article reader (`importResolvedSourceLink`), and neither is a show.
    func testAPDFAndAnArticleRouteApartAndAreNeitherAShow() throws {
        let pdf = try resolve("https://example.com/paper.pdf")
        XCTAssertTrue(pdf.isPDFDocument, "\(pdf.status) \(String(describing: pdf.failureReason))")
        XCTAssertNil(ShowLinkRule.offer(copiedURL: "https://example.com/paper.pdf", result: pdf))
        let article = try resolve("https://example.com/post")
        XCTAssertFalse(article.isPDFDocument)
        XCTAssertNotEqual(article.status, .playable, "an article page has no episode to play")
        XCTAssertNil(ShowLinkRule.offer(copiedURL: "https://example.com/post", result: article))
    }

    func testNothingPlayableOffersNothing() {
        let result = LinkResolutionResult(
            requestId: "r", status: .needsReview, originalLink: SourceLink(url: Self.feedURL), failureReason: "rss_feed_empty")
        XCTAssertNil(ShowLinkRule.offer(copiedURL: Self.feedURL, result: result))
    }
}
