import Foundation
import Testing
@testable import SessionKit

/// #7112: the item decides the room at the top of Now, not the card.
struct NowCardRoomTests {
    @Test func theRoomIsDecidedOnceWhenTheItemLoads() {
        var room = NowCardRoom()
        #expect(!room.isKept)
        let load1 = room.itemShown(id: "a", hasFriendsMargins: true, marginsAreOn: true)
        #expect(load1)
        #expect(room.isKept)
        // The same item with other rows: a friend's Margin removed, or one arriving, changes nothing.
        let load2 = room.itemShown(id: "a", hasFriendsMargins: false, marginsAreOn: true)
        #expect(!load2)
        #expect(room.isKept)
        let load3 = room.itemShown(id: "b", hasFriendsMargins: false, marginsAreOn: true)
        #expect(load3)
        let load4 = room.itemShown(id: "b", hasFriendsMargins: true, marginsAreOn: true)
        #expect(!load4)
        #expect(!room.isKept, "a friend's Margins that arrive while the item is open float until it is opened again")
        // The queue moving on and back is a new load each time.
        let load5 = room.itemShown(id: "a", hasFriendsMargins: true, marginsAreOn: true)
        #expect(load5)
        #expect(room.isKept)
        let load6 = room.itemShown(id: "", hasFriendsMargins: false, marginsAreOn: true)
        #expect(!load6, "no item yet is not a load")
        #expect(room.isKept)
    }

    @Test func onlyTheListenersMarginsSwitchTakesTheRoomAway() {
        var room = NowCardRoom()
        room.itemShown(id: "a", hasFriendsMargins: true, marginsAreOn: false)
        #expect(!room.isKept)
        room.marginsTurned(on: true)
        #expect(room.isKept)
        room.marginsTurned(on: false)
        #expect(!room.isKept)
        var own = NowCardRoom()
        own.itemShown(id: "b", hasFriendsMargins: false, marginsAreOn: true)
        own.marginsTurned(on: true)
        #expect(!own.isKept, "turning Margins on makes no room on an item with no friend's Margin")
    }

    @Test func aFoldLastsUntilMarginsGoOffOrTheItemChanges() {
        var room = NowCardRoom()
        room.folded(true)
        #expect(!room.isFolded, "nothing to fold without the room")
        room.itemShown(id: "a", hasFriendsMargins: true, marginsAreOn: true)
        room.folded(true)
        #expect(room.isFolded && room.isKept)
        room.marginsTurned(on: false)
        #expect(!room.isFolded)
        room.marginsTurned(on: true)
        room.folded(true)
        room.itemShown(id: "b", hasFriendsMargins: true, marginsAreOn: true)
        #expect(!room.isFolded)
    }

    @Test func theFirstFrameDrawsTheRoomTheItemWillHave() {
        var room = NowCardRoom()
        #expect(room.isKept(for: "a", hasFriendsMargins: true, marginsAreOn: true))
        #expect(!room.isKept(for: "a", hasFriendsMargins: true, marginsAreOn: false))
        room.itemShown(id: "a", hasFriendsMargins: false, marginsAreOn: true)
        #expect(!room.isKept(for: "a", hasFriendsMargins: true, marginsAreOn: true))
        #expect(room.isKept(for: "b", hasFriendsMargins: true, marginsAreOn: true))
    }

    @Test func theRoomIsMeasuredFromTheLongestCountdown() {
        let card = NowCardRoom.measuringCard(
            names: ["Al", "Benjamin Oyelaran-Whitfield", nil, "a friend"], count: 12, noun: .episode, isMedia: true,
            arrivals: [.playsByItself, .toneThenTap])
        #expect(card.subject == .friend("Benjamin Oyelaran-Whitfield"))
        #expect(card.headline == "Next Margin in 72 min")
        #expect(card.position == "12 of 12")
        #expect(card.detail == "You'll hear a tone. Tap Listen to hear it.")
        #expect(card.actions.count == 1)
        let text = NowCardRoom.measuringCard(names: [], count: 1, noun: .article, isMedia: false, arrivals: [])
        #expect(text.position == nil && text.actions.count == 1 && text.detail == "Plays by itself when you get there.")
    }

    @Test func theRoomNeverPassesThePill() {
        #expect(NowCardRoom.height(card: 126, roomAbovePill: 400) == 145)
        #expect(NowCardRoom.height(card: 126, roomAbovePill: nil) == 145)
        #expect(NowCardRoom.height(card: 300, roomAbovePill: 200) == 200)
        #expect(NowCardRoom.height(card: 300, roomAbovePill: -5) == 0)
    }

    @Test func theCardsCapIsTheRoomAboveThePillWithNoFloor() {
        // 4 above, 12 + 12 inside, 8 to the pill.
        #expect(NowCardRoom.cardContentCap(roomAbovePill: 166, padding: 12) == 130)
        // On an iPhone SE at accessibility5 the old 120 pt floor put the card on "1 note" (#6798).
        #expect(NowCardRoom.cardContentCap(roomAbovePill: 120, padding: 10) == 88)
        #expect(NowCardRoom.cardContentCap(roomAbovePill: 10, padding: 12) == 0)
    }

    @Test func thePageHidesOnlyWhereNoRowFitsUnderTheCountdown() {
        #expect(NowCardRoom.pageShowsUnderCard(openRoom: 0, roomAbovePill: 100), "not measured yet")
        #expect(NowCardRoom.pageShowsUnderCard(openRoom: 145, roomAbovePill: nil))
        #expect(NowCardRoom.pageShowsUnderCard(openRoom: 145, roomAbovePill: 145 + PlayerSplitLayout.pageRowUnderCard))
        #expect(!NowCardRoom.pageShowsUnderCard(openRoom: 145, roomAbovePill: 144 + PlayerSplitLayout.pageRowUnderCard))
    }
}

struct ArrivalTapGuardTests {
    @Test func aCardThatAppearsLetsTouchesThroughForHalfASecond() {
        var tapGuard = ArrivalTapGuard()
        #expect(tapGuard.treatment(at: 100) == .live)
        tapGuard.appeared(at: 100)
        #expect(tapGuard.treatment(at: 100) == .passesThrough)
        #expect(tapGuard.treatment(at: 100.49) == .passesThrough)
        #expect(tapGuard.treatment(at: 100.5) == .live)
        #expect(tapGuard.remaining(at: 100.2) > 0.29 && tapGuard.remaining(at: 101) == 0)
    }

    @Test func buttonsThatChangeInPlaceSwallowTouches() {
        var tapGuard = ArrivalTapGuard()
        tapGuard.appeared(at: 100)
        tapGuard.changed(at: 200)
        #expect(tapGuard.treatment(at: 200.1) == .swallows)
        #expect(tapGuard.treatment(at: 200.5) == .live)
        // Changing while it is still arriving goes on letting them through.
        tapGuard.appeared(at: 300)
        tapGuard.changed(at: 300.3)
        #expect(tapGuard.treatment(at: 300.7) == .passesThrough)
        #expect(tapGuard.treatment(at: 300.8) == .live)
    }

    @Test func whatTheListenersOwnPressBroughtUpIsLiveAtOnce() {
        var tapGuard = ArrivalTapGuard()
        tapGuard.listenerPressed(at: 100)
        tapGuard.changed(at: 100.2)
        #expect(tapGuard.treatment(at: 100.2) == .live, "#460: the second press goes straight to the Margin")
        tapGuard.changed(at: 101.5)
        #expect(tapGuard.treatment(at: 101.6) == .swallows, "a change long after the press came by itself")
    }
}

struct NowFloatingSpotTests {
    @Test func oneCardAtATimeInOrder() {
        #expect(NowCardQueue().isFreeForFollow && NowCardQueue().isFreeForFirstMarginPrompt && NowCardQueue().isFreeForWayTip)
        #expect(!NowCardQueue(marginCard: .other).isFreeForFollow)
        #expect(NowCardQueue(marginCard: .lastMargin).isFreeForFollow)
        #expect(!NowCardQueue(marginCard: .lastMargin).followReplacesLastMargin)
        #expect(NowCardQueue(marginCard: .lastMargin, followOfferShowing: true).followReplacesLastMargin)
        for busy in [NowCardQueue(footnoteCardShowing: true), .init(draftChangesCardShowing: true), .init(speechAskShowing: true),
                     .init(recordingIsLocked: true)] {
            #expect(!busy.isFreeForFollow && !busy.isFreeForFirstMarginPrompt && !busy.isFreeForWayTip)
        }
        #expect(!NowCardQueue(followOfferShowing: true).isFreeForFirstMarginPrompt)
        #expect(!NowCardQueue(marginCard: .lastMargin).isFreeForFirstMarginPrompt)
        #expect(!NowCardQueue(firstMarginPromptShowing: true).isFreeForWayTip)
    }

    @Test func whicheverCameFirstKeepsTheLowerPlace() {
        var stack = FloatingSpotStack()
        stack.update(card: false, tag: true)
        #expect(stack.lower == .tag)
        stack.update(card: true, tag: true)
        #expect(stack.lower == .tag && !stack.keepsLowerRoom)
        // The tag leaves: the card above it doesn't drop.
        stack.update(card: true, tag: false)
        #expect(stack.lower == .tag && stack.keepsLowerRoom)
        // A new tag goes back to its own place, still under the card.
        stack.update(card: true, tag: true)
        #expect(stack.lower == .tag && !stack.keepsLowerRoom)
        stack.update(card: false, tag: false)
        #expect(stack.lower == nil && !stack.keepsLowerRoom)
        stack.update(card: true, tag: false)
        stack.update(card: true, tag: true)
        #expect(stack.lower == .card)
        stack.update(card: false, tag: true)
        #expect(stack.lower == .card && stack.keepsLowerRoom)
    }

    @Test func oneReplacingTheOtherTakesTheLowerPlace() {
        var stack = FloatingSpotStack()
        stack.update(card: true, tag: false)
        stack.update(card: false, tag: true)
        #expect(stack.lower == .tag && !stack.keepsLowerRoom)
    }
}

struct TwoLineTitleTests {
    @Test func theNarrowestWidthBreaksBetweenWords() {
        #expect(TwoLineTitle.narrowestWidth(words: [], space: 5) == 0)
        #expect(TwoLineTitle.narrowestWidth(words: [40], space: 5) == 40)
        #expect(TwoLineTitle.narrowestWidth(words: [30, 28, 45], space: 5) == 63) // "Let Ben" / "know"
        #expect(TwoLineTitle.narrowestWidth(words: [100, 10, 10], space: 5) == 100)
    }

    @Test func dismissSharesTheFirstMainButtonsRow() {
        let waiting = PinnedMarginCard(subject: .friend("Ben"), stage: .waitingForTap, stopTrailNext: "Next Stop")
        #expect(waiting.sharedRowArrangement(atAccessibility3OrLarger: true)?.map { $0.map(\.job) } == [[.listen, .dismiss], [.nextStop]])
        let voice = PinnedMarginCard(subject: .friend("Ben"), stage: .speaking)
        #expect(voice.sharedRowArrangement(atAccessibility3OrLarger: true) == nil, "one button shares with nothing")
        let question = PinnedMarginCard(
            subject: .stop("Claude", .ai), stage: .waitingForTap,
            decision: .init(question: "Which?", options: ["A", "B"], defaultOption: "A"))
        #expect(question.sharedRowArrangement(atAccessibility3OrLarger: true) == nil)
        #expect(!PinnedMarginCard(subject: .friend("Ben"), stage: .lastMargin(senders: 1)).hasButtons && waiting.hasButtons)
    }
}
