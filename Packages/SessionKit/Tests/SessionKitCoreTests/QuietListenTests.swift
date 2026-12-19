import XCTest
@testable import SessionKit

/// "Margins off for this listen" (#5689): per item, ends on its own, and every automatic path asks it.
final class QuietListenTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_790_000_000)
    private let day: TimeInterval = 24 * 60 * 60

    func testAQuietListenIsPerItem() {
        var quiet = QuietListen()
        quiet.start(itemId: "episode", at: start)
        XCTAssertTrue(quiet.isQuiet(itemId: "episode", now: start))
        XCTAssertFalse(quiet.allowsAutomaticMargin(itemId: "episode", now: start))
        XCTAssertFalse(quiet.isQuiet(itemId: "other", now: start), "never global")
        XCTAssertTrue(quiet.allowsAutomaticMargin(itemId: "other", now: start))
    }

    func testEveryEndClearsItAndSaysWhetherItWasQuiet() {
        for reason in QuietListen.EndReason.allCases {
            var quiet = QuietListen()
            quiet.start(itemId: "episode", at: start)
            XCTAssertTrue(quiet.end(itemId: "episode", reason: reason, now: start), "\(reason)")
            XCTAssertFalse(quiet.isQuiet(itemId: "episode", now: start), "\(reason)")
            XCTAssertFalse(quiet.end(itemId: "episode", reason: reason, now: start), "a second end changes nothing")
        }
    }

    /// Builder answer 1: off lasts across leaving and relaunching, and ends after 14 days untouched.
    func testItEndsByItselfAfterFourteenDays() {
        var quiet = QuietListen()
        quiet.start(itemId: "episode", at: start)
        XCTAssertTrue(quiet.isQuiet(itemId: "episode", now: start.addingTimeInterval(13 * day)))
        XCTAssertFalse(quiet.isQuiet(itemId: "episode", now: start.addingTimeInterval(14 * day)))
        XCTAssertTrue(quiet.allowsAutomaticMargin(itemId: "episode", now: start.addingTimeInterval(15 * day)))
        XCTAssertFalse(quiet.end(itemId: "episode", reason: .endReached, now: start.addingTimeInterval(15 * day)),
                       "an expired listen was already over")
        XCTAssertTrue(quiet.startedAt.isEmpty, "and its entry is tidied away")
    }

    func testStartingAgainRestartsTheFourteenDaysAndPrunesOldOnes() {
        var quiet = QuietListen()
        quiet.start(itemId: "old", at: start)
        quiet.start(itemId: "episode", at: start)
        quiet.start(itemId: "episode", at: start.addingTimeInterval(10 * day))
        quiet.start(itemId: "new", at: start.addingTimeInterval(15 * day))
        XCTAssertTrue(quiet.isQuiet(itemId: "episode", now: start.addingTimeInterval(20 * day)))
        XCTAssertNil(quiet.startedAt["old"])
    }

    /// Relaunch: what the app stores reads back the same. Anything else stored there reads as nothing.
    func testWhatIsStoredReadsBack() {
        var quiet = QuietListen()
        quiet.start(itemId: "episode", at: start)
        let reread = QuietListen(stored: quiet.stored as [String: Any])
        XCTAssertEqual(reread, quiet)
        XCTAssertTrue(reread.isQuiet(itemId: "episode", now: start))
        XCTAssertEqual(QuietListen(stored: nil), QuietListen())
        XCTAssertEqual(QuietListen(stored: ["a", "b"]), QuietListen())
        XCTAssertEqual(QuietListen(stored: ["episode": "soon", "": 1.0] as [String: Any]), QuietListen())
        XCTAssertEqual(QuietListen.defaultsKey, "marginsQuietItemIds")
    }

    func testTheEndOfTheItemIsTheEndOfTheListen() {
        XCTAssertTrue(QuietListen.reachedEnd(progressPercent: 100))
        XCTAssertFalse(QuietListen.reachedEnd(progressPercent: 99))
    }

    // MARK: The gate on a friend's Margins

    /// Done when 3 (#5689): playback crossing a friend's Margin while Margins are off offers nothing, so nothing plays,
    /// sounds a tone or shows a card. Without the gate the same tick offers the Margin.
    func testAMarginCrossedWhileQuietIsNotOffered() {
        var quiet = QuietListen()
        quiet.start(itemId: "item", at: start)
        var queue = SharedMarginOfferQueue()
        let all = [prompt("sam", media: 100)]
        XCTAssertNil(tick(quiet, &queue, all, from: 90, to: 200), "off for this listen: the Margin is not put to the listener")
        XCTAssertTrue(queue.announcedIDs.isEmpty, "nor counted as offered")
        XCTAssertTrue(queue.isEmpty)

        var on = QuietListen()
        var openQueue = SharedMarginOfferQueue()
        XCTAssertEqual(tick(on, &openQueue, all, from: 90, to: 200)?.id, "sam", "with Margins on, the same tick offers it")
        on.start(itemId: "other", at: start)
        var otherQueue = SharedMarginOfferQueue()
        XCTAssertEqual(tick(on, &otherQueue, all, from: 90, to: 200)?.id, "sam", "another item's quiet listen changes nothing here")
    }

    /// Turned back on mid-listen (the pill), the next Margin crossed is offered, and one crossed while off is still new
    /// when the listener seeks back over it.
    func testAfterTurningMarginsOnTheyAreOfferedAgain() {
        var quiet = QuietListen()
        quiet.start(itemId: "item", at: start)
        var queue = SharedMarginOfferQueue()
        let all = [prompt("first", media: 100), prompt("second", media: 1_000)]
        XCTAssertNil(tick(quiet, &queue, all, from: 90, to: 200))
        quiet.end(itemId: "item", reason: .pill, now: start)
        XCTAssertEqual(tick(quiet, &queue, all, from: 950, to: 1_050)?.id, "second")
        XCTAssertEqual(tick(quiet, &queue, all, from: 95, to: 105)?.id, "first")
    }

    /// Margins crossed together and still waiting when Margins go off are not offered when they come back on
    /// mid-episode, minutes later and far from them; a seek back over one offers it again.
    func testMarginsWaitingWhenMarginsGoOffAreNotOfferedWhenTheyComeBackOn() {
        var quiet = QuietListen()
        var queue = SharedMarginOfferQueue()
        let all = [prompt("first", media: 100), prompt("second", media: 110), prompt("later", media: 600_000)]
        XCTAssertEqual(tick(quiet, &queue, all, from: 90, to: 200)?.id, "first", "first's card is up; second waits")
        XCTAssertEqual(queue.waitingIDs, ["second"])

        quiet.start(itemId: "item", at: start)
        queue.clearWaiting() // what the app does as Margins go off
        XCTAssertNil(tick(quiet, &queue, all, from: 200, to: 300_000))
        quiet.end(itemId: "item", reason: .pill, now: start)

        XCTAssertNil(tick(quiet, &queue, all, from: 300_000, to: 300_500), "a Margin crossed minutes ago is not offered now")
        XCTAssertEqual(tick(quiet, &queue, all, from: 599_800, to: 600_200)?.id, "later")
        XCTAssertEqual(tick(quiet, &queue, all, from: 105, to: 115)?.id, "second", "never heard, so a seek back offers it")
        XCTAssertEqual(queue.announcedIDs, ["first", "second", "later"])
    }

    // MARK: The pill

    func testThePillShowsOffBeforeAnythingElse() {
        let skip = NextMarginSkip.next(playheadMs: 0, marginTimesMs: [60_000])
        let listen = secondListen()
        XCTAssertEqual(state(quiet: true, skip: skip, listen: listen), .off)
        XCTAssertEqual(state(quiet: true, skip: nil, timed: false, listen: nil, canStart: false), .off,
                       "even on a text item, or with no Margin that has a time")
    }

    func testThePillCountsDownWhileAMarginIsAhead() {
        let skip = NextMarginSkip.next(playheadMs: 0, marginTimesMs: [60_000])!
        XCTAssertEqual(state(quiet: false, skip: skip, listen: secondListen()), .next(skip))
    }

    func testThePillOffersTheSecondListenOnlyWhenNothingIsAhead() {
        let listen = secondListen()!
        XCTAssertEqual(state(quiet: false, skip: nil, listen: listen), .secondListen(listen), "past the last Margin")
        XCTAssertEqual(state(quiet: false, skip: nil, timed: false, end: true, listen: listen), .secondListen(listen),
                       "a text item at its end")
        XCTAssertEqual(state(quiet: false, skip: nil, timed: false, end: false, listen: listen), .hidden,
                       "a text item part way: its Margins have no times to be past")
        XCTAssertEqual(state(quiet: false, skip: nil, listen: listen, canStart: false), .hidden, "nothing can start")
        XCTAssertEqual(state(quiet: false, skip: nil, listen: nil), .hidden, "no Margins")
    }

    /// #5794 (Cole's phone, Odd Lots at 1:08:03): past his only Margin, at 42:56, the pill offered "Skip to your Margins"
    /// mid-episode. Margins already heard wait for the end; a friend's unheard ones still show past the last Margin.
    func testThePillKeepsMarginsAlreadyHeardForTheEnd() {
        typealias Listen = ItemListeningChoices.SecondListen
        let mine = Listen.make(
            unheardFriendMargins: [], ownMargins: [.own(audioDurationMs: 20_000, transcript: "")], heardFriendMargins: [])!
        let heard = Listen.make(
            unheardFriendMargins: [], ownMargins: [],
            heardFriendMargins: [.init(senderName: "Sam", audioDurationMs: 40_000, transcript: "")])!
        for listen in [mine, heard] {
            XCTAssertEqual(state(quiet: false, skip: nil, listen: listen), .hidden, "\(listen.whose) past the last Margin, mid-listen")
            XCTAssertEqual(state(quiet: false, skip: nil, end: true, listen: listen), .secondListen(listen), "\(listen.whose) at the end")
            XCTAssertEqual(state(quiet: false, skip: nil, timed: false, end: true, listen: listen), .secondListen(listen))
        }
        let unheard = secondListen()!
        XCTAssertEqual(state(quiet: false, skip: nil, listen: unheard), .secondListen(unheard), "unheard: past the last Margin")
    }

    // MARK: The arrival's third start

    func testTheThirdStartNamesTheSource() {
        XCTAssertEqual(MarginsArrivalPreview.quietStartLabel(noun: .episode), "Episode first, Margins later")
        XCTAssertEqual(MarginsArrivalPreview.quietStartLabel(noun: .article), "Article first, Margins later")
        XCTAssertEqual(MarginsArrivalPreview.quietStartLabel(noun: .pdf), "PDF first, Margins later")
        for other in [SourceNoun.book, .audiobook, .text, .transcript] {
            XCTAssertEqual(MarginsArrivalPreview.quietStartLabel(noun: other), "Episode first, Margins later", other.capitalized)
        }
    }

    func testVoiceOverSaysWhoseMarginsStayQuiet() {
        func row(_ id: String, _ name: String, _ hearing: MarginsControlCenter.Hearing = .unheard) -> MarginsControlCenter.Row {
            MarginsControlCenter.Row(
                reference: .imported(id), depth: 0, senderLabel: name, hearing: hearing, words: .coming, leadIn: nil,
                timeMs: 1_000, isStarred: false, note: nil)
        }
        XCTAssertEqual(
            MarginsArrivalPreview.quietStartAccessibilityLabel(noun: .episode, rows: [row("a", "Sam"), row("b", "Sam")]),
            "Episode first. Sam's Margins stay quiet for this listen.")
        XCTAssertEqual(
            MarginsArrivalPreview.quietStartAccessibilityLabel(noun: .article, rows: [row("a", "Sam"), row("b", "Priya")]),
            "Article first. The Margins stay quiet for this listen.")
        XCTAssertEqual(
            MarginsArrivalPreview.quietStartAccessibilityLabel(noun: .episode, rows: [row("a", "")]),
            "Episode first. The Margins stay quiet for this listen.", "a file that names nobody")
        XCTAssertEqual(
            MarginsArrivalPreview.quietStartAccessibilityLabel(noun: .episode, rows: [row("a", "Sam"), row("b", "Priya", .heard)]),
            "Episode first. Sam's Margins stay quiet for this listen.", "only the unheard count")
    }

    // #6157: at the end the pill becomes the share callout when there is something new to share, ahead of a second
    // listen; never before the end, never over a Margin ahead, and never in a quiet listen.
    func testAtTheEndThePillBecomesTheShareCallout() throws {
        let listen = try XCTUnwrap(secondListen())
        let share = NextMarginPillState.EndShare.replies(title: "Share replies with Shanti")
        func resolve(quiet: Bool = false, skip: NextMarginSkip? = nil, end: Bool, endShare: NextMarginPillState.EndShare?) -> NextMarginPillState {
            NextMarginPillState.resolve(isQuiet: quiet, nextSkip: skip, hasTimedMargins: true, reachedEnd: end,
                                        secondListen: listen, canStartSecondListen: true, endShare: endShare)
        }
        XCTAssertEqual(resolve(end: true, endShare: share), .share(share))
        XCTAssertEqual(resolve(end: true, endShare: .yourMargins), .share(.yourMargins))
        XCTAssertEqual(resolve(end: true, endShare: nil), .secondListen(listen), "nothing new: today's pill")
        XCTAssertEqual(resolve(end: false, endShare: share), .secondListen(listen), "only at the end")
        XCTAssertEqual(resolve(quiet: true, end: true, endShare: share), .off)
        let skip = try XCTUnwrap(NextMarginSkip.next(playheadMs: 0, marginTimesMs: [60_000]))
        XCTAssertEqual(resolve(skip: skip, end: true, endShare: share), .next(skip))
        XCTAssertEqual(NextMarginPillState.EndShare.yourMargins.title, "Share your Margins")
    }

    // #6490: at a friend's item's end, once nothing is left to share back and none of the friend's Margins is left
    // unheard, the pill offers "A good part next". Never before the reply offer, never ahead of the friend's unheard
    // Margins, never mid-item, never in a quiet listen, never over a Margin ahead, and never without tasters to offer.
    func testAtAFriendsItemsEndTheTasterComesLast() throws {
        let unheard = try XCTUnwrap(secondListen())
        let heard = try XCTUnwrap(ItemListeningChoices.SecondListen.make(
            unheardFriendMargins: [], ownMargins: [], heardFriendMargins: [.init(senderName: "Sam", audioDurationMs: 40_000, transcript: "")]))
        XCTAssertNotEqual(heard.whose, .unheardFriends)
        let share = NextMarginPillState.EndShare.replies(title: "Share replies with Sam")
        func resolve(
            quiet: Bool = false, skip: NextMarginSkip? = nil, end: Bool = true, listen: ItemListeningChoices.SecondListen?,
            endShare: NextMarginPillState.EndShare? = nil, taster: Bool = true
        ) -> NextMarginPillState {
            NextMarginPillState.resolve(isQuiet: quiet, nextSkip: skip, hasTimedMargins: true, reachedEnd: end,
                                        secondListen: listen, canStartSecondListen: listen != nil, endShare: endShare,
                                        offersTaster: taster)
        }
        XCTAssertEqual(resolve(listen: nil), .taster, "all heard, nothing to share: the taster")
        XCTAssertEqual(resolve(listen: heard), .taster, "going back over heard Margins gives way at a friend's item's end")
        XCTAssertEqual(resolve(listen: unheard), .secondListen(unheard), "the friend's unheard Margins first")
        XCTAssertEqual(resolve(listen: nil, endShare: share), .share(share), "the reply offer first")
        XCTAssertEqual(resolve(listen: nil, endShare: .yourMargins), .share(.yourMargins))
        XCTAssertEqual(resolve(end: false, listen: nil), .hidden, "only at the end")
        XCTAssertEqual(resolve(end: false, listen: unheard), .secondListen(unheard))
        XCTAssertEqual(resolve(quiet: true, listen: nil), .off)
        let skip = try XCTUnwrap(NextMarginSkip.next(playheadMs: 0, marginTimesMs: [60_000]))
        XCTAssertEqual(resolve(skip: skip, listen: nil), .next(skip))
        XCTAssertEqual(resolve(listen: nil, taster: false), .hidden, "no tasters: today's pill")
        XCTAssertEqual(resolve(listen: heard, taster: false), .secondListen(heard), "no tasters: today's pill")
    }

    // MARK: Helpers

    private func state(
        quiet: Bool, skip: NextMarginSkip?, timed: Bool = true, end: Bool = false,
        listen: ItemListeningChoices.SecondListen?, canStart: Bool = true
    ) -> NextMarginPillState {
        NextMarginPillState.resolve(
            isQuiet: quiet, nextSkip: skip, hasTimedMargins: timed, reachedEnd: end, secondListen: listen,
            canStartSecondListen: canStart)
    }

    private func secondListen() -> ItemListeningChoices.SecondListen? {
        ItemListeningChoices.SecondListen.make(
            unheardFriendMargins: [.init(senderName: "Sam", audioDurationMs: 40_000, transcript: "")],
            ownMargins: [], heardFriendMargins: [])
    }

    private func tick(
        _ quiet: QuietListen, _ queue: inout SharedMarginOfferQueue, _ all: [ImportedCommentaryPrompt], from: Int, to: Int
    ) -> ImportedCommentaryPrompt? {
        quiet.offer(&queue, now: start, previous: snapshot(from), current: snapshot(to), selectedItemID: "item",
                    canOffer: true, prompts: all)
    }

    private func prompt(_ id: String, media: Int) -> ImportedCommentaryPrompt {
        var layer = ImportedCommentaryLayer(id: "layer", itemId: "item", packageDigest: "digest", packageId: "package",
                                            itemIdentity: SharedItemIdentity(itemType: .podcast, title: "Episode"),
                                            importedAt: Date(timeIntervalSince1970: 0),
                                            sourceResolutionStatus: .resolved, isEnabled: true)
        layer.revealMode = .guided
        let record = ImportedCommentaryInterjection(
            id: id, layerId: layer.id, packageScopedId: "packet-\(id)", createdAt: Date(timeIntervalSince1970: 0),
            anchorEvidence: PortableAnchorEvidence(anchorType: .media), approvedTranscript: "Words",
            resolution: ImportedAnchorResolution(evidenceClass: .exactEdition, localMediaTimeMs: media))
        return ImportedCommentaryPrompt(layer: layer, interjection: record, index: 1, count: 1)
    }

    private func snapshot(_ media: Int) -> SessionSnapshot {
        var value = SessionSnapshot()
        value.itemId = "item"
        value.currentMediaTimeMs = media
        return value
    }
}
