import Foundation
import SessionKit
import XCTest

/// #6350: a Margin answers the shared Margin whose card is up, or the one just heard while the source has not reached
/// another shared Margin's place since. Two shared Margins a few seconds apart, as on the owner's phone (questions 5 and 6
/// of a synthetic sender's written Margins, 181 characters apart; the reply was recorded at 2179, just past the sixth).
final class SharedMarginReplyTieTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_777_000_000)

    private func layer(digest: String = String(repeating: "c", count: 64), type: SharedItemType = .text) -> ImportedCommentaryLayer {
        var layer = ImportedCommentaryLayer(
            id: "layer", itemId: "item", packageDigest: digest, packageId: "packet",
            itemIdentity: SharedItemIdentity(itemType: type, canonicalURL: "https://example.com/a", title: "A"),
            displayLabel: "Claude (synthetic)", importedAt: t0)
        layer.isEnabled = true
        return layer
    }

    private func textPrompt(_ id: String, at char: Int, in layer: ImportedCommentaryLayer? = nil, index: Int = 1) -> ImportedCommentaryPrompt {
        let layer = layer ?? self.layer()
        let margin = ImportedCommentaryInterjection(
            id: id, layerId: layer.id, packageScopedId: "\(id)-scoped", createdAt: t0,
            anchorEvidence: PortableAnchorEvidence(anchorType: .text), approvedTranscript: "Question \(id)",
            resolution: ImportedAnchorResolution(evidenceClass: .articleTextVerified, localStartChar: char, localEndChar: char + 10))
        return ImportedCommentaryPrompt(layer: layer, interjection: margin, index: index, count: 6)
    }

    private func mediaPrompt(_ id: String, at ms: Int) -> ImportedCommentaryPrompt {
        let layer = layer(type: .podcast)
        let margin = ImportedCommentaryInterjection(
            id: id, layerId: layer.id, packageScopedId: "\(id)-scoped", createdAt: t0,
            anchorEvidence: PortableAnchorEvidence(anchorType: .media), approvedTranscript: "Words \(id)",
            resolution: ImportedAnchorResolution(evidenceClass: .exactEdition, localMediaTimeMs: ms))
        return ImportedCommentaryPrompt(layer: layer, interjection: margin, index: 1, count: 2)
    }

    private func draft(_ prompt: ImportedCommentaryPrompt) -> MarginReplyDraft {
        MarginReplyDraft(parent: prompt.interjection, in: prompt.layer)!
    }

    private lazy var q5 = textPrompt("claude-decision-5", at: 1_986, index: 5)
    private lazy var q6 = textPrompt("claude-decision-6", at: 2_167, index: 6)

    private var memory = SharedMarginReplyMemory()

    /// Question 5 heard and ended a few seconds before.
    private func hearQ5() {
        memory.began(draft(q5), itemId: "item")
        memory.ended(at: t0)
    }

    /// The owner's case: question 5 was heard seconds ago, the source is past question 6, whose card is up.
    func testTheCardUpIsAnsweredNotTheMarginHeardBeforeIt() {
        hearQ5()
        memory.sourceReached([q6])
        XCTAssertEqual(SharedMarginReplyTie.reply(cardUp: q6, remembered: memory.reply(forItem: "item", at: t0.addingTimeInterval(1))), draft(q6))
        // Even before the memory hears of the crossing (the card came up on the tick that crossed it), the card wins.
        hearQ5()
        XCTAssertEqual(SharedMarginReplyTie.reply(cardUp: q6, remembered: memory.reply(forItem: "item", at: t0.addingTimeInterval(1))), draft(q6))
    }

    /// The same with no card up (the crossing landed in the half second before the tap, or the card went): once the source
    /// has reached question 6, the Margin answers neither. It is never tied to question 5.
    func testOnceTheSourceReachesTheNextSharedMarginTheHeardOneIsNotAnswered() {
        hearQ5()
        memory.sourceReached([q6])
        XCTAssertNil(memory.reply(forItem: "item", at: t0.addingTimeInterval(1)))
        XCTAssertNil(SharedMarginReplyTie.reply(cardUp: nil, remembered: memory.reply(forItem: "item", at: t0.addingTimeInterval(1))))
    }

    /// Before question 6, or crossing only question 5's own place again (the rejoin steps back over it), the window holds.
    func testBeforeTheNextSharedMarginTheHeardOneIsStillAnswered() {
        hearQ5()
        memory.sourceReached([])
        memory.sourceReached([q5])
        XCTAssertEqual(SharedMarginReplyTie.reply(cardUp: nil, remembered: memory.reply(forItem: "item", at: t0.addingTimeInterval(19))), draft(q5))
    }

    /// The listener played question 5 from a list while already past question 6 (no seek): the source reached nothing
    /// since, so a Margin started within the window still answers question 5.
    func testAMarginPassedBeforeTheHeardOneWasPlayedDoesNotEndTheWindow() {
        hearQ5()
        XCTAssertEqual(memory.reply(forItem: "item", at: t0.addingTimeInterval(5)), draft(q5))
    }

    /// A podcast: two Margins three seconds apart.
    func testTheSameRuleOnAPodcast() {
        let a = mediaPrompt("a", at: 60_000), b = mediaPrompt("b", at: 63_000)
        memory.began(draft(a), itemId: "item")
        memory.ended(at: t0)
        XCTAssertEqual(SharedMarginReplyTie.reply(cardUp: nil, remembered: memory.reply(forItem: "item", at: t0)), draft(a))
        memory.sourceReached([b])
        XCTAssertNil(memory.reply(forItem: "item", at: t0))
        XCTAssertEqual(SharedMarginReplyTie.reply(cardUp: b, remembered: memory.reply(forItem: "item", at: t0)), draft(b))
    }

    func testNothingHeardAndNoCardIsAnOrdinaryMargin() {
        XCTAssertNil(SharedMarginReplyTie.reply(cardUp: nil, remembered: nil))
    }

    /// A stop answers no one (#5475): its card up answers nothing, and reaching a stop doesn't end a friend's window.
    func testStopsAnswerNoOneAndDoNotEndTheWindow() {
        let stops = layer(digest: "ai-stops:" + String(repeating: "d", count: 40))
        let stop = textPrompt("stop", at: 2_100, in: stops)
        hearQ5()
        XCTAssertNil(SharedMarginReplyTie.reply(cardUp: stop, remembered: memory.reply(forItem: "item", at: t0)))
        memory.sourceReached([stop])
        XCTAssertEqual(memory.reply(forItem: "item", at: t0), draft(q5))
    }

    func testIsParentMatchesOnlyThatMargin() {
        XCTAssertTrue(SharedMarginReplyTie.isParent(draft(q5).link, of: q5))
        XCTAssertFalse(SharedMarginReplyTie.isParent(draft(q5).link, of: q6))
    }

    // MARK: The card a Margin holds while it is made (#6350)

    private var q6Parent: MarginPacketIdentity { draft(q6).link.parent }
    private let guided = SharedMarginPromptStyle.style(revealMode: .guided, arrival: .crossed)
    private let toneCard = SharedMarginPromptStyle.style(revealMode: nil, arrival: .crossed)
    private let jumpedTo = SharedMarginPromptStyle.style(revealMode: nil, arrival: .jumpedTo)

    /// Spoken or written, saved or cancelled: a Margin that answered the waiting card ends it, as Skip does.
    func testAHeldCardTheMarginAnsweredGoes() {
        let held = HeldMarginCard(marginId: q6.id, style: guided)
        XCTAssertEqual(held.settle(pendingMarginId: q6.id, answering: draft(q6).link, parent: q6Parent), .goes, "spoken or written reply to it")
    }

    /// The desk's run on #6768: a waiting guided card, Add a Margin, Write instead, Stop replying, Save. The written Margin
    /// answers nothing, so the card gets its own auto-play back and plays; it is never left untimed or dropped.
    func testAHeldCardTheMarginDidNotAnswerGetsItsOwnTimerBack() {
        XCTAssertEqual(HeldMarginCard(marginId: q6.id, style: guided).settle(pendingMarginId: q6.id, answering: nil, parent: q6Parent),
                       .resumes(guided), "Stop replying, spoken or written: a guided card plays")
        XCTAssertEqual(HeldMarginCard(marginId: q6.id, style: toneCard).settle(pendingMarginId: q6.id, answering: nil, parent: q6Parent),
                       .resumes(toneCard), "a tone card waits its 12 s again")
        XCTAssertEqual(HeldMarginCard(marginId: q6.id, style: jumpedTo).settle(pendingMarginId: q6.id, answering: nil, parent: q6Parent),
                       .resumes(jumpedTo), "a card the listener jumped to keeps waiting for a tap, with no timer")
        XCTAssertEqual(HeldMarginCard(marginId: q6.id, style: guided).settle(pendingMarginId: q6.id, answering: draft(q5).link, parent: q6Parent),
                       .resumes(guided), "an answer to another Margin leaves this card its turn")
    }

    func testAHeldCardThatIsNoLongerUpIsLeftAlone() {
        let held = HeldMarginCard(marginId: q6.id, style: guided)
        XCTAssertEqual(held.settle(pendingMarginId: nil, answering: draft(q6).link, parent: q6Parent), .nothing)
        XCTAssertEqual(held.settle(pendingMarginId: q5.id, answering: nil, parent: q6Parent), .nothing)
    }
}
