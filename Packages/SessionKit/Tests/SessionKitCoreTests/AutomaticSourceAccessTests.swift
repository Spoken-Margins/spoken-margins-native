import Foundation
import XCTest
@testable import SessionKit
@testable import SessionKitFeeds
import SessionKitPersistence
import SessionKitSharing

/// #5340: an episode whose feed asks directories not to list it (`<itunes:block>Yes</itunes:block>`, Apple's convention:
/// https://podcasters.apple.com/support/823-podcast-requirements), or that came from a feed whose own address holds an
/// access secret, never sends its audio or feed link on its own. An unlisted or self-hosted feed with neither signal
/// shares as before.
final class AutomaticSourceAccessTests: XCTestCase {
    // MARK: Reading the feed

    private static func rss(channelBlock: String? = nil, blockAfterItems: Bool = false, items: [(guid: String, block: String?)]) -> Data {
        let channelTag = channelBlock.map { "<itunes:block>\($0)</itunes:block>" } ?? ""
        let entries = items.map { item in
            """
            <item><title>Episode \(item.guid)</title><guid>\(item.guid)</guid>\
            <enclosure url="https://media.example.com/\(item.guid).mp3" type="audio/mpeg"/>\
            \(item.block.map { "<itunes:block>\($0)</itunes:block>" } ?? "")</item>
            """
        }.joined()
        return Data("""
        <rss version="2.0" xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd"><channel><title>Show</title>\
        \(blockAfterItems ? "" : channelTag)\(entries)\(blockAfterItems ? channelTag : "")</channel></rss>
        """.utf8)
    }

    func testEpisodeLevelBlockAppliesToThatEpisodeOnly() throws {
        let feed = try FeedParser().parse(data: Self.rss(items: [("a", "Yes"), ("b", nil), ("c", "No")]))
        XCTAssertEqual(feed.items.map(\.publisherBlocked), [true, false, false])
        XCTAssertFalse(feed.publisherBlocked)
    }

    func testShowLevelBlockAppliesToEveryEpisodeWhereverItSits() throws {
        for after in [false, true] {
            let feed = try FeedParser().parse(data: Self.rss(channelBlock: "Yes", blockAfterItems: after, items: [("a", nil), ("b", "No")]))
            XCTAssertTrue(feed.publisherBlocked, "block after items: \(after)")
            XCTAssertEqual(feed.items.map(\.publisherBlocked), [true, true], "block after items: \(after)")
        }
    }

    func testOnlyYesCountsAndCaseAndSpaceDoNot() throws {
        let values: [(String?, Bool)] = [
            (nil, false), ("No", false), ("no", false), ("", false), ("false", false), ("true", false), ("1", false),
            ("Yes", true), ("yes", true), ("YES", true), ("  Yes\n", true),
        ]
        for (value, expected) in values {
            let feed = try FeedParser().parse(data: Self.rss(channelBlock: value, items: [("a", nil)]))
            XCTAssertEqual(feed.items.first?.publisherBlocked, expected, "itunes:block \(value ?? "absent")")
        }
    }

    func testABlockFromAnotherNamespaceIsNotApplesSignal() throws {
        let data = Data("""
        <rss version="2.0" xmlns:googleplay="http://www.google.com/schemas/play-podcasts/1.0"><channel><title>Show</title>
        <googleplay:block>yes</googleplay:block><block>yes</block>
        <item><title>A</title><guid>a</guid><enclosure url="https://media.example.com/a.mp3" type="audio/mpeg"/></item>
        </channel></rss>
        """.utf8)
        XCTAssertEqual(try FeedParser().parse(data: data).items.map(\.publisherBlocked), [false])
    }

    func testApplesNamespaceUnderAnotherPrefixCountsForTheLinkResolversParser() {
        XCTAssertTrue(PublisherBlockSignal.isBlock("apple:block", namespaceURI: PublisherBlockSignal.appleNamespace, value: "Yes"))
        XCTAssertTrue(PublisherBlockSignal.isBlock("itunes:block", namespaceURI: nil, value: "Yes"))
        XCTAssertFalse(PublisherBlockSignal.isBlock("itunes:explicit", namespaceURI: PublisherBlockSignal.appleNamespace, value: "Yes"))
        XCTAssertFalse(PublisherBlockSignal.isBlock("block", namespaceURI: nil, value: "Yes"))
    }

    func testRecoveryEntryCarriesTheBlock() throws {
        let feed = try FeedParser().parse(data: Self.rss(items: [("a", "Yes"), ("b", nil)]))
        XCTAssertEqual(feed.items.map { SharedEpisodeFeedEntry.entry(for: $0)?.publisherBlocked }, [true, nil])
    }

    // MARK: Carried to the item

    func testEntryCarriesBothRestrictionsAndOnlyAnUnblockedReadLiftsTheBlock() {
        var entry = FeedEntry(id: "e", subscriptionId: "s", canonicalURL: "https://media.example.com/a.mp3", title: "A")
        entry.publisherBlocked = true
        entry.fromPrivateFeed = true
        var item = Self.episode()
        entry.fillEpisodeIdentity(of: &item, showTitle: "Show")
        XCTAssertEqual(item.publisherBlocked, true)
        XCTAssertEqual(item.fromPrivateFeed, true)

        let plain = FeedEntry(id: "e", subscriptionId: "s", canonicalURL: "https://media.example.com/a.mp3", title: "A")
        plain.fillEpisodeIdentity(of: &item, showTitle: "Show")
        XCTAssertEqual(item.publisherBlocked, true, "a later entry without the tag doesn't lift a known restriction")
        XCTAssertEqual(LibraryItemSummary(item).publisherBlocked, true)
        XCTAssertEqual(LibraryItemSummary(item).fromPrivateFeed, true)

        // #6109: a read that found no block says so. Only the listener's own add lifts the feed block on it (an
        // automatic add, recovery or a taster never does); a private feed stays private.
        var unblocked = plain
        unblocked.publisherBlocked = false
        unblocked.fillEpisodeIdentity(of: &item, showTitle: "Show")
        XCTAssertEqual(item.publisherBlocked, true, "no listener add, no lift")
        unblocked.fillEpisodeIdentity(of: &item, showTitle: "Show", liftsFeedBlock: true)
        XCTAssertNil(item.publisherBlocked, "the publisher took the block off")
        XCTAssertEqual(item.fromPrivateFeed, true, "a private feed is never lifted by a read")
    }

    func testAnItemSavedByThisBuildStillDecodesWithoutTheNewKeysAndKeepsThem() throws {
        var item = Self.episode()
        item.publisherBlocked = true
        let data = try JSONEncoder().encode(item)
        XCTAssertEqual(try JSONDecoder().decode(Item.self, from: data).publisherBlocked, true)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        json["publisherBlocked"] = nil
        let older = try JSONSerialization.data(withJSONObject: json)
        XCTAssertNil(try JSONDecoder().decode(Item.self, from: older).publisherBlocked)
    }

    // MARK: The restriction

    private static let privateFeed = "https://feeds.example.com/show.rss?auth=8f2c1a9b7d3e4f50a6b2c8d1e9f03a7b"
    private static let ordinaryFeed = "https://feeds.example.com/show.rss"
    private static let enclosure = "https://media.example.com/episode-12.mp3"
    private static let page = "https://example.com/show/episode-12"

    private static func episode(
        page: String? = page, enclosure: String = enclosure, feed: String? = ordinaryFeed, guid: String? = "show-ep-12"
    ) -> Item {
        var item = Item(
            id: "episode", title: "Episode 12", mediaType: "transcript_backed_media", text: nil,
            externalReference: page, status: "ready", externalReferenceType: "url",
            media: ItemMedia(sourceType: .remoteStream, url: enclosure, durationMs: 3_600_000),
            sourceTitle: "Show", sourceURL: feed
        )
        item.episodeGUID = guid
        item.showTitle = "Show"
        item.publishedAt = "2026-11-20T10:00:00Z"
        return item
    }

    func testRestrictionTable() {
        var blocked = Self.episode()
        blocked.publisherBlocked = true
        var recovered = Self.episode(feed: nil)
        recovered.fromPrivateFeed = true
        var spokenNoteLike = Self.episode(feed: Self.privateFeed)
        spokenNoteLike.media = ItemMedia(sourceType: .nativeMediaFile, url: "file:///note.m4a")
        let rows: [(String, Item, AutomaticSourceAccess.Restriction?)] = [
            ("public feed", Self.episode(), nil),
            ("unlisted, self-hosted feed with no tag", Self.episode(feed: "https://me.example.org/podcast.xml"), nil),
            ("added by audio link, no feed known", Self.episode(feed: nil), nil),
            ("feed blocks itself", blocked, .publisherBlocked),
            ("private feed, ordinary enclosure", Self.episode(feed: Self.privateFeed), .privateFeed),
            ("private feed by host", Self.episode(feed: "https://www.patreon.com/rss/show"), .privateFeed),
            ("private feed by a host with a short id (#6555)", Self.episode(feed: "https://subscribers.transistor.fm/db5ca9723b4f91"), .privateFeed),
            ("the same provider's public feed", Self.episode(feed: "https://feeds.transistor.fm/the-caffeine-show"), nil),
            ("homemade feed on Dropbox", Self.episode(feed: "https://www.dropbox.com/scl/fi/a1b2c3/feed.xml?rlkey=q7w8e9r0t1&dl=1"), nil),
            ("private feed recorded without its address", recovered, .privateFeed),
            ("a sourceURL that is not a web link", Self.episode(feed: "Imported from Files"), nil),
            ("no web audio to protect", spokenNoteLike, nil),
        ]
        for (name, item, expected) in rows {
            XCTAssertEqual(AutomaticSourceAccess.restriction(of: item), expected, name)
            XCTAssertEqual(AutomaticSourceAccess.restriction(of: LibraryItemSummary(item)), expected, "\(name), summary")
        }
    }

    func testRestrictedItemKeepsItsPageButNotItsAudioOrFeed() {
        let item = Self.episode(feed: Self.privateFeed)
        XCTAssertEqual(AutomaticSourceAccess.sendableLink(Self.page, of: item), Self.page)
        XCTAssertNil(AutomaticSourceAccess.sendableLink(Self.enclosure, of: item))
        XCTAssertNil(AutomaticSourceAccess.sendableLink("HTTPS://MEDIA.example.com/episode-12.mp3#t=3", of: item), "another spelling of the audio link")
        XCTAssertNil(AutomaticSourceAccess.sendableLink("https://media.example.com/episode%2D12.mp3", of: item), "an escaped spelling")
        XCTAssertNil(AutomaticSourceAccess.sendableAudioLink(of: item))

        var blocked = Self.episode()
        blocked.publisherBlocked = true
        XCTAssertNil(AutomaticSourceAccess.sendableLink(Self.ordinaryFeed, of: blocked), "a blocked show's feed link")
        XCTAssertNil(AutomaticSourceAccess.sendableLink(Self.enclosure, of: blocked))

        let open = Self.episode()
        XCTAssertEqual(AutomaticSourceAccess.sendableLink(Self.enclosure, of: open), Self.enclosure)
        XCTAssertEqual(AutomaticSourceAccess.sendableAudioLink(of: open), Self.enclosure)
        XCTAssertNil(AutomaticSourceAccess.sendableLink(Self.privateFeed, of: open), "#168 still drops a secret link")
    }

    // MARK: At the export boundary

    func testPacketOfARestrictedEpisodeCarriesNoAudioOrFeedLinkButStillMatchesByGUID() throws {
        let noPage = Self.episode(page: Self.enclosure, feed: Self.privateFeed) // a feed item with no <link> stands in its audio
        var blocked = Self.episode()
        blocked.publisherBlocked = true
        let namedHost = Self.episode(feed: "https://subscribers.transistor.fm/db5ca9723b4f91")
        for (name, item, keptPage) in [("private feed, no page", noPage, nil as String?), ("blocked, with page", blocked, Self.page), ("private feed by host", namedHost, Self.page)] {
            let identity = SharedItemIdentityBuilder.exportIdentity(for: item, draftEditionDigests: [nil])
            XCTAssertNil(identity.enclosureURL, name)
            XCTAssertEqual(identity.canonicalURL, keptPage, name)
            XCTAssertEqual(identity.originalURL, keptPage, name)
            XCTAssertEqual(identity.episodeGUID, "show-ep-12", name)
            XCTAssertEqual(identity.showTitle, "Show", name)

            let manifest = try Self.manifestJSON(for: identity)
            XCTAssertFalse(manifest.contains("media.example.com"), "\(name): \(manifest)")
            XCTAssertFalse(manifest.contains("feeds.example.com"), name)
            XCTAssertFalse(manifest.contains("8f2c1a9b"), name)
            XCTAssertFalse(manifest.contains("transistor.fm"), name)
            XCTAssertTrue(manifest.contains("show-ep-12"), name)

            // The recipient's own copy, with its own subscriber link, still matches.
            var theirs = Self.episode(enclosure: "https://media.example.com/episode-12.mp3?u=friend", feed: "https://feeds.example.com/show.rss?auth=friendfriendfriendfriendfriend123")
            theirs.externalReference = nil
            XCTAssertTrue(ImportedItemResolver.canRepresentSameWork(identity, SharedItemIdentityBuilder.localIdentity(for: theirs)), name)
        }
    }

    func testPacketOfAnUnlistedEpisodeWithoutRestrictionIsUnchanged() throws {
        let item = Self.episode(feed: "https://me.example.org/podcast.xml")
        let identity = SharedItemIdentityBuilder.exportIdentity(for: item, draftEditionDigests: [nil])
        XCTAssertEqual(identity.enclosureURL, Self.enclosure)
        XCTAssertEqual(identity.canonicalURL, Self.page)
        let prepared = try Self.prepared(for: identity)
        XCTAssertEqual(prepared.manifest.item.enclosureURL, Self.enclosure)
        XCTAssertEqual(prepared.manifest.requiredCapabilities, [SharedCommentaryLayerArtifact.schemaVersion], "no new capability")
    }

    func testCredentialedGUIDIsStillDroppedForARestrictedEpisode() throws {
        var item = Self.episode(feed: Self.privateFeed, guid: "https://feeds.example.com/ep12?token=8f2c1a9b7d3e4f50a6b2c8d1e9f03a7b")
        item.publisherBlocked = true
        let manifest = try Self.manifestJSON(for: SharedItemIdentityBuilder.exportIdentity(for: item, draftEditionDigests: [nil]))
        XCTAssertFalse(manifest.contains("8f2c1a9b"), manifest)
    }

    func testAGUIDThatIsTheAudioLinkIsWithheldForARestrictedEpisodeOnly() throws {
        var blocked = Self.episode(guid: Self.enclosure)
        blocked.publisherBlocked = true
        let identity = SharedItemIdentityBuilder.exportIdentity(for: blocked, draftEditionDigests: [nil])
        XCTAssertNil(identity.episodeGUID)
        XCTAssertFalse(try Self.manifestJSON(for: identity).contains("media.example.com"))

        let open = SharedItemIdentityBuilder.exportIdentity(for: Self.episode(guid: Self.enclosure), draftEditionDigests: [nil])
        XCTAssertEqual(open.episodeGUID, Self.enclosure, "an unrestricted episode keeps its GUID")
        var plainGUID = Self.episode()
        plainGUID.publisherBlocked = true
        XCTAssertEqual(AutomaticSourceAccess.sendableEpisodeGUID("show-ep-12", of: plainGUID), "show-ep-12")
    }

    /// Audit of #5381: the stored fingerprint spine names the page or, with none, the audio link it was captured from,
    /// and went into the packet beside the filtered identity.
    func testFingerprintSpineNamesNoLinkTheIdentityLeftOut() throws {
        let noPage = Self.episode(page: Self.enclosure, feed: Self.privateFeed, guid: Self.enclosure)
        var blocked = Self.episode(page: nil)
        blocked.publisherBlocked = true
        for (name, item, guid) in [("private feed, page is the audio link", noPage, nil as String?), ("blocked, no page", blocked, "show-ep-12")] {
            let identity = SharedItemIdentityBuilder.exportIdentity(for: item, draftEditionDigests: [nil])
            let spine = EditionFingerprintSpineArtifact(
                id: "spine-1", itemId: item.id, canonicalURL: item.externalReference ?? item.media?.url,
                episodeGUID: item.episodeGUID, landmarks: []
            )
            let repaired = try XCTUnwrap(FingerprintSpineExportRepair.repaired(spine, item: identity, signatureAssetIDs: []), name)
            XCTAssertNil(repaired.canonicalURL, name)
            XCTAssertEqual(repaired.episodeGUID, guid, "\(name): a GUID that is the audio link goes; an opaque one stays")
            let manifest = try Self.manifestJSON(for: identity, spines: [spine])
            XCTAssertFalse(manifest.contains("media.example.com"), "\(name): \(manifest)")
        }

        // An open episode's spine keeps the link and GUID it shares with the identity, as before.
        let open = Self.episode()
        let identity = SharedItemIdentityBuilder.exportIdentity(for: open, draftEditionDigests: [nil])
        let spine = EditionFingerprintSpineArtifact(id: "spine-1", itemId: open.id, canonicalURL: Self.page, episodeGUID: "show-ep-12", landmarks: [])
        let repaired = try XCTUnwrap(FingerprintSpineExportRepair.repaired(spine, item: identity, signatureAssetIDs: []))
        XCTAssertEqual(repaired.canonicalURL, Self.page)
        XCTAssertEqual(repaired.episodeGUID, "show-ep-12")
    }

    func testCommunityMapAndPublicMarkSkipARestrictedEpisodeWithoutAnyRequest() {
        var blocked = Self.episode()
        blocked.publisherBlocked = true
        XCTAssertTrue(CommunityMapUploadPolicy.linksArePublic(blocked), "fetching a map for it is unchanged")
        let timeline = TranscriptTimeline(segments: [MediaTimelineSegment(id: "all", startMs: 0, endMs: 3_600_000, text: "All of it.")],
                                          chapters: [], durationMs: 3_600_000)
        for item in [blocked, Self.episode(feed: nil).with { $0.fromPrivateFeed = true }] {
            XCTAssertEqual(CommunityMapUploadPolicy.decide(optedIn: true, item: item, timeline: timeline, hasPublisherChapters: false,
                                                           previous: nil, now: Date()), .skip(.privateLink))
        }
        XCTAssertNil(MapTextDisclosure.checkableAddress(of: blocked))
        XCTAssertNil(MapTextDisclosure.checkableAddress(of: Self.episode(feed: Self.privateFeed)))
        XCTAssertEqual(MapTextDisclosure.checkableAddress(of: Self.episode()), Self.page)
    }

    func testMarkdownExportOfARestrictedEpisodeKeepsItsPageAndDropsItsAudio() throws {
        var blocked = Self.episode()
        blocked.publisherBlocked = true
        let restricted = try Self.export(blocked)
        XCTAssertEqual(restricted.item.externalReference, Self.page)
        XCTAssertNil(restricted.item.sourceURL)

        let noPage = try Self.export(Self.episode(page: Self.enclosure, feed: Self.privateFeed))
        XCTAssertNil(noPage.item.externalReference, "a page that is really the audio link stays too")
        XCTAssertNil(noPage.item.sourceURL)

        let open = try Self.export(Self.episode())
        XCTAssertEqual(open.item.externalReference, Self.page)
        XCTAssertEqual(open.item.sourceURL, Self.enclosure)
    }

    // MARK: Substack audio, where only the feed tells a paid episode from a public one (#6555)

    /// A blocked show's feed and audio look like any other link, so a brief or an AI answer can't go by their shape.
    func testABriefWithholdsARestrictedItemsPlainLookingLinks() throws {
        let store = try SQLiteSessionStore(path: ":memory:")
        var blocked = Self.episode(page: Self.enclosure)
        blocked.publisherBlocked = true
        try store.saveItem(blocked)
        let detail = try ItemDetailLoader.load(id: blocked.id, store: store, snapshotItemId: nil, snapshotSessionId: nil,
                                               placementPasses: SharedMarginPlacementPasses())
        XCTAssertEqual(detail.originalSourceURL?.absoluteString, Self.enclosure, "the link alone looks fine")
        XCTAssertNil(detail.sendableSourceURL)
        let rows = LibraryRowBuilder.rows(from: try LibraryReadSnapshot.read(store: store),
                                          context: StartupAudioContext(hasAcceptedCurrentTerms: true, hasSupertonicVoice: true))
        XCTAssertEqual(rows.first?.sourceLinkIsRestricted, true, "What next? leaves this row's feed link out")
    }

    private static let substackAudio = "https://api.substack.com/feed/podcast/171717/5b2d8e0c9a7f4e1d8c3b6a5f2e9d0c7b.mp3"
    private static let paidSubstackFeed = "https://api.substack.com/feed/podcast/424242/private/0f9e8d7c6b5a49382716051423324150.rss"
    private static let publicSubstackFeed = "https://api.substack.com/feed/podcast/424242.rss"

    private static func substackRows(page: String?) -> [(name: String, item: Item, isPublic: Bool)] {
        func item(_ feed: String?) -> Item { episode(page: page, enclosure: substackAudio, feed: feed, guid: substackAudio) }
        return [
            ("public feed", item(publicSubstackFeed), true),
            ("public feed on the show's own domain", item("https://www.someshow.com/feed"), true),
            ("paid feed", item(paidSubstackFeed), false),
            ("no feed known, as items kept before the feed was", item(nil), false),
            ("a source that is no feed address", item("Imported from Files"), false),
            ("paid feed known only by its mark", item(nil).with { $0.fromPrivateFeed = true }, false),
            ("marked paid, a public feed named since", item(publicSubstackFeed).with { $0.fromPrivateFeed = true }, false),
            ("blocked by its publisher", item(publicSubstackFeed).with { $0.publisherBlocked = true }, false),
            ("paid feed, audio since kept as a file", item(paidSubstackFeed).with {
                $0.media = ItemMedia(sourceType: .nativeMediaFile, url: "file:///episode.mp3")
            }, false),
        ]
    }

    func testSubstackAudioGoesOnlyWhenTheFeedIsKnownAndPublic() throws {
        XCTAssertEqual(ShareableLinkPolicy.shareableLink(Self.substackAudio), Self.substackAudio, "the link alone can't tell")
        for (name, item, isPublic) in Self.substackRows(page: Self.substackAudio) {
            let sent = isPublic ? Self.substackAudio : nil
            XCTAssertEqual(AutomaticSourceAccess.sendableLink(Self.substackAudio, of: item), sent, name)
            XCTAssertEqual(AutomaticSourceAccess.sendableLink(Self.substackAudio, of: LibraryItemSummary(item)), sent, "\(name), summary")
            XCTAssertEqual(AutomaticSourceAccess.sendableEpisodeGUID(Self.substackAudio, of: item), sent, name)
            XCTAssertEqual(MapTextDisclosure.checkableAddress(of: item), sent, name)
            XCTAssertEqual(CommunityMapUploadPolicy.linksArePublic(item), isPublic, "\(name): community map")
            XCTAssertNil(OriginalSourceLink.url(externalReference: item.externalReference, externalReferenceType: "url"), "\(name): no page")

            let identity = SharedItemIdentityBuilder.exportIdentity(for: item, draftEditionDigests: [nil])
            let spine = EditionFingerprintSpineArtifact(
                id: "spine-1", itemId: item.id, canonicalURL: Self.substackAudio, episodeGUID: Self.substackAudio, landmarks: [])
            XCTAssertEqual(try Self.manifestJSON(for: identity, spines: [spine]).contains("5b2d8e0c"), isPublic, "\(name): packet")

            let export = try Self.export(item)
            XCTAssertEqual(export.item.externalReference, sent, "\(name): Markdown page")
            if item.media?.sourceType == .remoteStream { XCTAssertEqual(export.item.sourceURL, sent, "\(name): Markdown audio") }
        }
        for (name, item, isPublic) in Self.substackRows(page: Self.page) {
            XCTAssertEqual(AutomaticSourceAccess.sendableLink(Self.page, of: item), Self.page, "\(name): its own page still goes")
            let identity = SharedItemIdentityBuilder.exportIdentity(for: item, draftEditionDigests: [nil])
            XCTAssertEqual(identity.canonicalURL, Self.page, name)
            XCTAssertEqual(try Self.manifestJSON(for: identity).contains("5b2d8e0c"), isPublic, name)
        }
    }

    /// The notes folder and Readwise read the item from the store, one Margin at a time.
    func testNotesAndReadwiseWithholdAPaidSubstackEpisodesAudio() throws {
        for (name, item, isPublic) in Self.substackRows(page: Self.substackAudio) {
            let root = FileManager.default.temporaryDirectory.appending(path: "substack-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }
            let store = try SQLiteSessionStore(path: root.appending(path: "library.sqlite").path)
            try store.saveItem(item)
            try store.saveSession(Session(
                id: "s", itemId: item.id, createdAt: Date(timeIntervalSince1970: 1_777_000_000), status: "completed",
                phase: .itemPlayback, currentTargetType: .transcriptBackedMedia, currentTargetId: item.id,
                position: Position(), completionPercent: 100, playbackRate: 1
            ))
            try store.saveInterjection(Interjection(
                id: "m", itemId: item.id, sessionId: "s", targetType: .item, targetId: item.id,
                createdAt: Date(timeIntervalSince1970: 1_777_000_100), roughPercent: 10,
                anchor: Anchor(anchorType: .media, startChar: 0, endChar: 0, anchorBefore: "", anchorAfter: ""),
                audioPath: nil, audioStatus: "none", transcriptionStatus: "transcribed", transcript: "A thought.",
                cleanedTranscript: nil, displayText: "A thought.", status: "active", captureKind: .written
            ))
            let grown = try GrownNotesComposer.items(store: store)
            XCTAssertEqual(grown.map(\.source), [isPublic ? Self.substackAudio : nil], "\(name): grown note")
            for links in [false, true] {
                let composed = try MarginNoteComposer.compose(
                    store: store, sessionIds: nil,
                    content: MarginNoteContent(shape: .eachMargin, itemNotesSince: nil, linksNotes: links, createsPersonNotes: false),
                    link: links ? .init(state: .init(), index: VaultNoteIndex()) : nil
                )
                XCTAssertFalse(composed.notes.isEmpty, name)
                XCTAssertEqual(composed.notes.contains { $0.markdown.contains("5b2d8e0c") }, isPublic, "\(name): notes, linked \(links)")
            }
            let engine = SessionEngine(profile: RuntimeCapabilityProfile(id: "x", displayName: "X", capabilities: [:]), repository: store)
            let export = try engine.buildExport(options: .marginNote(sessionId: "s", marginId: "m"))
            let highlight = try XCTUnwrap(ReadwiseHighlight(export: export, createdAt: Date()), name)
            XCTAssertEqual(highlight.sourceURL, isPublic ? Self.substackAudio : nil, "\(name): Readwise")
        }
    }

    func testAnItemKeepsItsPaidMarkWhenAPublicFeedIsNamedAsItsSource() {
        var item = AutomaticSourceAccess.keepingPrivateFeedMark(Self.episode(enclosure: Self.substackAudio, feed: Self.paidSubstackFeed))
        item.sourceURL = Self.publicSubstackFeed
        XCTAssertEqual(AutomaticSourceAccess.restriction(of: item), .privateFeed)
        XCTAssertNil(AutomaticSourceAccess.sendableAudioLink(of: item))
        XCTAssertNil(AutomaticSourceAccess.keepingPrivateFeedMark(Self.episode()).fromPrivateFeed)
    }

    /// The mark is stored for good, so it is written only on what names a private feed: a private host, a private path
    /// word, a credential parameter or a user and password. A feed judged private only by the shape of a code in it is
    /// still withheld while it is the source, but stops being once a public feed is named (#6555).
    func testOnlyAFeedNamedPrivateLeavesAPermanentMark() {
        let named = [
            Self.paidSubstackFeed,
            Self.privateFeed,
            "https://subscribers.transistor.fm/db5ca9723b4f91",
            "https://feeds.example.net/members/show.rss",
            "https://feeds.example.net/%70remium/show.rss",
            "https://listener:secret@feeds.example.net/show.rss",
            "https://feeds.example.net/show.rss?accessToken=abc"
        ]
        let shapeOnly = [
            "https://cdn.example.net/Zk9xQ2hTb2tlbjEyMzQ1Njc4OTBhYmNkZWZnaGlq/feed.xml",
            "https://feeds.example.net/show.rss?s=Zk9xQ2hTb2tlbjEyMzQ1Njc4OTBhYmNkZWZnaGlq",
            "https://d3ctxlq1ktw2nl.cloudfront.net/0a1b2c3d4e5f60718293a4b5c6d7e8f9.xml"
        ]
        for feed in named + shapeOnly {
            let before = Self.episode(feed: feed)
            XCTAssertEqual(AutomaticSourceAccess.restriction(of: before), .privateFeed, "\(feed): withheld while it is the source")
            var followed = AutomaticSourceAccess.keepingPrivateFeedMark(before)
            followed.sourceURL = Self.ordinaryFeed
            if named.contains(feed) {
                XCTAssertEqual(followed.fromPrivateFeed, true, feed)
                XCTAssertNil(AutomaticSourceAccess.sendableAudioLink(of: followed), feed)
            } else {
                XCTAssertNil(followed.fromPrivateFeed, feed)
                XCTAssertEqual(AutomaticSourceAccess.sendableAudioLink(of: followed), Self.enclosure, feed)
            }
        }
        let open = Self.episode(feed: "https://example.org/podcast/feed.xml")
        XCTAssertEqual(AutomaticSourceAccess.keepingPrivateFeedMark(open), open)
    }

    private static func export(_ item: Item) throws -> SessionExport {
        let session = Session(id: "session-1", itemId: item.id, status: "completed", phase: .itemPlayback,
                              currentTargetType: .transcriptBackedMedia, currentTargetId: item.id,
                              position: Position(), completionPercent: 100, playbackRate: 1)
        let repository = InMemorySessionRepository(items: [item.id: item], sessions: [session.id: session], interjections: [:])
        let engine = SessionEngine(
            profile: RuntimeCapabilityProfile(id: "export", displayName: "Export", capabilities: [:]), repository: repository
        )
        return try engine.buildExport(options: ExportOptions(
            sessionId: session.id, includeFullText: false, includeReference: true, includeListeningMap: false,
            includeInterjections: true, includeTurns: false
        ))
    }

    private static func prepared(
        for identity: SharedItemIdentity, spines: [EditionFingerprintSpineArtifact] = []
    ) throws -> PreparedSpokenMarginsPackage {
        let selection = ReviewedInterjectionSelection(
            packageScopedId: "margin-0001",
            revision: InterjectionShareRevision(
                id: "revision-1", interjectionId: "ij-1", itemId: "episode", sessionId: "session-1",
                createdAt: Date(timeIntervalSince1970: 1_790_000_000), approvedTranscript: "A thought.",
                anchorBefore: "", anchorAfter: "", status: .senderApproved
            ),
            anchor: PortableAnchorEvidence(anchorType: .media, mediaTimeMs: 600_000),
            representation: .textOnly
        )
        return try SpokenMarginsPackageBuilder.prepare(
            packageId: "package-5340", createdAt: Date(timeIntervalSince1970: 1_790_000_000), item: identity,
            itemTransportSelection: .reference, selections: [selection], fingerprintSpines: spines
        )
    }

    private static func manifestJSON(for identity: SharedItemIdentity, spines: [EditionFingerprintSpineArtifact] = []) throws -> String {
        let prepared = try prepared(for: identity, spines: spines)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        var text = String(decoding: try encoder.encode(prepared.manifest), as: UTF8.self)
        for data in prepared.artifactData.values { text += String(decoding: data, as: UTF8.self) }
        return text
    }
}

private extension Item {
    func with(_ change: (inout Item) -> Void) -> Item {
        var copy = self
        change(&copy)
        return copy
    }
}
