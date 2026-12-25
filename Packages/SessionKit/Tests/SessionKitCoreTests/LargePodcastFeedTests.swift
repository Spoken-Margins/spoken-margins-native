import Foundation
import SessionKit
import SessionKitFeeds
import XCTest

/// #6929: a long-running show's feed is many megabytes. Over the parser's limit it was read on as a web page and
/// refused in words about a page over 1 MB.
final class LargePodcastFeedTests: XCTestCase {
    private static let limit = FeedParserLimits.defaultMaximumBytes

    func testTheLimitCoversTheLargestFeedSeen() {
        // The Daily, feeds.simplecast.com/54nAGcIl, on 2026-12-24.
        XCTAssertGreaterThan(Self.limit, 20_818_131)
    }

    func testAFeedOverTheLimitIsRefusedAsAFeed() async throws {
        let openings = [
            #"<?xml version="1.0"?><rss version="2.0"><channel>"#,
            "\u{FEFF}\n <rss version=\"2.0\"><channel>",
            #"<feed xmlns="http://www.w3.org/2005/Atom">"#,
        ]
        // An address that says it is a feed, and one that doesn't.
        for link in ["https://feeds.example/54nAGcIl", "https://example.com/show"] {
            for opening in openings {
                for result in try await resolve(link, reply: padded(opening)) {
                    XCTAssertEqual(result.failureReason, "rss_feed_too_large", "\(link) \(opening)")
                    XCTAssertEqual(CopiedLinkRoute.of(copiedURL: link, result: result), .notAdded)
                    let words = SourceLinkFailureMessage.text(
                        status: result.status.rawValue, reason: result.failureReason, provider: "rss")
                    XCTAssertEqual(words, "This show's feed is larger than the 32 MB the app reads.")
                }
            }
        }
    }

    func testALargeReplyThatIsNotAFeedIsStillAPage() async throws {
        let link = "https://example.com/article"
        for result in try await resolve(link, reply: padded("<!doctype html><html><body>")) {
            XCTAssertEqual(CopiedLinkRoute.of(copiedURL: link, result: result), .article)
        }
    }

    /// The cheap check must say yes exactly when the full parse does.
    func testTheFeedCheckAgreesWithTheFullParse() {
        let replies = [
            #"<rss version="2.0"><channel><item><title>A</title><link>https://a.example</link></item></channel></rss>"#,
            #"<rss version="2.0"><channel></channel></rss>"#,
            #"<feed xmlns="http://www.w3.org/2005/Atom"><entry><title>A</title></entry></feed>"#,
            #"<rss version="2.0"><channel><item><title>cut off"#,
            "<!doctype html><html><body>page</body></html>",
            #"<opml version="2.0"><body/></opml>"#,
            #"{"version":"https://jsonfeed.org/version/1.1","title":"J","items":[]}"#,
            #"{"a":1}"#,
            "",
        ]
        for reply in replies {
            let data = Data(reply.utf8)
            XCTAssertEqual(FeedParser().isFeed(data), (try? FeedParser().parse(data: data)) != nil, reply)
        }
    }

    private func padded(_ opening: String) -> Data {
        var data = Data(opening.utf8)
        data.append(Data(repeating: 0x20, count: Self.limit + 1 - data.count))
        return data
    }

    private func resolve(_ link: String, reply: Data) async throws -> [LinkResolutionResult] {
        let resolver = PublicPodcastLinkResolver(fetch: { _ in reply }, asynchronousFetch: { _ in reply })
        let request = LinkResolutionRequest(id: "large", inputURL: link, sourceSurface: "in_app", createdAt: Date())
        return [try resolver.resolve(request), try await resolver.resolveAsync(request)]
    }
}
