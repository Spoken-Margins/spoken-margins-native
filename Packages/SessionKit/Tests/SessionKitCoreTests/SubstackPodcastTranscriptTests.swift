import Foundation
import XCTest
import SessionKit
@testable import SessionKitFeeds

/// A Substack episode added from its post link had chapters and no transcript: only the show's podcast feed names one.
final class SubstackPodcastTranscriptTests: XCTestCase {
    private let audio = "https://api.substack.com/feed/podcast/230458923/f4c9d621.mp3"

    func testOnlyASubstackEpisodeAudioAddressNamesAPost() {
        XCTAssertEqual(SubstackPodcastTranscript.postId(audioURL: audio), "230458923")
        XCTAssertEqual(SubstackPodcastTranscript.postId(audioURL: audio + "?r=abc"), "230458923")
        XCTAssertEqual(SubstackPodcastTranscript.postId(audioURL: "https://API.SUBSTACK.COM/feed/podcast/7/a.mp3"), "7")
        XCTAssertEqual(SubstackPodcastTranscript.postId(
            audioURL: "https://pscrb.fm/rss/p/api.substack.com/feed/podcast/228761111/5d66.mp3"), "228761111")
        for other in [
            nil, "", "http://api.substack.com/feed/podcast/7/a.mp3", "https://evil.example/feed/podcast/7/a.mp3",
            "https://api.substack.com.evil.example/feed/podcast/7/a.mp3", "https://api.substack.com/api/v1/audio/upload/7/src",
            "https://api.substack.com/feed/podcast/69345.rss", "https://api.substack.com/feed/podcast/abc/a.mp3",
            "https://api.substack.com/feed/podcast/７/a.mp3", "https://api.substack.com/feed/podcast/7/b/a.mp3",
        ] {
            XCTAssertNil(SubstackPodcastTranscript.postId(audioURL: other), other ?? "nil")
        }
    }

    func testThePageNamesTheFeedsThatMayHoldThePost() {
        func feeds(_ html: String, _ post: String = "230458923") -> [String] {
            SubstackPodcastTranscript.feedURLs(pageHTML: html, postId: post).map(\.absoluteString)
        }
        let main = "https://api.substack.com/feed/podcast/69345.rss"
        XCTAssertEqual(feeds(#"{"publication_id":69345,"post":{"id":230458923,"section_id":null}}"#), [main])
        XCTAssertEqual(feeds(#"JSON.parse("{\"publication_id\": 69345}")"#), [main])
        // A show that is one section of a publication, its data inside a JavaScript string.
        XCTAssertEqual(feeds(#"{\"publication_id\":69345,\"id\":230458923,\"type\":\"podcast\",\"section_id\":198869}"#),
                       ["https://api.substack.com/feed/podcast/69345/s/198869.rss", main])
        // Another post's section, and a longer id that starts with this one, are not this post's.
        XCTAssertEqual(feeds(#"{"publication_id":69345,"id":2304589231,"section_id":7,"other":{"section_id":8}}"#), [main])
        XCTAssertEqual(feeds(#"{"publication_id":null} <p>publication_id 7</p>"#), [])
        XCTAssertEqual(feeds(#"{"publication_id":69345}"#, "../7"), [])
    }

    func testThePodcastFeedGivesTheTranscriptOfThePostWhoseAudioPlays() {
        func item(_ post: String, _ transcript: String) -> String {
            """
            <item><title>Episode \(post)</title><guid>substack:post:\(post)</guid>
            <enclosure url="https://pscrb.fm/rss/p/api.substack.com/feed/podcast/\(post)/other-hash.mp3" type="audio/mpeg" length="1"/>
            \(transcript)</item>
            """
        }
        // Past the 200 entries a followed feed keeps: a long-running show's older episode is still found.
        let filler = (1...220).map { item("\($0)", "") }.joined()
        let feed = Data("""
        <rss version="2.0" xmlns:podcast="https://podcastindex.org/namespace/1.0"><channel><title>Show</title>
        \(filler)\(item("230458923", #"<podcast:transcript url="https://api.substack.com/t.vtt" type="text/vtt"/>"#))
        </channel></rss>
        """.utf8)
        XCTAssertEqual(SubstackPodcastTranscript.transcriptLinks(feedData: feed, postId: "230458923").map(\.url),
                       ["https://api.substack.com/t.vtt"])
        XCTAssertEqual(SubstackPodcastTranscript.transcriptLinks(feedData: feed, postId: "23045892"), [])
        XCTAssertEqual(SubstackPodcastTranscript.transcriptLinks(feedData: feed, postId: "5"), [])
        XCTAssertEqual(SubstackPodcastTranscript.transcriptLinks(feedData: Data("<html/>".utf8), postId: "5"), [])
    }

    func testAskedOnlyForASubstackEpisodeThatHasAPageAndNoTranscript() {
        func summary(transcriptId: String? = nil, audioURL: String? = nil, page: String = "https://www.dwarkesh.com/p/e",
                     fromPrivateFeed: Bool? = nil) -> LibraryItemSummary {
            LibraryItemSummary(
                id: "i", title: "t", mediaType: "transcript_backed_media", status: "ready", externalReference: page,
                media: ItemMedia(sourceType: .remoteStream, url: audioURL ?? audio), hasListenableText: false,
                textCharacterCount: nil, transcriptId: transcriptId, fromPrivateFeed: fromPrivateFeed)
        }
        XCTAssertEqual(SubstackPodcastTranscript.lookup(for: summary())?.postId, "230458923")
        XCTAssertNil(SubstackPodcastTranscript.lookup(for: summary(transcriptId: "has-one")))
        XCTAssertNil(SubstackPodcastTranscript.lookup(for: summary(audioURL: "https://cdn.example/e.mp3")))
        XCTAssertNil(SubstackPodcastTranscript.lookup(for: summary(fromPrivateFeed: true)))
        XCTAssertNil(SubstackPodcastTranscript.lookup(for: summary(page: "not a link")))
    }
}
