import Foundation
@testable import SessionKit
@testable import SessionKitSharing
import XCTest

/// #6291: a friend's "Send as a file" packet of a feed episode names it by the episode page, with the audio in
/// `enclosureURL`. A listener who adds that episode by its audio link has no GUID and the audio as its address, so the
/// packet must match by the audio file itself, and only the same file may match.
final class EpisodeAudioLinkMatchTests: XCTestCase {
    private let page = "https://hackerpublicradio.org/eps/hpr4777/index.html"
    private let audio = "https://hub.hackerpublicradio.org/ccdn.php?filename=/eps/hpr4777/hpr4777.mp3"

    /// The sender's copy, as Find a Podcast adds a feed episode: the page as its address, the audio as its media.
    private func feedEpisode(durationMs: Int? = 1_800_000) -> Item {
        var item = Item(
            id: "feed-episode", title: "HPR4777: An episode", mediaType: "transcript_backed_media",
            text: nil, externalReference: page, status: "ready", externalReferenceType: "url",
            media: ItemMedia(sourceType: .remoteStream, url: audio, durationMs: durationMs)
        )
        // HPR's feed (hpr_mp3_rss.php, read 2026-12-14) gives the page as <link> and the enclosure address as <guid>.
        item.episodeGUID = audio
        item.showTitle = "Hacker Public Radio"
        item.publishedAt = "Mon, 14 Dec 2026 00:00:00 GMT"
        return item
    }

    /// The listener's copy, added with nothing but an audio link.
    private func audioLinkItem(_ link: String, durationMs: Int? = nil, guid: String? = nil) -> Item {
        var item = Item(
            id: "audio-link-\(UUID().uuidString)", title: "hpr4777.mp3", mediaType: "transcript_backed_media",
            text: nil, externalReference: link, status: "ready", externalReferenceType: "url",
            media: ItemMedia(sourceType: .remoteStream, url: link, durationMs: durationMs)
        )
        item.episodeGUID = guid
        return item
    }

    private var packet: SharedItemIdentity {
        SharedItemIdentityBuilder.exportIdentity(for: feedEpisode(), draftEditionDigests: [nil])
    }

    private func identity(_ type: SharedItemType, enclosure: String?, guid: String?) -> SharedItemIdentity {
        SharedItemIdentity(
            itemType: type, canonicalURL: page, originalURL: page, title: "HPR4777: An episode",
            showTitle: type == .podcast ? "Hacker Public Radio" : nil, episodeGUID: guid, enclosureURL: enclosure,
            durationMs: 1_800_000
        )
    }

    private func matches(_ packet: SharedItemIdentity, _ local: Item) -> Bool {
        ImportedItemResolver.canRepresentSameWork(packet, SharedItemIdentityBuilder.localIdentity(for: local))
    }

    // MARK: Done when 1

    func testAFeedEpisodePacketMatchesTheSameEpisodeAddedByItsAudioLink() {
        XCTAssertEqual(packet.canonicalURL, page, "the packet names the page, as the app exports it")
        XCTAssertEqual(packet.enclosureURL, audio)
                let local = audioLinkItem(audio)
        XCTAssertTrue(matches(packet, local))
        XCTAssertEqual(SharedPacketItemMatcher.matchingItemId(for: packet, among: [local]), local.id)
        let resolution = ImportedItemResolver.resolve(
            item: packet, interjections: [], against: SharedItemIdentityBuilder.localIdentity(for: local), itemText: nil
        )
        XCTAssertNotEqual(resolution.status, .wrongSource)
    }

    // MARK: Done when 2: neighbours, only the same file matches

    func testNeighboursOfTheAudioLink() {
        let rows: [(String, String, Bool)] = [
            ("same link", audio, true),
            ("host case", "https://HUB.hackerpublicradio.org/ccdn.php?filename=/eps/hpr4777/hpr4777.mp3", true),
            ("tracking query", audio + "&utm_source=share", true),
            ("redirect prefix", "https://dts.podtrac.com/redirect.mp3/hub.hackerpublicradio.org/ccdn.php?filename=/eps/hpr4777/hpr4777.mp3", true),
            ("another episode", "https://hub.hackerpublicradio.org/ccdn.php?filename=/eps/hpr4778/hpr4778.mp3", false),
            ("another edition of the episode", "https://hub.hackerpublicradio.org/ccdn.php?filename=/eps/hpr4777/hpr4777.opus", false),
            ("the script with no file", "https://hub.hackerpublicradio.org/ccdn.php", false)
        ]
        for (name, link, expected) in rows {
            XCTAssertEqual(matches(packet, audioLinkItem(link)), expected, name)
        }
    }

    func testAScriptThatPicksTheEpisodeByItsQueryNamesNoOneFile() {
        let script = SharedItemIdentity(
            itemType: .podcast, canonicalURL: page, title: "Episode", enclosureURL: "https://cdn.example.com/dl.php?id=1"
        )
        XCTAssertFalse(matches(script, audioLinkItem("https://cdn.example.com/dl.php?id=2")), "another episode")
        XCTAssertFalse(matches(script, audioLinkItem("https://cdn.example.com/dl.php?id=1")), "the key can't tell them apart")
        XCTAssertTrue(PodcastEnclosureIdentity.namesOneFile(audio))
        XCTAssertTrue(PodcastEnclosureIdentity.namesOneFile("https://media.example.com/show/ep1.MP3?token=x"))
        XCTAssertFalse(PodcastEnclosureIdentity.namesOneFile("https://media.example.com/show/ep1"))
    }

    func testAPageOnlyPacketDoesNotMatchTheAudioLink() {
        XCTAssertFalse(matches(identity(.podcast, enclosure: nil, guid: "hpr4777-guid"), audioLinkItem(audio)))
    }

    func testAnArticlePacketThatSharesThePageNeverLandsOnTheAudio() {
        for type in [SharedItemType.text, .pdf, .epub] {
            XCTAssertFalse(matches(identity(type, enclosure: nil, guid: nil), audioLinkItem(audio)), "\(type)")
            // Even one that somehow carries the audio link is another work.
            XCTAssertFalse(matches(identity(type, enclosure: audio, guid: nil), audioLinkItem(audio)), "\(type) with audio")
        }
    }

    func testTheSameFileWithLengthsFarApartIsAnotherCut() {
        XCTAssertFalse(matches(packet, audioLinkItem(audio, durationMs: 120_000)), "a trailer at the same address")
        XCTAssertTrue(matches(packet, audioLinkItem(audio, durationMs: 1_900_000)), "ad fill within the tolerance")
    }

    func testTwoGUIDsThatDisagreeStillKeepTheEpisodesApart() {
        XCTAssertFalse(matches(packet, audioLinkItem(audio, durationMs: 1_800_000, guid: "another-guid")))
    }

    func testAListenersFileLinkedToTheEpisodeByItsAudioMatches() {
        let linkedFile = SharedItemIdentity(
            itemType: .other, canonicalURL: audio, originalURL: nil, title: "hpr4777.mp3",
            enclosureURL: audio, exactEditionSHA256: String(repeating: "a", count: 64)
        )
        XCTAssertTrue(ImportedItemResolver.canRepresentSameWork(packet, linkedFile))
    }

    // MARK: Audit on 052a06f: the Library holds the episode twice

    /// The recipient's own copy from Find a Podcast, with no GUID (a feed with none, or one ShareableLinkPolicy drops).
    private func feedCopyWithoutGUID() -> Item {
        var item = feedEpisode()
        item.episodeGUID = nil
        return item
    }

    func testAPacketFromTheFeedLandsOnTheFeedCopyWhenBothCopiesAreHeld() {
        let feedCopy = feedCopyWithoutGUID()
        let linkCopy = audioLinkItem(audio)
        let packet = SharedItemIdentityBuilder.exportIdentity(for: feedCopyWithoutGUID(), draftEditionDigests: [nil])
        XCTAssertNil(packet.episodeGUID)
        XCTAssertEqual(SharedPacketItemMatcher.matchingItemId(for: packet, among: [feedCopy, linkCopy]), feedCopy.id)
        XCTAssertEqual(SharedPacketItemMatcher.matchingItemId(for: packet, among: [linkCopy, feedCopy]), feedCopy.id)
    }

    func testAPacketFromAnAudioLinkCopyLandsOnTheLinkCopyWhenBothCopiesAreHeld() {
        let feedCopy = feedCopyWithoutGUID()
        let linkCopy = audioLinkItem(audio)
        let packet = SharedItemIdentityBuilder.exportIdentity(for: audioLinkItem(audio), draftEditionDigests: [nil])
        XCTAssertEqual(packet.canonicalURL, audio)
        XCTAssertEqual(SharedPacketItemMatcher.matchingItemId(for: packet, among: [feedCopy, linkCopy]), linkCopy.id)
        XCTAssertEqual(SharedPacketItemMatcher.matchingItemId(for: packet, among: [linkCopy, feedCopy]), linkCopy.id)
    }

    func testAPacketWithAGUIDStillLandsOnTheFeedCopyWithThatGUID() {
        let feedCopy = feedEpisode()
        let linkCopy = audioLinkItem(audio)
        XCTAssertEqual(SharedPacketItemMatcher.matchingItemId(for: packet, among: [linkCopy, feedCopy]), feedCopy.id)
    }

    func testEpisodesOfAShowThatServesOneFileAreApartByTheirDays() {
        let live = "https://radio.example.com/live.mp3"
        func episode(_ day: String?) -> SharedItemIdentity {
            SharedItemIdentity(itemType: .podcast, canonicalURL: "https://radio.example.com/show", title: "Show",
                               enclosureURL: live, publishedAt: day)
        }
        let monday = "Mon, 14 Dec 2026 09:00:00 GMT", tuesday = "Tue, 15 Dec 2026 09:00:00 GMT"
        XCTAssertFalse(ImportedItemResolver.sameEpisodeFile(episode(monday), episode(tuesday)))
        XCTAssertTrue(ImportedItemResolver.sameEpisodeFile(episode(monday), episode("Mon, 14 Dec 2026 18:00:00 GMT")))
        XCTAssertTrue(ImportedItemResolver.sameEpisodeFile(episode(monday), episode(nil)), "an audio-link copy has no day")
    }
}
