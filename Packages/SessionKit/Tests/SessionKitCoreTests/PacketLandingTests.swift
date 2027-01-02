#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation
import SessionKit
import SessionKitPersistence
import SessionKitSharing
import XCTest
import ZIPFoundation

/// Which Library item a friend's packet lands on, and what may go in one or come out of one (#7263). Each packet is
/// written by the real writer and read back by the real reader, and what is saved goes into a real SQLite Library.
///
/// The Mac-only files (SharedPacketEditionMatchTests, LinkedFileEpisodeMatchTests, ExactLocalAudioImportTests) cover
/// more of the same rules, but no pull request runs them.
final class PacketLandingTests: XCTestCase {
    private var root: URL!
    private var store: SQLiteSessionStore!
    private let created = Date(timeIntervalSince1970: 1_777_000_000)
    private let page = "https://podcasts.example.com/episodes/harbour-lights"
    private let enclosure = "https://cdn.example.com/audio/harbour-lights.mp3"
    private let articleURL = "https://news.example.com/story"
    private let original = "The story, as first saved. It runs two short paragraphs."

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("PacketLandingTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = try SQLiteSessionStore(path: root.appendingPathComponent("listener.sqlite").path)
    }

    override func tearDownWithError() throws {
        store = nil
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: Which item

    /// The listener holds the episode twice: streamed from its feed, and as the same bytes imported from Files. Until
    /// they say which episode the file is, the file does not take the friend's Margins from the feed's row.
    func testAnUnlinkedFileDoesNotWinOverTheEpisodeFromItsFeed() throws {
        let digest = String(repeating: "a", count: 64)
        let packet = try received(episodePacket(guid: "harbour-lights", digest: digest)).manifest.item
        let items = try library([
            episode("from-feed", guid: "harbour-lights", audio: enclosure),
            audioFile("unlinked-file")
        ])
        XCTAssertEqual(match(packet, items, digest: digest), "from-feed")
        XCTAssertEqual(match(packet, items.reversed(), digest: digest), "from-feed")

        let linked = try ImportedFileEpisodeLink.link(
            audioFile("unlinked-file"),
            to: LinkResolutionCandidate(
                sourceLink: SourceLink(url: page), title: "Harbour Lights", showTitle: "Example Show",
                episodeGUID: "harbour-lights", audioURL: enclosure, confidence: 1),
            pageURL: page)
        XCTAssertEqual(match(packet, [items.first { $0.id == "from-feed" }!, linked], digest: digest), "unlinked-file",
                       "once the listener links the file to the episode, the file they chose wins")
    }

    /// A re-saved article keeps its older copy. Both copies hold the same words, so only the exact edition the packet
    /// names tells them apart, and it beats the newer copy.
    func testThePacketsExactEditionBeatsANewerCopyOfTheSameText() throws {
        let packet = try received(articlePacket(text: original)).manifest.item
        let items = try library([
            article("as-sent", text: original, added: 100),
            article("respaced", text: original.replacingOccurrences(of: ". ", with: ".  "), added: 200)
        ])
        XCTAssertEqual(match(packet, items), "as-sent")
        XCTAssertEqual(match(packet, items.reversed()), "as-sent")
    }

    /// A packet for none of the copies lands on the most recently added one.
    func testAPacketForNeitherEditionLandsOnTheNewestCopy() throws {
        let packet = try received(articlePacket(text: "Rewritten again; nothing here matches.")).manifest.item
        let items = try library([
            article("older", text: original, added: 100),
            article("newer", text: "The story, as corrected later.", added: 200)
        ])
        XCTAssertEqual(match(packet, items), "newer")
        XCTAssertEqual(match(packet, items.reversed()), "newer")
    }

    /// One episode in two feed editions (#5286): the same page, title and day, each with its own GUID and file. The
    /// packet's audio address matches neither, so the GUID alone picks the row it was made on.
    func testWithTwoFeedEditionsTheGUIDPicksTheRow() throws {
        let items = try library([
            episode("mp3-row", guid: "hl-mp3", audio: enclosure),
            episode("opus-row", guid: "hl-opus", audio: "https://cdn.example.com/audio/harbour-lights.opus")
        ])
        for (guid, row) in [("hl-mp3", "mp3-row"), ("hl-opus", "opus-row")] {
            let packet = try received(episodePacket(guid: guid, audio: "https://mirror.example.org/their-copy.ogg"))
                .manifest.item
            XCTAssertEqual(match(packet, items), row, guid)
            XCTAssertEqual(match(packet, items.reversed()), row, guid)
        }
    }

    /// An item in the Trash no longer holds the friend's layer that landed on it.
    func testADeletedItemStopsHoldingAFriendsLayer() throws {
        let item = article("story", text: original, added: 100)
        try store.saveItem(item)
        let packet = try received(articlePacket(text: original))
        try SpokenMarginsPackageImporter.importPackage(packet, itemId: item.id, importedAt: created, repository: store)
        let layer = try XCTUnwrap(try store.loadImportedCommentaryLayers(itemId: item.id).first)
        XCTAssertTrue(SharedPacketItemMatcher.layerHasValidItemAssociation(
            layer, item: try store.loadItem(id: item.id), ownedAudiobookDigest: nil))

        try store.moveItemToTrash(id: item.id)

        XCTAssertFalse(SharedPacketItemMatcher.layerHasValidItemAssociation(
            layer, item: try store.loadItem(id: item.id), ownedAudiobookDigest: nil))
    }

    // MARK: What may go in or come out

    /// A map-only packet has no Margins; importing it as one would leave an empty friend's layer on the item.
    func testAMapOnlyPacketIsNotImportedAsAMarginLayer() throws {
        let text = "The harbour town woke slowly that morning, with the fishing boats rocking against their ropes.\n\n"
            + "Marta carried her father's ledger down to the customs shed, where a clerk promised to read every line."
        let blocks = ListeningEdition.blocks(in: text)
        let proposal = try ListeningMapPacketBuilder.proposal(
            id: "map-harbour", generator: "test", languageCode: "en", createdAt: created,
            scenes: blocks.enumerated().map { index, block in
                .init(title: "Part \(index + 1)", summary: "Section \(index + 1).", startChar: block.startChar, endChar: block.endChar)
            },
            text: text)
        let packet = try received(ListeningMapPacketBuilder.prepare(
            packageId: "map-packet", createdAt: created,
            item: ListeningMapPacketBuilder.identity(itemType: .text, title: "The Harbour Town", canonicalURL: articleURL, text: text),
            proposal: proposal, senderDisplayLabel: "A Friend"))
        XCTAssertTrue(ListeningMapPacket.isMapPacket(packet.manifest))

        XCTAssertThrowsError(try SpokenMarginsPackageImporter.importPackage(
            packet, itemId: "story", importedAt: created, repository: store)
        ) {
            XCTAssertEqual($0 as? SpokenMarginsPackageArchiveError,
                           .invalidManifest("a listening map packet has no Margins to import"))
        }
        XCTAssertEqual(try store.loadImportedCommentaryLayers(itemId: "story").count, 0)
    }

    /// A meeting transcript stays on the phone, even when the sender confirms they may share it (#2997).
    func testAMeetingTranscriptNeverTravelsInAPacket() throws {
        let words = "Priya said the quarterly numbers stay inside this room until Friday."
        func packetText(referenceType: String) throws -> String {
            var item = article("meeting", text: words, added: 100)
            item.externalReference = nil
            item.externalReferenceType = referenceType
            let identity = SharedItemIdentity(
                itemType: .text, title: "Planning meeting",
                normalizedContentSHA256: PortableArticleAnchorResolver.normalizedContentSHA256(words),
                exactEditionSHA256: PortableArticleAnchorResolver.exactEditionSHA256(words))
            let transport = SharedMarginExport.itemTransport(
                item: item, identity: identity, isAppAuthored: false, confirmsPrivateRights: true)
            let url = try write(prepare(item: identity, transport: transport))
            let archive = try Archive(url: url, accessMode: .read)
            var everything = Data()
            for entry in archive {
                _ = try archive.extract(entry) { everything.append($0) }
            }
            return String(decoding: everything, as: UTF8.self)
        }
        XCTAssertTrue(try packetText(referenceType: "file").contains(words),
                      "an ordinary private file the sender confirmed does travel, so the check below can see it")
        XCTAssertFalse(try packetText(referenceType: TranscriptItemText.referenceType).contains("quarterly numbers"))
    }

    // MARK: Onto a local audio file

    /// A packet lands on the listener's own audio file only while it is still the file the Library recorded.
    func testAChangedAudioFileIsRefused() throws {
        let file = root.appendingPathComponent("episode.m4a")
        try Data("the bytes the Library recorded".utf8).write(to: file)
        let recorded = try digest(of: file)
        let recipient = SharedPacketItemMatcher.localIdentity(for: audioFile("owned"), ownedAudiobookDigest: recorded)
        let packet = try received(episodePacket(guid: "harbour-lights"))
        XCTAssertEqual(
            try LocalAudioPacketAdmission.admitted(packet, recipient: recipient, itemId: "owned", actualDigest: recorded),
            .podcastCommentary)

        try Data("different bytes under the same name".utf8).write(to: file)

        XCTAssertThrowsError(try LocalAudioPacketAdmission.admitted(
            packet, recipient: recipient, itemId: "owned", actualDigest: try digest(of: file)))
    }

    /// An article's packet that does not name this exact file has no place on audio.
    func testAnArticlePacketIsRefusedByALocalAudioFile() throws {
        let recorded = String(repeating: "b", count: 64)
        let recipient = SharedPacketItemMatcher.localIdentity(for: audioFile("owned"), ownedAudiobookDigest: recorded)
        let packet = try received(articlePacket(text: original))

        XCTAssertThrowsError(try LocalAudioPacketAdmission.admitted(
            packet, recipient: recipient, itemId: "owned", actualDigest: recorded))
    }

    // MARK: Library

    private func article(_ id: String, text: String, added: TimeInterval) -> Item {
        Item(id: id, title: "A story", mediaType: "text", text: text, externalReference: articleURL, status: "ready",
             createdAt: Date(timeIntervalSince1970: added))
    }

    private func episode(_ id: String, guid: String, audio: String) -> Item {
        var item = Item(id: id, title: "Harbour Lights", mediaType: "podcast", text: nil, externalReference: page,
                        status: "ready", media: ItemMedia(sourceType: .remoteStream, url: audio),
                        createdAt: Date(timeIntervalSince1970: 100))
        item.episodeGUID = guid
        item.showTitle = "Example Show"
        item.publishedAt = "2026-09-29T10:00:00Z"
        return item
    }

    /// An audio file the listener imported from Files, not linked to any episode.
    private func audioFile(_ id: String) -> Item {
        let url = "file:///var/mobile/Audiobooks/\(id).m4a"
        return Item(id: id, title: "harbour-lights", mediaType: "audiobook", text: nil, externalReference: url,
                    status: "ready", externalReferenceType: "audiobook",
                    media: ItemMedia(sourceType: .nativeMediaFile, url: url, nativeMediaId: "audio-\(id)"),
                    createdAt: Date(timeIntervalSince1970: 200))
    }

    private func library(_ items: [Item]) throws -> [Item] {
        for item in items { try store.saveItem(item) }
        return try items.map { try store.loadItem(id: $0.id) }
    }

    private func match(_ packet: SharedItemIdentity, _ items: [Item], digest: String? = nil) -> String? {
        SharedPacketItemMatcher.matchingItemId(for: packet, among: items, ownedAudiobookDigest: { item in
            item.mediaType == "audiobook" ? digest : nil
        })
    }

    private func digest(of url: URL) throws -> String {
        SHA256.hash(data: try Data(contentsOf: url)).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Packets

    private func episodePacket(guid: String, audio: String? = nil, digest: String? = nil) throws -> PreparedSpokenMarginsPackage {
        try prepare(item: SharedItemIdentity(
            itemType: .podcast, canonicalURL: page, originalURL: page, title: "Harbour Lights",
            showTitle: "Example Show", episodeGUID: guid, enclosureURL: audio ?? enclosure,
            publishedAt: "2026-09-29T10:00:00Z", exactEditionSHA256: digest
        ), anchor: PortableAnchorEvidence(anchorType: .media, mediaTimeMs: 600_000))
    }

    private func articlePacket(text: String) throws -> PreparedSpokenMarginsPackage {
        try prepare(item: SharedItemIdentity(
            itemType: .text, canonicalURL: articleURL, originalURL: articleURL, title: "A story",
            normalizedContentSHA256: PortableArticleAnchorResolver.normalizedContentSHA256(text),
            exactEditionSHA256: PortableArticleAnchorResolver.exactEditionSHA256(text)
        ))
    }

    private func prepare(
        item: SharedItemIdentity,
        transport: ReviewedItemTransportSelection = .reference,
        anchor: PortableAnchorEvidence = PortableAnchorEvidence(anchorType: .text, exactText: "The story, as first saved.")
    ) throws -> PreparedSpokenMarginsPackage {
        try SpokenMarginsPackageBuilder.prepare(
            packageId: "package-\(UUID().uuidString)", createdAt: created, item: item, itemTransportSelection: transport,
            selections: [.init(
                packageScopedId: "margin-0001",
                revision: InterjectionShareRevision(
                    id: "revision-1", interjectionId: "note-1", itemId: "their-item", sessionId: "their-session",
                    createdAt: created, approvedTranscript: "A friend's thought.", anchorBefore: "", anchorAfter: "",
                    status: .senderApproved),
                anchor: anchor, representation: .textOnly)],
            senderDisplayLabel: "A Friend")
    }

    private func write(_ prepared: PreparedSpokenMarginsPackage) throws -> URL {
        let url = root.appendingPathComponent("\(UUID().uuidString).spokenmargins")
        _ = try SpokenMarginsPackageArchive.write(prepared, to: url)
        return url
    }

    private func received(_ prepared: PreparedSpokenMarginsPackage) throws -> VerifiedSpokenMarginsPackage {
        try SpokenMarginsPackageArchive.read(
            from: try write(prepared), extractingAssetsTo: root.appendingPathComponent("assets-\(UUID().uuidString)"))
    }
}
