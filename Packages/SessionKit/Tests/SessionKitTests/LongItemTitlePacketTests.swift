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
    /// The Devanagari conjunct "kṣa" (क + virama + ष): three scalars, one Character in Unicode 15.1 and later, two before.
    private static let ksha = "\u{0915}\u{094D}\u{0937}"
    /// "e" with a combining acute (NFD): two scalars, one Character.
    private static let nfdE = "e\u{301}"

    /// Neighbouring inputs around the limit: (name, the Library title, the title the packet must carry, or nil where it
    /// depends on the runtime's Unicode version and only the invariants are checked).
    private static let table: [(String, String, String?)] = [
        ("short, unchanged", "A Useful Article", "A Useful Article"),
        ("short with outer spaces, unchanged", "  A Useful Article  ", "  A Useful Article  "),
        ("exactly 500 scalars", String(repeating: "b", count: 500), String(repeating: "b", count: 500)),
        ("501 scalars", String(repeating: "c", count: 501), String(repeating: "c", count: 500)),
        ("precomposed é (one scalar) at the boundary", a499 + "é" + "tail", a499 + "é"),
        ("NFD e + combining acute across the boundary", a499 + nfdE + "tail", a499),
        ("NFD accents: 250 Characters, exactly 500 scalars", String(repeating: nfdE, count: 250), String(repeating: nfdE, count: 250)),
        ("NFD accents: 260 Characters, 520 scalars", String(repeating: nfdE, count: 260), String(repeating: nfdE, count: 250)),
        ("ZWJ family emoji across the boundary", a499 + "👨‍👩‍👧" + "tail", a499),
        ("ZWJ emoji throughout", String(repeating: "👩‍💻", count: 200), String(repeating: "👩‍💻", count: 166)),
        ("flag across the boundary", a499 + "🇨🇦" + "tail", a499),
        ("flags throughout", String(repeating: "🇨🇦", count: 300), String(repeating: "🇨🇦", count: 250)),
        ("Devanagari conjuncts, 600 scalars", String(repeating: ksha, count: 200), nil),
        ("Hindi title, 700 scalars", String(repeating: "\u{0928}\u{092E}\u{0938}\u{094D}\u{0924}\u{0947} ", count: 100), nil),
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
            if let expected { XCTAssertEqual(identity.title, expected, name) }
            // At most 500 by every count a reader uses: Swift and Python Characters, a browser's grapheme clusters (never
            // more than the scalars), and the schema's code points.
            XCTAssertLessThanOrEqual(identity.title.unicodeScalars.count, SharedItemTitle.maximumScalars, name)
            XCTAssertLessThanOrEqual(identity.title.count, SharedItemTitle.maximumScalars, name)
            if title.unicodeScalars.count > SharedItemTitle.maximumScalars {
                // A cut ends on a Character boundary of the trimmed title, and no more of it would fit.
                let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
                XCTAssertTrue(trimmed.hasPrefix(identity.title), name)
                let rest = trimmed.dropFirst(identity.title.count).drop(while: { $0.isWhitespace })
                if let next = rest.first {
                    XCTAssertGreaterThan(
                        trimmed.unicodeScalars.count - rest.unicodeScalars.count + next.unicodeScalars.count,
                        SharedItemTitle.maximumScalars, name)
                }
            }

            let url = root.appendingPathComponent("\(UUID().uuidString).spokenmargins")
            XCTAssertNoThrow(try exportPacket(prepare(identity), to: url), name)
            let read = try? SpokenMarginsPackageArchive.read(from: url, extractingAssetsTo: root.appendingPathComponent(UUID().uuidString))
            XCTAssertEqual(read?.manifest.item.title, identity.title, name)

            // The receiver's own copy (same link, full title) is still the item the packet lands on.
            XCTAssertEqual(SharedPacketItemMatcher.matchingItemId(for: identity, among: [item]), item.id, name)
        }
    }

    /// Two editions of one podcast episode (same page, different files) match by title (#5286). The sender's title is
    /// cut; the friend's copy keeps the full one.
    func testAnotherEditionOfALongTitledEpisodeStillMatchesTheFriendsFullTitle() {
        let titles = [
            "Episode 12: " + String(repeating: "a very long description in the title ", count: 20),
            String(repeating: Self.ksha + "\u{093F} ", count: 150),
            String(repeating: Self.nfdE, count: 260)
        ]
        for title in titles {
            XCTAssertGreaterThan(title.unicodeScalars.count, SharedItemTitle.maximumScalars)
            let sender = episode("sender", file: "https://cdn.example.com/e12.mp3", title: title)
            let friend = episode("friend", file: "https://cdn.example.com/e12.opus", title: title)
            let packet = SharedItemIdentityBuilder.exportIdentity(for: sender, draftEditionDigests: [nil])
            XCTAssertLessThanOrEqual(packet.title.unicodeScalars.count, SharedItemTitle.maximumScalars, title)
            XCTAssertTrue(
                ImportedItemResolver.canRepresentSameWork(packet, SharedItemIdentityBuilder.localIdentity(for: friend)), title)
            XCTAssertEqual(SharedPacketItemMatcher.matchingItemId(for: packet, among: [friend]), friend.id, title)
        }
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
