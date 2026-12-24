import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import SessionKit
@testable import SessionKitFeeds
import SessionKitPersistence

/// #6159: an episode added from a followed feed lost the feed's `<podcast:transcript>`. Following parses with
/// `FeedParser`, which had nowhere to keep the links, and adding the episode resolves only its bare audio address, so
/// the transcript import saw no links (`sourceTranscriptDiscovery = no_links`). A pasted link kept them.
/// Real SQLite, a feed served through a stub URL protocol, and the same attach step the app's import runs.
final class FollowedFeedTranscriptTests: XCTestCase {
    private var root: URL!
    private var repository: SQLiteSessionStore!
    private let feedURL = "https://transcripts.example/feed.rss"

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("followed-transcript-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        repository = try SQLiteSessionStore(path: root.appendingPathComponent("library.sqlite").path)
    }

    override func tearDownWithError() throws {
        repository = nil
        try? FileManager.default.removeItem(at: root)
    }

    func testFollowingKeepsTheFeedsTranscriptAndAddingTheEpisodePassesItOn() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [TranscriptFeedURLProtocol.self]
        let coordinator = FollowedSourceCoordinator(repository: repository, session: URLSession(configuration: configuration), signals: nil)
        let subscription = try await coordinator.follow(urlString: feedURL)

        // Read back from SQLite: the links survive the stored record, not only the in-memory entry.
        let entries = Dictionary(uniqueKeysWithValues: try repository.loadFeedEntries(subscriptionId: subscription.id)
            .map { ($0.episodeGUID ?? "?", $0) })
        let withTranscript = try XCTUnwrap(entries["ep-vtt"])
        XCTAssertEqual(withTranscript.transcriptLinks, [
            SourceTranscriptLink(url: "https://transcripts.example/ep1.vtt", type: "text/vtt", language: "en", rel: "captions"),
            SourceTranscriptLink(url: "https://transcripts.example/ep1.srt", type: "application/srt"),
        ], "both links, in feed order")
        XCTAssertNil(entries["ep-none"]?.transcriptLinks, "an episode with no transcript keeps the key out")
        XCTAssertNil(entries["ep-lookalike"]?.transcriptLinks,
                     "a <transcript> in another namespace, or one with no type, is not a Podcasting 2.0 transcript")

        // Adding it: the bare audio address resolves with no transcript; the entry's links go on the candidate the
        // app schedules the transcript import from.
        let bare = LinkResolutionCandidate(sourceLink: SourceLink(url: withTranscript.audioURL ?? ""), title: "ep1.mp3",
                                           audioURL: withTranscript.audioURL, confidence: 1)
        let result = LinkResolutionResult(requestId: "r", status: .playable, originalLink: bare.sourceLink, selectedCandidate: bare)
        let attached = FeedEntryEpisodeIdentity.attach(withTranscript, showTitle: subscription.source.title, to: result)
        XCTAssertEqual(attached.selectedCandidate?.transcriptLinks, withTranscript.transcriptLinks)
    }

    /// Neighbours: another prefix bound to the namespace (with or without its trailing slash), Atom
    /// entries, attribute spellings the link resolver accepts, and lookalikes it refuses.
    func testParserReadsTheSameTranscriptTagsAsThePastePath() throws {
        let rss = """
        <?xml version="1.0"?>
        <rss version="2.0" xmlns:p2="https://podcastindex.org/namespace/1.0/" xmlns:other="https://example.com/ns">
        <channel><title>Show</title>
        <item><guid>a</guid><title>A</title><enclosure url="https://x.example/a.mp3" type="audio/mpeg"/>
          <p2:transcript URL=" https://x.example/a.json " MIME-TYPE="application/json" lang="de"/>
          <other:transcript url="https://x.example/other.vtt" type="text/vtt"/>
          <transcript url="https://x.example/bare.vtt" type="text/vtt"/>
          <p2:transcript url="https://x.example/untyped.vtt"/>
          <p2:transcript type="text/vtt"/>
        </item>
        </channel></rss>
        """
        let item = try XCTUnwrap(FeedParser().parse(data: Data(rss.utf8)).items.first)
        XCTAssertEqual(item.transcriptLinks, [SourceTranscriptLink(url: "https://x.example/a.json", type: "application/json", language: "de")])

        let atom = """
        <?xml version="1.0"?>
        <feed xmlns="http://www.w3.org/2005/Atom" xmlns:podcast="https://github.com/podcastindex-org/podcast-namespace/blob/main/docs/1.0.md">
        <title>Show</title>
        <entry><id>e</id><title>E</title><link rel="alternate" href="https://x.example/e"/>
          <link rel="enclosure" type="audio/mpeg" href="https://x.example/e.mp3"/>
          <podcast:transcript url="https://x.example/e.vtt" type="text/vtt"/>
        </entry></feed>
        """
        let entry = try XCTUnwrap(FeedParser().parse(data: Data(atom.utf8)).items.first)
        XCTAssertEqual(entry.transcriptLinks, [SourceTranscriptLink(url: "https://x.example/e.vtt", type: "text/vtt")])

        let many = (1...20).map { #"<p2:transcript url="https://x.example/\#($0).vtt" type="text/vtt"/>"# }.joined()
        let flood = rss.replacingOccurrences(of: "<p2:transcript type=\"text/vtt\"/>", with: many)
        XCTAssertEqual(try XCTUnwrap(FeedParser().parse(data: Data(flood.utf8)).items.first).transcriptLinks.count,
                       FeedParser.maximumTranscriptLinksPerItem, "a feed can't swell the stored entry with links")
    }

    /// A candidate that already has transcript links keeps them; an entry saved before this build decodes with none.
    func testAttachKeepsResolvedLinksAndOldEntriesDecode() throws {
        var entry = FeedEntry(id: "e", subscriptionId: "s", canonicalURL: "https://x.example/e", audioURL: "https://x.example/e.mp3", title: "E")
        entry.transcriptLinks = [SourceTranscriptLink(url: "https://x.example/feed.vtt", type: "text/vtt")]
        let own = [SourceTranscriptLink(url: "https://x.example/own.srt", type: "application/srt")]
        let candidate = LinkResolutionCandidate(sourceLink: SourceLink(url: "https://x.example/e.mp3"), title: "E",
                                                audioURL: "https://x.example/e.mp3", transcriptLinks: own, confidence: 1)
        let result = LinkResolutionResult(requestId: "r", status: .playable, originalLink: candidate.sourceLink, selectedCandidate: candidate)
        XCTAssertEqual(FeedEntryEpisodeIdentity.attach(entry, showTitle: nil, to: result).selectedCandidate?.transcriptLinks, own)

        let old = #"{"id":"e","subscriptionId":"s","canonicalURL":"https://x.example/e","title":"E","state":"unseen"}"#
        XCTAssertNil(try JSONDecoder().decode(FeedEntry.self, from: Data(old.utf8)).transcriptLinks)
    }
}

/// An RSS feed of three episodes: one with two transcripts, one with none, one with only lookalike tags.
private final class TranscriptFeedURLProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "transcripts.example" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let rss = """
        <?xml version="1.0" encoding="UTF-8"?>
        <rss version="2.0" xmlns:podcast="https://podcastindex.org/namespace/1.0" xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd">
        <channel>
          <title>Transcript Show</title>
          <link>https://transcripts.example/</link>
          <item>
            <guid>ep-vtt</guid><title>With transcript</title><link>https://transcripts.example/1</link>
            <pubDate>Thu, 10 Dec 2026 10:00:00 +0000</pubDate>
            <enclosure url="https://transcripts.example/ep1.mp3" type="audio/mpeg" length="1000"/>
            <podcast:transcript url="https://transcripts.example/ep1.vtt" type="text/vtt" language="en" rel="captions"/>
            <podcast:transcript url="https://transcripts.example/ep1.srt" type="application/srt"/>
          </item>
          <item>
            <guid>ep-none</guid><title>No transcript</title><link>https://transcripts.example/2</link>
            <pubDate>Wed, 09 Dec 2026 10:00:00 +0000</pubDate>
            <enclosure url="https://transcripts.example/ep2.mp3" type="audio/mpeg" length="1000"/>
          </item>
          <item>
            <guid>ep-lookalike</guid><title>Lookalike</title><link>https://transcripts.example/3</link>
            <pubDate>Tue, 08 Dec 2026 10:00:00 +0000</pubDate>
            <enclosure url="https://transcripts.example/ep3.mp3" type="audio/mpeg" length="1000"/>
            <itunes:transcript url="https://transcripts.example/ep3.vtt" type="text/vtt"/>
            <podcast:transcript url="https://transcripts.example/ep3-untyped.vtt"/>
          </item>
        </channel>
        </rss>
        """
        let data = Data(rss.utf8)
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
