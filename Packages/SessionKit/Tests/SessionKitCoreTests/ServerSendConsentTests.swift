import Foundation
import XCTest
@testable import SessionKit

/// Consent before the phone first sends the listener's own words or audio to our server (#2842, Apple agreement
/// 3.3.3): nothing is sealed or posted until the listener has agreed, the agreement is per feature and per wording
/// version, and deleting the app (its defaults) takes it away.
final class ServerSendConsentTests: XCTestCase {
    private func freshDefaults() -> UserDefaults {
        let name = "ServerSendConsentTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        // Only the name crosses into the teardown closure: UserDefaults itself would be a data-race error in Swift 6.
        addTeardownBlock { UserDefaults(suiteName: name)?.removePersistentDomain(forName: name) }
        return defaults
    }

    func testNobodyHasAgreedOnAFreshInstall() {
        for feature in ServerSendFeature.allCases {
            XCTAssertFalse(ServerSendConsent.hasConsented(to: feature, in: freshDefaults()))
        }
    }

    func testAgreeingIsRememberedAndWithdrawingTakesItBack() {
        let defaults = freshDefaults()
        ServerSendConsent.record(.shareLinks, in: defaults)
        XCTAssertTrue(ServerSendConsent.hasConsented(to: .shareLinks, in: defaults))
        ServerSendConsent.withdraw(.shareLinks, in: defaults)
        XCTAssertFalse(ServerSendConsent.hasConsented(to: .shareLinks, in: defaults))
    }

    /// Build 36's alert (version 1) never mentioned the App Attest code or the tie from a link to its install, so
    /// whoever agreed to it is asked again (#2239).
    func testAnAgreementToTheFirstWordsDoesNotCoverTheAttestedCheck() {
        XCTAssertGreaterThanOrEqual(ServerSendConsent.disclosureVersion, 2)
        let defaults = freshDefaults()
        defaults.set(1, forKey: "serverSendConsent.share-links.version")
        XCTAssertFalse(ServerSendConsent.hasConsented(to: .shareLinks, in: defaults))
    }

    /// Version 2's alert never said a friend's open leaves a mark on the server, so whoever agreed to it reads the
    /// alert once more (#5275).
    func testAnAgreementBeforeOpenedMarksDoesNotCoverThem() {
        XCTAssertGreaterThanOrEqual(ServerSendConsent.disclosureVersion, 3)
        let defaults = freshDefaults()
        defaults.set(2, forKey: "serverSendConsent.share-links.version")
        XCTAssertFalse(ServerSendConsent.hasConsented(to: .shareLinks, in: defaults))
        let text = ShareLinkConsentCopy.message
        for phrase in ["their browser or app tells our server the link was opened", "your app shows \"Opened\"", "Nothing else is kept, and it is deleted with the link", "Either of you can turn this off in Settings"] {
            XCTAssertTrue(text.contains(phrase), "the consent text should say: \(phrase)")
        }
    }

    /// Versions 3 and 4 never said Apple keeps a mark for a phone whose links were reported, which outlives the app
    /// (#1728). Whoever agreed to them reads the words once more, and no number already shipped is reused.
    func testAnAgreementBeforeTheDeviceCheckMarkDoesNotCoverIt() {
        XCTAssertEqual(ServerSendConsent.disclosureVersion(repliesOffered: false), 5)
        XCTAssertEqual(ServerSendConsent.disclosureVersion(repliesOffered: true), 6)
        for replies in [false, true] {
            for old in [1, 2, 3, 4] {
                let defaults = freshDefaults()
                defaults.set(old, forKey: "serverSendConsent.share-links.version")
                XCTAssertFalse(ServerSendConsent.hasConsented(to: .shareLinks, repliesOffered: replies, in: defaults), "v\(old), replies \(replies)")
            }
            XCTAssertTrue(ShareLinkConsentCopy.message(repliesOffered: replies).contains("our server asks Apple to keep a mark for this iPhone"))
            XCTAssertTrue(ShareLinkConsentCopy.message(repliesOffered: replies).contains("a short-lived code from Apple when you make a link"),
                          "a check that carries the flag may be asked for a token: the words say so")
            XCTAssertTrue(ShareLinkConsentCopy.summary(repliesOffered: replies).contains("Apple keeps a mark for this iPhone"))
        }
    }

    /// A paused or ended phone checks once, quietly, when Share Margins opens (`ShareLinkSender.refreshStandingIfDue`),
    /// and that check can send the Apple code with no link made: the words name it. The 90-day sentence names the
    /// app's random code, so it can't be read as the Apple code the server "keeps nothing" of (#1728 audit).
    func testTheWordsNameTheQuietCheckAndWhichCodeTheServerDeletes() {
        for replies in [false, true] {
            let text = ShareLinkConsentCopy.message(repliesOffered: replies)
            XCTAssertTrue(text.contains("when you make a link, or when Share Margins checks whether a pause has ended"), "replies \(replies)")
            XCTAssertTrue(text.contains("Our server deletes the app's random code after 90 days without use"), "replies \(replies)")
            XCTAssertFalse(text.contains("keeps nothing. Our server deletes the code"), "replies \(replies)")
        }
    }

    /// The DeviceCheck bump asks again before the next link, but answers to links already sent keep arriving: they wait
    /// on the server only until the link ends, and the pickup sends nothing new (#1728 review).
    func testAnAnswersAgreementFromBeforeTheBumpStillCollectsAnswers() {
        for (stored, agreed) in [(4, true), (6, true), (3, false), (5, false), (7, false)] {
            let defaults = freshDefaults()
            defaults.set(stored, forKey: "serverSendConsent.share-links.version")
            XCTAssertEqual(ServerSendConsent.hasAgreedToAnswers(in: defaults), agreed, "v\(stored)")
        }
        let defaults = freshDefaults()
        XCTAssertFalse(ServerSendConsent.hasAgreedToAnswers(in: defaults), "never asked")
        ServerSendConsent.record(.shareLinks, repliesOffered: true, in: defaults)
        XCTAssertTrue(ServerSendConsent.hasAgreedToAnswers(in: defaults))
        ServerSendConsent.withdraw(.shareLinks, in: defaults)
        XCTAssertFalse(ServerSendConsent.hasAgreedToAnswers(in: defaults), "withdrawn")
        defaults.set("4", forKey: "serverSendConsent.share-links.version")
        XCTAssertFalse(ServerSendConsent.hasAgreedToAnswers(in: defaults), "a value of the wrong type is not an agreement")
    }

    func testAnAgreementToEarlierWordsNoLongerCounts() {
        let defaults = freshDefaults()
        let current = ServerSendConsent.disclosureVersion
        defaults.set(current - 1, forKey: "serverSendConsent.share-links.version")
        XCTAssertFalse(ServerSendConsent.hasConsented(to: .shareLinks, in: defaults), "a bumped wording asks again")
        defaults.set(current + 1, forKey: "serverSendConsent.share-links.version")
        XCTAssertFalse(ServerSendConsent.hasConsented(to: .shareLinks, in: defaults), "a record from a newer build is not trusted either")
        defaults.set("1", forKey: "serverSendConsent.share-links.version")
        XCTAssertFalse(ServerSendConsent.hasConsented(to: .shareLinks, in: defaults), "a value of the wrong type is not an agreement")
    }

    func testTheWordsNameWhatTheUploadCarriesAndWhereTheFileGoes() {
        let text = ShareLinkConsentCopy.message
        // Each thing the upload holds (docs/legal/privacy-policy-draft.md row 14) and the way out.
        for phrase in ["Margins", "audio and text", "excerpt of the source", "title and address", "sender name", "key that is only in the link", "30 days", "random code for this app", "tie each link to this install", "Deleting the app deletes your phone's copy", "90 days without use", "send the file instead"] {
            XCTAssertTrue(text.contains(phrase), "the consent text should say: \(phrase)")
        }
        XCTAssertFalse(ShareLinkConsentCopy.title.isEmpty)
        XCTAssertNotEqual(ShareLinkConsentCopy.accept, ShareLinkConsentCopy.decline)
    }

    /// The alert is short lines a listener reads, not a block they scroll past (2026-12-01); the full words stay one tap
    /// away behind Learn More. Each short line names a fact the full words state, so the two can't disagree.
    func testTheAlertIsShortLinesAndEachIsAFactTheFullWordsState() {
        for replies in [false, true] {
            let summary = ShareLinkConsentCopy.summary(repliesOffered: replies)
            let full = ShareLinkConsentCopy.message(repliesOffered: replies)
            XCTAssertLessThan(summary.count * 2, full.count, "the alert should be under half the full words")
            let lines = summary.components(separatedBy: "\n\n")
            for line in lines {
                XCTAssertLessThanOrEqual(line.count, 150, "an alert line is a sentence or two, not a paragraph: \(line)")
            }
            // Every alert line, word for word, with the phrases of the full words that state the same fact. A new or
            // changed line fails here until it is matched to what the full words say.
            var covered: [String: [String]] = [
                "Your Margins, a short excerpt of the source, its title and address, and your name if you typed one go to our server.":
                    ["Margins", "excerpt of the source", "title and address", "sender name if you typed one", "our server"],
                "They're locked with a key only the link has. We can't read them. Anyone with the link can.":
                    ["key that is only in the link", "We can't read them", "Anyone who has the link"],
                "The link stops working after 30 days.": ["The link stops working after 30 days"],
                "When your friend opens it, our server tells your app. Either of you can turn this off in Settings.":
                    ["tells our server the link was opened", "your app shows \"Opened\"", "Either of you can turn this off in Settings"],
                "A random code with no name ties your links to this phone's copy of the app.":
                    ["random code for this app", "holds no name", "tie each link to this install"],
                "Or send the file. It never touches our server.": ["send the file instead", "never touches our server"],
                "If your links are reported, Apple keeps a mark for this iPhone for us, even after you delete the app.":
                    ["reported, our server asks Apple to keep a mark for this iPhone", "stays after the app is deleted"],
            ]
            if replies { covered["Your friend can answer through the link."] = ["Your friend can answer through the link"] }
            XCTAssertEqual(Set(lines), Set(covered.keys), "each alert line needs its matching phrases in the full words")
            for (line, phrases) in covered {
                for phrase in phrases {
                    XCTAssertTrue(full.contains(phrase), "the full words should back \"\(line)\" with: \(phrase)")
                }
            }
            XCTAssertEqual(summary.contains("answer through the link"), replies)
            XCTAssertEqual(full.contains("answer through the link"), replies)
        }
        XCTAssertNotEqual(ShareLinkConsentCopy.learnMore, ShareLinkConsentCopy.accept)
        XCTAssertNotEqual(ShareLinkConsentCopy.learnMore, ShareLinkConsentCopy.decline)
        XCTAssertFalse(ShareLinkConsentCopy.detailsTitle.isEmpty)
    }

    /// A club is a different send from a share link, so agreeing to links does not cover it, and the other way round.
    func testAgreeingToLinksDoesNotCoverClubsOrTheOtherWayRound() {
        let defaults = freshDefaults()
        ServerSendConsent.record(.shareLinks, in: defaults)
        XCTAssertFalse(ServerSendConsent.hasConsented(to: .clubs, in: defaults))
        ServerSendConsent.record(.clubs, in: defaults)
        XCTAssertTrue(ServerSendConsent.hasConsented(to: .clubs, in: defaults))
        ServerSendConsent.withdraw(.shareLinks, in: defaults)
        XCTAssertTrue(ServerSendConsent.hasConsented(to: .clubs, in: defaults))
        ServerSendConsent.withdraw(.clubs, in: defaults)
        XCTAssertFalse(ServerSendConsent.hasConsented(to: .clubs, in: defaults))
        XCTAssertEqual(ServerSendFeature.clubs.rawValue, "clubs")
    }

    /// The club alert says what `docs/design/club-mailbox.md` says the server holds and what a club cannot do.
    func testTheClubWordsNameWhatIsSentWhatTheServerKeepsAndWhatAClubCannotDo() {
        let text = ClubConsentCopy.message
        // Each thing design sections 2, 3, 5, 7 and 8 say a club sends, keeps or cannot do.
        for phrase in ["box on our server", "sends its name and the name they chose", "Everyone who posts sends each Margin",
                       "audio and text", "excerpt of the source", "source's title and address", "random code made on your phone for that club",
                       "key that is only in the invite link", "We can't read it, except in one case", "reports the club as abuse material",
                       "keep it for a year", "Anyone who has the link can read the club, from its first post, and post to it",
                       "A post can't be taken back", "no way to take someone out", "start a new club",
                       "no list of members", "no names", "makes no code of its own", "the club's number and a proof",
                       "how big each post is, their order and the day the club was last used", "kept only in memory, for up to an hour",
                       "90 days with no post and no visit", "7 days if nobody has posted",
                       "open the app or pull to refresh", "not in the background", "send a friend the file instead"] {
            XCTAssertTrue(text.contains(phrase), "the club consent text should say: \(phrase)")
        }
        XCTAssertFalse(ClubConsentCopy.title.isEmpty)
        XCTAssertNotEqual(ClubConsentCopy.accept, ClubConsentCopy.decline)
        XCTAssertNotEqual(ClubConsentCopy.message, ShareLinkConsentCopy.message)
    }
}

/// The upload itself refuses to start without the agreement, whoever calls it.
final class ShareLinkConsentGateTests: XCTestCase {
    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var posts: Int { lock.withLock { count } }
        func bump() { lock.withLock { count += 1 } }
    }

    func testWithoutConsentNothingIsSealedOrPosted() async throws {
        let counter = Counter()
        let client = ShareLinkClient(consent: { false }) { _, _, _ in
            counter.bump()
            return (201, Data())
        }
        let preview = try ShareLinkPreviewBuilder.make(
            title: "T", show: nil, pageURL: nil, enclosureURL: nil, marginTexts: ["Hello."]
        )
        let result = await client.makeLink(packet: Data([1, 2, 3]), preview: preview, linksState: .on)
        XCTAssertEqual(result, .needsConsent)
        XCTAssertEqual(counter.posts, 0)
    }

    func testConsentIsAskedBeforeTheServerSwitchIsLookedAt() async throws {
        let client = ShareLinkClient(consent: { false }) { _, _, _ in (201, Data()) }
        let preview = try ShareLinkPreviewBuilder.make(
            title: "T", show: nil, pageURL: nil, enclosureURL: nil, marginTexts: ["Hello."]
        )
        let off = ServerFeatureState.off(.switchedOff)
        let result = await client.makeLink(packet: Data([1]), preview: preview, linksState: off)
        XCTAssertEqual(result, .needsConsent, "the listener is asked first; an off switch is reported only after they agree")
    }
}
