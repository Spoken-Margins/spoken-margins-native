import Foundation
import SessionKitFeeds
import XCTest

/// Which of an Atom entry's links is the post: a rule of the feed parser that no test ran.
final class FeedParserAtomLinkTests: XCTestCase {
    /// An Atom entry lists several links: the post itself (`alternate`, also the default when `rel` is absent), its
    /// comments (`replies`), its API address (`self`, `edit`), a related page. Only the post is what a tap on the entry
    /// imports. Taking whichever link came last passed every test, and on a Blogger feed that is the comments page.
    func testAnAtomEntryOpensItsAlternateLinkWhateverOtherLinksFollowIt() throws {
        let feed = """
        <?xml version="1.0" encoding="UTF-8"?>
        <feed xmlns="http://www.w3.org/2005/Atom">
          <title>A blog</title>
          <link rel="self" href="https://blog.example/feeds/posts/default"/>
          <link rel="alternate" href="https://blog.example/"/>
          <entry>
            <id>tag:blog.example,2024:post-1</id>
            <title>With rel</title>
            <updated>2024-01-15T10:00:00Z</updated>
            <link rel="alternate" type="text/html" href="https://blog.example/2024/01/post-1.html"/>
            <link rel="replies" type="application/atom+xml" href="https://blog.example/feeds/1/comments/default"/>
            <link rel="replies" type="text/html" href="https://blog.example/2024/01/post-1.html#comment-form"/>
            <link rel="edit" href="https://www.blogger.example/feeds/1/posts/default/1"/>
            <link rel="self" href="https://www.blogger.example/feeds/1/posts/default/1"/>
            <link rel="related" href="https://elsewhere.example/cited"/>
          </entry>
          <entry>
            <id>tag:blog.example,2024:post-2</id>
            <title>Without rel</title>
            <updated>2024-01-16T10:00:00Z</updated>
            <link href="https://blog.example/2024/01/post-2.html"/>
            <link rel="self" href="https://www.blogger.example/feeds/1/posts/default/2"/>
          </entry>
        </feed>
        """
        let parsed = try FeedParser().parse(data: Data(feed.utf8))
        XCTAssertEqual(parsed.items.map(\.url), [
            "https://blog.example/2024/01/post-1.html",
            "https://blog.example/2024/01/post-2.html",
        ])
        XCTAssertEqual(parsed.homePageURL, "https://blog.example/")
        XCTAssertEqual(parsed.feedURL, "https://blog.example/feeds/posts/default")
    }
}
