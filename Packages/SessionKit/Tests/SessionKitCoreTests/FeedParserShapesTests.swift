import Foundation
import XCTest
@testable import SessionKitFeeds
import SessionKitTestInputs

/// #6441: the feed parser read each field in one shape only. Dates with fractional seconds, RFC 822 dates with a zone
/// name or no weekday, an `updated` that follows the publish date, a Media RSS caption after the description, and
/// RSS 1.0 (RDF) feeds all lost data or the whole feed. Each table below lists the neighbouring shapes of one field.
/// Fixtures in `Fixtures/feed-shapes/` keep the real structure of live feeds (Blogger, a news site's Media RSS, an
/// RSS 1.0 journal feed, 2026-12-18) with placeholder text.
final class FeedParserShapesTests: XCTestCase {

    // MARK: Dates

    /// 2024-01-15T10:00:00Z
    private static let base = Date(timeIntervalSince1970: 1_705_312_800)

    /// (written date, expected instant). Read through a one-item RSS feed, as a feed delivers it.
    private static let dateRows: [(String, Date?)] = [
        // ISO 8601 / RFC 3339, as Atom, JSON Feed, `atom:updated` and `dc:date` write it
        ("2024-01-15T10:00:00Z", base),
        ("2024-01-15T10:00:00.1Z", base + 0.1),
        ("2024-01-15T10:00:00.12Z", base + 0.12),
        ("2024-01-15T10:00:00.000Z", base),
        ("2024-01-15T10:00:00.123Z", base + 0.123),
        ("2024-01-15T10:00:00.123456Z", base + 0.123456),
        ("2024-01-15T10:00:00.123456789Z", base + 0.123456789),
        ("2024-01-15T10:00:00+00:00", base),
        ("2024-01-15T05:00:00-05:00", base),
        ("2024-01-15T03:00:00.814-07:00", base + 0.814),
        ("2024-01-15T15:30:00+0530", base),
        ("2024-01-15T10:00:00", base), // no zone: UTC
        ("2024-01-15T10:00Z", base), // no seconds
        ("2024-01-15 10:00:00Z", base), // space for T
        ("2024-01-15t10:00:00z", base), // lower case
        ("2024-01-15", base - 36_000), // date only, as RSS 1.0 journals write dc:date
        ("\n   2024-01-15T10:00:00Z  \n", base),
        // RFC 822, as RSS `pubDate` writes it
        ("Mon, 15 Jan 2024 10:00:00 GMT", base),
        ("Mon, 15 Jan 2024 10:00:00 UT", base),
        ("Mon, 15 Jan 2024 10:00:00 Z", base),
        ("Mon, 15 Jan 2024 10:00:00 +0000", base),
        ("Mon, 15 Jan 2024 05:00:00 -0500", base),
        ("Mon, 15 Jan 2024 05:00:00 EST", base),
        ("Mon, 15 Jan 2024 06:00:00 EDT", base),
        ("Mon, 15 Jan 2024 04:00:00 CST", base),
        ("Mon, 15 Jan 2024 03:00:00 MST", base),
        ("Mon, 15 Jan 2024 02:00:00 PST", base),
        ("Mon, 15 Jan 2024 03:00:00 PDT", base),
        ("15 Jan 2024 10:00:00 GMT", base), // no weekday
        ("Mon, 15 Jan 2024 10:00 GMT", base), // no seconds
        ("Mon, 15 Jan 2024 10:00:00", base), // no zone: UTC
        ("Mon,15 Jan 2024 10:00:00 GMT", base), // no space after the comma
        ("Wed, 15 Jan 2024 10:00:00 GMT", base), // wrong weekday: the date wins
        ("Monday, 15 January 2024 10:00:00 GMT", base), // full names
        ("mon, 15 jan 2024 10:00:00 gmt", base), // lower case
        ("Mon, 15 Jan 24 10:00:00 GMT", base), // two-digit year
        ("Fri, 5 Jan 2024 10:00:00 GMT", base - 10 * 86_400), // one-digit day
        ("Fri, 05 Jan 2024 10:00:00 GMT", base - 10 * 86_400),
        // Not dates
        ("", nil),
        ("not a date", nil),
        ("2024-13-45T10:00:00Z", nil),
        ("Mon, 32 Jan 2024 10:00:00 GMT", nil),
        ("Mon, 15 Foo 2024 10:00:00 GMT", nil),
        ("2024-01-15T25:00:00Z", nil),
        (String(repeating: "2024-01-15T10:00:00Z", count: 500), nil),
    ]

    func testEveryDateShapeAFeedWritesIsRead() throws {
        var failures: [String] = []
        for (written, expected) in Self.dateRows {
            let rss = """
            <rss version="2.0"><channel><title>T</title><item><title>A</title><link>https://example.com/a</link>\
            <pubDate>\(written)</pubDate></item></channel></rss>
            """
            let got = try FeedParser().parse(data: Data(rss.utf8)).items.first?.publishedAt
            switch (got, expected) {
            case (nil, nil): continue
            case let (got?, expected?) where abs(got.timeIntervalSince(expected)) < 0.000_5: continue
            default: failures.append("\(written.debugDescription.prefix(60)) -> \(got.map { "\($0.timeIntervalSince1970)" } ?? "nil"), expected \(expected.map { "\($0.timeIntervalSince1970)" } ?? "nil")")
            }
        }
        XCTAssertEqual(failures, [], "date rows that fail")
    }

    /// (feed, expected publishedAt): the publish date wins over `updated`, whichever comes first.
    func testThePublishDateWinsOverUpdatedInEveryOrder() throws {
        func rssItem(_ dates: String) -> String {
            """
            <rss version="2.0" xmlns:atom="http://www.w3.org/2005/Atom" xmlns:dc="http://purl.org/dc/elements/1.1/">\
            <channel><title>T</title><item><title>A</title><link>https://example.com/a</link>\(dates)</item></channel></rss>
            """
        }
        func atomEntry(_ dates: String) -> String {
            """
            <feed xmlns="http://www.w3.org/2005/Atom"><title>T</title><entry><title>A</title>\
            <link rel="alternate" href="https://example.com/a"/>\(dates)</entry></feed>
            """
        }
        let rows: [(String, String, Date)] = [
            ("RSS pubDate, then atom:updated", rssItem("<pubDate>Mon, 15 Jan 2024 10:00:00 GMT</pubDate><atom:updated>2024-02-01T00:00:00.814-07:00</atom:updated>"), Self.base),
            ("RSS atom:updated, then pubDate", rssItem("<atom:updated>2024-02-01T00:00:00Z</atom:updated><pubDate>Mon, 15 Jan 2024 10:00:00 GMT</pubDate>"), Self.base),
            ("RSS pubDate, then dc:date", rssItem("<pubDate>Mon, 15 Jan 2024 10:00:00 GMT</pubDate><dc:date>2024-01-16T10:00:00Z</dc:date>"), Self.base),
            ("RSS dc:date only", rssItem("<dc:date>2024-01-15T10:00:00Z</dc:date>"), Self.base),
            ("RSS atom:updated only", rssItem("<atom:updated>2024-01-15T10:00:00Z</atom:updated>"), Self.base),
            ("Atom published, then updated", atomEntry("<published>2024-01-15T10:00:00Z</published><updated>2024-02-01T00:00:00Z</updated>"), Self.base),
            ("Atom updated, then published", atomEntry("<updated>2024-02-01T00:00:00Z</updated><published>2024-01-15T10:00:00Z</published>"), Self.base),
            ("Atom updated only", atomEntry("<updated>2024-01-15T10:00:00Z</updated>"), Self.base),
            ("Atom 0.3 issued, then modified", atomEntry("<issued>2024-01-15T10:00:00Z</issued><modified>2024-02-01T00:00:00Z</modified>"), Self.base),
        ]
        for (label, feed, expected) in rows {
            let got = try FeedParser().parse(data: Data(feed.utf8)).items.first?.publishedAt
            XCTAssertEqual(got?.timeIntervalSince1970 ?? -1, expected.timeIntervalSince1970, accuracy: 0.001, label)
        }
    }

    func testBloggerAtomEntriesKeepTheirPublishDates() throws {
        let parsed = try FeedParser().parse(data: Self.fixture("blogger-atom.xml"))
        XCTAssertEqual(parsed.items.map(\.title), ["Second post", "First post"])
        // 2026-04-23T17:38:00.001-04:00, not the later `updated`
        XCTAssertEqual(parsed.items.first?.publishedAt?.timeIntervalSince1970 ?? -1, 1_776_980_280.001, accuracy: 0.0005)
        XCTAssertNotNil(parsed.items.last?.publishedAt)
    }

    func testBloggerRSSItemsKeepTheirPubDate() throws {
        let data = try Self.fixture("blogger-rss.xml")
        let item = try XCTUnwrap(FeedParser().parse(data: data).items.first)
        // Wed, 20 May 2020 23:53:00 +0000, not the following atom:updated
        XCTAssertEqual(item.publishedAt?.timeIntervalSince1970, 1_590_018_780)
    }

    func testJSONFeedDatesWithFractionsAndModifiedOnly() throws {
        let json = """
        {"version":"https://jsonfeed.org/version/1.1","title":"T","items":[
          {"id":"1","url":"https://example.com/1","date_published":"2024-01-15T10:00:00.123Z","date_modified":"2024-02-01T00:00:00Z"},
          {"id":"2","url":"https://example.com/2","date_modified":"2024-01-15T10:00:00Z"}]}
        """
        let items = try FeedParser().parse(data: Data(json.utf8)).items
        XCTAssertEqual(items.first?.publishedAt?.timeIntervalSince1970 ?? -1, Self.base.timeIntervalSince1970 + 0.123, accuracy: 0.0005)
        XCTAssertEqual(items.last?.publishedAt, Self.base)
    }

    // MARK: Descriptions and Media RSS

    func testAPhotoCaptionAfterTheDescriptionDoesNotReplaceIt() throws {
        let data = try Self.fixture("nyt-media-after-description.xml")
        let item = try XCTUnwrap(FeedParser().parse(data: data).items.first)
        XCTAssertEqual(item.summary, "The article's own description.")
        XCTAssertEqual(item.title, "Placeholder headline")
        XCTAssertEqual(item.imageURL, "https://static.news.example.com/images/photo.jpg", "the picture is still read")
        XCTAssertEqual(item.publishedAt?.timeIntervalSince1970, 1_797_606_245)
    }

    func testAMediaContentWithACreditDoesNotEraseTheDescription() throws {
        let data = try Self.fixture("guardian-media-after-description.xml")
        let item = try XCTUnwrap(FeedParser().parse(data: data).items.first)
        XCTAssertEqual(item.summary, "The article's own description.")
        XCTAssertNil(item.content, "an empty media:content is no body")
        XCTAssertEqual(item.author, "Example Reporter")
        XCTAssertEqual(item.publishedAt?.timeIntervalSince1970, 1_797_606_245, "pubDate, not the dc:date after it")
    }

    /// (label, Media RSS prefix, item body, expected summary) for Media RSS in every order and under any prefix.
    func testMediaElementsNeverWriteTheItemsText() throws {
        let rows: [(String, String, String, String)] = [
            ("media:content self-closed after", "media", "<description>Real</description><media:content url=\"https://e.com/p.jpg\" medium=\"image\"/>", "Real"),
            ("media:content with credit child after", "media", "<description>Real</description><media:content url=\"https://e.com/p.jpg\"><media:credit>C</media:credit></media:content>", "Real"),
            ("media:description before", "media", "<media:description>Caption</media:description><description>Real</description>", "Real"),
            ("media:description after", "media", "<description>Real</description><media:description>Caption</media:description>", "Real"),
            ("media:group holding a description", "media", "<description>Real</description><media:group><media:description>Caption</media:description></media:group>", "Real"),
            ("another prefix bound to Media RSS", "m", "<description>Real</description><m:content url=\"https://e.com/p.jpg\"/><m:description>Caption</m:description>", "Real"),
            ("media:title after title", "media", "<description>Real</description><media:title>Photo title</media:title>", "Real"),
            ("content:encoded after description (unchanged: the body is the summary)", "media", "<description>Real</description><content:encoded>&lt;p&gt;Body&lt;/p&gt;</content:encoded>", "Body"),
        ]
        for (label, prefix, body, summary) in rows {
            let rss = """
            <rss version="2.0" xmlns:\(prefix)="http://search.yahoo.com/mrss/" xmlns:content="http://purl.org/rss/1.0/modules/content/">\
            <channel><title>T</title><item><title>Headline</title><link>https://example.com/a</link>\(body)</item></channel></rss>
            """
            let item = try XCTUnwrap(FeedParser().parse(data: Data(rss.utf8)).items.first, label)
            XCTAssertEqual(item.summary, summary, label)
            XCTAssertEqual(item.title, "Headline", label)
        }
    }

    /// Media RSS is a fallback: an item with no title or description of its own takes the Media RSS one, in any order.
    func testMediaTitleAndDescriptionStandInWhenTheItemHasNone() throws {
        let rows: [(String, String, String, String?)] = [
            ("only media:title", "<link>https://example.com/a</link><media:title>Media title</media:title>", "Media title", nil),
            ("only media:description", "<title>Headline</title><link>https://example.com/a</link><media:description>Caption</media:description>", "Headline", "Caption"),
            ("media:description, then description", "<title>Headline</title><link>https://example.com/a</link><media:description>Caption</media:description><description>Real</description>", "Headline", "Real"),
            ("description, then media:description", "<title>Headline</title><link>https://example.com/a</link><description>Real</description><media:description>Caption</media:description>", "Headline", "Real"),
            ("empty description, then media:description", "<title>Headline</title><link>https://example.com/a</link><description></description><media:description>Caption</media:description>", "Headline", "Caption"),
            ("media:title, then title", "<media:title>Media title</media:title><title>Headline</title><link>https://example.com/a</link>", "Headline", nil),
        ]
        for (label, body, title, summary) in rows {
            let rss = """
            <rss version="2.0" xmlns:media="http://search.yahoo.com/mrss/"><channel><title>T</title><item>\(body)</item></channel></rss>
            """
            let item = try XCTUnwrap(FeedParser().parse(data: Data(rss.utf8)).items.first, label)
            XCTAssertEqual(item.title, title, label)
            XCTAssertEqual(item.summary, summary, label)
        }
    }

    func testAYouTubeEntryKeepsItsDescriptionAndChapters() throws {
        let data = try Self.fixture("youtube-atom.xml")
        let item = try XCTUnwrap(FeedParser().parse(data: data).items.first)
        XCTAssertEqual(item.title, "Placeholder video")
        XCTAssertEqual(item.summary?.hasPrefix("Placeholder video description."), true, item.summary ?? "nil")
        XCTAssertEqual(item.descriptionChapters?.chapters.count, 3)
        XCTAssertEqual(item.publishedAt?.timeIntervalSince1970, 1_795_359_600, "published, not the later updated")
        XCTAssertEqual(item.imageURL, "https://i1.ytimg.com/vi/AAAAAAAAAAA/hqdefault.jpg")
    }

    func testAtomContentStillWritesTheSummaryAndBody() throws {
        let data = try Self.fixture("blogger-atom.xml")
        let item = try XCTUnwrap(FeedParser().parse(data: data).items.first)
        XCTAssertEqual(item.summary, "Placeholder body two.")
        XCTAssertNotNil(item.content)
    }

    // MARK: Formats

    func testRSS1RDFJournalFeedIsRead() throws {
        let data = try Self.fixture("nature-rss1-rdf.xml")
        let parsed = try FeedParser().parse(data: data)
        XCTAssertEqual(parsed.format, .rss)
        XCTAssertEqual(parsed.title, "Example Journal")
        XCTAssertEqual(parsed.homePageURL, "https://www.journal.example.com/journal")
        XCTAssertEqual(parsed.items.map(\.url), ["https://www.journal.example.com/articles/a-2", "https://www.journal.example.com/articles/a-1"])
        XCTAssertEqual(parsed.items.map(\.title), ["Placeholder paper two", "Placeholder paper one"])
        XCTAssertEqual(parsed.items.first?.publishedAt?.timeIntervalSince1970, 1_797_552_000) // 2026-12-18
        XCTAssertEqual(parsed.items.last?.publishedAt?.timeIntervalSince1970, 1_797_517_800) // 2026-12-17T09:30-05:00
        XCTAssertEqual(parsed.items.last?.summary, "Placeholder abstract one.")
        XCTAssertEqual(parsed.items.first?.author, "Example Author")
        XCTAssertEqual(parsed.imageURL, "https://www.journal.example.com/logo.png")
        // The link-list probe and the parser agree on what a feed is.
        XCTAssertEqual(ListLinkProbe.classify(data), .feed)
    }

    func testEveryRSSVersionRootIsRead() throws {
        let item = "<item><title>A</title><link>https://example.com/a</link></item>"
        let rows: [(String, String)] = [
            ("RSS 0.91", "<rss version=\"0.91\"><channel><title>T</title>\(item)</channel></rss>"),
            ("RSS 2.0", "<rss version=\"2.0\"><channel><title>T</title>\(item)</channel></rss>"),
            ("RSS 0.90 (RDF)", "<rdf:RDF xmlns:rdf=\"http://www.w3.org/1999/02/22-rdf-syntax-ns#\" xmlns=\"http://my.netscape.com/rss/0.9/\"><channel><title>T</title><link>https://example.com/</link></channel>\(item)</rdf:RDF>"),
            ("RSS 1.0 (RDF)", "<rdf:RDF xmlns:rdf=\"http://www.w3.org/1999/02/22-rdf-syntax-ns#\" xmlns=\"http://purl.org/rss/1.0/\"><channel rdf:about=\"https://example.com/\"><title>T</title></channel>\(item)</rdf:RDF>"),
            ("Atom", "<feed xmlns=\"http://www.w3.org/2005/Atom\"><title>T</title><entry><title>A</title><link href=\"https://example.com/a\"/></entry></feed>"),
        ]
        for (label, feed) in rows {
            let parsed = try FeedParser().parse(data: Data(feed.utf8))
            XCTAssertEqual(parsed.items.map(\.url), ["https://example.com/a"], label)
            XCTAssertEqual(parsed.title, "T", label)
        }
    }

    func testAnRDFDocumentWithNoChannelIsStillNotAFeed() {
        let rdf = "<rdf:RDF xmlns:rdf=\"http://www.w3.org/1999/02/22-rdf-syntax-ns#\"><rdf:Description rdf:about=\"https://example.com/\"/></rdf:RDF>"
        XCTAssertThrowsError(try FeedParser().parse(data: Data(rdf.utf8))) { error in
            XCTAssertEqual(error as? FeedParserError, .unsupported)
        }
    }

    private static func fixture(_ name: String) throws -> Data {
        try Data(contentsOf: TestInputs.packageURL("Tests/SessionKitCoreTests/Fixtures/feed-shapes/\(name)"))
    }
}
