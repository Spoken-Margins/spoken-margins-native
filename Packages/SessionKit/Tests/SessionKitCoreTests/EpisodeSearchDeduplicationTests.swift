import Foundation
import XCTest
@testable import SessionKit
import SessionKitPersistence
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

/// #5449: an episode added from search goes through the link path, which saves it under its audio address; Following
/// saves the same episode under its feed entry. Whichever came second made a second Library row. The engine now finds
/// the episode already here and reuses it, with its own id, on a real SQLite store.
final class EpisodeSearchDeduplicationTests: XCTestCase {
    private var root: URL!
    private var store: SQLiteSessionStore!
    private var engine: SessionEngine!

    private static let enclosure = "https://nyt.simplecastaudio.com/3e43/episodes/78a9/audio/128/default.mp3?aid=rss_feed"
    private static let guid = "08090338-7e87-4299-bb2f-48c0c3571314"
    private static let appleLink = "https://podcasts.apple.com/us/podcast/trumps-mission/id1528594034?i=1000803695211"
    private static let entryLink = "https://www.nytimes.com/2025/11/24/podcasts/hard-fork-jensen.html"

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = try SQLiteSessionStore(path: root.appendingPathComponent("library.sqlite").path)
        engine = makeEngine(store)
    }

    override func tearDownWithError() throws {
        engine = nil
        store = nil
        try? FileManager.default.removeItem(at: root)
    }

    private func makeEngine(_ repository: SessionRepository) -> SessionEngine {
        SessionEngine(profile: RuntimeCapabilityProfile(id: "test", displayName: "Test",
            capabilities: ["sync": ["canonical_persistence", "browser_session_handoff"]]), repository: repository)
    }

    private static let title = "Trump's Mission to Get Jensen Huang Back at Nvidia"

    private func candidate(audio: String = enclosure, guid: String? = guid, show: String? = "Hard Fork",
                           title: String = title) -> LinkResolutionCandidate {
        LinkResolutionCandidate(sourceLink: SourceLink(url: "https://feeds.simplecast.com/6HKOhNgS", role: "canonical_feed"),
                                title: title, showTitle: show, episodeGUID: guid, audioURL: audio, confidence: 1)
    }

    /// The search tap: the Apple link, no feed entry.
    @discardableResult
    private func addFromSearch(_ candidate: LinkResolutionCandidate? = nil, on engine: SessionEngine? = nil) throws -> Item {
        let request = LinkResolutionRequest(id: "search", inputURL: Self.appleLink, sourceSurface: "podcast_search_episode",
                                            createdAt: Date(timeIntervalSince1970: 1_000))
        let candidate = candidate ?? self.candidate()
        let result = LinkResolutionResult(requestId: request.id, status: .playable, originalLink: SourceLink(url: Self.appleLink),
                                          selectedCandidate: candidate)
        return try XCTUnwrap((engine ?? self.engine).importResolvedSourceLinkInBackground(request, result: result))
    }

    /// Following's ▶ or Add on the show's row: the feed entry's link, with the entry as the source identity.
    @discardableResult
    private func addFromFollowing(_ candidate: LinkResolutionCandidate? = nil, entry: String = "entry-1",
                                  on engine: SessionEngine? = nil) throws -> Item {
        let request = LinkResolutionRequest(id: "quick-add-\(entry)", inputURL: Self.entryLink, sourceSurface: "followed_source",
                                            createdAt: Date(timeIntervalSince1970: 2_000))
        let candidate = candidate ?? self.candidate()
        let result = LinkResolutionResult(requestId: request.id, status: .playable, originalLink: SourceLink(url: Self.entryLink),
                                          selectedCandidate: candidate)
        return try XCTUnwrap((engine ?? self.engine).importResolvedSourceLinkInBackground(
            request, result: result, sourceIdentity: "sub-hard-fork:\(entry)"))
    }

    private func podcastItems() throws -> [Item] {
        try store.listItems(includeDeleted: true).filter { $0.mediaType == TargetType.transcriptBackedMedia.rawValue }
    }

    /// The id the first path computes today, so no stored id or id rule changes.
    private static func audioURLId(_ audio: String = enclosure) -> String {
        "item-source-v2-" + sha256("audio-url:\(audio)")
    }

    private static func feedEntryId(_ entry: String = "entry-1") -> String {
        "item-source-v2-" + sha256("feed-entry:sub-hard-fork:\(entry)")
    }

    private static func sha256(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// #6555: the row keeps the audio it was added with, so a paid copy stays marked when the public show is followed.
    func testAPaidCopyReusedByAFollowedPublicShowStaysMarkedPrivate() throws {
        let paid = LinkResolutionCandidate(
            sourceLink: SourceLink(url: "https://api.substack.com/feed/podcast/424242/private/0f9e8d7c6b5a49382716051423324150.rss", role: "canonical_feed"),
            title: Self.title, showTitle: "Hard Fork", episodeGUID: Self.guid,
            audioURL: "https://api.substack.com/feed/podcast/171717/5b2d8e0c9a7f4e1d8c3b6a5f2e9d0c7b.mp3", confidence: 1)
        let first = try addFromSearch(paid)
        var followed = try addFromFollowing()
        XCTAssertEqual(followed.id, first.id)
        XCTAssertEqual(followed.media?.url, paid.audioURL)
        followed.sourceURL = "https://feeds.simplecast.com/6HKOhNgS" // what the app then writes from the subscription
        XCTAssertNil(AutomaticSourceAccess.sendableAudioLink(of: followed))
    }

    // 5a
    func testSearchThenFollowingIsOneItem() throws {
        let searched = try addFromSearch()
        let followed = try addFromFollowing()
        XCTAssertEqual(followed.id, searched.id)
        XCTAssertEqual(searched.id, Self.audioURLId(), "the search add keeps today's id")
        XCTAssertEqual(try podcastItems().map(\.id), [searched.id])
    }

    // 5b
    func testFollowingThenSearchIsOneItem() throws {
        let followed = try addFromFollowing()
        let searched = try addFromSearch()
        XCTAssertEqual(searched.id, followed.id)
        XCTAssertEqual(followed.id, Self.feedEntryId(), "the Following add keeps today's id")
        XCTAssertEqual(try podcastItems().count, 1)
    }

    // 5c
    func testAFinishedEpisodeIsReusedAndShowsAsJustAdded() throws {
        var heard = try addFromFollowing()
        heard.sourceCompletedAt = Date(timeIntervalSinceNow: -86_400)
        try store.saveItem(heard)

        let again = try addFromSearch()

        XCTAssertEqual(again.id, heard.id)
        let kept = try store.loadItem(id: heard.id)
        XCTAssertNil(kept.sourceCompletedAt, "added again plays from the start")
        XCTAssertNotNil(kept.addedAgainAt)
        XCTAssertEqual(try podcastItems().count, 1)
    }

    // 5d
    func testAnEpisodeIsMatchedByItsGUIDUnderTheSameShow() throws {
        let followed = try addFromFollowing(candidate(audio: "https://cdn.example.com/feed-copy.mp3"))
        let searched = try addFromSearch(candidate(audio: "https://cdn.example.com/apple-copy.mp3", show: "  hard fork "))
        XCTAssertEqual(searched.id, followed.id, "the same GUID under the same show, spelled differently, is one episode")
        XCTAssertEqual(try podcastItems().count, 1)

        let otherShow = try addFromSearch(candidate(audio: "https://cdn.example.com/other.mp3", show: "Another Show"))
        XCTAssertNotEqual(otherShow.id, followed.id, "a GUID alone can repeat across shows")
        XCTAssertEqual(try podcastItems().count, 2)
    }

    func testDifferentEpisodesStayDifferent() throws {
        let one = try addFromFollowing()
        let two = try addFromSearch(candidate(audio: "https://cdn.example.com/two.mp3", guid: "another-guid"))
        let noGuid = try addFromSearch(candidate(audio: "https://cdn.example.com/three.mp3", guid: nil))
        XCTAssertEqual(Set([one.id, two.id, noGuid.id]).count, 3)
    }

    /// A feed that reuses one static enclosure with a new GUID each day: day 1 followed, day 2 found by search, is two
    /// items. (Two link imports of one address were always one item: they share the address's id.)
    func testOneAddressWithTwoGUIDsIsTwoEpisodes() throws {
        let dayOne = try addFromFollowing(candidate(guid: "day-1"))
        let dayTwo = try addFromSearch(candidate(guid: "day-2"))
        XCTAssertNotEqual(dayTwo.id, dayOne.id)
    }

    /// Two feed entries are two items, even with the same address: a feed entry reuses only an item a link added.
    func testTwoFeedEntriesWithOneAddressStayTwoItems() throws {
        let one = try addFromFollowing(candidate(guid: nil), entry: "entry-1")
        let two = try addFromFollowing(candidate(guid: nil), entry: "entry-2")
        XCTAssertNotEqual(one.id, two.id)
        XCTAssertEqual(two.id, Self.feedEntryId("entry-2"))
    }

    /// A feed that gives every episode one `<guid>` (the audit on PR #5511): episode 2 found by search is its own item,
    /// and so is episode 2 arriving from Following after episode 1 was found by search.
    func testOneGUIDRepeatedAcrossAShowsEpisodesIsNotOneEpisode() throws {
        let one = try addFromFollowing(candidate(audio: "https://cdn.example.com/ep1.mp3", guid: "https://show.example/", title: "Episode One"))
        let two = try addFromSearch(candidate(audio: "https://cdn.example.com/ep2.mp3", guid: "https://show.example/", title: "Episode Two"))
        XCTAssertNotEqual(two.id, one.id)
        XCTAssertNil(try store.loadItem(id: one.id).addedAgainAt, "episode one is not touched")

        let three = try addFromSearch(candidate(audio: "https://cdn.example.com/ep3.mp3", guid: "https://show.example/", title: "Episode Three"))
        let four = try addFromFollowing(candidate(audio: "https://cdn.example.com/ep4.mp3", guid: "https://show.example/", title: "Episode Four"), entry: "entry-4")
        XCTAssertNotEqual(four.id, three.id)
        XCTAssertEqual(try podcastItems().count, 4)
    }

    /// A feed's static "latest.mp3" with no GUID: a link to it later is a new episode, not the old item, unless the
    /// title agrees.
    func testOneStaticAddressWithNoGUIDNeedsTheSameTitle() throws {
        let latest = "https://cdn.example.com/latest.mp3"
        let monday = try addFromFollowing(candidate(audio: latest, guid: nil, title: "Monday's briefing"))
        let tuesday = try addFromSearch(candidate(audio: latest, guid: nil, title: "Tuesday's briefing"))
        XCTAssertNotEqual(tuesday.id, monday.id)
        let mondayAgain = try addFromSearch(candidate(audio: latest, guid: nil, title: "Monday’s Briefing"))
        XCTAssertEqual(mondayAgain.id, tuesday.id, "a second link to one address keeps that address's own id, as before")
    }

    /// A long title (over the packet's 500) spelled with "\u{2026}" by search and "..." by the feed, same GUID under the
    /// same show: the whole titles fold to the same words, so it is one episode, as it was before packet titles were cut.
    func testALongTitleSpelledWithOtherPunctuationIsOneEpisode() throws {
        let words = String(repeating: "abcde ", count: 100)
        let searched = try addFromSearch(candidate(audio: "https://cdn.example.com/apple-copy.mp3", title: "Part 1\u{2026} " + words))
        let followed = try addFromFollowing(candidate(audio: "https://cdn.example.com/feed-copy.mp3", title: "Part 1... " + words))
        XCTAssertEqual(followed.id, searched.id)
        XCTAssertEqual(try podcastItems().count, 1)
    }

    /// An item added from a packet holds the packet's cut title; the same episode from the feed, with its full title,
    /// same GUID and show, is that item, whichever came first.
    func testACutTitleAndTheFullTitleAreOneEpisode() throws {
        let full = "Episode 12: " + String(repeating: "a long description in the title ", count: 20)
        let cut = SharedItemTitle.packetTitle(full)
        XCTAssertLessThan(cut.count, full.count)
        let fromPacket = try addFromSearch(candidate(audio: "https://cdn.example.com/apple-copy.mp3", title: cut))
        let followed = try addFromFollowing(candidate(audio: "https://cdn.example.com/feed-copy.mp3", title: full))
        XCTAssertEqual(followed.id, fromPacket.id)
        let again = try addFromSearch(candidate(audio: "https://cdn.example.com/third-copy.mp3", title: full))
        XCTAssertEqual(again.id, fromPacket.id)
        XCTAssertEqual(try podcastItems().count, 1)
    }

    /// Following's import of a bare audio address carries the entry's own title, GUID and show (#5449), which is what
    /// lets it find the episode search added.
    func testAFeedEntryLendsItsIdentityToTheResolvedAddress() throws {
        let bare = LinkResolutionCandidate(sourceLink: SourceLink(url: Self.enclosure, role: "audio_file"), title: "default",
                                           audioURL: Self.enclosure, confidence: 1)
        let entry = FeedEntry(id: "entry-1", subscriptionId: "sub-hard-fork", canonicalURL: Self.entryLink, audioURL: Self.enclosure,
                              title: Self.title, episodeGUID: Self.guid)
        let result = LinkResolutionResult(requestId: "r", status: .playable, originalLink: bare.sourceLink, selectedCandidate: bare)
        let attached = try XCTUnwrap(FeedEntryEpisodeIdentity.attach(entry, showTitle: "Hard Fork", to: result).selectedCandidate)
        XCTAssertEqual(attached.title, Self.title)
        XCTAssertEqual(attached.episodeGUID, Self.guid)
        XCTAssertEqual(attached.showTitle, "Hard Fork")
        XCTAssertEqual(attached.audioURL, Self.enclosure)

        let searched = try addFromSearch()
        XCTAssertEqual(try addFromFollowing(attached).id, searched.id)
        XCTAssertNotEqual(try addFromFollowing(bare, entry: "entry-bare").id, searched.id,
                          "without the entry's identity one address alone is not enough")
    }

    // 5e
    func testATrashedMatchIsRestoredAndALiveOneWinsOverATrashedOne() throws {
        let followed = try addFromFollowing()
        try store.moveItemToTrash(id: followed.id)
        let restored = try addFromSearch()
        XCTAssertEqual(restored.id, followed.id)
        XCTAssertNil(try store.loadItem(id: followed.id).deletedAt)

        // An older copy in the trash under another id: the live one is still the one reused.
        var olderTrashed = try store.loadItem(id: followed.id)
        olderTrashed.id = "item-source-v2-older-copy"
        olderTrashed.createdAt = Date(timeIntervalSince1970: 1)
        olderTrashed.deletedAt = Date()
        try store.saveItem(olderTrashed)
        let again = try addFromSearch()
        XCTAssertEqual(again.id, followed.id)
        XCTAssertNotNil(try store.loadItem(id: olderTrashed.id).deletedAt, "the trashed copy stays where it is")
    }

    func testOnlyPodcastItemsAreMatched() throws {
        var article = Item(id: "article", title: "Not an episode", mediaType: "text", text: "Words.", externalReference: nil,
                           status: "ready", media: ItemMedia(sourceType: .remoteStream, url: Self.enclosure, durationMs: nil))
        article.episodeGUID = Self.guid
        article.showTitle = "Hard Fork"
        try store.saveItem(article)
        let searched = try addFromSearch()
        XCTAssertEqual(searched.id, Self.audioURLId())
    }

    func testARepositoryWithoutTheLookupFindsTheEpisodeToo() throws {
        let memory = InMemorySessionRepository()
        let engine = makeEngine(memory)
        let followed = try addFromFollowing(on: engine)
        let searched = try addFromSearch(on: engine)
        XCTAssertEqual(searched.id, followed.id)
        XCTAssertEqual(try memory.listItems(includeDeleted: true).count, 1)
    }
}
