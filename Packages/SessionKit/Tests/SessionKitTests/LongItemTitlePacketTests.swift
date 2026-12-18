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

    /// Neighbouring inputs around the limit: (name, the Library title, the title the packet must carry). A title of 500
    /// or fewer Characters that is not blank is sent exactly as Build 29 sends it, however many scalars it holds.
    private static let table: [(String, String, String)] = [
        ("short, unchanged", "A Useful Article", "A Useful Article"),
        ("short with outer spaces, unchanged", "  A Useful Article  ", "  A Useful Article  "),
        ("exactly 500 Characters", String(repeating: "b", count: 500), String(repeating: "b", count: 500)),
        ("500 Characters with outer spaces, unchanged", " " + String(repeating: "b", count: 498) + " ",
         " " + String(repeating: "b", count: 498) + " "),
        ("501 Characters", String(repeating: "c", count: 501), String(repeating: "c", count: 500)),
        ("precomposed é (one scalar) at the boundary", a499 + "é" + "tail", a499 + "é"),
        ("NFD e + combining acute across the boundary, composed before the cut", a499 + nfdE + "tail", a499 + "é"),
        ("NFD accents: 250 Characters, exactly 500 scalars", String(repeating: nfdE, count: 250), String(repeating: nfdE, count: 250)),
        ("NFD accents: 260 Characters, 520 scalars, sent whole as Build 29 does", String(repeating: nfdE, count: 260),
         String(repeating: nfdE, count: 260)),
        ("NFD accents: 501 Characters", String(repeating: nfdE, count: 501), String(repeating: "é", count: 500)),
        ("ZWJ family emoji across the boundary", a499 + "👨‍👩‍👧" + "tail", a499),
        ("ZWJ emoji throughout, 200 Characters, unchanged", String(repeating: "👩‍💻", count: 200), String(repeating: "👩‍💻", count: 200)),
        ("ZWJ emoji throughout, 501 Characters", String(repeating: "👩‍💻", count: 501), String(repeating: "👩‍💻", count: 166)),
        ("flag across the boundary", a499 + "🇨🇦" + "tail", a499),
        ("flags throughout, 300 Characters, unchanged", String(repeating: "🇨🇦", count: 300), String(repeating: "🇨🇦", count: 300)),
        ("Devanagari conjuncts, 600 scalars, unchanged", String(repeating: ksha, count: 200), String(repeating: ksha, count: 200)),
        ("Hindi title, 700 scalars, unchanged", hindi, hindi),
        ("multi-byte throughout", String(repeating: "日", count: 700), String(repeating: "日", count: 500)),
        ("cut lands after a space", String(repeating: "d", count: 499) + " " + String(repeating: "e", count: 50),
         String(repeating: "d", count: 499)),
        ("over 500 only through runs of inner spaces", String(repeating: "word  ", count: 100),
         Array(repeating: "word", count: 100).joined(separator: " ")),
        ("long run of leading spaces", String(repeating: " ", count: 600) + "Title", "Title"),
        ("leading newline on a long title", "\n" + String(repeating: "f", count: 600), String(repeating: "f", count: 500)),
        ("very long", String(repeating: "g", count: 20_000), String(repeating: "g", count: 500)),
        ("whitespace only", " \n\t ", SharedItemTitle.untitled),
        ("empty", "", SharedItemTitle.untitled)
    ]

    private static let hindi = String(repeating: "\u{0928}\u{092E}\u{0938}\u{094D}\u{0924}\u{0947} ", count: 100)

    func testEveryNeighbouringTitleExportsAndTheShippedBuildImportsIt() throws {
        for (name, title, expected) in Self.table {
            let item = Item(
                id: "item-\(UUID().uuidString)", title: title, mediaType: "text", text: "Some text with the durable idea in it.",
                externalReference: "https://example.com/article", status: "ready", externalReferenceType: "url"
            )
            let identity = SharedItemIdentityBuilder.exportIdentity(for: item, draftEditionDigests: [nil])
            XCTAssertEqual(identity.title, expected, name)
            // Every title fits the Characters every shipped reader counts; a title that had to be cut also fits the
            // schema's code points and any browser's grapheme clusters.
            XCTAssertLessThanOrEqual(identity.title.count, 500, name)
            if title.count > 500 {
                XCTAssertLessThanOrEqual(identity.title.unicodeScalars.count, 500, name)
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
    /// cut, or (500 or fewer Characters but more than 500 scalars) sent whole as Build 29 sends it; the friend's copy
    /// keeps the full one.
    func testAnotherEditionOfALongTitledEpisodeStillMatchesTheFriendsFullTitle() {
        let titles = [
            "Episode 12: " + String(repeating: "a very long description in the title ", count: 20),
            String(repeating: Self.ksha + "\u{093F} ", count: 150),
            String(repeating: Self.nfdE, count: 260),
            Self.hindi
        ]
        for title in titles {
            XCTAssertGreaterThan(title.unicodeScalars.count, SharedItemTitle.maximumScalars)
            let sender = episode("sender", file: "https://cdn.example.com/e12.mp3", title: title)
            let friend = episode("friend", file: "https://cdn.example.com/e12.opus", title: title)
            let packet = SharedItemIdentityBuilder.exportIdentity(for: sender, draftEditionDigests: [nil])
            XCTAssertLessThanOrEqual(packet.title.count, 500, title)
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

    /// The receiving side's title comparisons, each with its own fold, against neighbouring inputs: (name, the packet's
    /// title, the receiver's own title, whether the word-folding sites match, whether the search fallback's
    /// case-and-accent compare matches). Build 29 sends any title of 500 or fewer Characters whole, so those must keep
    /// matching whole; a cut title must match the receiver's full one; and what matched whole before still matches.
    private static let agreementTable: [(String, String, String, Bool, Bool)] = {
        let long = "Episode 12: " + String(repeating: "a long description in the title ", count: 20)
        let otherLong = "Episode 13: " + String(repeating: "a long description in the title ", count: 20)
        let tailLong = long + " part two"
        let nfdLong = String(repeating: "E\u{301}pisode cafe\u{301} ", count: 60)
        let nfcLong = nfdLong.precomposedStringWithCanonicalMapping
        let spacedLong = long.replacingOccurrences(of: " ", with: "   ")
        let near500 = String(repeating: "word ", count: 96)
        let near500Spaced = String(repeating: "word   ", count: 96)
        let hindi80 = String(repeating: "\u{0928}\u{092E}\u{0938}\u{094D}\u{0924}\u{0947} ", count: 80)
        let nfd260 = String(repeating: "e\u{301}", count: 260)
        let nfc260 = String(repeating: "\u{E9}", count: 260)
        let ellipsis = "Part 1\u{2026} " + String(repeating: "abcde ", count: 100)
        let dots = "Part 1... " + String(repeating: "abcde ", count: 100)
        return [
            ("short, same", "A Useful Episode", "A Useful Episode", true, true),
            ("short, case", "a useful episode", "A Useful Episode", true, true),
            ("short, inner and outer spaces", " A  Useful Episode ", "A Useful Episode", true, false),
            ("short, NFD against NFC", "Cafe\u{301} Talk", "Caf\u{E9} Talk", true, true),
            ("short, punctuation", "Monday\u{2019}s Briefing", "Monday's briefing", true, false),
            ("short lookalike", "Episode 12", "Episode 13", false, false),
            ("Build 29: 560 scalars, 500 or fewer Characters, sent whole", hindi80, hindi80, true, true),
            ("Build 29: 520 NFD scalars against the receiver's NFC copy", nfd260, nfc260, true, true),
            ("this build's cut against the full title", SharedItemTitle.packetTitle(long), long, true, true),
            ("this build's cut against an NFC copy, sent from NFD", SharedItemTitle.packetTitle(nfdLong), nfcLong, true, true),
            ("this build's cut against an NFD copy, sent from NFC", SharedItemTitle.packetTitle(nfcLong), nfdLong, true, true),
            ("this build's cut against a copy with runs of spaces", SharedItemTitle.packetTitle(long), spacedLong, true, true),
            ("a cut from runs of spaces against the plain copy", SharedItemTitle.packetTitle(spacedLong), long, true, true),
            ("whole title against a copy over 500 only through spaces", near500, near500Spaced, true, false),
            ("very long cut against the full title",
             SharedItemTitle.packetTitle(String(repeating: "h", count: 20_000)), String(repeating: "h", count: 20_000), true, true),
            ("long, differs only in punctuation, both whole", ellipsis, dots, true, false),
            ("long lookalike, differs early", SharedItemTitle.packetTitle(long), otherLong, false, false),
            ("long, differs only past the cut: the title agrees, the page, day and show decide",
             SharedItemTitle.packetTitle(long), tailLong, true, true)
        ]
    }()

    func testEveryTitleComparisonKeepsOldMatchesAndMatchesACutTitle() throws {
        let page = "https://example.com/show/episode-12"
        for (name, packetTitle, localTitle, words, compare) in Self.agreementTable {
            let edition = SharedItemIdentity(
                itemType: .podcast, canonicalURL: page, title: packetTitle, showTitle: "Show",
                enclosureURL: "https://cdn.example.com/e12.mp3", publishedAt: "2026-11-24")
            let localEdition = SharedItemIdentity(
                itemType: .podcast, canonicalURL: page, title: localTitle, showTitle: "Show",
                enclosureURL: "https://cdn.example.com/e12.opus", publishedAt: "2026-11-24")
            let anotherEdition = ImportedItemResolver.sameEpisodeInAnotherEdition(edition, localEdition)
            XCTAssertEqual(anotherEdition, words, "another edition: " + name)

            let privatePacket = SharedItemIdentity(itemType: .podcast, title: packetTitle, showTitle: "Show")
            let privateAgree = ImportedItemResolver.privateFeedEpisodesAgree(privatePacket, localEdition)
            XCTAssertEqual(privateAgree, words, "private feed: " + name)

            let feed = ParsedFeed(format: .rss, title: "Show", homePageURL: nil, feedURL: nil, items: [
                ParsedFeedItem(id: "one", title: localTitle, url: "https://example.com/1"),
                ParsedFeedItem(id: "other", title: "Something else entirely", url: "https://example.com/2")
            ])
            var pasted: String?
            if case .matched(let episode) = SharedEpisodeFeedMatcher.match(privatePacket, in: feed) { pasted = episode.id }
            XCTAssertEqual(pasted, words ? "one" : nil, "pasted feed: " + name)

            let friendAudio = "https://cdn.example.com/friend.mp3"
            let review = LinkResolutionResult(
                requestId: "lookup", status: .needsReview, originalLink: SourceLink(url: page),
                selectedCandidate: nil, candidates: [searchCandidate(localTitle, audio: friendAudio),
                                                     searchCandidate("Something else entirely", audio: "https://cdn.example.com/other.mp3")])
            let request = LinkResolutionRequest(id: "r", inputURL: page, sourceSurface: "spoken_margins_package", createdAt: created)
            let settled = try? SharedPodcastResolutionPolicy.settle(review, item: edition, request: request)
            let chosen = settled?.result.selectedCandidate?.audioURL
            XCTAssertEqual(chosen, compare ? friendAudio : nil, "search fallback: " + name)
        }
    }

    private func searchCandidate(_ title: String, audio: String) -> LinkResolutionCandidate {
        LinkResolutionCandidate(
            sourceLink: SourceLink(url: "https://example.com/feed.xml", provider: "rss", role: "canonical_feed"),
            title: title, episodeGUID: "guid-" + audio, audioURL: audio, confidence: 0.7)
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
