import Foundation
import XCTest
@testable import SessionKit
@testable import SessionKitFeeds
import SessionKitSharing

/// #6109: when a friend's browser can't play the episode under a share link, the line names the real cause and offers
/// the repair that can fix it: read the feed again, or find a public copy.
final class ShareLinkRepairTests: XCTestCase {
    private static let ordinaryFeed = "https://feeds.example.com/show.rss"
    private static let privateFeed = "https://feeds.example.com/show.rss?auth=8f2c1a9b7d3e4f50a6b2c8d1e9f03a7b"
    private static let enclosure = "https://media.example.com/episode-12.mp3"

    private static func episode(enclosure: String = enclosure, feed: String? = ordinaryFeed, guid: String? = "show-ep-12") -> Item {
        var item = Item(
            id: "episode", title: "Episode 12: The Tide Line", mediaType: "transcript_backed_media", text: nil,
            externalReference: "https://example.com/show/episode-12", status: "ready", externalReferenceType: "url",
            media: ItemMedia(sourceType: .remoteStream, url: enclosure, durationMs: 3_600_000),
            sourceTitle: "Harbor Review", sourceURL: feed
        )
        item.episodeGUID = guid
        item.showTitle = "Harbor Review"
        return item
    }

    // MARK: Cause and words

    func testEveryCauseNamesItselfAndOffersARepair() {
        var blocked = Self.episode()
        blocked.publisherBlocked = true
        var blockedAndPrivate = Self.episode(feed: Self.privateFeed)
        blockedAndPrivate.publisherBlocked = true
        let rows: [(String, Item, ShareLinkRepair.Cause, Bool)] = [
            ("feed blocks the episode", blocked, .showHidesEpisode, true),
            ("blocked and private: the block is the one a read can lift", blockedAndPrivate, .showHidesEpisode, true),
            ("private feed", Self.episode(feed: Self.privateFeed), .privateFeed, false),
            ("a file on the phone", Self.episode(enclosure: "file:///episode.mp3", feed: nil), .audioOnlyOnPhone, false),
            ("an http address is on the publisher's server, not the phone", Self.episode(enclosure: "http://media.example.com/episode-12.mp3", feed: nil), .noPublicAudio, false),
            ("an HTTP address in capitals", Self.episode(enclosure: "HTTP://media.example.com/episode-12.mp3", feed: nil), .noPublicAudio, false),
            ("no audio address at all", Self.episode(enclosure: "", feed: nil), .audioOnlyOnPhone, false),
            ("open episode the web still refused", Self.episode(), .noPublicAudio, false),
        ]
        for (name, item, cause, offersCheck) in rows {
            XCTAssertEqual(ShareLinkRepair.cause(of: item), cause, name)
            XCTAssertEqual(ShareLinkRepair.cause(of: LibraryItemSummary(item)), cause, "\(name), summary")
            XCTAssertEqual(ShareLinkRepair.offersFeedCheck(cause), offersCheck, name)
        }
    }

    func testARestrictedEpisodeNeverBlamesAMissingPublicLink() {
        for cause in ShareLinkRepair.Cause.allCases {
            let line = ShareLinkRepair.causeLine(cause)
            XCTAssertFalse(line.isEmpty, "\(cause)")
            if cause == .showHidesEpisode || cause == .privateFeed {
                XCTAssertFalse(line.localizedCaseInsensitiveContains("no public audio"), "\(cause): \(line)")
            }
        }
        // The old remedy told the sender to do what they had already done.
        XCTAssertFalse(ShareLinkRepair.Cause.allCases.map(ShareLinkRepair.causeLine).joined().contains("add the episode from there"))
    }

    /// Every reason the check can return has words; only the missing-audio reason has a cause and a repair. A new reason
    /// fails here until someone decides both.
    func testEveryReasonHasWordsAndAKnownRepairChoice() {
        let repairable: Set<ShareLinkPlayCheck.Reason> = [.noEpisodeAudio]
        let notRepairable: Set<ShareLinkPlayCheck.Reason> = [.article, .paidPost, .noPostVoice, .audioRefused, .audioFormat, .linkBroken, .linksOff]
        XCTAssertEqual(repairable.union(notRepairable), Set(ShareLinkPlayCheck.Reason.allCases), "a reason with no repair decision")
        for reason in ShareLinkPlayCheck.Reason.allCases {
            let words = ShareLinkPlayCheck.words(for: reason)
            XCTAssertFalse(words.heading.isEmpty, "\(reason)")
            XCTAssertFalse(words.remedy.isEmpty, "\(reason)")
            XCTAssertEqual(ShareLinkRepair.isRepairable(reason), repairable.contains(reason), "\(reason)")
        }
    }

    func testResultWords() {
        let results: [ShareLinkRepair.Result] = [.checking, .feedCleared, .clearedButPrivate, .stillHidden, .notInFeed, .couldNotReach]
        XCTAssertEqual(Set(results.map(ShareLinkRepair.line)).count, results.count, "every result says something different")
        XCTAssertEqual(results.filter(\.isFixed), [.feedCleared])
        XCTAssertEqual(results.filter(\.offersCheckAgain), [.couldNotReach], "only an unreached feed is offered again")
    }

    // MARK: Check the feed again (Done when 3)

    private static func rss(channelBlock: Bool, itemBlock: Bool = false, guid: String = "show-ep-12", enclosure: String = enclosure) -> Data {
        Data("""
        <rss version="2.0" xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd"><channel><title>Harbor Review</title>\
        \(channelBlock ? "<itunes:block>Yes</itunes:block>" : "")\
        <item><title>Episode 12: The Tide Line</title><guid>\(guid)</guid>\
        <enclosure url="\(enclosure)" type="audio/mpeg"/>\(itemBlock ? "<itunes:block>Yes</itunes:block>" : "")</item>\
        <item><title>Episode 11</title><guid>show-ep-11</guid><enclosure url="https://media.example.com/episode-11.mp3" type="audio/mpeg"/></item>\
        </channel></rss>
        """.utf8)
    }

    /// The owner's case: a self-hosted feed carried the block, then dropped it. Reading it again takes the block off,
    /// and the next packet carries the episode's audio.
    func testAFeedThatDroppedItsBlockClearsTheItemAndThePacketCarriesTheAudio() throws {
        let blockedFeed = try FeedParser().parse(data: Self.rss(channelBlock: true))
        var item = Self.episode()
        // Added from the blocked feed, as Following does.
        let entry = try XCTUnwrap(blockedFeed.items.first)
        if entry.publisherBlocked { item.publisherBlocked = true }
        XCTAssertEqual(AutomaticSourceAccess.restriction(of: item), .publisherBlocked)
        XCTAssertNil(SharedItemIdentityBuilder.exportIdentity(for: item, draftEditionDigests: [nil]).enclosureURL)

        let unblocked = try FeedParser().parse(data: Self.rss(channelBlock: false))
        let outcome = PublisherBlockRecheck.outcome(for: item, in: unblocked)
        XCTAssertEqual(outcome, .cleared)
        let repaired = PublisherBlockRecheck.applying(outcome, to: item)
        XCTAssertNil(AutomaticSourceAccess.restriction(of: repaired))
        XCTAssertEqual(SharedItemIdentityBuilder.exportIdentity(for: repaired, draftEditionDigests: [nil]).enclosureURL, Self.enclosure)
    }

    func testRecheckOutcomes() throws {
        var item = Self.episode()
        item.publisherBlocked = true
        let rows: [(String, Data, PublisherBlockRecheck.Outcome)] = [
            ("show still blocked", Self.rss(channelBlock: true), .stillBlocked),
            ("episode still blocked", Self.rss(channelBlock: false, itemBlock: true), .stillBlocked),
            ("unblocked", Self.rss(channelBlock: false), .cleared),
            ("found by audio when the GUID changed", Self.rss(channelBlock: false, guid: "renumbered"), .cleared),
            ("found by audio, other spelling", Self.rss(channelBlock: false, guid: "renumbered", enclosure: "HTTP://MEDIA.example.com/episode-12.mp3"), .cleared),
            ("episode gone from the feed", Self.rss(channelBlock: false, guid: "other", enclosure: "https://media.example.com/other.mp3"), .episodeGone),
        ]
        for (name, data, expected) in rows {
            let outcome = PublisherBlockRecheck.outcome(for: item, in: try FeedParser().parse(data: data))
            XCTAssertEqual(outcome, expected, name)
            XCTAssertEqual(PublisherBlockRecheck.applying(outcome, to: item).publisherBlocked, expected == .cleared ? nil : true, name)
        }
        let showBlockedNoEpisode = try FeedParser().parse(data: Self.rss(channelBlock: true, guid: "other", enclosure: "https://media.example.com/other.mp3"))
        XCTAssertEqual(PublisherBlockRecheck.outcome(for: item, in: showBlockedNoEpisode), .stillBlocked, "a show-wide block answers for every episode")
    }

    func testRepairSaysFixedOnlyWhenNothingElseKeepsTheAudioBack() throws {
        let unblocked = try FeedParser().parse(data: Self.rss(channelBlock: false))
        var open = Self.episode()
        open.publisherBlocked = true
        XCTAssertEqual(PublisherBlockRecheck.repair(open, with: unblocked).result, .feedCleared)
        var privateToo = Self.episode(feed: Self.privateFeed)
        privateToo.publisherBlocked = true
        let repaired = PublisherBlockRecheck.repair(privateToo, with: unblocked)
        XCTAssertEqual(repaired.result, .clearedButPrivate)
        XCTAssertNil(repaired.item.publisherBlocked)
        XCTAssertEqual(PublisherBlockRecheck.repair(open, with: try FeedParser().parse(data: Self.rss(channelBlock: true))).result, .stillHidden)
        let gone = try FeedParser().parse(data: Self.rss(channelBlock: false, guid: "other", enclosure: "https://media.example.com/other.mp3"))
        XCTAssertEqual(PublisherBlockRecheck.repair(open, with: gone).result, .notInFeed)
    }

    func testClearingTheBlockLeavesAPrivateFeedPrivate() throws {
        var item = Self.episode(feed: Self.privateFeed)
        item.publisherBlocked = true
        let repaired = PublisherBlockRecheck.applying(.cleared, to: item)
        XCTAssertEqual(AutomaticSourceAccess.restriction(of: repaired), .privateFeed)
        XCTAssertNil(SharedItemIdentityBuilder.exportIdentity(for: repaired, draftEditionDigests: [nil]).enclosureURL)
    }

    /// Adding the episode again from its own feed takes the block off too; a read of any other feed, or of the same
    /// feed still blocked, never does.
    func testOnlyAReadOfTheItemsOwnFeedMayLiftTheBlock() {
        let item = Self.episode()
        func candidate(_ url: String, role: String) -> LinkResolutionCandidate {
            LinkResolutionCandidate(
                sourceLink: SourceLink(url: url, role: role), title: "Episode 12: The Tide Line",
                durationMs: 3_600_000, audioURL: Self.enclosure, confidence: 1)
        }
        XCTAssertTrue(SessionEngine.isReadOfOwnFeed(candidate(Self.ordinaryFeed, role: "canonical_feed"), item: item))
        XCTAssertTrue(SessionEngine.isReadOfOwnFeed(candidate("HTTPS://FEEDS.example.com/show.rss", role: "canonical_feed"), item: item), "another spelling")
        XCTAssertFalse(SessionEngine.isReadOfOwnFeed(candidate("https://other.example.com/show.rss", role: "canonical_feed"), item: item), "another feed")
        XCTAssertFalse(SessionEngine.isReadOfOwnFeed(candidate(Self.ordinaryFeed, role: "source"), item: item), "not a feed read")
        XCTAssertFalse(SessionEngine.isReadOfOwnFeed(candidate(Self.ordinaryFeed, role: "canonical_feed"), item: Self.episode(feed: nil)), "no feed known")
    }

    /// Only the listener's own re-add lifts a block on a Library item; a followed show's automatic add never does
    /// (Design default 4), and a read that still finds the block never does (audit on #6642).
    func testOnlyTheListenersOwnReAddLiftsTheBlock() {
        var blocked = Self.episode()
        blocked.publisherBlocked = true
        func candidate(blocked: Bool?) -> LinkResolutionCandidate {
            var candidate = LinkResolutionCandidate(
                sourceLink: SourceLink(url: Self.ordinaryFeed, role: "canonical_feed"), title: "Episode 12: The Tide Line",
                durationMs: 3_600_000, audioURL: Self.enclosure, confidence: 1)
            candidate.publisherBlocked = blocked
            return candidate
        }
        XCTAssertTrue(SessionEngine.reimportLiftsFeedBlock(candidate(blocked: nil), item: blocked, listenerAdded: true))
        XCTAssertFalse(SessionEngine.reimportLiftsFeedBlock(candidate(blocked: nil), item: blocked, listenerAdded: false), "automatic add")
        XCTAssertFalse(SessionEngine.reimportLiftsFeedBlock(candidate(blocked: true), item: blocked, listenerAdded: true), "still blocked")
        XCTAssertFalse(SessionEngine.reimportLiftsFeedBlock(candidate(blocked: nil), item: Self.episode(), listenerAdded: true), "nothing to lift")
    }

    // MARK: What the screen shows and VoiceOver says (audit on #6649)

    /// The announcement reads the same line the screen draws, so a blocked, private or phone-only episode is never
    /// said to have "no public audio link", whatever the feed check is doing.
    func testTheSpokenLineNamesTheCauseNeverTheFallback() throws {
        let line = try XCTUnwrap(ShareLinkPlayCheck.line(for: .problem(.noEpisodeAudio)))
        XCTAssertTrue(ShareLinkRepair.announcementWaitsForCause(line), "a missing-audio problem waits for its cause")
        XCTAssertTrue(line.accessibilityLabel.contains("no public audio"), "the fallback the screen must replace")
        let results: [ShareLinkRepair.Result?] = [nil, .checking, .feedCleared, .clearedButPrivate, .stillHidden, .notInFeed, .couldNotReach]
        for cause in [ShareLinkRepair.Cause.showHidesEpisode, .privateFeed, .audioOnlyOnPhone] {
            for result in results {
                let spoken = ShareLinkRepair.shown(line, cause: cause, result: result).accessibilityLabel
                XCTAssertFalse(spoken.contains("no public audio"), "\(cause) \(String(describing: result)): \(spoken)")
            }
        }
        XCTAssertEqual(
            ShareLinkRepair.shown(line, cause: .showHidesEpisode, result: nil).accessibilityLabel,
            "Warning. Your friend's browser plays your Margins without the episode. The show hides this episode from podcast apps.")
        let fixed = ShareLinkRepair.shown(line, cause: .showHidesEpisode, result: .feedCleared)
        XCTAssertFalse(fixed.isAnnounced, "a fixed item is no warning")
        XCTAssertEqual(fixed.accessibilityLabel, "Fixed: your next link plays the episode.")
        for reason in ShareLinkPlayCheck.Reason.allCases where reason != .noEpisodeAudio {
            let other = try XCTUnwrap(ShareLinkPlayCheck.line(for: .problem(reason)))
            XCTAssertFalse(ShareLinkRepair.announcementWaitsForCause(other), "\(reason) keeps its own words")
        }
    }

    // MARK: The followed show's stored entry takes the lift (audit on #6649)

    private static func entry(id: String, subscription: String, guid: String?, audio: String = enclosure, blocked: Bool?) -> FeedEntry {
        var entry = FeedEntry(
            id: id, subscriptionId: subscription, canonicalURL: "https://example.com/show/\(id)", audioURL: audio,
            title: "Episode", episodeGUID: guid)
        entry.publisherBlocked = blocked
        return entry
    }

    private static func subscription(id: String, feed: String) -> FeedSubscription {
        FeedSubscription(id: id, source: SourceIdentity(id: id, kind: .podcastFeed, canonicalURL: feed, host: "feeds.example.com"))
    }

    /// After "Check the feed again" lifts the item's block, adding the episode again from the show's list before the
    /// next refresh must not put the block back from the entry stored while the feed was blocked.
    func testALiftReachesTheShowsStoredEntrySoAReAddKeepsItLifted() throws {
        let repository = InMemorySessionRepository()
        try repository.saveFeedSubscription(Self.subscription(id: "own", feed: "HTTPS://FEEDS.example.com/show.rss/"))
        try repository.saveFeedSubscription(Self.subscription(id: "other", feed: "https://feeds.example.com/other.rss"))
        try repository.saveFeedEntry(Self.entry(id: "this", subscription: "own", guid: "show-ep-12", blocked: true))
        try repository.saveFeedEntry(Self.entry(id: "sibling", subscription: "own", guid: "show-ep-11", audio: "https://media.example.com/episode-11.mp3", blocked: true))
        try repository.saveFeedEntry(Self.entry(id: "elsewhere", subscription: "other", guid: "show-ep-12", blocked: true))
        try repository.saveFeedEntry(Self.entry(id: "no-guid", subscription: "own", guid: nil, audio: "HTTPS://MEDIA.example.com/episode-12.mp3#t=0", blocked: true))

        let lifted = Self.episode() // the item after the recheck: no block
        let blockedEntry = try XCTUnwrap(repository.loadFeedEntries(subscriptionId: "own").first { $0.id == "this" })
        var reAdded = lifted
        blockedEntry.fillEpisodeIdentity(of: &reAdded, showTitle: "Harbor Review", liftsFeedBlock: true)
        XCTAssertEqual(reAdded.publisherBlocked, true, "without the entry lift a re-add puts the block back")

        XCTAssertEqual(try PublisherBlockRecheck.liftStoredEntries(for: lifted, in: repository), 2)
        let stored = Dictionary(uniqueKeysWithValues: try repository.loadFeedEntries(subscriptionId: nil).map { ($0.id, $0.publisherBlocked) })
        XCTAssertEqual(stored["this"], .some(false))
        XCTAssertEqual(stored["no-guid"], .some(false), "matched by its audio address when it has no GUID")
        XCTAssertEqual(stored["sibling"], .some(true), "another episode keeps its block")
        XCTAssertEqual(stored["elsewhere"], .some(true), "another feed's entry is not this feed's answer")

        let liftedEntry = try XCTUnwrap(repository.loadFeedEntries(subscriptionId: "own").first { $0.id == "this" })
        for listenerAdded in [true, false] {
            var again = lifted
            liftedEntry.fillEpisodeIdentity(of: &again, showTitle: "Harbor Review", liftsFeedBlock: listenerAdded)
            XCTAssertNil(again.publisherBlocked, "listenerAdded \(listenerAdded)")
        }
        XCTAssertEqual(try PublisherBlockRecheck.liftStoredEntries(for: Self.episode(feed: nil), in: repository), 0, "no feed known")
    }
}
