import Foundation
import XCTest
import SessionKit
@testable import SessionKitFeeds
import SessionKitPersistence
import SessionKitTestInputs

/// #6382, found on the owner's phone: Zvi's "AI #199: Lighting a Fire", a followed Substack post, showed its scenes on
/// Timeline but none of its links. A followed post is read from its feed (#2368), and the feed's HTML body lost every
/// `<a href>` when it was turned into text, so the importer had no links to keep; the same post shared from Safari
/// had them all. `substack-zvi-post-with-headings.rss` is a real Zvi feed item (#4461) with its links.
final class FeedBodyLinksTests: XCTestCase {
    private static let post = "https://thezvi.substack.com/p/jensen-huang-really-liked-selling"

    private func fixtureItem() throws -> ParsedFeedItem {
        let data = try TestInputs.data(.contracts, "fixtures/feeds/substack-zvi-post-with-headings.rss")
        return try XCTUnwrap(FeedParser().parse(data: data).items.first)
    }

    private func entry(_ item: ParsedFeedItem, withVoice: Bool) -> FeedEntry {
        FeedEntry(
            id: "zvi", subscriptionId: "zvi", canonicalURL: item.url,
            audioURL: withVoice ? "https://substack-video.s3.amazonaws.com/video_upload/post/225210833/tts/x/voice.mp3" : nil,
            title: item.title, bodyWordCount: PublisherAudioDetector.bodyWordCount(of: item),
            fullBody: item.content, publisherNarrationConfirmed: withVoice ? true : nil)
    }

    /// The real import on a real store, and the item's Timeline source as the player builds it.
    private func imported(_ handoff: BrowserTextHandoff) throws -> (item: Item, elements: [SourceElement]) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try SQLiteSessionStore(path: root.appendingPathComponent("library.sqlite").path)
        let engine = SessionEngine(profile: RuntimeCapabilityProfile(id: "feed", displayName: "Feed",
            capabilities: ["sync": ["canonical_persistence"]]), repository: store)
        let item = try engine.importBrowserTextInBackground(handoff)
        let text = try XCTUnwrap(item.text)
        let record = try store.loadSourceElements(itemId: item.id)
        let source = TimelineSourceContent(text: text, elements: record?.elements(for: text) ?? [])
        return (item, source.elements)
    }

    private func assertLinksReachTimeline(_ handoff: BrowserTextHandoff, file: StaticString = #filePath, line: UInt = #line) throws {
        let result = try imported(handoff)
        let links = result.elements.filter { $0.kind == .link }
        XCTAssertGreaterThanOrEqual(links.count, 20, "the post's links are Timeline rows", file: file, line: line)
        let bloomberg = try XCTUnwrap(links.first { $0.url.hasPrefix("https://www.bloomberg.com/news/articles/2026-11-13/") },
                                      "\(links.map(\.url))", file: file, line: line)
        XCTAssertEqual(bloomberg.label, "originally from Bloomberg", file: file, line: line)
        let text = try XCTUnwrap(result.item.text)
        let start = text.index(text.startIndex, offsetBy: bloomberg.start)
        XCTAssertTrue(text[start...].hasPrefix("originally from Bloomberg"), "the row sits on its words", file: file, line: line)
        XCTAssertFalse(text.contains("](") || text.contains("https://"), "the listener hears words, never addresses",
                       file: file, line: line)
    }

    /// A background refresh (#2368): no voice found, the feed's own text.
    func testABackgroundFeedImportKeepsThePostsLinksForTimeline() throws {
        let item = try fixtureItem()
        let handoff = try XCTUnwrap(PublisherAudioDetector.feedBodyHandoff(for: entry(item, withVoice: false)))
        try assertLinksReachTimeline(handoff)
    }

    /// A listener's Add once the Substack voice is found.
    func testAFollowedPostWithItsVoiceKeepsItsLinksForTimeline() throws {
        let item = try fixtureItem()
        let handoff = try XCTUnwrap(PublisherAudioDetector.articleHandoff(for: entry(item, withVoice: true)))
        try assertLinksReachTimeline(handoff)
    }

    /// The links change nothing that counts or shows the body's words.
    func testWordCountAndUpNextPreviewReadTheWordsOnly() throws {
        let item = try fixtureItem()
        let body = try XCTUnwrap(item.content)
        XCTAssertTrue(body.contains("](https://"), "the fixture body keeps links")
        XCTAssertEqual(PublisherAudioDetector.bodyWordCount(of: item),
                       PublisherAudioDetector.wordCount(FeedBodyMarkdown.plainText(body)))
        XCTAssertFalse(FeedBodyMarkdown.plainText(body).contains("https://"))
        let preview = try XCTUnwrap(FollowingUpNext.descriptionText(of: entry(item, withVoice: false)))
        XCTAssertFalse(preview.contains("](") || preview.contains("https://"), preview)
    }

    /// A body with links but no headings stays plain text (the Markdown line rules would change a flattened body), and
    /// keeps the link words alone: no address is spoken.
    func testALinkedBodyWithoutHeadingsStaysPlainTextWithItsWords() throws {
        let body = FeedArticleBodyText.html(
            "<p>Read <a href=\"https://a.example/a\">the paper</a>, 2 * 3 * 4 timestamps.</p>", keepingLinks: true)
        let entry = FeedEntry(id: "e", subscriptionId: "s", canonicalURL: Self.post, title: "Post", fullBody: body)
        let handoff = try XCTUnwrap(PublisherAudioDetector.feedBodyHandoff(for: entry))
        XCTAssertNil(handoff.contentFormat)
        XCTAssertEqual(try imported(handoff).item.text, "Read the paper, 2 * 3 * 4 timestamps.")
    }

    // MARK: Neighbouring inputs

    func testWebLinksBecomeMarkdownLinksAndEverythingElseKeepsItsWords() {
        let rows: [(html: String, text: String)] = [
            ("<p>See <a href=\"https://a.example/x\">this</a>.</p>", "See [this](https://a.example/x)."),
            ("<p>See <A HREF='https://a.example/x' rel=\"nofollow\">this</A> now</p>", "See [this](https://a.example/x) now"),
            ("<a class=\"c\" href=\"http://a.example/?q=1&amp;r=2\">query</a>", "[query](http://a.example/?q=1&r=2)"),
            ("<a href=\"https://a.example/x\"><strong>bold</strong> and <em>more</em></a>", "[bold and more](https://a.example/x)"),
            ("<a href=\"https://a.example/x\"> spaced </a>end", "[spaced](https://a.example/x) end"),
            ("<a href=\"https://en.wikipedia.org/wiki/Foo_(bar)\">Foo</a>", "[Foo](https://en.wikipedia.org/wiki/Foo_%28bar%29)"),
            ("<a href=\"https://a.example/a b\">space</a>", "[space](https://a.example/a%20b)"),
            ("<a href=\"https://a.example/x\">Don&#8217;t</a>", "[Don’t](https://a.example/x)"),
            ("<a href=\"https://a.example/x\">[1]</a>", "[1]"),
            ("<a href=\"https://a.example/x\"><img src=\"p.png\"></a>Text", "Text"),
            ("<a class=\"footnote-anchor\" href=\"#footnote-1\">1</a>", "1"),
            ("<a href=\"mailto:me@a.example\">mail me</a>", "mail me"),
            ("<a href=\"/relative/path\">relative</a>", "relative"),
            ("<a href=\"javascript:alert(1)\">script</a>", "script"),
            ("<a name=\"top\">no address</a>", "no address"),
            ("<h2><a href=\"https://a.example/x\">Linked title</a></h2><p>Body</p>", "## Linked title\n\nBody"),
            ("<p>Two <a href=\"https://a.example/1\">one</a> <a href=\"https://b.example/2\">two</a></p>",
             "Two [one](https://a.example/1) [two](https://b.example/2)"),
            ("<p>&lt;a href=\"https://a.example\"&gt;text&lt;/a&gt;</p>", "<a href=\"https://a.example\">text</a>"),
            ("<p>A\u{E001}B\u{E002}C\u{E003}</p>", "ABC"),
            ("<a href=\"https://a.example/x\"><h2>Linked heading</h2></a><p>Body</p>", "## Linked heading\n\nBody"),
            ("<a href=\"https://a.example/a&amp;amp;b\">twice</a>", "[twice](https://a.example/a&amp;b)"),
            ("<a href=\"https://a.example/&lt;x&gt;\">angle</a>", "[angle](https://a.example/<x>)"),
            ("<a href=\"https://a.example/a&#32;b&nbsp;c\">space</a>", "[space](https://a.example/a%20b%C2%A0c)"),
            ("<a href=\"https://a.example/a\tb\">tab</a>", "[tab](https://a.example/a%09b)"),
            ("<a href=\"HTTPS://A.example/x\">caps</a>", "[caps](HTTPS://A.example/x)"),
            ("<a href=\"https:///nohost\">no host</a>", "no host")
        ]
        for row in rows {
            XCTAssertEqual(FeedArticleBodyText.html(row.html, keepingLinks: true), row.text, row.html)
        }
    }

    /// PubMed abstracts and every other caller keep the plain text they had.
    func testWithoutKeepingLinksTheBodyIsUnchanged() {
        XCTAssertEqual(FeedArticleBodyText.html("<p>See <a href=\"https://a.example/x\">this</a>.</p>"), "See this .")
    }

    func testTheJSONFeedHTMLBodyKeepsItsLinks() throws {
        let json = """
        {"version":"https://jsonfeed.org/version/1.1","title":"Publisher","items":[
        {"id":"html","url":"https://publisher.example/html","content_html":"<p>Read <a href=\\"https://a.example/x\\">this</a>.</p>"}]}
        """
        let items = try FeedParser().parse(data: Data(json.utf8)).items
        XCTAssertEqual(items.first?.content, "Read [this](https://a.example/x).")
    }
}
