import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import SessionKit

/// Introduction links on the iPhone (#4784, Honest limit 2 of the Design): the app reads the `"answers": "none"` mark
/// from the link's sealed preview, sends no opened mark and shows no "can see that you did" notice for it, and its
/// Share words and cards name no one to send to.
final class ShareLinkIntroMarkTests: XCTestCase {
    private let id = "5e2d0c4b7a8f41e39c6b2d18f0a7e4c1"
    private let otherID = "0123456789abcdef0123456789abcdef"
    private let token = String(repeating: "ab", count: 32)
    private let now = Date(timeIntervalSince1970: 1_795_000_000)

    private func defaults() throws -> UserDefaults {
        let suite = "intro-\(UUID().uuidString)"
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        return try XCTUnwrap(UserDefaults(suiteName: suite))
    }

    // MARK: Reading the mark

    /// Only a JSON object whose `answers` is exactly the string "none" is an introduction, as on the web (`isIntroPreview`).
    func testOnlyAnswersExactlyNoneIsAnIntroduction() {
        let rows: [(String, Bool)] = [
            (#"{"schema":"spokenmargins.link-preview.v1","answers":"none"}"#, true),
            (#"{"answers":"none"}"#, true),
            (#"{"schema":"spokenmargins.link-preview.v1"}"#, false),
            (#"{"answers":"None"}"#, false),
            (#"{"answers":"NONE"}"#, false),
            (#"{"answers":" none"}"#, false),
            (#"{"answers":"none "}"#, false),
            (#"{"answers":"box"}"#, false),
            (#"{"answers":""}"#, false),
            (#"{"answers":true}"#, false),
            (#"{"answers":0}"#, false),
            (#"{"answers":null}"#, false),
            (#"{"answers":["none"]}"#, false),
            (#"{"answers":{"none":true}}"#, false),
            (#"[{"answers":"none"}]"#, false),
            (#""none""#, false),
            ("", false),
            ("not json", false),
            (#"{"answers":"none"}"#, true),
        ]
        for (json, expected) in rows {
            XCTAssertEqual(ShareLinkIntroMark.isIntro(previewJSON: Data(json.utf8)), expected, json)
        }
    }

    func testTheMarkIsReadOnlyFromThePreviewPartUnderTheLinksKey() throws {
        let key = ShareLinkSealing.Key.random()
        let intro = Data(#"{"schema":"spokenmargins.link-preview.v1","answers":"none"}"#.utf8)
        let sealed = try ShareLinkSealing.seal(packet: intro, preview: intro, key: key)
        XCTAssertTrue(ShareLinkIntroMark.read(sealed: sealed.preview, key: key))
        XCTAssertFalse(ShareLinkIntroMark.read(sealed: sealed.preview, key: .random()), "another key opens nothing")
        XCTAssertFalse(ShareLinkIntroMark.read(sealed: sealed.packet, key: key), "the packet part is not a preview")
        XCTAssertFalse(ShareLinkIntroMark.read(sealed: Data(), key: key))
        let plain = try ShareLinkSealing.seal(Data(#"{"schema":"spokenmargins.link-preview.v1"}"#.utf8), as: .preview, key: key)
        XCTAssertFalse(ShareLinkIntroMark.read(sealed: plain, key: key))
    }

    // MARK: Fetching it

    private final class RequestLog: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [URL] = []
        var urls: [URL] { lock.lock(); defer { lock.unlock() }; return stored }
        func record(_ url: URL) { lock.lock(); stored.append(url); lock.unlock() }
    }

    private func link(key: ShareLinkSealing.Key?) throws -> ShareLinkURL {
        let base = URL(string: "https://spokenmargins.com/l/\(id)")!
        return try XCTUnwrap(ShareLinkURL(url: key.flatMap { ShareLinkSealing.linkURL(base: base, key: $0) } ?? base))
    }

    func testTheAppFetchesThePreviewAndReadsTheMark() async throws {
        let key = ShareLinkSealing.Key.random()
        let intro = try ShareLinkSealing.seal(Data(#"{"answers":"none"}"#.utf8), as: .preview, key: key)
        let plain = try ShareLinkSealing.seal(Data(#"{"schema":"spokenmargins.link-preview.v1"}"#.utf8), as: .preview, key: key)
        let log = RequestLog()
        let introLink = ShareLinkPacketDownloader { url, maximumBytes in
            log.record(url)
            XCTAssertLessThanOrEqual(maximumBytes, ShareLinkIntroMark.maximumSealedBytes)
            return (200, intro)
        }
        let opened = try link(key: key)
        let isIntro = await introLink.introMark(opened)
        XCTAssertTrue(isIntro)
        XCTAssertEqual(log.urls, [opened.previewURL], "only the preview")
        XCTAssertEqual(opened.previewURL.host, opened.packetURL.host, "from the pinned host the packet came from")
        XCTAssertEqual(opened.previewURL.path, "/l/\(id)/preview")
        XCTAssertNil(opened.previewURL.fragment, "the key never leaves the phone")

        let plainLink = await ShareLinkPacketDownloader { _, _ in (200, plain) }.introMark(try link(key: key))
        XCTAssertFalse(plainLink, "a phone-made link is a conversation link")
    }

    /// Every failure counts as a conversation link, so the app says what it said before (#4784 Default 7).
    func testEveryFailureCountsAsNoMark() async throws {
        let key = ShareLinkSealing.Key.random()
        let intro = try ShareLinkSealing.seal(Data(#"{"answers":"none"}"#.utf8), as: .preview, key: key)
        for status in [404, 410, 429, 500, 503] {
            let marked = await ShareLinkPacketDownloader { _, _ in (status, intro) }.introMark(try link(key: key))
            XCTAssertFalse(marked, "status \(status)")
        }
        for code in [URLError.Code.notConnectedToInternet, .timedOut, .cancelled, .secureConnectionFailed] {
            let marked = await ShareLinkPacketDownloader { _, _ in throw URLError(code) }.introMark(try link(key: key))
            XCTAssertFalse(marked, "\(code)")
        }
        let log = RequestLog()
        let keyless = await ShareLinkPacketDownloader { url, _ in log.record(url); return (200, intro) }.introMark(try link(key: nil))
        XCTAssertFalse(keyless)
        XCTAssertEqual(log.urls, [], "a link with no key asks the server for nothing")
    }

    /// A preview that never answers counts as no mark once the ceiling passes. The ceiling is the behaviour under test,
    /// so this one waits on the clock; the fetch never answers, so it can't race.
    func testAPreviewThatNeverAnswersCountsAsNoMarkAtTheCeiling() async throws {
        let key = ShareLinkSealing.Key.random()
        let downloader = ShareLinkPacketDownloader { _, _ in
            try await Task.sleep(nanoseconds: 3_600 * 1_000_000_000)
            return (200, Data())
        }
        let marked = await downloader.introMark(try link(key: key), ceiling: 0.05)
        XCTAssertFalse(marked)
        XCTAssertEqual(ShareLinkIntroMark.ceiling, 5, "the web's ceiling (INTRO_FETCH_CEILING_MS)")
    }

    // MARK: Keeping it

    func testTheIntroductionLinksAreKeptByIdAndOlderKeysAreUntouched() throws {
        let defaults = try defaults()
        let marks = ShareLinkIntroMarks(defaults: defaults)
        XCTAssertEqual(marks.all(), [])
        marks.record(id: id)
        marks.record(id: id)
        marks.record(id: otherID)
        XCTAssertEqual(ShareLinkIntroMarks(defaults: defaults).all(), [id, otherID])
        XCTAssertNil(defaults.data(forKey: FriendLinkSignals.defaultsKey), "the opened-mark entries are a separate key")
    }

    /// Claude audit on cfd9fc2 (#5595): an introduction link opened again, whose preview read then fails, must stay an
    /// introduction. Otherwise the notice and the opened mark come back while Share still reads as an introduction.
    @MainActor
    func testALinkKeptAsAnIntroductionStaysOneWhenALaterPreviewReadFails() async throws {
        let defaults = try defaults()
        let marks = ShareLinkIntroMarks(defaults: defaults)
        let signals = FriendLinkSignals(defaults: defaults)
        let key = ShareLinkSealing.Key.random()
        let opened = try link(key: key)
        let intro = try ShareLinkSealing.seal(Data(#"{"answers":"none"}"#.utf8), as: .preview, key: key)

        let first = await marks.resolve(opened, using: ShareLinkPacketDownloader { _, _ in (200, intro) })
        XCTAssertTrue(first)
        signals.recordArrival(id: id, token: token, offered: true, intro: first, now: now)

        let log = RequestLog()
        let failing = ShareLinkPacketDownloader { url, _ in log.record(url); throw URLError(.timedOut) }
        let again = await marks.resolve(opened, using: failing)
        XCTAssertTrue(again, "a kept introduction stays one")
        XCTAssertEqual(log.urls, [], "and isn't asked about again")
        signals.recordArrival(id: id, token: token, offered: true, intro: again, now: now)
        let entry = signals.signal(for: id, now: now)
        XCTAssertEqual(entry?.offered, false)
        XCTAssertFalse(FriendLinkArrival.make(waiting: [self.entry(link: id)], signals: signals.all(now: now), receiptsOn: true, ownLinkIDs: []).showsNotice)
        XCTAssertFalse(FriendLinkSignaller.shouldSignal(id: id, entry: entry, receiptsOn: true, ownLinkIDs: [], inFlight: []))

        // A conversation link whose read fails is not kept, so a later read can still find its mark.
        let other = try XCTUnwrap(ShareLinkURL(url: ShareLinkSealing.linkURL(base: URL(string: "https://spokenmargins.com/l/\(otherID)")!, key: key)!))
        let unread = await marks.resolve(other, using: failing)
        XCTAssertFalse(unread)
        XCTAssertEqual(marks.all(), [id])
    }

    // MARK: No opened notice, no opened mark

    private func entry(link: String?, name: String = "Cole") -> SharedMarginReview.Entry {
        let layer = ImportedCommentaryLayer(
            id: "l1", itemId: "item", packageDigest: "d", packageId: "p",
            itemIdentity: SharedItemIdentity(itemType: .podcast, title: "Episode", durationMs: 600_000),
            displayLabel: name, importedAt: now, sourceResolutionStatus: .resolved, isEnabled: true, isMuted: false,
            shareLinkId: link)
        let record = ImportedCommentaryInterjection(
            id: "m-l1", layerId: "l1", packageScopedId: "m-l1", createdAt: now,
            anchorEvidence: PortableAnchorEvidence(anchorType: .media), approvedTranscript: "Words",
            audioPath: "ImportedCommentary/m.m4a", audioDurationMs: 4_000,
            resolution: ImportedAnchorResolution(evidenceClass: .acousticVerified, localMediaTimeMs: 1_000, confidence: 1))
        return SharedMarginReview.Entry(layer: layer, interjection: record, mediaTimeMs: 1_000, isApproximate: false)
    }

    /// The Test Desk FAIL of 2026-11-30, step 9: an introduction link opened in the app said "When you open these
    /// Margins, your friend can see that you did." and offered "Don't tell them", though nobody reads its opens.
    @MainActor
    func testAnIntroductionLinkShowsNoOpenedNoticeAndSendsNoMarkEvenWhenItsServerKeepsMarks() throws {
        let signals = FriendLinkSignals(defaults: try defaults())
        signals.recordArrival(id: id, token: token, offered: true, intro: true, now: now)
        let all = signals.all(now: now)
        XCTAssertEqual(all[id]?.offered, false)
        XCTAssertFalse(FriendLinkArrival.make(waiting: [entry(link: id)], signals: all, receiptsOn: true, ownLinkIDs: []).showsNotice)
        XCTAssertFalse(FriendLinkSignaller.shouldSignal(id: id, entry: all[id], receiptsOn: true, ownLinkIDs: [], inFlight: []))

        // A conversation link from the same server keeps the notice and the mark.
        signals.recordArrival(id: otherID, token: token, offered: true, now: now)
        let conversation = signals.all(now: now)
        XCTAssertTrue(FriendLinkArrival.make(waiting: [entry(link: otherID)], signals: conversation, receiptsOn: true, ownLinkIDs: []).showsNotice)
        XCTAssertTrue(FriendLinkSignaller.shouldSignal(id: otherID, entry: conversation[otherID], receiptsOn: true, ownLinkIDs: [], inFlight: []))
    }

    /// An earlier build recorded the link as offered before it could read the mark; opening it again clears that.
    func testReopeningAnIntroductionLinkClearsAnOfferAnEarlierBuildRecorded() throws {
        let signals = FriendLinkSignals(defaults: try defaults())
        signals.recordArrival(id: id, token: token, offered: true, now: now)
        signals.recordArrival(id: id, token: token, offered: true, intro: true, now: now)
        XCTAssertEqual(signals.signal(for: id, now: now)?.offered, false)
    }

    // MARK: Share words and cards

    private func date(_ seconds: Double) -> Date { Date(timeIntervalSince1970: 1_700_000_000 + seconds) }

    private func layer(_ name: String, link: String?, importedAt: Double = 100) -> ImportedCommentaryLayer {
        ImportedCommentaryLayer(
            id: name.lowercased(), itemId: "item", packageDigest: "digest-\(name.lowercased())", packageId: "package-\(name)",
            itemIdentity: SharedItemIdentity(itemType: .podcast, title: "Episode", durationMs: 1_800_000),
            displayLabel: name, importedAt: date(importedAt), sourceResolutionStatus: .resolved,
            isEnabled: true, isMuted: false, shareLinkId: link
        )
    }

    private func own(_ id: String, madeAt: Double, replyingTo layerId: String? = nil) -> Interjection {
        Interjection(
            id: id, itemId: "item", sessionId: "session", targetType: .item, targetId: "item", createdAt: date(madeAt),
            roughPercent: 10, anchor: Anchor(anchorType: .media, startChar: 0, endChar: 0, anchorBefore: "", anchorAfter: "", mediaTimeMs: 160_000),
            audioPath: "Interjections/\(id).m4a", audioStatus: "ready", transcriptionStatus: "complete",
            transcript: "Words", cleanedTranscript: nil, displayText: "Words", status: "active",
            replyTo: layerId.map {
                MarginReplyLink(conversationId: "conversation", parentPackageDigest: "digest-\($0)", parentPackageScopedId: "f-1")
            }
        )
    }

    /// The web's rows (`reply-back.test.ts`, #4784 amendment 1): intro only, intro and a real friend, real friend only.
    func testShareNamesNoOneOnAnIntroductionAndOnlyTheRealFriendBesideOne() throws {
        let intro = layer("Cole", link: id)
        let ben = layer("Ben", link: otherID, importedAt: 150)
        let marks: Set<String> = [id]
        let rows: [(String, [Interjection], [ImportedCommentaryLayer], String, String?, Bool)] = [
            ("a new Margin on an intro link", [own("m", madeAt: 200)], [intro], "Share your Margins", ReplyBackOffer.introCaption, true),
            ("a reply on an intro link", [own("r", madeAt: 200, replyingTo: "cole")], [intro], "Share your Margins", ReplyBackOffer.introCaption, true),
            ("a new Margin, intro and a real friend", [own("m", madeAt: 200)], [intro, ben], "Share your Margins with Ben", nil, false),
            ("a reply to the intro, beside a real friend", [own("r", madeAt: 200, replyingTo: "cole")], [intro, ben], "Share your Margins with Ben", nil, false),
            ("a reply to the real friend", [own("r", madeAt: 200, replyingTo: "ben")], [intro, ben], "Share replies with Ben", "These arrive marked new, so Ben can hear just them.", false),
        ]
        for (name, margins, layers, title, caption, isIntro) in rows {
            let offer = try XCTUnwrap(ReplyBackOffer.make(localMargins: margins, layers: layers, introLinkIDs: marks), name)
            XCTAssertEqual(offer.title, title, name)
            XCTAssertEqual(offer.caption, caption, name)
            XCTAssertEqual(offer.intro, isIntro, name)
            XCTAssertFalse(offer.title.contains("Cole"), "\(name): the introduction's sender is never a destination")
            XCTAssertTrue(margins.allSatisfy(offer.isPreselected), "\(name): which Margins start picked doesn't change")
        }
        // Without the mark the same layer is a conversation, as before.
        let unmarked = try XCTUnwrap(ReplyBackOffer.make(localMargins: [own("r", madeAt: 200, replyingTo: "cole")], layers: [intro], introLinkIDs: []))
        XCTAssertEqual(unmarked.title, "Share replies with Cole")
        XCTAssertFalse(unmarked.intro)
        XCTAssertEqual(PlaybackShareStart.start(localMargins: [own("m", madeAt: 200)], layers: [intro], introLinkIDs: marks),
                       .friendAnswersPicked(try XCTUnwrap(ReplyBackOffer.make(localMargins: [own("m", madeAt: 200)], layers: [intro], introLinkIDs: marks))))
    }

    func testTheCardsInviteNoAnswerToTheSenderOfAnIntroduction() throws {
        let intro = layer("Cole", link: id)
        let saved = try XCTUnwrap(PinnedMarginCard.answerSaved(now: date(210), localMargins: [own("m", madeAt: 200)], layers: [intro], introLinkIDs: [id]))
        XCTAssertEqual(saved.headline, "Your Margin is saved at 2:40")
        XCTAssertEqual(saved.detail, "It stays on this phone unless you share it.")
        XCTAssertNil(saved.detailSymbolBefore, "no Share icon in a line that names no control")
        XCTAssertNil(saved.detailAroundSymbol)

        let last = try XCTUnwrap(PinnedMarginCard.friendsLast(now: date(400), heardAMargin: true, localMargins: [], layers: [intro], introLinkIDs: [id]))
        XCTAssertEqual(last.headline, "That was Cole's last Margin")
        XCTAssertEqual(last.detail, "Add a Margin of your own. It stays on this phone unless you share it.")

        // A conversation link keeps the owner's words.
        let conversation = try XCTUnwrap(PinnedMarginCard.answerSaved(now: date(210), localMargins: [own("m", madeAt: 200)], layers: [intro], introLinkIDs: []))
        XCTAssertEqual(conversation.detail, "To send it to Cole, tap Share below. You pick which of your Margins go.")
        let conversationLast = try XCTUnwrap(PinnedMarginCard.friendsLast(now: date(400), heardAMargin: true, localMargins: [], layers: [intro], introLinkIDs: []))
        XCTAssertEqual(conversationLast.detail, "To answer Cole, add a Margin of your own.")
        // An introduction beside a real friend's layer is a conversation with that friend.
        let mixed = try XCTUnwrap(PinnedMarginCard.friendsLast(now: date(400), heardAMargin: true, localMargins: [], layers: [intro, layer("Ben", link: nil, importedAt: 150)], introLinkIDs: [id]))
        XCTAssertEqual(mixed.detail, "To answer your friends, add a Margin of your own.")
    }
}
