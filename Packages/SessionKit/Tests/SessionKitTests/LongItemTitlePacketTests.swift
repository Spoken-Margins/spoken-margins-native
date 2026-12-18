import Foundation
import SessionKit
@testable import SessionKitFeeds
@testable import SessionKitSharing
import XCTest

/// An item whose title is past the packet reader's 500 Characters (or blank) could not be shared at all: the writer's
/// own validation refused the manifest. The packet now carries `SharedItemTitle.packetTitle`, the last shipped build's
/// reader still imports it (`exportPacket` runs Build 29's reader), and the receiver still matches its own full-length
/// copy where titles take part in matching.
final class LongItemTitlePacketTests: XCTestCase {
    private let created = Date(timeIntervalSince1970: 1_777_000_000)
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LongItemTitlePacketTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private static let a499 = String(repeating: "a", count: 499)

    /// Neighbouring inputs around the limit: (name, the Library title, the title the packet must carry).
    private static let table: [(String, String, String)] = [
        ("short, unchanged", "A Useful Article", "A Useful Article"),
        ("short with outer spaces, unchanged", "  A Useful Article  ", "  A Useful Article  "),
        ("exactly 500", String(repeating: "b", count: 500), String(repeating: "b", count: 500)),
        ("501", String(repeating: "c", count: 501), String(repeating: "c", count: 500)),
        ("precomposed é at the boundary", a499 + "é" + "tail", a499 + "é"),
        ("e + combining acute at the boundary", a499 + "e\u{301}" + "tail", a499 + "e\u{301}"),
        ("ZWJ family emoji at the boundary", a499 + "👨‍👩‍👧" + "tail", a499 + "👨‍👩‍👧"),
        ("flag emoji at the boundary", a499 + "🇨🇦" + "tail", a499 + "🇨🇦"),
        ("multi-byte throughout", String(repeating: "日", count: 700), String(repeating: "日", count: 500)),
        ("cut lands after a space", String(repeating: "d", count: 499) + " " + String(repeating: "e", count: 50),
         String(repeating: "d", count: 499)),
        ("long run of leading spaces", String(repeating: " ", count: 600) + "Title", "Title"),
        ("leading newline on a long title", "\n" + String(repeating: "f", count: 600), String(repeating: "f", count: 500)),
        ("whitespace only", " \n\t ", SharedItemTitle.untitled),
        ("empty", "", SharedItemTitle.untitled)
    ]

    func testEveryNeighbouringTitleExportsAndTheShippedBuildImportsIt() throws {
        for (name, title, expected) in Self.table {
            let item = Item(
                id: "item-\(UUID().uuidString)", title: title, mediaType: "text", text: "Some text with the durable idea in it.",
                externalReference: "https://example.com/article", status: "ready", externalReferenceType: "url"
            )
            let identity = SharedItemIdentityBuilder.exportIdentity(for: item, draftEditionDigests: [nil])
            XCTAssertEqual(identity.title, expected, name)
            XCTAssertLessThanOrEqual(identity.title.count, SharedItemTitle.maximumCharacters, name)

            let url = root.appendingPathComponent("\(UUID().uuidString).spokenmargins")
            XCTAssertNoThrow(try exportPacket(prepare(identity), to: url), name)
            let read = try? SpokenMarginsPackageArchive.read(from: url, extractingAssetsTo: root.appendingPathComponent(UUID().uuidString))
            XCTAssertEqual(read?.manifest.item.title, expected, name)

            // The receiver's own copy (same link, full title) is still the item the packet lands on.
            XCTAssertEqual(SharedPacketItemMatcher.matchingItemId(for: identity, among: [item]), item.id, name)
        }
    }

    /// Two editions of one podcast episode (same page, different files) match by title (#5286). The sender's title is
    /// cut; the friend's copy keeps the full one.
    func testAnotherEditionOfALongTitledEpisodeStillMatchesTheFriendsFullTitle() {
        let title = "Episode 12: " + String(repeating: "a very long description in the title ", count: 20)
        XCTAssertGreaterThan(title.count, SharedItemTitle.maximumCharacters)
        let sender = episode("sender", file: "https://cdn.example.com/e12.mp3", title: title)
        let friend = episode("friend", file: "https://cdn.example.com/e12.opus", title: title)
        let packet = SharedItemIdentityBuilder.exportIdentity(for: sender, draftEditionDigests: [nil])
        XCTAssertLessThanOrEqual(packet.title.count, SharedItemTitle.maximumCharacters)
        XCTAssertTrue(ImportedItemResolver.canRepresentSameWork(packet, SharedItemIdentityBuilder.localIdentity(for: friend)))
        XCTAssertEqual(SharedPacketItemMatcher.matchingItemId(for: packet, among: [friend]), friend.id)
    }

    /// A packet from a private feed carries no GUID or link; the recipient's pasted feed is searched by title.
    func testThePastedFeedFindsALongTitledEpisodeByItsCutTitle() throws {
        let title = String(repeating: "Bonus episode with a long title ", count: 20)
        let feed = try FeedParser().parse(data: Data("""
        <rss version="2.0"><channel><title>Show</title>
        <item><title>\(title)</title><guid>private-guid</guid><enclosure url="https://example.com/a.mp3" type="audio/mpeg"/></item>
        <item><title>Another episode</title><guid>other</guid><enclosure url="https://example.com/b.mp3" type="audio/mpeg"/></item>
        </channel></rss>
        """.utf8))
        let packet = SharedItemIdentity(itemType: .podcast, title: SharedItemTitle.packetTitle(title))
        guard case .matched(let episode) = SharedEpisodeFeedMatcher.match(packet, in: feed) else {
            return XCTFail("expected one episode, got \(SharedEpisodeFeedMatcher.match(packet, in: feed))")
        }
        XCTAssertEqual(episode.id, "private-guid")
    }

    // MARK: Fixtures

    private func episode(_ id: String, file: String, title: String) -> Item {
        var item = Item(
            id: id, title: title, mediaType: "transcript_backed_media", text: nil,
            externalReference: "https://example.com/show/episode-12", status: "ready", externalReferenceType: "url",
            media: ItemMedia(sourceType: .remoteStream, url: file, durationMs: nil)
        )
        item.episodeGUID = file
        item.showTitle = "Show"
        item.publishedAt = "Tue, 24 Nov 2026 00:00:00 +0000"
        return item
    }

    private func prepare(_ item: SharedItemIdentity) throws -> PreparedSpokenMarginsPackage {
        let revision = InterjectionShareRevision(
            id: "revision-approved", interjectionId: "private-note", itemId: "private-item",
            sessionId: "private-session", createdAt: created, approvedTranscript: "A sender-reviewed thought.",
            anchorBefore: "Before this passage.", anchorAfter: "After this passage.", status: .senderApproved
        )
        return try SpokenMarginsPackageBuilder.prepare(
            packageId: "package-article-001", createdAt: created, item: item, itemTransportSelection: .reference,
            selections: [.init(
                packageScopedId: "margin-001", revision: revision,
                anchor: .init(anchorType: .text, exactText: "The durable idea that prompted this note."),
                representation: .textOnly
            )],
            senderDisplayLabel: "A Friend", suggestedRevealMode: .companion
        )
    }
}
