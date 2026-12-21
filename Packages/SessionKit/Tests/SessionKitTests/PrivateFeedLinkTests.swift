import Foundation
@testable import SessionKit
import SessionKitSharing
import ShippedPacketReader
import XCTest
import ZIPFoundation

/// Paid podcast feeds put a per-subscriber secret in the feed and audio links. A shared
/// packet must never carry that secret, or anyone holding the packet can listen as the sender.
final class PrivateFeedLinkTests: XCTestCase {
    private struct PrivateFeed {
        let name: String
        let secret: String
        let feedURL: String
        let episodeURL: String
        let enclosureURL: String
        let episodeGUID: String
        /// The episode page when it holds no secret; nil when the page link itself can grant access.
        let publicEpisodeURL: String?
    }

    private let privateFeeds: [PrivateFeed] = [
        PrivateFeed(
            name: "Patreon query token",
            secret: "pAtReOnSeCrEt7f3a9c2e41b8d6",
            feedURL: "https://www.patreon.com/rss/someshow?auth=pAtReOnSeCrEt7f3a9c2e41b8d6",
            episodeURL: "https://www.patreon.com/posts/episode-12-98765",
            enclosureURL: "https://c10.patreonusercontent.com/4/patreon-media/p/post/98765/a1/episode.mp3?token-time=1790000000&token-hash=pAtReOnSeCrEt7f3a9c2e41b8d6",
            episodeGUID: "https://c10.patreonusercontent.com/4/patreon-media/p/post/98765/a1/episode.mp3?token-time=1790000000&token-hash=pAtReOnSeCrEt7f3a9c2e41b8d6",
            publicEpisodeURL: nil
        ),
        PrivateFeed(
            name: "Substack private path token",
            secret: "5b2d8e0c9a7f4e1d8c3b6a5f2e9d0c7b",
            feedURL: "https://api.substack.com/feed/podcast/424242/private/5b2d8e0c9a7f4e1d8c3b6a5f2e9d0c7b.rss",
            episodeURL: "https://someshow.substack.com/p/episode-12",
            enclosureURL: "https://api.substack.com/feed/podcast/171717/5b2d8e0c9a7f4e1d8c3b6a5f2e9d0c7b.mp3",
            episodeGUID: "substack:post:171717",
            publicEpisodeURL: "https://someshow.substack.com/p/episode-12"
        ),
        PrivateFeed(
            name: "Userinfo password",
            secret: "hunter2UserInfoSecret",
            feedURL: "https://listener:hunter2UserInfoSecret@feeds.example.org/members-show.rss",
            episodeURL: "https://listener:hunter2UserInfoSecret@feeds.example.org/episodes/12",
            enclosureURL: "https://listener:hunter2UserInfoSecret@media.example.org/episodes/12.mp3",
            episodeGUID: "example-episode-12",
            publicEpisodeURL: nil
        ),
        PrivateFeed(
            name: "Signed audio link on an unknown host",
            secret: "Zk9xQ2hTb2tlbjEyMzQ1Njc4OTBhYmNkZWZnaGlq",
            feedURL: "https://feeds.example.net/show.rss?key=Zk9xQ2hTb2tlbjEyMzQ1Njc4OTBhYmNkZWZnaGlq",
            episodeURL: "https://example.net/show/episode-12",
            enclosureURL: "https://cdn.example.net/Zk9xQ2hTb2tlbjEyMzQ1Njc4OTBhYmNkZWZnaGlq/episode-12.mp3",
            episodeGUID: "https://cdn.example.net/Zk9xQ2hTb2tlbjEyMzQ1Njc4OTBhYmNkZWZnaGlq/episode-12.mp3",
            publicEpisodeURL: "https://example.net/show/episode-12"
        ),
        // #945: the same private addresses written with percent-encoding must be withheld too.
        // The secret is the part both spellings share, so a leak in either one is caught.
        PrivateFeed(
            name: "Encoded private path marker",
            secret: "remium",
            feedURL: "https://feeds.example.net/%70remium/feed.rss",
            episodeURL: "https://example.net/show/episode-12",
            enclosureURL: "https://feeds.example.net/%70remium/episode-12.mp3",
            episodeGUID: "https://feeds.example.net/%70remium/episode-12.mp3",
            publicEpisodeURL: "https://example.net/show/episode-12"
        ),
        PrivateFeed(
            name: "Encoded private path marker on the episode page",
            secret: "remium",
            feedURL: "https://feeds.example.net/Pre%6dium/feed.rss",
            episodeURL: "https://feeds.example.net/%70remium/episode-12",
            enclosureURL: "https://feeds.example.net/%50REMIUM/episode-12.mp3",
            episodeGUID: "example-episode-12",
            publicEpisodeURL: nil
        ),
        PrivateFeed(
            name: "Encoded path token",
            secret: "k9xQ2hTb2tlbjEyMzQ1Njc4OTBhYmNkZWZnaGlq",
            feedURL: "https://feeds.example.net/%5Ak9xQ2hTb2tlbjEyMzQ1Njc4OTBhYmNkZWZnaGlq/show.rss",
            episodeURL: "https://example.net/show/episode-12",
            enclosureURL: "https://cdn.example.net/%5ak9xQ2hTb2tlbjEyMzQ1Njc4OTBhYmNkZWZnaGlq/episode-12.mp3",
            episodeGUID: "https://cdn.example.net/%5ak9xQ2hTb2tlbjEyMzQ1Njc4OTBhYmNkZWZnaGlq/episode-12.mp3",
            publicEpisodeURL: "https://example.net/show/episode-12"
        ),
        PrivateFeed(
            name: "Encoded token behind an encoded slash, with a malformed escape",
            secret: "k9xQ2hTb2tlbjEyMzQ1Njc4OTBhYmNkZWZnaGlq",
            feedURL: "https://feeds.example.net/shows%2F%5Ak9xQ2hTb2tlbjEyMzQ1Njc4OTBhYmNkZWZnaGlq/show.rss",
            episodeURL: "https://example.net/show/episode-12",
            enclosureURL: "https://cdn.example.net/%5Ak9xQ2hTb2tlbjEyMzQ1Njc4OTBhYmNkZWZnaGlq%zz/episode-12.mp3",
            episodeGUID: "example-episode-12",
            publicEpisodeURL: "https://example.net/show/episode-12"
        ),
        PrivateFeed(
            name: "Token with an encoded slash at its edge",
            secret: "k9xQ2hTb2tlbjEyMzQ1Njc4OTBhYmNkZWZnaGlq",
            feedURL: "https://feeds.example.net/Zk9xQ2hTb2tlbjEyMzQ1Njc4OTBhYmNkZWZnaGlq%2F/show.rss",
            episodeURL: "https://example.net/show/episode-12",
            enclosureURL: "https://cdn.example.net/%2F%5Ak9xQ2hTb2tlbjEyMzQ1Njc4OTBhYmNkZWZnaGlq/episode-12.mp3",
            episodeGUID: "example-episode-12",
            publicEpisodeURL: "https://example.net/show/episode-12"
        )
    ]

    func testPacketFromAPrivateFeedCarriesNoSubscriberSecretAnywhere() throws {
        for feed in privateFeeds {
            let root = try temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: root) }
            let packageURL = root.appendingPathComponent("private.spokenmargins")

            _ = try exportPacket(try prepare(feed), to: packageURL)

            let archive = try Archive(url: packageURL, accessMode: .read)
            for entry in archive {
                var data = Data()
                _ = try archive.extract(entry) { data.append($0) }
                XCTAssertFalse(
                    String(decoding: data, as: UTF8.self).contains(feed.secret),
                    "\(feed.name): \(entry.path) leaks the subscriber secret"
                )
            }
        }
    }

    /// A share link's preview (#487) is built from the packet, so it can't name a private address the packet withheld.
    func testShareLinkPreviewOfAPrivateFeedPacketHoldsNoSecretAndNoFeedOrAudioAddress() throws {
        for feed in privateFeeds {
            let root = try temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: root) }
            let packageURL = root.appendingPathComponent("private.spokenmargins")
            _ = try exportPacket(try prepare(feed), to: packageURL)

            let preview = try ShareLinkPacketPreview.preview(ofPackageAt: packageURL, scratch: root.appendingPathComponent("assets"))
            let text = String(decoding: try ShareLinkPreviewBuilder.encoded(preview), as: UTF8.self)

            XCTAssertEqual(preview.margins.map(\.text), ["A sender-reviewed thought."], feed.name)
            XCTAssertEqual(preview.source.title, "Episode 12: The Private One", feed.name)
            XCTAssertEqual(preview.source.show, "Members Only Show", feed.name)
            XCTAssertFalse(text.contains(feed.secret), "\(feed.name): the preview leaks the subscriber secret")
            for address in [feed.feedURL, feed.enclosureURL] {
                XCTAssertFalse(text.contains(address), "\(feed.name): the preview names \(address)")
            }
            XCTAssertTrue(preview.source.url == nil || preview.source.url == feed.publicEpisodeURL, "\(feed.name): \(preview.source.url ?? "")")
            XCTAssertNil(preview.source.url.flatMap { URLComponents(string: $0)?.query }, feed.name)
        }
    }

    /// #487: a link carries the file share itself. Each private-feed packet goes up through `ShareLinkClient`, comes
    /// back down through `ShareLinkPacketDownloader` as the friend's phone fetches it, and must be the file byte for
    /// byte, name no private address in either part, and still import into Build 29's frozen reader.
    func testAPrivateFeedPacketSentAsALinkIsTheFileShareAndStillImportsIntoBuild29() async throws {
        for feed in privateFeeds {
            let root = try temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: root) }
            let packageURL = root.appendingPathComponent("private.spokenmargins")
            _ = try exportPacket(try prepare(feed), to: packageURL)
            let fileShare = try Data(contentsOf: packageURL)
            let preview = try ShareLinkPacketPreview.preview(ofPackageAt: packageURL, scratch: root.appendingPathComponent("assets"))

            let server = UploadServer()
            let client = ShareLinkClient(
                server: { URL(string: "https://\(ProductServer.productionHost)\($0)")! },
                consent: { true },
                post: { _, contentType, body in try server.receive(contentType: contentType, body: body) }
            )
            let result = await client.makeLink(packet: fileShare, preview: preview, linksState: .on)
            guard case .link(let url, _) = result else { return XCTFail("\(feed.name): expected a link, got \(result)") }
            let link = try XCTUnwrap(ShareLinkURL(url: url), "\(feed.name): \(url) is not a link the app opens")
            let stored = try XCTUnwrap(server.stored, feed.name)

            let downloader = ShareLinkPacketDownloader { url, _ in
                url.path == "/l/\(link.id)/packet" ? (200, stored.packet) : (404, Data())
            }
            let downloaded = try await downloader.download(link, into: root.appendingPathComponent("download"))
            XCTAssertEqual(try Data(contentsOf: downloaded), fileShare, "\(feed.name): the link's packet is not the file share")

            let opened = try ShareLinkSealing.open(.init(preview: stored.preview, packet: stored.packet), key: link.key)
            let previewText = String(decoding: opened.preview, as: UTF8.self)
            for leak in [feed.secret, feed.feedURL, feed.enclosureURL] {
                XCTAssertFalse(previewText.contains(leak), "\(feed.name): the link's preview names \(leak)")
            }
            let archive = try Archive(url: downloaded, accessMode: .read)
            for entry in archive {
                var data = Data()
                _ = try archive.extract(entry) { data.append($0) }
                XCTAssertFalse(
                    String(decoding: data, as: UTF8.self).contains(feed.secret),
                    "\(feed.name): the link's packet leaks the subscriber secret in \(entry.path)"
                )
            }

            XCTAssertEqual(try ShippedPacketReader.importPacket(at: downloaded), ["margin-001"], feed.name)
        }
    }

    /// #6555: from the Library item to what a friend receives, as a file and as a link. A paid feed on a named host has
    /// an audio address with no secret in it; a homemade public podcast on a file service keeps every link it needs.
    func testANamedHostsPrivateFeedAndAHomemadePublicFeedEachSendTheRightLinks() async throws {
        let homemade = "https://www.dropbox.com/scl/fi/a1b2c3d4e5f6g7h8i9j0k/episode-1.mp3?rlkey=q7w8e9r0t1y2u3i4o5p6a7s8d&dl=1"
        let substackAudio = "https://api.substack.com/feed/podcast/171717/5b2d8e0c9a7f4e1d8c3b6a5f2e9d0c7b.mp3"
        let rows: [(name: String, feed: String?, audio: String, sent: String?)] = [
            // The owner's decision, 2026-12-21: this audio address alone no longer counts as private, since every public
            // Substack episode has one like it. The feed decides, so the paid rows here and in `privateFeeds` stay withheld.
            ("public Substack", "https://api.substack.com/feed/podcast/424242.rss", substackAudio, substackAudio),
            ("paid Substack", "https://api.substack.com/feed/podcast/424242/private/0f9e8d7c6b5a49382716051423324150.rss", substackAudio, nil),
            ("Substack audio with no feed known", nil, substackAudio, nil),
            ("private", "https://subscribers.transistor.fm/db5ca9723b4f91", "https://media.transistor.fm/a1b2c3d4/e5f60718.mp3", nil),
            ("public", "https://www.dropbox.com/scl/fi/z9y8x7w6v5u4t3s2r1q0p/feed.xml?rlkey=q7w8e9r0t1y2u3i4o5p6a7s8d&dl=1", homemade, homemade)
        ]
        for row in rows {
            let root = try temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: root) }
            var episode = Item(
                id: "episode", title: "Episode 1", mediaType: "transcript_backed_media", text: nil,
                externalReference: row.audio, status: "ready", externalReferenceType: "url",
                media: ItemMedia(sourceType: .remoteStream, url: row.audio, durationMs: 3_600_000),
                sourceTitle: "Show", sourceURL: row.feed
            )
            episode.episodeGUID = "show-ep-1"
            episode.showTitle = "Show"
            let prepared = try SpokenMarginsPackageBuilder.prepare(
                packageId: "named-host-package", createdAt: fixedDate,
                item: SharedItemIdentityBuilder.exportIdentity(for: episode, draftEditionDigests: [nil]),
                itemTransportSelection: .reference, selections: [selection()]
            )
            let packageURL = root.appendingPathComponent("named-host.spokenmargins")
            _ = try exportPacket(prepared, to: packageURL)
            let fileShare = try Data(contentsOf: packageURL)
            let preview = try ShareLinkPacketPreview.preview(ofPackageAt: packageURL, scratch: root.appendingPathComponent("preview"))
            let server = UploadServer()
            let client = ShareLinkClient(
                server: { URL(string: "https://\(ProductServer.productionHost)\($0)")! }, consent: { true },
                post: { _, contentType, body in try server.receive(contentType: contentType, body: body) }
            )
            guard case .link(let url, _) = await client.makeLink(packet: fileShare, preview: preview, linksState: .on) else { return XCTFail(row.name) }
            let link = try XCTUnwrap(ShareLinkURL(url: url), row.name)
            let stored = try XCTUnwrap(server.stored, row.name)
            let opened = try ShareLinkSealing.open(.init(preview: stored.preview, packet: stored.packet), key: link.key)
            XCTAssertEqual(opened.packet, fileShare, "\(row.name): the link carries the file")
            XCTAssertFalse(String(decoding: opened.preview, as: UTF8.self).contains("rlkey"), row.name)
            XCTAssertFalse(String(decoding: opened.preview, as: UTF8.self).contains("transistor.fm"), row.name)

            let received = try SpokenMarginsPackageArchive.read(from: packageURL, extractingAssetsTo: root.appendingPathComponent("assets")).manifest
            XCTAssertEqual(received.item.enclosureURL, row.sent, row.name)
            XCTAssertEqual(received.item.canonicalURL, row.sent, row.name)
            XCTAssertNil(received.item.source, row.name)
            XCTAssertEqual(received.item.episodeGUID, "show-ep-1", row.name)
            XCTAssertEqual(received.itemTransport.kind, row.sent == nil ? .recipientSupplied : .reference, row.name)
            XCTAssertEqual(try ShippedPacketReader.importPacket(at: packageURL), ["margin-001"], row.name)
        }
    }

    func testPacketFromAPrivateFeedStillImportsAndIdentifiesTheEpisode() throws {
        for feed in privateFeeds {
            let root = try temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: root) }
            let packageURL = root.appendingPathComponent("private.spokenmargins")
            _ = try exportPacket(try prepare(feed), to: packageURL)

            let verified = try SpokenMarginsPackageArchive.read(
                from: packageURL,
                extractingAssetsTo: root.appendingPathComponent("assets")
            )
            let item = verified.manifest.item
            XCTAssertEqual(item.canonicalURL, feed.publicEpisodeURL, feed.name)
            XCTAssertEqual(item.originalURL, feed.publicEpisodeURL, feed.name)
            XCTAssertNil(item.enclosureURL, feed.name)
            XCTAssertNil(item.source, feed.name)
            XCTAssertEqual(
                verified.manifest.itemTransport.kind,
                feed.publicEpisodeURL == nil ? .recipientSupplied : .reference,
                feed.name
            )
            XCTAssertEqual(item.title, "Episode 12: The Private One", feed.name)
            XCTAssertEqual(item.showTitle, "Members Only Show", feed.name)
            XCTAssertEqual(item.durationMs, 3_600_000, feed.name)
            XCTAssertEqual(item.publishedAt, "2026-09-01T00:00:00Z", feed.name)
            XCTAssertNil(verified.editionFingerprintSpines.first?.canonicalURL, feed.name)
            if feed.episodeGUID.hasPrefix("https://") {
                XCTAssertNil(item.episodeGUID, "\(feed.name): a GUID that is a private link must not travel")
            } else {
                XCTAssertEqual(item.episodeGUID, feed.episodeGUID, "\(feed.name): a plain GUID is how the recipient finds the episode")
            }
        }
    }

    func testPacketFromAPublicFeedKeepsItsLinks() throws {
        let enclosure = "https://traffic.megaphone.fm/ABC1234567890.mp3?updated=1790000000"
        let item = SharedItemIdentity(
            itemType: .podcast,
            canonicalURL: "https://example.com/podcast/episode-12",
            originalURL: "https://example.com/podcast/episode-12",
            title: "Episode 12",
            showTitle: "Public Show",
            episodeGUID: "https://example.com/podcast/episode-12",
            enclosureURL: enclosure,
            durationMs: 3_600_000,
            source: SharedSourceIdentity(sourceType: .podcastFeed, canonicalURL: "https://feeds.megaphone.fm/PUBLIC123")
        )
        let prepared = try SpokenMarginsPackageBuilder.prepare(
            packageId: "public-package",
            createdAt: fixedDate,
            item: item,
            itemTransportSelection: .reference,
            selections: [selection()]
        )
        XCTAssertEqual(prepared.manifest.item, item)
        XCTAssertEqual(prepared.manifest.itemTransport.kind, .reference)
    }

    /// #945: escapes that decode to ordinary text are not private. The packet keeps these links exactly
    /// as the sender followed them, with no decoding on the way in.
    func testPacketFromAPublicFeedKeepsItsEncodedLinksUnchanged() throws {
        let item = SharedItemIdentity(
            itemType: .podcast,
            canonicalURL: "https://example.com/caf%C3%A9/episode-12",
            originalURL: "https://example.com/caf%C3%A9/episode-12",
            title: "Episode 12",
            showTitle: "Public Show",
            episodeGUID: "https://example.com/caf%C3%A9/episode-12",
            enclosureURL: "https://feeds.example.net/my%20show/episode-12.mp3?q=100%25&page=2",
            durationMs: 3_600_000,
            source: SharedSourceIdentity(sourceType: .podcastFeed, canonicalURL: "https://feeds.example.net/shows%2Fnews%2Ffeed.rss")
        )
        let prepared = try SpokenMarginsPackageBuilder.prepare(
            packageId: "public-encoded-package",
            createdAt: fixedDate,
            item: item,
            itemTransportSelection: .reference,
            selections: [selection()]
        )
        XCTAssertEqual(prepared.manifest.item, item)
        XCTAssertEqual(prepared.manifest.itemTransport.kind, .reference)
    }

    func testLinkPolicyKeepsCommonPublicPodcastHostsShareable() {
        let publicLinks = [
            "https://traffic.megaphone.fm/ABC1234567890.mp3?updated=1790000000",
            "https://cdn.simplecast.com/audio/8f2c1c9e-1a2b-4c3d-9e8f-0a1b2c3d4e5f/episodes/1b2c3d4e-5f60-4718-293a-4b5c6d7e8f90/audio/128/default.mp3",
            "https://traffic.omny.fm/d/clips/8f2c1c9e-1a2b-4c3d-9e8f-0a1b2c3d4e5f/1b2c3d4e-5f60-4718-293a-4b5c6d7e8f90/audio.mp3?utm_source=Podcast&in_playlist=2c3d4e5f-6071-4829-3a4b-5c6d7e8f9001",
            "https://sphinx.acast.com/p/open/s/5f1e2d3c4b5a697887766554/e/64a1b2c3d4e5f60718293a4b/media.mp3",
            "https://www.buzzsprout.com/123456/12345678-episode-title.mp3",
            "https://rss.art19.com/episodes/8f2c1c9e-1a2b-4c3d-9e8f-0a1b2c3d4e5f.mp3",
            "https://dts.podtrac.com/redirect.mp3/chrt.fm/track/ABC123/traffic.megaphone.fm/XYZ9876543210.mp3",
            "https://anchor.fm/s/abc123/podcast/play/12345678/https%3A%2F%2Fd3ctxlq1ktw2nl.cloudfront.net%2Fstaging%2F2026-9-1%2F12345678-44100-2-abcdef1234567890.m4a"
        ]
        for link in publicLinks {
            XCTAssertEqual(ShareableLinkPolicy.shareableLink(link), link, link)
        }
        XCTAssertEqual(ShareableLinkPolicy.shareableLink("http://example.com/essay"), "http://example.com/essay")
    }

    /// #209: Amperwave (Audacy) feeds from Apple's top charts end in 32 hex digits without
    /// hyphens, which `UUID(uuidString:)` rejects, so they were stripped from packets as private.
    /// The exemption is scoped to that public feed host; the same shape elsewhere stays private.
    func testPublicAmperwaveFeedKeepsItsLinkButTheSameShapeElsewhereStaysPrivate() {
        let publicFeeds = [
            "https://rss.amperwave.net/v2/feed/audacynetwork/16aa3c6bf526fae9db63070c73cad09f",
            "https://rss.amperwave.net/v2/feed/audacynetwork/e69da14a26973f1dc761432876205254"
        ]
        for feed in publicFeeds {
            XCTAssertEqual(ShareableLinkPolicy.shareableLink(feed), feed, feed)
        }
        let stillPrivate = [
            // A private token of the same shape on any other host.
            "https://feeds.example.net/v2/feed/network/16aa3c6bf526fae9db63070c73cad09f",
            // Longer than a hyphenless UUID, or not hex: still a secret on Amperwave too.
            "https://rss.amperwave.net/v2/feed/audacynetwork/16aa3c6bf526fae9db63070c73cad09f16aa3c6b",
            "https://rss.amperwave.net/v2/feed/audacynetwork/Zk9xQ2hTb2tlbjEyMzQ1Njc4OTBhYmNkZWZn",
            // Private markers and credential parameters are never exempt.
            "https://rss.amperwave.net/v2/feed/private/16aa3c6bf526fae9db63070c73cad09f",
            "https://rss.amperwave.net/v2/feed/audacynetwork/16aa3c6bf526fae9db63070c73cad09f?token=abc"
        ]
        for link in stillPrivate {
            XCTAssertNil(ShareableLinkPolicy.shareableLink(link), link)
        }
    }

    func testLinkPolicyRejectsLinksThatCanGrantAccess() {
        let privateLinks = [
            "https://www.patreon.com/rss/someshow?auth=abc",
            "https://feeds.supercast.com/episodes/abc",
            "https://api.substack.com/feed/podcast/424242/private/abc.rss",
            "https://user:pass@example.com/feed.rss",
            "https://example.com/feed.rss?token=short",
            "https://example.com/feed.rss?X-Amz-Signature=abc&X-Amz-Expires=300",
            "https://example.com/audio.mp3?Policy=abc&Key-Pair-Id=def",
            "https://example.com/premium/feed.rss",
            "https://cdn.example.net/Zk9xQ2hTb2tlbjEyMzQ1Njc4OTBhYmNkZWZnaGlq/episode.mp3",
            "https://example.com/feed.rss?s=Zk9xQ2hTb2tlbjEyMzQ1Njc4OTBhYmNkZWZnaGlq==",
            "file:///var/mobile/Containers/Data/Application/ABC/Library/episode.mp3",
            "not a link"
        ]
        for link in privateLinks {
            XCTAssertNil(ShareableLinkPolicy.shareableLink(link), link)
        }
    }

    func testEpisodeGUIDIsKeptUnlessItIsAPrivateLink() {
        XCTAssertEqual(ShareableLinkPolicy.shareableEpisodeGUID("patreon-98765"), "patreon-98765")
        XCTAssertEqual(ShareableLinkPolicy.shareableEpisodeGUID("8f2c1c9e-1a2b-4c3d-9e8f-0a1b2c3d4e5f"), "8f2c1c9e-1a2b-4c3d-9e8f-0a1b2c3d4e5f")
        XCTAssertEqual(ShareableLinkPolicy.shareableEpisodeGUID("https://example.com/?p=123"), "https://example.com/?p=123")
        XCTAssertNil(ShareableLinkPolicy.shareableEpisodeGUID("https://www.patreon.com/posts/98765?token=abc"))
        XCTAssertNil(ShareableLinkPolicy.shareableEpisodeGUID("http://user:secret@example.com/episode"))
    }

    private func prepare(_ feed: PrivateFeed) throws -> PreparedSpokenMarginsPackage {
        let item = SharedItemIdentity(
            itemType: .podcast,
            canonicalURL: feed.episodeURL,
            originalURL: feed.episodeURL,
            title: "Episode 12: The Private One",
            showTitle: "Members Only Show",
            episodeGUID: feed.episodeGUID,
            enclosureURL: feed.enclosureURL,
            publishedAt: "2026-09-01T00:00:00Z",
            durationMs: 3_600_000,
            source: SharedSourceIdentity(sourceType: .podcastFeed, canonicalURL: feed.feedURL, title: "Members Only Show")
        )
        let spine = EditionFingerprintSpineArtifact(
            id: "spine-1",
            itemId: "episode-12",
            canonicalURL: feed.enclosureURL,
            episodeGUID: feed.episodeGUID,
            producingEditionDurationMs: 3_600_000,
            createdAt: fixedDate,
            landmarks: []
        )
        return try SpokenMarginsPackageBuilder.prepare(
            packageId: "private-package",
            createdAt: fixedDate,
            item: item,
            itemTransportSelection: .reference,
            selections: [selection()],
            fingerprintSpines: [spine]
        )
    }

    private func selection() -> ReviewedInterjectionSelection {
        ReviewedInterjectionSelection(
            packageScopedId: "margin-001",
            revision: InterjectionShareRevision(
                id: "revision-approved", interjectionId: "note", itemId: "item",
                sessionId: "session", createdAt: fixedDate, approvedTranscript: "A sender-reviewed thought.",
                anchorBefore: "Before.", anchorAfter: "After.", status: .senderApproved
            ),
            anchor: .init(anchorType: .media, mediaTimeMs: 600_000),
            representation: .textOnly
        )
    }

    private var fixedDate: Date { Date(timeIntervalSince1970: 1_777_000_000) }

    /// Stands in for `POST /api/v1/links`: keeps the two sealed parts of the multipart body, as the server stores them.
    private final class UploadServer: @unchecked Sendable {
        private let lock = NSLock()
        private var parts: (preview: Data, packet: Data)?
        var stored: (preview: Data, packet: Data)? { lock.withLock { parts } }

        func receive(contentType: String, body: Data) throws -> (status: Int, body: Data) {
            guard let boundary = contentType.components(separatedBy: "boundary=").last else { return (400, Data()) }
            let delimiter = Data("--\(boundary)".utf8)
            var starts: [Range<Data.Index>] = []
            var cursor = body.startIndex
            while let found = body.range(of: delimiter, in: cursor..<body.endIndex) {
                starts.append(found)
                cursor = found.upperBound
            }
            var named: [String: Data] = [:]
            for (index, start) in starts.dropLast().enumerated() {
                let section = body[start.upperBound..<starts[index + 1].lowerBound]
                guard let headerEnd = section.range(of: Data("\r\n\r\n".utf8)) else { return (400, Data()) }
                let header = String(decoding: section[section.startIndex..<headerEnd.lowerBound], as: UTF8.self)
                guard let name = header.components(separatedBy: "name=\"").dropFirst().first?.components(separatedBy: "\"").first else {
                    return (400, Data())
                }
                // The part's data runs to the CRLF before the next delimiter.
                named[name] = Data(section[headerEnd.upperBound...].dropLast(2))
            }
            guard let preview = named["preview"], let packet = named["packet"] else { return (400, Data()) }
            lock.withLock { parts = (preview, packet) }
            let id = "0123456789abcdef0123456789abcdef"
            return (201, Data(#"{"id":"\#(id)","path":"/l/\#(id)","expiresAt":"2026-12-03T00:00:00Z"}"#.utf8))
        }
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("PrivateFeedLinkTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
