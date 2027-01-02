import XCTest
import SessionKit
import SessionKitFeeds

/// The title of an episode added by a bare audio link, which has only its address to go by (#7304).
final class PodcastLinkTitleTests: XCTestCase {
    private let hpr = "https://hub.hackerpublicradio.org/ccdn.php?filename=/eps/hpr4803/hpr4803.mp3"

    func testBareAudioLinkIsTitledByItsAudioFile() async throws {
        let table: [(link: String, title: String)] = [
            (hpr, "hpr4803"),
            ("https://hub.hackerpublicradio.org/ccdn.php?filename=hpr4803.mp3", "hpr4803"),
            ("https://example.com/get.php?filename=%2Feps%2FMy%20Show%2Dpart%20one.MP3", "My Show part one"),
            ("https://example.com/get.php?url=https%3A%2F%2Fcdn.example.com%2Fa%2Fepisode-7.m4a%3Fx%3D1", "episode 7"),
            ("https://example.com/get.php?id=4803&filename=/eps/hpr4803.opus", "hpr4803"),
            ("https://example.com/?filename=hpr4803.mp3", "hpr4803"),
            ("https://dts.podtrac.com/redirect.mp3/hub.hackerpublicradio.org/ccdn.php?filename=/eps/hpr4803/hpr4803.mp3", "hpr4803"),
            ("https://pdst.fm/e/cdn.example.com/show/episode-7.mp3", "episode 7"),
            ("https://example.com/show/episode-7.mp3", "episode 7"),
            ("https://example.com/show/episode-7.mp3?token=abc", "episode 7"),
            // The path names an audio file, so a second one in the query (an intro, a fallback) doesn't.
            ("https://example.com/show/episode-7.mp3?intro=jingle.mp3", "episode 7")
        ]
        let resolver = PublicPodcastLinkResolver(fetch: { _ in throw URLError(.badURL) }, asynchronousFetch: { _ in throw URLError(.badURL) })
        for row in table {
            let request = LinkResolutionRequest(id: "title", inputURL: row.link, sourceSurface: "paste_link", createdAt: Date())
            for result in [try resolver.resolve(request), try await resolver.resolveAsync(request)] {
                XCTAssertEqual(result.selectedCandidate?.title, row.title, row.link)
                XCTAssertEqual(result.selectedCandidate?.sourceLink.title, row.title, row.link)
                XCTAssertEqual(result.selectedCandidate?.audioURL, row.link)
            }
        }
    }

    /// A link the publisher's feed declared audio, whose query names no file, keeps the address's own name.
    func testDeclaredAudioWithNoNamedFileKeepsTheAddressName() throws {
        let resolver = PublicPodcastLinkResolver(fetch: { _ in throw URLError(.badURL) })
        for link in ["https://example.com/ccdn.php?filename=", "https://example.com/ccdn.php?id=7",
                     "https://example.com/ccdn.php?filename=/eps/.mp3", "https://example.com/ccdn.php?filename=%20.mp3",
                     "https://example.com/ccdn.php"] {
            let request = LinkResolutionRequest(
                id: "title", inputURL: link, sourceSurface: "follow", createdAt: Date(), declaredAudio: true)
            XCTAssertEqual(try resolver.resolve(request).selectedCandidate?.title, "ccdn", link)
        }
    }
}
