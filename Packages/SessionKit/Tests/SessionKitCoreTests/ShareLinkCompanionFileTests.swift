import Foundation
import SessionKit
@testable import SessionKitSharing
import XCTest

/// The `.spokenmargins` file goes in the same message as a share link only when the friend has nothing to play from the
/// link (#6206). An episode pasted from a public feed has no page address of its own (its page address is the feed,
/// which the preview leaves out), but its packet carries a public `https` audio address the link's page plays, so the
/// link goes alone. Real packets: the builder writes each, the archive writes it and reads it back.
final class ShareLinkCompanionFileTests: XCTestCase {
    private var root: URL!
    private let createdAt = Date(timeIntervalSince1970: 1_777_000_000)

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("link-companion-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testTheFileGoesOnlyWhenThereIsNoPageAndNoPublicAudio() throws {
        let rows: [(String, SharedItemIdentity, Bool)] = [
            // The issue's case: a self-hosted public feed, its URL as the page address, the MP3 on GitHub Pages.
            ("public feed episode with no page", SharedItemIdentity(
                itemType: .podcast, canonicalURL: "https://someone.github.io/show/feed.rss", title: "Episode 1",
                enclosureURL: "https://someone.github.io/show/episode-1.mp3"), false),
            ("episode with audio and no address at all", SharedItemIdentity(
                itemType: .podcast, title: "Episode 13", enclosureURL: "https://traffic.megaphone.fm/ABC1234567891.mp3"), false),
            ("episode with a page", SharedItemIdentity(
                itemType: .podcast, canonicalURL: "https://example.com/episode-12", title: "Episode 12",
                enclosureURL: "https://traffic.megaphone.fm/ABC1234567890.mp3"), false),
            // Only an episode's page plays from the audio address: an article with a voiceover and no page keeps the file.
            ("article with audio and no page", SharedItemIdentity(
                itemType: .text, title: "Read aloud", enclosureURL: "https://cdn.example.com/voiceover.mp3"), true),
            ("article with a page", SharedItemIdentity(itemType: .text, canonicalURL: "https://example.com/article", title: "An Article"), false),
            ("episode with neither", SharedItemIdentity(itemType: .podcast, title: "Bundled"), true),
            ("episode whose only address is its feed", SharedItemIdentity(
                itemType: .podcast, canonicalURL: "https://someone.github.io/show/feed.rss", title: "Episode 2"), true),
            ("pasted text", SharedItemIdentity(itemType: .text, title: "Pasted"), true),
            ("pdf", SharedItemIdentity(itemType: .pdf, title: "A Paper"), true),
            ("recording", SharedItemIdentity(itemType: .other, title: "A Recording"), true)
        ]
        for (name, item, expected) in rows {
            let package = try readBack(item: item, name: name)
            let preview = try ShareLinkPacketPreview.preview(of: package)
            XCTAssertEqual(ShareLinkPacketPreview.needsCompanionFile(of: package, preview: preview), expected, name)
        }
    }

    /// A doubt keeps the file in the message: an audio address that isn't plainly public `https` never takes it out.
    func testOnlyAPlainPublicHttpsAudioAddressCounts() {
        let rows: [(String?, Bool)] = [
            ("https://someone.github.io/show/episode-1.mp3", true),
            ("  https://someone.github.io/show/episode-1.mp3\n", true),
            ("HTTPS://cdn.example.com/ep.mp3", true),
            (nil, false),
            ("", false),
            ("   ", false),
            ("http://someone.github.io/show/episode-1.mp3", false),
            ("https://user:pass@cdn.example.com/ep.mp3", false),
            ("https://cdn.example.com:8443/ep.mp3", false),
            ("https://cdn.example.com/ep.mp3?token=abc123", false),
            ("https://c10.patreonusercontent.com/4/patreon-media/p/post/98765/a1/episode.mp3?token-time=1790000000&token-hash=pAtReOnSeCrEt7f3a9c2e41b8d6", false),
            ("file:///private/episode.mp3", false),
            // A friend elsewhere can't reach a home-network or local address.
            ("https://nas.local/ep.mp3", false),
            ("https://192.168.1.10/ep.mp3", false),
            ("https://localhost/ep.mp3", false),
            ("https://nas/ep.mp3", false),
            ("https://router.home/ep.mp3", false),
            ("episode.mp3", false)
        ]
        for (address, expected) in rows {
            XCTAssertEqual(ShareLinkPacketPreview.isPublicAudioAddress(address), expected, address ?? "nil")
        }
    }

    private func readBack(item: SharedItemIdentity, name: String) throws -> VerifiedSpokenMarginsPackage {
        let selection = ReviewedInterjectionSelection(
            packageScopedId: "margin-0001",
            revision: InterjectionShareRevision(
                id: "revision-0", interjectionId: "ij-0", itemId: "item", sessionId: "session",
                createdAt: createdAt, approvedTranscript: "Thought 1.",
                anchorBefore: "Before.", anchorAfter: "After.", status: .senderApproved
            ),
            anchor: PortableAnchorEvidence(anchorType: .media, mediaTimeMs: 13_000),
            representation: .textOnly
        )
        let slug = name.replacingOccurrences(of: " ", with: "-")
        let prepared = try SpokenMarginsPackageBuilder.prepare(
            packageId: "companion-\(slug)", createdAt: createdAt, item: item,
            itemTransportSelection: .reference, selections: [selection]
        )
        let url = root.appendingPathComponent("\(slug).spokenmargins")
        _ = try SpokenMarginsPackageArchive.write(prepared, to: url)
        return try SpokenMarginsPackageArchive.read(from: url, extractingAssetsTo: root.appendingPathComponent("assets-\(slug)"))
    }
}
