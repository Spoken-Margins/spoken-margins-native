import XCTest
@testable import SessionKit

/// The item screen's top while a friend's Margins wait (#3219): who, how many and how long, and what a Margin is.
final class FriendMarginsIntroTests: XCTestCase {
    private func spoken(_ seconds: Int, from name: String = "Cole") -> ItemListeningChoices.WaitingMargin {
        .init(senderName: name, audioDurationMs: seconds * 1_000, transcript: "")
    }

    private func written(words: Int, from name: String = "Cole") -> ItemListeningChoices.WaitingMargin {
        .init(senderName: name, audioDurationMs: nil, transcript: Array(repeating: "word", count: words).joined(separator: " "))
    }

    func testNoFriendMarginsShowsNothing() {
        XCTAssertNil(FriendMarginsIntro(playable: [], notPlayable: [], noun: .episode))
    }

    /// The Test Desk look of #5351 (#5400): a link with one written Margin on an article that isn't placed yet showed no
    /// intro, because the intro read only the Margins the review can play, and that list came back empty.
    func testAnUnplacedArticleMarginStillGetsAnIntro() throws {
        let now = Date(timeIntervalSince1970: 0)
        let layer = ImportedCommentaryLayer(
            id: "l1", itemId: "item", packageDigest: "d", packageId: "p",
            itemIdentity: SharedItemIdentity(itemType: .text, title: "Article"),
            displayLabel: "Ana", importedAt: now, sourceResolutionStatus: .resolved, isEnabled: true)
        let written = ImportedCommentaryInterjection(
            id: "w", layerId: "l1", packageScopedId: "w", createdAt: now,
            anchorEvidence: PortableAnchorEvidence(anchorType: .text), approvedTranscript: "A written Margin")
        let entries = SharedMarginReview.entries(layers: [layer], records: ["l1": [written]])
        XCTAssertTrue(entries.isEmpty, "the review can't play it")
        let unheard = FriendUnheardMargins.waiting(layers: [layer], records: ["l1": [written]])
        let intro = try XCTUnwrap(FriendMarginsIntro(entries: entries, unheard: unheard, noun: .article))
        XCTAssertEqual(intro.senderLine, "From Ana")
        XCTAssertEqual(intro.countLine, "1 Margin", "no length for a Margin that won't start")
        XCTAssertEqual(intro.notPlayableLine, "It can't play at its place. It's listed below.")
        XCTAssertEqual(intro.explanation, "A Margin is a note Ana left at a moment in this article.", "no promise it plays there")
        XCTAssertEqual(intro.playableCount, 0)
    }

    /// The owner's reviewed screen: two spoken and one written, about two minutes, the written-Margin explanation.
    func testColesThreeReadAsTheReviewedScreen() throws {
        let intro = try XCTUnwrap(FriendMarginsIntro(playable: [spoken(40), spoken(40), written(words: 100)], notPlayable: [], noun: .episode))
        XCTAssertEqual(intro.senderLine, "From Cole")
        XCTAssertEqual(intro.countLine, "3 Margins · about 2 min")
        XCTAssertEqual(
            intro.explanation,
            "A Margin is a note Cole left at a moment in this episode. You'll hear each one there."
        )
    }

    /// "Two versions" (owner, 2026-11-02): "voice note" only when every Margin is spoken.
    func testExplanationSaysVoiceNoteOnlyWhenEveryMarginIsSpoken() throws {
        let allSpoken = try XCTUnwrap(FriendMarginsIntro(playable: [spoken(30), spoken(30)], notPlayable: [], noun: .episode))
        XCTAssertEqual(allSpoken.explanation, "A Margin is a voice note Cole left at a moment in this episode.")
        let oneWritten = try XCTUnwrap(FriendMarginsIntro(playable: [written(words: 20)], notPlayable: [], noun: .episode))
        XCTAssertTrue(oneWritten.explanation?.hasPrefix("A Margin is a note Cole left") == true)
    }

    /// No single name: a phrase that is never wrong, in the sender line and the explanation alike.
    func testSenderWithoutOneNameIsAFriend() throws {
        for margins in [[spoken(30, from: "")], [spoken(30, from: "Cole"), spoken(30, from: "Sam")], [spoken(30, from: "  ")]] {
            let intro = try XCTUnwrap(FriendMarginsIntro(playable: margins, notPlayable: [], noun: .episode))
            XCTAssertEqual(intro.senderLine, "From a friend", "\(margins.map(\.senderName))")
            XCTAssertEqual(intro.explanation, "A Margin is a voice note your friend left at a moment in this episode.")
        }
        XCTAssertEqual(FriendMarginsIntro(playable: [spoken(30, from: " Zoë ")], notPlayable: [], noun: .episode)?.senderLine, "From Zoë")
    }

    func testCountLineIsSingularForOneAndNeverUnderAMinute() {
        XCTAssertEqual(FriendMarginsIntro(playable: [spoken(5)], notPlayable: [], noun: .episode)?.countLine, "1 Margin · about 1 min")
        XCTAssertEqual(
            FriendMarginsIntro(playable: Array(repeating: spoken(90), count: 4), notPlayable: [], noun: .episode)?.countLine,
            "4 Margins · about 6 min"
        )
    }

    // MARK: Replies coming back (#3889)

    private func reply(_ seconds: Int = 30, from name: String = "Sam", to parent: String = "mine-1") -> ItemListeningChoices.WaitingMargin {
        .init(senderName: name, audioDurationMs: seconds * 1_000, transcript: "", replyToYouParentId: parent)
    }

    private func writtenReply(words: Int = 20, from name: String = "Sam", to parent: String = "mine-1") -> ItemListeningChoices.WaitingMargin {
        .init(senderName: name, audioDurationMs: nil,
              transcript: Array(repeating: "word", count: words).joined(separator: " "), replyToYouParentId: parent)
    }

    /// The design's table (#3889), row by row: sender line, count line, and whether the explanation shows.
    func testRepliesReadAsRepliesToYourMargins() throws {
        let table: [(String, [ItemListeningChoices.WaitingMargin], String, String, Bool)] = [
            ("all replies", [reply(30), reply(30, to: "mine-2")], "Replies from Sam", "2 replies to your Margins · about 1 min", false),
            ("one reply", [reply(60)], "Replies from Sam", "1 reply to your Margin · about 1 min", false),
            ("two replies to one Margin", [reply(30), writtenReply(words: 50)], "Replies from Sam", "2 replies to your Margin · about 1 min", false),
            ("mixed", [reply(30), spoken(30, from: "Sam")], "From Sam", "1 reply and 1 new Margin · about 1 min", false),
            ("mixed, several new", [reply(30), spoken(30, from: "Sam"), spoken(30, from: "Sam")], "From Sam", "1 reply and 2 new Margins · about 2 min", false),
            ("mixed, several replies", [reply(30), reply(30, to: "mine-2"), spoken(30, from: "Sam")], "From Sam", "2 replies and 1 new Margin · about 2 min", false),
            ("replies, no name", [reply(30, from: ""), reply(30, from: "  ")], "Replies from a friend", "2 replies to your Margin · about 1 min", false),
            ("replies, several senders", [reply(30, from: "Sam"), reply(30, from: "Ana", to: "mine-2"), reply(30, from: "Sam", to: "mine-3")],
             "Replies from friends", "3 replies to your Margins · about 2 min", false),
            ("replies, one named and one unnamed sender", [reply(30, from: "Sam"), reply(30, from: "", to: "mine-2")],
             "Replies from friends", "2 replies to your Margins · about 1 min", false),
            ("mixed, several senders", [reply(30, from: "Sam"), spoken(30, from: "Ana"), spoken(30, from: "Ana")],
             "From friends", "1 reply and 2 new Margins · about 2 min", false),
            ("mixed, no name", [reply(30, from: ""), spoken(30, from: "")], "From a friend", "1 reply and 1 new Margin · about 1 min", false),
            ("no replies to you", [spoken(30, from: "Sam"), spoken(30, from: "Sam")], "From Sam", "2 Margins · about 1 min", true),
        ]
        for (name, margins, sender, count, explained) in table {
            let intro = try XCTUnwrap(FriendMarginsIntro(playable: margins, notPlayable: [], noun: .episode), name)
            XCTAssertEqual(intro.senderLine, sender, name)
            XCTAssertEqual(intro.countLine, count, name)
            XCTAssertEqual(intro.explanation != nil, explained, name)
        }
    }

    /// None of these words reach a sender, and a first-time friend's explanation never reaches a reply.
    func testRepliesNeverCarryTheFirstTimeFriendsWords() throws {
        for margins in [[reply()], [reply(), spoken(30, from: "Sam")], [writtenReply()], [reply(from: "")]] {
            let intro = try XCTUnwrap(FriendMarginsIntro(playable: margins, notPlayable: [], noun: .episode))
            let words = [intro.senderLine, intro.countLine, intro.explanation ?? ""].joined(separator: " ")
            XCTAssertNil(intro.explanation, words)
            XCTAssertFalse(words.contains("A Margin is"), words)
            XCTAssertFalse(words.contains("your friend"), words)
            XCTAssertTrue(intro.countLine.contains("repl"), words)
        }
    }

    /// A Margin that is not a reply to the listener's own (a reply to someone else's, or whose parent is not here)
    /// carries no parent id, so it reads as a new Margin and the first-time intro stays.
    func testAMarginThatDoesNotAnswerTheListenerIsNew() throws {
        let intro = try XCTUnwrap(FriendMarginsIntro(playable: [spoken(30, from: "Sam")], notPlayable: [], noun: .episode))
        XCTAssertEqual(intro.senderLine, "From Sam")
        XCTAssertEqual(intro.countLine, "1 Margin · about 1 min")
        XCTAssertNotNil(intro.explanation)
    }

    /// A stand-in label names nobody (#4125): one sender's stand-in reads "a friend", never "From Unsigned sender".
    /// Two different labels, stand-in or not, stay two senders, as before the stand-in rule.
    func testAStandInSenderLabelReadsAsAFriendAndTwoLabelsStayTwoSenders() throws {
        for label in ["Unsigned sender", "Imported collection", "Someone", "your friend"] {
            let intro = try XCTUnwrap(FriendMarginsIntro(playable: [spoken(30, from: label)], notPlayable: [], noun: .episode))
            XCTAssertEqual(intro.senderLine, "From a friend", label)
        }
        let two = try XCTUnwrap(FriendMarginsIntro(playable: [
            reply(30, from: "Someone"), reply(30, from: "", to: "mine-2"),
        ], notPlayable: [], noun: .episode))
        XCTAssertEqual(two.senderLine, "Replies from friends")
    }

    // MARK: Replies whose Margin is not on this phone (#4174)

    private func orphan(_ name: String = "Sam") -> ItemListeningChoices.WaitingMargin {
        .init(senderName: name, audioDurationMs: 30_000, transcript: "", replyToYouParentId: nil, parentMissing: true)
    }

    /// The design's two sentences, one and several; nothing when every parent resolves.
    func testRepliesToMarginsNotOnThisPhoneSayWhy() throws {
        let one = try XCTUnwrap(FriendMarginsIntro(playable: [orphan(), reply()], notPlayable: [], noun: .episode))
        XCTAssertEqual(one.missingParentLine, "1 answers a Margin that isn't on this phone. Replies don't carry the Margin they answer.")
        let two = try XCTUnwrap(FriendMarginsIntro(playable: [orphan(), orphan(), reply()], notPlayable: [], noun: .episode))
        XCTAssertEqual(two.missingParentLine, "2 answer Margins that aren't on this phone. Replies don't carry the Margins they answer.")
        let none = try XCTUnwrap(FriendMarginsIntro(playable: [reply(), spoken(30, from: "Sam")], notPlayable: [], noun: .episode))
        XCTAssertNil(none.missingParentLine)
    }

    /// An orphan reply still counts as a new Margin here (its parent is not the listener's own), so the count and the
    /// first-time explanation are unchanged; only the extra line is added.
    func testAnOrphanReplyKeepsTheCountAndAddsTheLine() throws {
        let intro = try XCTUnwrap(FriendMarginsIntro(playable: [orphan()], notPlayable: [], noun: .episode))
        XCTAssertEqual(intro.countLine, "1 Margin · about 1 min")
        XCTAssertNotNil(intro.explanation)
        XCTAssertNotNil(intro.missingParentLine)
    }

    // MARK: Margins that can't play (#5400)

    /// The Design's table: the count promises only what plays, a line names the rest, and "You'll hear each one there"
    /// goes when any can't play. The sender line and the missing-parent line read every waiting Margin.
    func testTheCountPromisesOnlyWhatPlaysAndALineNamesTheRest() throws {
        let senders: [(String, [String])] = [("named", ["Ana"]), ("unnamed", [""]), ("two senders", ["Ana", "Ben"]), ("a blank and a name", ["", "Ana"])]
        for playableCount in [0, 1, 3] {
            for notPlayableCount in [0, 1, 2] where playableCount + notPlayableCount > 0 {
                for (who, names) in senders {
                    for anyWritten in [false, true] {
                        let label = "P=\(playableCount) U=\(notPlayableCount) \(who) written=\(anyWritten)"
                        // Senders take turns across both lists, so a sender can be in either.
                        let all = (0..<(playableCount + notPlayableCount)).map { index -> ItemListeningChoices.WaitingMargin in
                            let name = names[index % names.count]
                            return anyWritten && index == playableCount + notPlayableCount - 1 ? written(words: 75, from: name) : spoken(30, from: name)
                        }
                        let playable = Array(all.prefix(playableCount)), notPlayable = Array(all.dropFirst(playableCount))
                        let intro = try XCTUnwrap(FriendMarginsIntro(playable: playable, notPlayable: notPlayable, noun: .article), label)
                        let asIfAllPlayed = try XCTUnwrap(FriendMarginsIntro(playable: all, notPlayable: [], noun: .article), label)

                        XCTAssertEqual(intro.senderLine, asIfAllPlayed.senderLine, label)
                        XCTAssertEqual(intro.playableCount, playableCount, label)
                        let countWords = { (n: Int) in "\(n) Margin\(n == 1 ? "" : "s")" }
                        switch playableCount {
                        case 0: XCTAssertEqual(intro.countLine, countWords(notPlayableCount), "\(label): no length")
                        case 1: XCTAssertEqual(intro.countLine, "1 Margin · about 1 min", label)
                        default: XCTAssertEqual(intro.countLine, "3 Margins · about 2 min", label)
                        }
                        let expectedLine: String? = switch (playableCount, notPlayableCount) {
                        case (_, 0): nil
                        case (0, 1): "It can't play at its place. It's listed below."
                        case (0, _): "They can't play at their places. They're listed below."
                        case (_, 1): "1 more can't play at its place. It's listed below."
                        default: "\(notPlayableCount) more can't play at their places. They're listed below."
                        }
                        XCTAssertEqual(intro.notPlayableLine, expectedLine, label)

                        // Spelled out: one usable name across every Margin, else "your friend". One Margin from "two senders"
                        // carries only Ana's name.
                        let total = playableCount + notPlayableCount
                        let friend = who == "named" || (who == "two senders" && total == 1) ? "Ana" : "your friend"
                        XCTAssertEqual(intro.explanation, anyWritten
                            ? "A Margin is a note \(friend) left at a moment in this article." + (notPlayableCount == 0 ? " You'll hear each one there." : "")
                            : "A Margin is a voice note \(friend) left at a moment in this article.", label)
                    }
                }
            }
        }
    }

    /// Replies that can't play: the reply words, the line, and still no explanation (J12 step 7).
    func testRepliesThatCanNotPlayKeepTheReplyWords() throws {
        let none = try XCTUnwrap(FriendMarginsIntro(playable: [], notPlayable: [reply(30), reply(30, to: "mine-2")], noun: .article))
        XCTAssertEqual(none.senderLine, "Replies from Sam")
        XCTAssertEqual(none.countLine, "2 replies to your Margins")
        XCTAssertEqual(none.notPlayableLine, "They can't play at their places. They're listed below.")
        XCTAssertNil(none.explanation)

        let some = try XCTUnwrap(FriendMarginsIntro(playable: [reply(30)], notPlayable: [orphan()], noun: .article))
        XCTAssertEqual(some.senderLine, "From Sam", "one reply and one new Margin")
        XCTAssertEqual(some.countLine, "1 reply to your Margin · about 1 min", "only the one that plays is counted")
        XCTAssertEqual(some.notPlayableLine, "1 more can't play at its place. It's listed below.")
        XCTAssertNotNil(some.missingParentLine, "the missing parent is said whichever list it's in")
        XCTAssertNil(some.explanation)

        let oneReply = try XCTUnwrap(FriendMarginsIntro(playable: [], notPlayable: [reply(30)], noun: .article))
        XCTAssertEqual(oneReply.senderLine, "Replies from Sam")
        XCTAssertEqual(oneReply.countLine, "1 reply to your Margin")
        XCTAssertEqual(oneReply.notPlayableLine, "It can't play at its place. It's listed below.")

        let mixed = try XCTUnwrap(FriendMarginsIntro(playable: [], notPlayable: [reply(30), spoken(30, from: "Sam")], noun: .article))
        XCTAssertEqual(mixed.senderLine, "From Sam")
        XCTAssertEqual(mixed.countLine, "1 reply and 1 new Margin", "no length")
        XCTAssertNil(mixed.explanation)

        let orphaned = try XCTUnwrap(FriendMarginsIntro(playable: [], notPlayable: [orphan()], noun: .article))
        XCTAssertEqual(orphaned.missingParentLine, "1 answers a Margin that isn't on this phone. Replies don't carry the Margin they answer.")
        XCTAssertEqual(orphaned.countLine, "1 Margin")
    }

    /// The explanation names the open item the way every screen does (#3597).
    func testTheExplanationNamesTheItem() throws {
        for (noun, word) in [(SourceNoun.episode, "episode"), (.article, "article"), (.pdf, "PDF"), (.text, "text")] {
            let spokenIntro = try XCTUnwrap(FriendMarginsIntro(playable: [spoken(30, from: "Ana")], notPlayable: [], noun: noun))
            XCTAssertEqual(spokenIntro.explanation, "A Margin is a voice note Ana left at a moment in this \(word).")
            let writtenIntro = try XCTUnwrap(FriendMarginsIntro(playable: [written(words: 20, from: "Ana")], notPlayable: [], noun: noun))
            XCTAssertEqual(writtenIntro.explanation, "A Margin is a note Ana left at a moment in this \(word). You'll hear each one there.")
        }
    }
}
