import Foundation
import SessionKit
import XCTest

/// A Margin recorded while a friend's shared Margin plays, or just after, answers it (#473, owner 2026-10-25).
final class SharedMarginReplyMemoryTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_777_000_000)
    private var memory = SharedMarginReplyMemory()

    private func layer(_ id: String, label: String) -> ImportedCommentaryLayer {
        var layer = ImportedCommentaryLayer(
            id: id, itemId: "item", packageDigest: String(repeating: id.first ?? "a", count: 64), packageId: id,
            itemIdentity: SharedItemIdentity(itemType: .podcast, canonicalURL: "https://example.com/a", title: "A"),
            displayLabel: label, importedAt: t0
        )
        layer.isEnabled = true
        return layer
    }

    private func draft(_ id: String, from layer: ImportedCommentaryLayer) -> MarginReplyDraft {
        let margin = ImportedCommentaryInterjection(
            id: id, layerId: layer.id, packageScopedId: "\(id)-scoped", createdAt: t0,
            anchorEvidence: PortableAnchorEvidence(anchorType: .media), approvedTranscript: "Words \(id)",
            resolution: ImportedAnchorResolution(evidenceClass: .exactEdition, localMediaTimeMs: 1_000)
        )
        return MarginReplyDraft(parent: margin, in: layer)!
    }

    func testRecordingWhileTheSharedMarginPlaysAnswersIt() {
        let ana = draft("a1", from: layer("a", label: "Ana"))
        memory.began(ana, itemId: "item")
        XCTAssertEqual(memory.reply(forItem: "item", at: t0.addingTimeInterval(600)), ana, "still playing, however long it takes")
    }

    func testRecordingJustAfterItEndsAnswersIt() {
        let ana = draft("a1", from: layer("a", label: "Ana"))
        memory.began(ana, itemId: "item")
        memory.ended(at: t0.addingTimeInterval(30))
        XCTAssertEqual(memory.reply(forItem: "item", at: t0.addingTimeInterval(30)), ana, "the instant it ends")
        XCTAssertEqual(memory.reply(forItem: "item", at: t0.addingTimeInterval(30 + SharedMarginReplyMemory.window)), ana, "the last second counts")
    }

    /// The window's edges, in one table: seconds after the friend's Margin ended, and whether a new Margin answers it.
    func testTheWindowTable() {
        let ana = draft("a1", from: layer("a", label: "Ana"))
        let rows: [(after: TimeInterval, answers: Bool)] = [(0, true), (19.9, true), (20, true), (20.01, false), (21, false), (600, false)]
        memory.began(ana, itemId: "item")
        memory.ended(at: t0)
        for row in rows {
            XCTAssertEqual(memory.reply(forItem: "item", at: t0.addingTimeInterval(row.after)) == ana, row.answers, "\(row.after) s after it ended")
        }
        XCTAssertEqual(SharedMarginReplyMemory.window, 20, "the owner's 2026-10-25 default; change it on #473, not here")
        XCTAssertNil(SharedMarginReplyMemory().reply(forItem: "item", at: t0), "no friend's Margin heard: an ordinary Margin")
    }

    func testRecordingAfterTheWindowIsIndependent() {
        let ana = draft("a1", from: layer("a", label: "Ana"))
        memory.began(ana, itemId: "item")
        memory.ended(at: t0)
        XCTAssertNil(memory.reply(forItem: "item", at: t0.addingTimeInterval(SharedMarginReplyMemory.window + 0.5)))
    }

    func testTwoSharedMarginsInARowAnswerTheLatestOne() {
        let ana = draft("a1", from: layer("a", label: "Ana"))
        let ben = draft("b1", from: layer("b", label: "Ben"))
        memory.began(ana, itemId: "item")
        memory.ended(at: t0.addingTimeInterval(10))
        memory.began(ben, itemId: "item")
        XCTAssertEqual(memory.reply(forItem: "item", at: t0.addingTimeInterval(12)), ben, "Ben's is playing, though Ana's ended 2 s ago")
        memory.ended(at: t0.addingTimeInterval(20))
        XCTAssertEqual(memory.reply(forItem: "item", at: t0.addingTimeInterval(25)), ben)
        XCTAssertNil(memory.reply(forItem: "item", at: t0.addingTimeInterval(20 + SharedMarginReplyMemory.window + 1)),
                     "Ana's window ended long ago and Ben's has too: nothing is left to answer")
    }

    func testAnotherItemIsNeverAnAnswer() {
        memory.began(draft("a1", from: layer("a", label: "Ana")), itemId: "item")
        XCTAssertNil(memory.reply(forItem: "other", at: t0))
    }

    func testAnEndWithNothingHeardChangesNothing() {
        memory.ended(at: t0)
        XCTAssertNil(memory.reply(forItem: "item", at: t0))
    }

    func testASecondEndDoesNotExtendTheWindow() {
        memory.began(draft("a1", from: layer("a", label: "Ana")), itemId: "item")
        memory.ended(at: t0)
        memory.ended(at: t0.addingTimeInterval(15)) // a stop path that runs twice
        XCTAssertNil(memory.reply(forItem: "item", at: t0.addingTimeInterval(SharedMarginReplyMemory.window + 1)))
    }

    func testAClockStepBackwardsStillCountsAsJustAfter() {
        let ana = draft("a1", from: layer("a", label: "Ana"))
        memory.began(ana, itemId: "item")
        memory.ended(at: t0.addingTimeInterval(5))
        XCTAssertEqual(memory.reply(forItem: "item", at: t0), ana)
    }

    func testTheToggleSwitchesBetweenReplyAndIndependentWithoutLosingTheParent() {
        let ana = draft("a1", from: layer("a", label: "Ana"))
        var choice = MarginReplyChoice(suggested: ana)
        XCTAssertEqual(choice.effective, ana)
        XCTAssertTrue(choice.canToggle)
        choice.toggle()
        XCTAssertNil(choice.effective)
        XCTAssertTrue(choice.isIndependent)
        XCTAssertTrue(choice.canToggle, "the way back stays")
        choice.toggle()
        XCTAssertEqual(choice.effective, ana)
    }

    func testAMarginWithNothingToAnswerHasNothingToToggle() {
        var choice = MarginReplyChoice(suggested: nil)
        XCTAssertNil(choice.effective)
        XCTAssertFalse(choice.canToggle)
        choice.toggle()
        XCTAssertFalse(choice.isIndependent, "no state to flip, so a later suggestion isn't pre-dismissed")
    }

    func testTheWordsNameTheStateAndTheWayToSwitchIt() {
        let ana = draft("a1", from: layer("a", label: "Ana"))
        var choice = MarginReplyChoice(suggested: ana)
        XCTAssertEqual(choice.caption, ana.caption)
        XCTAssertEqual(choice.switchTitle, "Stop replying")
        choice.toggle()
        XCTAssertEqual(choice.caption, "Not a reply")
        XCTAssertEqual(choice.switchTitle, "Reply to Ana")
        XCTAssertNil(MarginReplyChoice().caption)
        XCTAssertNil(MarginReplyChoice().switchTitle)
    }

    /// #3890: the way back names "a friend" when the sender set no name, and no state ever shows the old words.
    func testAFriendWithNoNameIsNamedAFriendAfterStoppingToo() {
        var choice = MarginReplyChoice(suggested: draft("a1", from: layer("a", label: MarginLayerSynthesis.unnamedSenderLabel)))
        XCTAssertEqual(choice.caption, "Replying to a friend: \u{201C}Words a1\u{201D}")
        XCTAssertEqual(choice.switchTitle, "Stop replying")
        choice.toggle()
        XCTAssertEqual(choice.caption, "Not a reply")
        XCTAssertEqual(choice.switchTitle, "Reply to a friend")
        for state in 0..<2 {
            for text in [choice.caption, choice.switchTitle].compactMap({ $0 }) {
                for old in ["Someone", "independent", "Independent"] {
                    XCTAssertFalse(text.contains(old), "\(text) (state \(state)) still says \(old)")
                }
            }
            choice.toggle()
        }
    }

    /// #3792: the empty editor names the person the Margin answers, so the screen has one job; "Stop replying"
    /// flips it back at once, and a sender with no name is asked "What do you want to say back?", never the stand-in label.
    func testTheWritingPromptNamesWhoTheMarginAnswers() {
        var choice = MarginReplyChoice(suggested: draft("a1", from: layer("a", label: "Ana")))
        XCTAssertEqual(choice.writingPrompt, "What do you want to say to Ana?")
        choice.toggle()
        XCTAssertEqual(choice.writingPrompt, "What do you want to remember?", "independent: nobody is being answered")
        choice.toggle()
        XCTAssertEqual(choice.writingPrompt, "What do you want to say to Ana?")
        XCTAssertEqual(MarginReplyChoice().writingPrompt, "What do you want to remember?")
        XCTAssertEqual(MarginReplyChoice().writingPrompt, MarginReplyChoice.rememberPrompt)
    }

    func testTheWritingPromptNeverSaysTheStandInForANamelessSender() {
        for label in ["", "   ", SharedPacketArrival.unsignedSenderLabel, SharedPacketArrival.importedCollectionLabel, MarginLayerSynthesis.unnamedSenderLabel, "someone", " SOMEONE "] {
            let choice = MarginReplyChoice(suggested: draft("a1", from: layer("a", label: label)))
            XCTAssertEqual(choice.writingPrompt, "What do you want to say back?", "label: \(label)")
        }
        let padded = MarginReplyChoice(suggested: draft("a1", from: layer("a", label: "  Ana  ")))
        XCTAssertEqual(padded.writingPrompt, "What do you want to say to Ana?")
    }

    /// A conductor jump or the listener's own voice ends the window at once (#5238); without it a voice cut with no end
    /// call would stay "still sounding" for good.
    func testForgetEndsTheWindowAndAnUnendedVoiceStaysOpen() {
        let ana = draft("a1", from: layer("a", label: "Ana"))
        memory.began(ana, itemId: "item")
        XCTAssertEqual(memory.reply(forItem: "item", at: t0.addingTimeInterval(3_600)), ana, "no end call: open until one comes")
        memory.forget()
        XCTAssertNil(memory.reply(forItem: "item", at: t0))
        memory.began(ana, itemId: "item")
        memory.ended(at: t0)
        memory.forget()
        XCTAssertNil(memory.reply(forItem: "item", at: t0.addingTimeInterval(5)), "inside the 20 s, but forgotten")
    }
}
