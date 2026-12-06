import Foundation
import XCTest
@testable import SessionKit

/// The item screen's start controls (#3219): two fixed choices when a friend's Margins wait, today's single button
/// otherwise.
final class ItemListeningChoicesTests: XCTestCase {
    private func spoken(_ seconds: Int, from name: String = "Cole") -> ItemListeningChoices.WaitingMargin {
        .init(senderName: name, audioDurationMs: seconds * 1_000, transcript: "")
    }

    private func written(words: Int, from name: String = "Cole") -> ItemListeningChoices.WaitingMargin {
        .init(senderName: name, audioDurationMs: nil, transcript: Array(repeating: "word", count: words).joined(separator: " "))
    }

    private func choices(
        _ margins: [ItemListeningChoices.WaitingMargin],
        behind: [ItemListeningChoices.WaitingMargin] = [], atEnd: Bool = false,
        finished: Bool = false, continuing: Bool = false, preparing: Bool = false
    ) -> ItemListeningChoices {
        ItemListeningChoices(
            unheardFriendMargins: margins, marginsBehindPlace: behind, placeIsAtEnd: atEnd,
            hasFinishedSession: finished, hasContinuationSession: continuing, isPreparingAudio: preparing
        )
    }

    /// Three Margins of about 40 s each plus three 20 s lead-ins: the owner's reviewed screen, "· 3 min".
    private var colesThree: [ItemListeningChoices.WaitingMargin] { [spoken(40), spoken(40), written(words: 100)] }

    /// Every state the plain button knew, with a friend's Margins waiting: the words never change, so a listener who
    /// has already heard the episode (or started it, or is waiting for its audio) still sees the same two choices.
    func testFriendMarginsGiveTheSameTwoChoicesInEveryItemState() {
        for finished in [false, true] {
            for continuing in [false, true] {
                for preparing in [false, true] {
                    let result = choices(colesThree, finished: finished, continuing: continuing, preparing: preparing)
                    let state = "finished \(finished), continuing \(continuing), preparing \(preparing)"
                    XCTAssertEqual(result.primaryTitle, "Play", state)
                    XCTAssertEqual(result.marginsOnlyTitle, "Skip to Cole's Margins · 3 min", state)
                }
            }
        }
    }

    func testVoiceOverHearsWhoseHowManyAndHowLong() {
        XCTAssertEqual(
            choices(colesThree).marginsOnlyAccessibilityLabel,
            "Skip to Cole's Margins, 3 new Margins, about 3 minutes"
        )
        XCTAssertEqual(
            choices([spoken(10)]).marginsOnlyAccessibilityLabel,
            "Skip to Cole's Margins, 1 new Margin, about 1 minute"
        )
    }

    /// The name only when it is one named friend; otherwise a phrase that is never wrong.
    func testWhoseMarginsNamesOneFriendOnly() {
        let table: [([ItemListeningChoices.WaitingMargin], String)] = [
            ([spoken(30, from: "Cole")], "Cole's Margins"),
            ([spoken(30, from: "  Cole \n")], "Cole's Margins"),
            ([spoken(30, from: "Cole"), spoken(30, from: "Cole")], "Cole's Margins"),
            ([spoken(30, from: "Cole"), spoken(30, from: "Sam")], "the Margins"),
            ([spoken(30, from: "")], "the Margins"),
            ([spoken(30, from: "   ")], "the Margins"),
            ([spoken(30, from: "Cole"), spoken(30, from: "")], "the Margins"),
            ([spoken(30, from: "Zoë")], "Zoë's Margins"),
        ]
        for (margins, expected) in table {
            XCTAssertEqual(ItemListeningChoices.whoseMargins(margins), expected, "\(margins.map(\.senderName))")
        }
    }

    /// Each Margin counts its 20 s lead-in; written ones are timed at the voice's pace; never under a minute.
    func testMarginsOnlyMinutes() {
        XCTAssertEqual(ItemListeningChoices.marginsOnlyMinutes([spoken(1)]), 1, "a short Margin still says 1 min")
        XCTAssertEqual(ItemListeningChoices.marginsOnlyMinutes([spoken(40), spoken(40), spoken(40)]), 3)
        XCTAssertEqual(ItemListeningChoices.marginsOnlyMinutes([written(words: 150)]), 1, "60 s read + 20 s lead-in")
        XCTAssertEqual(ItemListeningChoices.marginsOnlyMinutes([written(words: 0)]), 1)
        XCTAssertEqual(ItemListeningChoices.marginsOnlyMinutes(Array(repeating: spoken(100), count: 10)), 20)
        XCTAssertEqual(
            ItemListeningChoices.marginsOnlyMinutes([.init(senderName: "Cole", audioDurationMs: -5_000, transcript: "")]), 1,
            "a bad negative duration doesn't shorten the total"
        )
    }

    /// Items without a friend's Margins look as they did: one button, today's words, no second choice.
    func testNoFriendMarginsKeepTheSingleButtonAndItsWords() {
        XCTAssertEqual(choices([]).primaryTitle, "Start listening")
        XCTAssertEqual(choices([], continuing: true).primaryTitle, "Continue")
        XCTAssertEqual(choices([], finished: true, continuing: true).primaryTitle, "Replay")
        XCTAssertEqual(choices([], continuing: true, preparing: true).primaryTitle, "Listen now")
        XCTAssertEqual(choices([], finished: true, continuing: true, preparing: true).primaryTitle, "Listen now")
        for continuing in [false, true] {
            let result = choices([], continuing: continuing)
            XCTAssertNil(result.marginsOnlyTitle)
            XCTAssertNil(result.marginsOnlyAccessibilityLabel)
        }
    }

    // MARK: Replies coming back (#3889)

    private func reply(_ seconds: Int = 30, from name: String = "Sam", to parent: String = "mine-1") -> ItemListeningChoices.WaitingMargin {
        .init(senderName: name, audioDurationMs: seconds * 1_000, transcript: "", replyToYouParentId: parent)
    }

    /// The design's table (#3889): the Skip choice's title and what VoiceOver reads, row by row.
    func testSkipNamesRepliesWhenEveryWaitingMarginIsOne() {
        let table: [(String, [ItemListeningChoices.WaitingMargin], String, String)] = [
            ("all replies", [reply(30), reply(30, to: "mine-2")],
             "Skip to Sam's replies · 2 min", "Skip to Sam's replies, 2 replies to your Margins, about 2 minutes"),
            ("one reply", [reply(30)],
             "Skip to Sam's reply · 1 min", "Skip to Sam's reply, 1 reply to your Margin, about 1 minute"),
            ("two replies to one Margin", [reply(30), reply(30)],
             "Skip to Sam's replies · 2 min", "Skip to Sam's replies, 2 replies to your Margin, about 2 minutes"),
            ("replies, no name", [reply(30, from: ""), reply(30, from: "", to: "mine-2")],
             "Skip to the replies · 2 min", "Skip to the replies, 2 replies to your Margins, about 2 minutes"),
            ("one reply, no name", [reply(30, from: "")],
             "Skip to the reply · 1 min", "Skip to the reply, 1 reply to your Margin, about 1 minute"),
            ("replies, several senders", [reply(30, from: "Sam"), reply(30, from: "Ana", to: "mine-2")],
             "Skip to the replies · 2 min", "Skip to the replies, 2 replies to your Margins, about 2 minutes"),
            ("mixed", [reply(30), spoken(30, from: "Sam")],
             "Skip to Sam's Margins · 2 min", "Skip to Sam's Margins, 1 reply and 1 new Margin, about 2 minutes"),
            ("mixed, no name", [reply(30, from: ""), spoken(30, from: "")],
             "Skip to the Margins · 2 min", "Skip to the Margins, 1 reply and 1 new Margin, about 2 minutes"),
            ("mixed, several senders", [reply(30, from: "Sam"), spoken(30, from: "Ana"), spoken(30, from: "Ana")],
             "Skip to the Margins · 3 min", "Skip to the Margins, 1 reply and 2 new Margins, about 3 minutes"),
            ("no replies to you", [spoken(30, from: "Sam"), spoken(30, from: "Sam")],
             "Skip to Sam's Margins · 2 min", "Skip to Sam's Margins, 2 new Margins, about 2 minutes"),
        ]
        for (name, margins, title, label) in table {
            let result = choices(margins)
            XCTAssertEqual(result.primaryTitle, "Play", name)
            XCTAssertEqual(result.marginsOnlyTitle, title, name)
            XCTAssertEqual(result.marginsOnlyAccessibilityLabel, label, name)
        }
    }

    /// The minutes are today's computation over the waiting Margins; a reply adds no time for its parent.
    func testSkipMinutesDoNotChangeForReplies() {
        let replies = [reply(100), reply(100, to: "mine-2")]
        let plain = [spoken(100, from: "Sam"), spoken(100, from: "Sam")]
        XCTAssertEqual(ItemListeningChoices.marginsOnlyMinutes(replies), ItemListeningChoices.marginsOnlyMinutes(plain))
    }

    func testAReplyIsOneWhoseParentIsTheListenersOwn() {
        XCTAssertTrue(reply().isReplyToYou)
        XCTAssertFalse(spoken(30).isReplyToYou)
    }

    /// The one rule (#3889): only a parent that is the listener's own Margin makes a reply to them. A reply to another
    /// friend's Margin, or whose parent isn't in this Library, is a new Margin on this screen.
    func testOnlyAParentThatIsTheListenersOwnCountsAsAReplyToThem() {
        let table: [(SharedMarginReview.ReplyContext.Parent, String?)] = [
            (.yours(interjectionId: "mine-1", mediaTimeMs: 105_000), "mine-1"),
            (.yours(interjectionId: "mine-2", mediaTimeMs: nil), "mine-2"),
            (.shared(marginId: "layer::m1", label: "Ana", mediaTimeMs: 105_000), nil),
            (.missing, nil),
        ]
        for (parent, expected) in table {
            XCTAssertEqual(SharedMarginReview.ReplyContext(parent: parent).yoursParentId, expected, "\(parent)")
        }
    }

    // MARK: Margins behind the saved place (#4125)

    /// The design's states A to D (#4125), one row each: the words, what VoiceOver reads, and what each button does.
    /// Row C and D fail on `main`, where a friend's Margin behind the place still gave "Play" and "Skip to …".
    func testTheFourStatesOfTheItemScreensButtons() {
        let one = [spoken(40, from: "Sam")]
        struct Row {
            let name: String
            let result: ItemListeningChoices
            let primary: String
            let primaryAction: ItemListeningChoices.Action
            let secondary: String?
            let secondaryAction: ItemListeningChoices.Action?
        }
        let rows = [
            Row(name: "A: no friend Margins", result: choices([], continuing: true), primary: "Continue", primaryAction: .play,
                secondary: nil, secondaryAction: nil),
            Row(name: "B: waiting, none behind the place", result: choices(one, continuing: true), primary: "Play", primaryAction: .play,
                secondary: "Skip to Sam's Margins · 1 min", secondaryAction: .reviewNewMargins(thenContinue: false)),
            Row(name: "C: behind a place short of the end", result: choices(one, behind: one, continuing: true),
                primary: "Hear Sam's Margins first · 1 min", primaryAction: .reviewNewMargins(thenContinue: true),
                secondary: "Listen without them", secondaryAction: .continueWithout),
            Row(name: "D: behind a place at the end", result: choices(one, behind: one, atEnd: true, continuing: true),
                primary: "Hear Sam's Margins first · 1 min", primaryAction: .reviewNewMargins(thenContinue: true),
                secondary: "Play from the start", secondaryAction: .startFromBeginning),
        ]
        for row in rows {
            XCTAssertEqual(row.result.primaryTitle, row.primary, row.name)
            XCTAssertEqual(row.result.primaryAction, row.primaryAction, row.name)
            XCTAssertEqual(row.result.secondaryTitle, row.secondary, row.name)
            XCTAssertEqual(row.result.secondaryAction, row.secondaryAction, row.name)
        }
    }

    /// Behind the place, every other item state gives the same two buttons: they describe what plays, not whether the
    /// audio is ready or the episode was once finished (a finished one has nothing behind it, so never gets here).
    func testBehindThePlaceIsTheSameInEveryOtherItemState() {
        let one = [spoken(40, from: "Sam")]
        for continuing in [false, true] {
            for preparing in [false, true] {
                let result = choices(one, behind: one, continuing: continuing, preparing: preparing)
                XCTAssertEqual(result.primaryTitle, "Hear Sam's Margins first · 1 min")
                XCTAssertEqual(result.secondaryTitle, "Listen without them")
            }
        }
    }

    /// The words and minutes are counted over the Margins the first button plays, not every waiting Margin.
    func testTheFirstButtonCountsOnlyTheMarginsBehindThePlace() {
        let behind = [spoken(40, from: "Sam")]
        let ahead = [spoken(40, from: "Sam"), spoken(40, from: "Sam"), spoken(40, from: "Sam")]
        let result = choices(behind + ahead, behind: behind)
        XCTAssertEqual(result.primaryTitle, "Hear Sam's Margins first · 1 min")
        XCTAssertEqual(
            result.primaryAccessibilityLabel,
            "Hear Sam's Margins first, 1 new Margin, about 1 minute, then carry on from where you were.")
    }

    /// The design's words rule: replies only, mixed, several senders, no name, and the stand-in names.
    func testTheFirstButtonNamesWhoseAndWhatLikeTheSkipChoice() {
        let table: [(String, [ItemListeningChoices.WaitingMargin], String, String)] = [
            ("one named sender", [spoken(30, from: "Sam")],
             "Hear Sam's Margins first · 1 min",
             "Hear Sam's Margins first, 1 new Margin, about 1 minute, then carry on from where you were."),
            ("replies only", [reply(30), reply(30, to: "mine-2")],
             "Hear Sam's replies first · 2 min",
             "Hear Sam's replies first, 2 replies to your Margins, about 2 minutes, then carry on from where you were."),
            ("one reply", [reply(30)],
             "Hear Sam's reply first · 1 min",
             "Hear Sam's reply first, 1 reply to your Margin, about 1 minute, then carry on from where you were."),
            ("mixed replies and Margins", [reply(30), spoken(30, from: "Sam")],
             "Hear Sam's Margins first · 2 min",
             "Hear Sam's Margins first, 1 reply and 1 new Margin, about 2 minutes, then carry on from where you were."),
            ("several senders", [spoken(30, from: "Sam"), spoken(30, from: "Ana")],
             "Hear the Margins first · 2 min",
             "Hear the Margins first, 2 new Margins, about 2 minutes, then carry on from where you were."),
            ("several senders, replies", [reply(30, from: "Sam"), reply(30, from: "Ana", to: "mine-2")],
             "Hear the replies first · 2 min",
             "Hear the replies first, 2 replies to your Margins, about 2 minutes, then carry on from where you were."),
            ("no name", [spoken(30, from: "")],
             "Hear the Margins first · 1 min",
             "Hear the Margins first, 1 new Margin, about 1 minute, then carry on from where you were."),
        ]
        for (name, margins, title, label) in table {
            let result = choices(margins, behind: margins)
            XCTAssertEqual(result.primaryTitle, title, name)
            XCTAssertEqual(result.primaryAccessibilityLabel, label, name)
        }
    }

    func testVoiceOverTellsTheSecondChoiceWhatItDoesToTheMargins() {
        let sam = [spoken(30, from: "Sam")]
        XCTAssertEqual(choices(sam, behind: sam).secondaryAccessibilityLabel, "Listen without them. Sam's Margins stay new.")
        XCTAssertEqual(
            choices([spoken(30, from: "Sam"), spoken(30, from: "Ana")], behind: [spoken(30, from: "Sam"), spoken(30, from: "Ana")])
                .secondaryAccessibilityLabel,
            "Listen without them. The Margins stay new.")
        XCTAssertEqual(choices(sam, behind: sam, atEnd: true).secondaryAccessibilityLabel, "Play from the start")
    }

    /// Only "Skip to …" is a margins-only choice; the old accessors are nil for the new states so a screen still
    /// reading them never shows "Listen without them" as a skip.
    func testTheMarginsOnlyAccessorsAreOnlyForTheSkipChoice() {
        let sam = [spoken(30, from: "Sam")]
        XCTAssertNotNil(choices(sam).marginsOnlyTitle)
        XCTAssertNil(choices(sam, behind: sam).marginsOnlyTitle)
        XCTAssertNil(choices(sam, behind: sam).marginsOnlyAccessibilityLabel)
        XCTAssertNil(choices(sam, behind: sam, atEnd: true).marginsOnlyTitle)
    }

    /// The same class as the Skip words: a sender's label that is a stand-in names nobody, whatever its case.
    func testAStandInSenderLabelNamesNobody() {
        for label in ["Unsigned sender", "unsigned  SENDER", "Imported collection", "Someone", "someone", "Your friend", "  ", ""] {
            XCTAssertEqual(ItemListeningChoices.whoseMargins([spoken(30, from: label)]), "the Margins", "\(label.debugDescription)")
            XCTAssertEqual(choices([spoken(30, from: label)]).marginsOnlyTitle, "Skip to the Margins · 1 min", "\(label.debugDescription)")
        }
        XCTAssertEqual(
            ItemListeningChoices.whoseMargins([spoken(30, from: "Someone"), spoken(30, from: "Unsigned sender")]), "the Margins",
            "two different stand-ins are still nobody")
        XCTAssertEqual(
            ItemListeningChoices.whoseMargins([spoken(30, from: "Sam"), spoken(30, from: "Someone")]), "the Margins",
            "a name beside a stand-in is two senders")
        XCTAssertEqual(ItemListeningChoices.whoseMargins([spoken(30, from: "Someone Else")]), "Someone Else's Margins")
    }

    // MARK: Your own Margins (#5637)

    private func own(_ seconds: Int) -> ItemListeningChoices.WaitingMargin {
        .own(audioDurationMs: seconds * 1_000, transcript: "")
    }

    private func plain(
        own: [ItemListeningChoices.WaitingMargin], friends: [ItemListeningChoices.WaitingMargin] = [],
        behind: [ItemListeningChoices.WaitingMargin] = [], finished: Bool = false, continuing: Bool = false,
        preparing: Bool = false, catchUp: ConversationCatchUp? = nil
    ) -> ItemListeningChoices {
        ItemListeningChoices(
            unheardFriendMargins: friends, marginsBehindPlace: behind, hasFinishedSession: finished,
            hasContinuationSession: continuing, isPreparingAudio: preparing, catchUp: catchUp, ownMargins: own)
    }

    /// Three own Margins of 30 s, each with its moment's 30 s run-up: 3 minutes. Beside every plain primary word.
    func testYourOwnMarginsTakeTheSecondButtonInThePlainState() {
        let three = [own(30), own(30), own(30)]
        let table: [(finished: Bool, continuing: Bool, primary: String)] = [
            (false, false, "Start listening"), (false, true, "Continue"), (true, false, "Replay"), (true, true, "Replay"),
        ]
        for row in table {
            let result = plain(own: three, finished: row.finished, continuing: row.continuing)
            XCTAssertEqual(result.primaryTitle, row.primary)
            XCTAssertEqual(result.primaryAction, .play)
            XCTAssertEqual(result.secondaryTitle, "Skip to your Margins · 3 min", row.primary)
            XCTAssertEqual(result.secondaryAccessibilityLabel, "Skip to your Margins, 3 Margins, about 3 minutes")
            XCTAssertEqual(result.secondaryAction, .reviewOwnMargins)
            XCTAssertNil(result.marginsOnlyTitle, "not the friend's review")
        }
        XCTAssertEqual(plain(own: [own(5)]).secondaryAccessibilityLabel, "Skip to your Margins, 1 Margin, about 1 minute")
    }

    func testAFriendsOfferKeepsTheSecondButton() {
        let mine = [own(30)]
        let sam = [spoken(30, from: "Sam")]
        XCTAssertEqual(plain(own: mine, friends: sam).secondaryTitle, "Skip to Sam's Margins · 1 min")
        XCTAssertEqual(plain(own: mine, friends: sam).secondaryAction, .reviewNewMargins(thenContinue: false))
        XCTAssertEqual(plain(own: mine, friends: sam, behind: sam).secondaryAction, .continueWithout)
        XCTAssertNil(plain(own: [], finished: true).secondaryTitle, "no Margins, no second button")
        XCTAssertNil(plain(own: mine, preparing: true).secondaryTitle, "not while the audio is still being made")
    }

    // MARK: Only your own Margins Play would still reach (#5794)

    private func ownMargin(_ id: String, mediaMs: Int? = nil, char: Int = 0, type: AnchorType = .media) -> Interjection {
        Interjection(
            id: id, itemId: "item", sessionId: "s", targetType: .item, targetId: "item", createdAt: Date(timeIntervalSince1970: 1),
            roughPercent: 0,
            anchor: Anchor(anchorType: type, startChar: char, endChar: char, anchorBefore: "", anchorAfter: "", mediaTimeMs: mediaMs),
            audioPath: "\(id).m4a", audioStatus: "ready", transcriptionStatus: "done", transcript: "Words", cleanedTranscript: nil,
            displayText: nil, status: "active")
    }

    private func savedSession(percent: Int, mediaMs: Int? = nil, char: Int = 0, finished: Bool = false) -> Session {
        Session(
            id: "s", itemId: "item", updatedAt: Date(timeIntervalSince1970: 2), status: finished ? "finished" : "in_progress",
            phase: finished ? .finished : .itemPlayback, currentTargetType: .itemTextTTS, currentTargetId: "item",
            position: Position(charOffset: char, mediaTimeMs: mediaMs), completionPercent: percent, playbackRate: 1)
    }

    /// The item screen as the app builds it: the own Margins `PlayRule.ownMarginsAhead` keeps, into the plain state.
    private func itemScreen(_ margins: [Interjection], _ sessions: [Session], finished: Bool = false) -> ItemListeningChoices {
        let ahead = PlayRule.ownMarginsAhead(margins, sessions: sessions, addedAgainAt: nil)
        return plain(
            own: ahead.map { _ in own(20) }, finished: finished, continuing: !sessions.isEmpty && !finished)
    }

    /// Cole's phone (#5794): Odd Lots at 1:08:03 of 1:14:18, his only Margin at 42:56. No "Skip to your Margins".
    func testNoSkipToYourMarginsWhenTheyAreAllBehindThePlace() {
        let margins = [ownMargin("a", mediaMs: 2_576_000)]
        let screen = itemScreen(margins, [savedSession(percent: 91, mediaMs: 4_083_000)])
        XCTAssertEqual(screen.primaryTitle, "Continue")
        XCTAssertNil(screen.secondaryTitle, "his only Margin is behind the saved place")
        XCTAssertNil(screen.secondaryAction)
    }

    func testSkipToYourMarginsCountsOnlyTheOnesAhead() {
        let margins = [ownMargin("a", mediaMs: 60_000), ownMargin("b", mediaMs: 600_000), ownMargin("c", mediaMs: 900_000)]
        let sessions = [savedSession(percent: 40, mediaMs: 600_000)]
        XCTAssertEqual(PlayRule.ownMarginsAhead(margins, sessions: sessions, addedAgainAt: nil).map(\.id), ["b", "c"],
                       "one at the place itself is not behind")
        XCTAssertEqual(itemScreen(margins, sessions).secondaryAccessibilityLabel, "Skip to your Margins, 2 Margins, about 2 minutes")
    }

    /// A fresh listen, a finished one (Play begins again) and a saved place at the end (the listen is over, #5637) keep
    /// every own Margin as the second listen.
    func testEveryOwnMarginCountsWhenTheListenIsNewOrOver() {
        let margins = [ownMargin("a", mediaMs: 60_000), ownMargin("b", mediaMs: 600_000)]
        let table: [(String, [Session])] = [
            ("no session", []),
            ("finished", [savedSession(percent: 100, mediaMs: 1_800_000, finished: true)]),
            ("at the end", [savedSession(percent: 99, mediaMs: 1_790_000)]),
        ]
        for (name, sessions) in table {
            XCTAssertEqual(PlayRule.ownMarginsAhead(margins, sessions: sessions, addedAgainAt: nil).map(\.id), ["a", "b"], name)
        }
        XCTAssertEqual(
            itemScreen(margins, [savedSession(percent: 100, mediaMs: 1_800_000, finished: true)], finished: true).secondaryTitle,
            "Skip to your Margins · 2 min")
    }

    /// An article compares by character; a Margin with no place to compare is never called behind.
    func testTextAndUnplacedOwnMargins() {
        let early = ownMargin("early", char: 100, type: .text)
        let late = ownMargin("late", char: 5_000, type: .text)
        let untimed = ownMargin("untimed", mediaMs: nil)
        let text = [savedSession(percent: 40, char: 2_000)]
        XCTAssertEqual(PlayRule.ownMarginsAhead([early, late, untimed], sessions: text, addedAgainAt: nil).map(\.id), ["late", "untimed"])
        let audio = [savedSession(percent: 40, mediaMs: 600_000)]
        XCTAssertEqual(PlayRule.ownMarginsAhead([untimed], sessions: audio, addedAgainAt: nil).map(\.id), ["untimed"])
    }

    // MARK: The second listen: the pill's state 3 and "Hear them in order" (#5689)

    func testTheSecondListenPrefersUnheardFriendsThenYoursThenHeardFriends() {
        let sam = [spoken(40, from: "Sam"), spoken(40, from: "Sam")]
        let mine = [own(30)]
        let heard = [spoken(40, from: "Sam"), spoken(40, from: "Priya")]
        typealias Listen = ItemListeningChoices.SecondListen
        let unheard = Listen.make(unheardFriendMargins: sam, ownMargins: mine, heardFriendMargins: heard)
        XCTAssertEqual(unheard?.whose, .unheardFriends)
        XCTAssertEqual(unheard?.title, "Skip to Sam's Margins · 2 min")
        XCTAssertEqual(unheard?.title, plain(own: [], friends: sam).secondaryTitle, "the item screen's own words")
        XCTAssertEqual(unheard?.accessibilityLabel, "Skip to Sam's Margins, 2 new Margins, about 2 minutes")

        let yours = Listen.make(unheardFriendMargins: [], ownMargins: mine, heardFriendMargins: heard)
        XCTAssertEqual(yours?.whose, .own)
        XCTAssertEqual(yours?.title, "Skip to your Margins · 1 min")

        let theMargins = Listen.make(unheardFriendMargins: [], ownMargins: [], heardFriendMargins: heard)
        XCTAssertEqual(theMargins?.whose, .heardFriends)
        XCTAssertEqual(theMargins?.title, "Skip to the Margins · 2 min")
        XCTAssertEqual(
            Listen.make(unheardFriendMargins: [], ownMargins: [], heardFriendMargins: [spoken(40, from: "Sam")])?.title,
            "Skip to the Margins · 1 min", "heard ones always read \"the Margins\"")

        XCTAssertNil(Listen.make(unheardFriendMargins: [], ownMargins: [], heardFriendMargins: []))
    }

    func testTheSecondListenStartsFromTheFirstMarginThatCanStart() {
        func row(_ id: String, _ hearing: MarginsControlCenter.Hearing, depth: Int = 0) -> MarginsControlCenter.Row {
            MarginsControlCenter.Row(
                reference: hearing == .yours ? .local("s::\(id)") : .imported(id), depth: depth, senderLabel: "Sam",
                hearing: hearing, words: .text("Words"), leadIn: nil, timeMs: 1_000, isStarred: false, note: nil)
        }
        let rows = [row("unplaced", .yours), row("sam", .heard), row("reply", .yours, depth: 1), row("mine", .yours)]
        let canStart: (MarginsControlCenter.Row) -> Bool = { $0.id != "local-s::unplaced" }
        typealias Listen = ItemListeningChoices.SecondListen
        XCTAssertEqual(Listen.firstStart(.own, rows: rows, canStart: canStart)?.id, "local-s::reply")
        XCTAssertEqual(Listen.firstStart(.heardFriends, rows: rows, canStart: canStart)?.id, "imported-sam")
        XCTAssertNil(Listen.firstStart(.unheardFriends, rows: rows, canStart: canStart), "the review plays those")
        XCTAssertNil(Listen.firstStart(.own, rows: rows, canStart: { _ in false }))
        XCTAssertEqual(Listen.firstStart(.heardFriends, rows: [row("a", .heard), row("b", .heard, depth: 1)],
                                         canStart: { $0.id == "imported-b" })?.id, "imported-b",
                       "a reply when no thread's first Margin can start")
    }
}
