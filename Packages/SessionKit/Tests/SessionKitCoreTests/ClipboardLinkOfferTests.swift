import XCTest
@testable import SessionKit

/// #1379: the Library offers a copied link once per copy, and never decides from the clipboard's text.
final class ClipboardLinkOfferTests: XCTestCase {
    func testNothingIsOfferedBeforeTheFirstCheck() {
        XCTAssertFalse(ClipboardLinkOffer().isOffered)
    }

    func testACopiedLinkIsOffered() {
        var offer = ClipboardLinkOffer()
        offer.observe(changeCount: 7, holdsProbableLink: true)
        XCTAssertTrue(offer.isOffered)
    }

    func testAClipboardWithoutALinkIsNeverOffered() {
        var offer = ClipboardLinkOffer()
        offer.observe(changeCount: 7, holdsProbableLink: false)
        XCTAssertFalse(offer.isOffered)
    }

    func testDismissingHidesTheOfferForThatCopyAcrossForegroundChecks() {
        var offer = ClipboardLinkOffer()
        offer.observe(changeCount: 7, holdsProbableLink: true)
        offer.markHandled()
        XCTAssertFalse(offer.isOffered)
        // Returning to the app checks again; nothing was copied since.
        offer.observe(changeCount: 7, holdsProbableLink: true)
        XCTAssertFalse(offer.isOffered)
    }

    func testANewCopyIsOfferedAfterADismissal() {
        var offer = ClipboardLinkOffer()
        offer.observe(changeCount: 7, holdsProbableLink: true)
        offer.markHandled()
        offer.observe(changeCount: 8, holdsProbableLink: true)
        XCTAssertTrue(offer.isOffered)
    }

    func testCopyingTheSameLinkAgainIsANewCopy() {
        var offer = ClipboardLinkOffer()
        offer.observe(changeCount: 7, holdsProbableLink: true)
        offer.markHandled()
        offer.observe(changeCount: 8, holdsProbableLink: true)
        XCTAssertTrue(offer.isOffered, "a new copy bumps the change count even when the link is the same")
    }

    func testCopyingTextAfterALinkHidesTheOffer() {
        var offer = ClipboardLinkOffer()
        offer.observe(changeCount: 7, holdsProbableLink: true)
        offer.observe(changeCount: 8, holdsProbableLink: false)
        XCTAssertFalse(offer.isOffered)
    }

    func testAHandledCountSurvivesARelaunch() {
        var offer = ClipboardLinkOffer(handledChangeCount: 7)
        offer.observe(changeCount: 7, holdsProbableLink: true)
        XCTAssertFalse(offer.isOffered)
        offer.observe(changeCount: 9, holdsProbableLink: true)
        XCTAssertTrue(offer.isOffered)
    }

    func testMarkingHandledBeforeAnyCheckChangesNothing() {
        var offer = ClipboardLinkOffer()
        offer.markHandled()
        offer.observe(changeCount: 1, holdsProbableLink: true)
        XCTAssertTrue(offer.isOffered)
    }

    // MARK: Likely-link signals (#2697)

    private func signals(url: Bool = true, hasURLs: Bool = true, strings: Bool = true, items: Int = 1) -> ClipboardLinkOffer.Signals {
        .init(probableWebURL: url, hasURLs: hasURLs, hasStrings: strings, itemCount: items)
    }

    func testSignalTable() {
        XCTAssertTrue(signals().looksLikeLink, "a copied URL item")
        XCTAssertTrue(signals(hasURLs: false).looksLikeLink, "a string such as 'Title https://...' from a share sheet")
        XCTAssertFalse(signals(url: false).looksLikeLink, "no probable web link")
        XCTAssertFalse(signals(items: 2).looksLikeLink, "several items")
        XCTAssertFalse(signals(items: 0).looksLikeLink, "empty clipboard")
        XCTAssertFalse(signals(hasURLs: false, strings: false).looksLikeLink, "an image or file")
    }

    func testTypeSignalTable() {
        func link(_ types: [String], strings: Bool = true) -> Bool {
            ClipboardLinkOffer.Signals(probableWebURL: true, hasURLs: types.contains("public.url"), hasStrings: strings,
                                       itemCount: 1, types: types).looksLikeLink
        }
        XCTAssertFalse(link(["public.utf8-plain-text", "public.html"]), "a long web selection")
        XCTAssertFalse(link(["public.utf8-plain-text", "public.rtf"]), "a Notes or Pages selection")
        XCTAssertFalse(link(["public.utf8-plain-text", "com.apple.webarchive"]))
        XCTAssertFalse(link(["public.utf8-plain-text", "com.apple.flat-rtfd"]))
        XCTAssertTrue(link(["public.url", "public.utf8-plain-text"]), "an address-bar copy")
        XCTAssertTrue(link(["public.url", "public.html", "public.utf8-plain-text"]), "a copied link that also carries HTML")
        XCTAssertTrue(link(["public.utf8-plain-text"]), "a plain 'Title https://...' string")
        XCTAssertTrue(link(["public.url"], strings: false))
    }

    func testObserveUsesTheSignals() {
        var offer = ClipboardLinkOffer()
        offer.observe(changeCount: 3, signals: signals(items: 2))
        XCTAssertFalse(offer.isOffered)
        offer.observe(changeCount: 4, signals: signals())
        XCTAssertTrue(offer.isOffered)
    }

    func testPasteResultTable() {
        let article = String(repeating: "A sentence about things. ", count: 200) + "Read more at https://example.com/post today."
        func link(_ address: String) -> ClipboardLinkOffer.PasteResult { .link(URL(string: address)!) }
        let cases: [(String?, ClipboardLinkOffer.PasteResult)] = [
            ("https://example.com/post", link("https://example.com/post")),
            ("  https://example.com/post\n", link("https://example.com/post")),
            ("Episode title https://example.com/ep/1", link("https://example.com/ep/1")),
            ("example.com/post", link("https://example.com/post")),
            ("Episode title\nhttps://example.com/ep/1", link("https://example.com/ep/1")),
            ("Check this out https://example.com/ep/1\n", link("https://example.com/ep/1")),
            (article, .notALink),
            ("a few words with no link", .notALink),
            ("https://a.com/x and https://b.com/y", .notALink),
            ("", .nothingPasted),
            ("  \n ", .nothingPasted),
            (nil, .nothingPasted),
            (String(repeating: "x", count: 100_000), .notALink),
            ("mailto:me@example.com", .notALink),
            ("ftp://example.com/file", .notALink),
        ]
        for (content, expected) in cases {
            XCTAssertEqual(ClipboardLinkOffer.pasteResult(for: content), expected, "\(String(describing: content?.prefix(40)))")
        }
    }

    /// A Paste tap must never end with nothing to show (#2835): a link, or a message.
    func testEveryPasteResultHasALinkOrAMessage() {
        for surface in [ClipboardLinkOffer.Surface.card, .bar] {
            for origin in [ClipboardLinkOffer.PasteOrigin.pasted, .typed] {
                for content in [nil, "", "words", "https://example.com/a", "ftp://x.com/y"] {
                    let result = ClipboardLinkOffer.pasteResult(for: content, surface: surface, origin: origin)
                    switch result {
                    case .link, .clubInvite, .text, .linkList, .maybeUnmarkedList, .aiRules: continue
                    case .nothingPasted, .notALink, .unusable, .assistantPrompt:
                        XCTAssertFalse(result.message(on: surface)?.isEmpty ?? true, "\(surface) \(origin) \(String(describing: content))")
                    }
                }
            }
        }
        XCTAssertNil(ClipboardLinkOffer.PasteResult.link(URL(string: "https://example.com")!).message)
    }

    /// #5876: one table behind the Library card and the Add sheet's bar. Every row runs on both surfaces; a row that
    /// routes wrong on either fails here. Copied text is refused on the card (links only, #1379) and added on the bar.
    func testCardAndBarDecisionTable() {
        typealias R = ClipboardLinkOffer.PasteResult
        func link(_ address: String) -> R { .link(URL(string: address)!) }
        let marked = #"{"schemaVersion":"\#(LinkListFile.schemaVersion)","entries":[{"url":"https://example.com/a"}]}"#
        let unmarked = #"{"entries":[{"url":"https://example.com/a"},{"url":"https://example.com/b"}]}"#
        let note = String(repeating: "n", count: 270) + " https://example.com/post"
        let text = "Paragraph one about birds.\n\nParagraph two about bees."
        let notALinkOnBar = R.notALink
        let doc = "https://docs.google.com/document/d/1AbCdEf/edit"
        let prompt = AssistantSetupPrompt.make(date: Date(timeIntervalSince1970: 1_800_000_000), notes: "", quickFolderName: nil)
        let rules = #"{"format":"\#(AIRulesReply.format)","rules":[]}"#
        let rows: [(name: String, content: String?, card: R, barPasted: R, barTyped: R)] = [
            ("article", "https://example.com/post", link("https://example.com/post"),
             link("https://example.com/post"), link("https://example.com/post")),
            ("episode", "https://podcasts.apple.com/us/podcast/x/id1?i=2", link("https://podcasts.apple.com/us/podcast/x/id1?i=2"),
             link("https://podcasts.apple.com/us/podcast/x/id1?i=2"), link("https://podcasts.apple.com/us/podcast/x/id1?i=2")),
            ("show feed", "https://feeds.example.com/show.rss", link("https://feeds.example.com/show.rss"),
             link("https://feeds.example.com/show.rss"), link("https://feeds.example.com/show.rss")),
            ("PDF", "https://example.com/paper.pdf", link("https://example.com/paper.pdf"),
             link("https://example.com/paper.pdf"), link("https://example.com/paper.pdf")),
            ("one link with a note", "Check this out https://example.com/post", link("https://example.com/post"),
             link("https://example.com/post"), link("https://example.com/post")),
            ("280-character note", note, link("https://example.com/post"),
             link("https://example.com/post"), link("https://example.com/post")),
            ("friend's share link", "https://spokenmargins.com/l/abc123#key", link("https://spokenmargins.com/l/abc123#key"),
             link("https://spokenmargins.com/l/abc123#key"), link("https://spokenmargins.com/l/abc123#key")),
            // A private doc's copy steps are the import's to show (#2998); the table only sees a link.
            ("Google Doc", doc, link(doc), link(doc), link(doc)),
            ("marked link list", marked, .linkList(marked), .linkList(marked), .linkList(marked)),
            ("AI rules reply", rules, .aiRules(rules), .aiRules(rules), .aiRules(rules)),
            ("the app's own prompt", prompt, .assistantPrompt, .assistantPrompt, .assistantPrompt),
            ("unmarked entries", unmarked, .maybeUnmarkedList(unmarked), .maybeUnmarkedList(unmarked), .maybeUnmarkedList(unmarked)),
            // A paragraph in the field was long-pressed in, not typed: it is added as copied text.
            ("text", text, .notALink, .text(title: "Paragraph one about birds.", body: text),
             .text(title: "Paragraph one about birds.", body: text)),
            ("typed words", "hello there", .notALink, .text(title: "hello there", body: "hello there"), notALinkOnBar),
            ("typed sentence at the length", String(repeating: "w", count: 120), .notALink,
             .text(title: String(repeating: "w", count: 120), body: String(repeating: "w", count: 120)), notALinkOnBar),
            ("mailto", "mailto:me@example.com", .notALink,
             .unusable(ClipboardIntakeUnusableReason.unsupportedLink(scheme: "mailto").message),
             .unusable(ClipboardIntakeUnusableReason.unsupportedLink(scheme: "mailto").message)),
            ("empty", "", .nothingPasted, .nothingPasted, .nothingPasted),
            ("nil", nil, .nothingPasted, .nothingPasted, .nothingPasted),
        ]
        for row in rows {
            XCTAssertEqual(ClipboardLinkOffer.pasteResult(for: row.content, surface: .card), row.card, "card: \(row.name)")
            XCTAssertEqual(ClipboardLinkOffer.pasteResult(for: row.content, surface: .bar, origin: .pasted), row.barPasted,
                           "bar pasted: \(row.name)")
            XCTAssertEqual(ClipboardLinkOffer.pasteResult(for: row.content, surface: .bar, origin: .typed), row.barTyped,
                           "bar typed: \(row.name)")
        }
        XCTAssertEqual(R.notALink.message(on: .bar), ClipboardLinkOffer.typedWordsMessage)
        XCTAssertEqual(R.notALink.message(on: .card), "That copy is text, not a link. Use + then Paste to add text.")
        XCTAssertEqual(R.nothingPasted.message(on: .bar), ClipboardIntakeUnusableReason.empty.message)
    }

    /// A book club invite is joined from either surface, never read as a web page (#1799).
    func testAClubInviteIsJoined() {
        let invite = ClubInvite.random().url()
        XCTAssertEqual(ClipboardLinkOffer.pasteResult(for: invite.absoluteString, surface: .card), .clubInvite(invite))
        XCTAssertEqual(ClipboardLinkOffer.pasteResult(for: invite.absoluteString, surface: .bar, origin: .typed), .clubInvite(invite))
    }

    /// A reply that names "entries" but holds no list is text the listener pasted: the bar adds it, the card refuses it.
    func testABarReplyWithNoListIsAddedAsText() {
        let prose = "We discussed the \"entries\" in the ledger at length, and nothing else."
        guard case .text = ClipboardLinkOffer.readReply(prose, surface: .bar) else {
            return XCTFail("\(ClipboardLinkOffer.readReply(prose, surface: .bar))")
        }
        guard case .refused = ClipboardLinkOffer.readReply(prose, surface: .card) else {
            return XCTFail("\(ClipboardLinkOffer.readReply(prose, surface: .card))")
        }
    }

    /// A large paste is classified as text without hanging (the app calls it detached, `long-source`).
    func testAOneMegabyteTextIsTextOnTheBar() {
        let big = String(repeating: "A long passage of copied words. ", count: 33_000)
        guard case .text = ClipboardLinkOffer.pasteResult(for: big, surface: .bar, origin: .pasted) else {
            return XCTFail("1 MB of text should be a text item on the bar")
        }
        XCTAssertEqual(ClipboardLinkOffer.pasteResult(for: big, surface: .card), .notALink)
    }

    // MARK: Busy (#4777, #5876)

    /// The card's import keeps the card up through a dismissal attempt, a clipboard change and the timer.
    func testABusyOfferSurvivesMarkHandledAChangeAndTheTimer() {
        var offer = ClipboardLinkOffer()
        offer.observe(changeCount: 7, holdsProbableLink: true)
        offer.beginBusy()
        offer.markHandled()
        XCTAssertTrue(offer.isOffered, "opening the Add sheet mid-import doesn't settle the card")
        offer.observe(changeCount: 8, holdsProbableLink: false)
        XCTAssertTrue(offer.isOffered, "a new copy doesn't hide the card mid-import")
        XCTAssertFalse(ClipboardLinkOffer.mayAutoDismiss(isAdding: offer.isBusy, isResolvingSourceLink: false, showsError: false))
        offer.endBusy()
        offer.markHandled()
        XCTAssertFalse(offer.isOffered, "with a result, the card settles that copy")
        XCTAssertEqual(offer.handledChangeCount, 8)
    }

    func testDisplayHost() {
        let cases: [(String, String)] = [
            ("https://www.example.com/post?x=1", "example.com"),
            ("https://WWW.Example.com/", "example.com"),
            ("https://open.substack.com/pub/a/p/b", "open.substack.com"),
            ("https://wwwx.example.com/", "wwwx.example.com"),
        ]
        for (address, expected) in cases {
            XCTAssertEqual(ClipboardLinkOffer.displayHost(of: URL(string: address)!), expected, address)
        }
    }

    // MARK: Auto-dismiss (#2696)

    func testTimeoutsArePinned() {
        XCTAssertEqual(ClipboardLinkOffer.autoDismissDelay, 6)
        XCTAssertEqual(ClipboardLinkOffer.autoDismissDelay(assistiveTechnologyRunning: false), 6, "others keep the 6 s")
    }

    /// #3720: with VoiceOver or Switch Control running, the card has no timer: finding Paste takes longer than any
    /// fixed wait, and a card that vanishes under a focused control leaves the listener nothing to activate.
    func testTheCardHasNoTimerWhileAssistiveTechnologyRuns() {
        XCTAssertNil(ClipboardLinkOffer.autoDismissDelay(assistiveTechnologyRunning: true))
    }

    func testNeverAutoDismissesWhileBusyOrShowingAnError() {
        XCTAssertTrue(ClipboardLinkOffer.mayAutoDismiss(isAdding: false, isResolvingSourceLink: false, showsError: false))
        XCTAssertFalse(ClipboardLinkOffer.mayAutoDismiss(isAdding: true, isResolvingSourceLink: false, showsError: false))
        XCTAssertFalse(ClipboardLinkOffer.mayAutoDismiss(isAdding: false, isResolvingSourceLink: true, showsError: false))
        XCTAssertFalse(ClipboardLinkOffer.mayAutoDismiss(isAdding: false, isResolvingSourceLink: false, showsError: true))
    }
}
