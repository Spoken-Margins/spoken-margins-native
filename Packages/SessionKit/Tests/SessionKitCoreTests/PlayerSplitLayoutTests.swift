import Foundation
@testable import SessionKit
import XCTest

/// #5490: in iPhone landscape at accessibility-large the player's stacked dock left the Now, Timeline or Margins pane
/// about 130 pt (one line of passage, no full Timeline or Margins row, a strip too short to drag). The player now splits
/// on a phone held on its side: controls on the left, the pane the whole height on the right (`PlayerSplitLayout`).
final class PlayerSplitLayoutTests: XCTestCase {
    private struct Phone {
        let name: String
        let width: Double
        let height: Double
        let side: Double
        let bottom: Double
    }

    /// Landscape windows and safe areas (leading = trailing, bottom).
    private static let phones = [
        Phone(name: "iPhone SE (3rd gen.)", width: 667, height: 375, side: 0, bottom: 0),
        Phone(name: "iPhone 16e", width: 844, height: 390, side: 47, bottom: 21),
        Phone(name: "iPhone 17 Pro", width: 874, height: 402, side: 62, bottom: 21),
        Phone(name: "iPhone 17 Pro Max", width: 956, height: 440, side: 62, bottom: 21),
        // The app-hosted layout tests mount the screen with no safe area of its own.
        Phone(name: "a test window", width: 667, height: 375, side: 0, bottom: 0),
    ]

    /// The bottom of a landscape iPhone's navigation bar, from the top of the window. The bar is 32 pt in a compact
    /// height (UIKit's landscape bar) and the status bar is hidden; 44 pt is the regular bar, the worst case kept here.
    private static let barBottoms: [Double] = [32, 44]

    /// The least height the pane's content gets under its switch (the Design's figure). At accessibility 5 the passage's
    /// body text is about 53 pt a line, so three lines, the page's padding and Back to playing's band
    /// (`BoundedDockHeight.nowPaneReserve`) fit, with room for a 40 pt drag (#5490 Done when 1 and 2); the stacked dock
    /// left about 70 pt of passage.
    static let paneContentMinimum: Double = 280

    private func split(_ phone: Phone) throws -> PlayerSplitLayout.Split {
        try XCTUnwrap(PlayerSplitLayout.decide(
            width: phone.width, height: phone.height, safeLeading: phone.side, safeTrailing: phone.side,
            safeBottom: phone.bottom, isPhone: true), "\(phone.name) in landscape splits")
    }

    func testEveryPhoneInLandscapeSplits() throws {
        for phone in Self.phones { _ = try split(phone) }
    }

    func testPortraitAndIPadKeepTheStackedLayout() {
        for phone in Self.phones {
            XCTAssertNil(PlayerSplitLayout.decide(
                width: phone.height, height: phone.width, safeLeading: 0, safeTrailing: 0, safeBottom: phone.side,
                isPhone: true), "\(phone.name) in portrait")
        }
        // An iPad, full screen in landscape and in a short, wide Split View or Stage Manager window.
        for (width, height) in [(1180.0, 820.0), (1366, 1024), (700, 380), (980, 400)] {
            XCTAssertNil(PlayerSplitLayout.decide(
                width: width, height: height, safeLeading: 0, safeTrailing: 0, safeBottom: 20, isPhone: false),
                "an iPad window \(width) x \(height)")
        }
    }

    func testTheColumnIsBetween300And340Points() throws {
        for phone in Self.phones {
            let split = try split(phone)
            XCTAssertGreaterThanOrEqual(split.columnWidth, 300, phone.name)
            XCTAssertLessThanOrEqual(split.columnWidth, 340, phone.name)
        }
    }

    func testColumnSeparationAndPaneFitInsideTheSideInsets() throws {
        for phone in Self.phones {
            let split = try split(phone)
            XCTAssertGreaterThanOrEqual(split.leadingInset, max(phone.side, PlayerSplitLayout.minimumSideInset), phone.name)
            XCTAssertGreaterThanOrEqual(split.trailingInset, max(phone.side, PlayerSplitLayout.minimumSideInset), phone.name)
            let sides: Double = split.leadingInset + split.trailingInset
            let total: Double = sides + split.columnWidth + split.separation + split.paneWidth
            XCTAssertEqual(total, phone.width, accuracy: 0.5, phone.name)
            XCTAssertGreaterThan(split.paneWidth, split.columnWidth * 0.9, "\(phone.name): the pane is the larger part or close")
        }
    }

    func testTheSwitchLeavesRoomForFind() throws {
        for phone in Self.phones {
            let split = try split(phone)
            let switchAndButtons: Double = split.switchWidth + PlayerSplitLayout.findRoom
            XCTAssertLessThanOrEqual(switchAndButtons, split.paneWidth + 0.5, phone.name)
            // Three slots of at least a 44 pt target each, with the switch's padding and gaps.
            let threeSlots: Double = 3 * 44
            let paddingAndGaps: Double = 16
            XCTAssertGreaterThanOrEqual(split.switchWidth, threeSlots + paddingAndGaps, phone.name)
        }
    }

    /// #5623: on an iPhone SE on its side the switch kept room for two bar buttons where only Find is, and at 196 pt its
    /// words touched ("TimelineMargins"). It now leaves Find's room only; the split's own guard is unchanged.
    func testTheSwitchIsWideEnoughForItsWordsOnAnIPhoneSE() throws {
        let se = try split(Self.phones[0])
        XCTAssertEqual(se.switchWidth, 242, accuracy: 0.5)
        let iPhone17 = try split(Self.phones[2])
        XCTAssertEqual(iPhone17.switchWidth, PlayerSplitLayout.switchMaximum, accuracy: 0.5)
    }

    func testThePaneIsTallEnoughForThreeLinesAndADrag() throws {
        for phone in Self.phones {
            let split = try split(phone)
            for barBottom in Self.barBottoms {
                let content = PlayerSplitLayout.paneContentHeight(
                    split, height: phone.height, barBottom: barBottom, safeBottom: phone.bottom)
                XCTAssertGreaterThanOrEqual(content, Self.paneContentMinimum, "\(phone.name), bar to \(barBottom)")
                let bandAndThreeLines: Double = BoundedDockHeight.nowPaneReserve + 120
                XCTAssertGreaterThanOrEqual(content, bandAndThreeLines,
                                            "\(phone.name), bar to \(barBottom): Back to playing's band and three lines")
            }
        }
    }

    /// #5490 Design (2026-12-20): the Test Desk on 2d259c93c saw only the title in Now at accessibility5 on its side. With
    /// the title as one pane line (about 43 pt) and the chapter button (44 pt), an iPhone 17's pane holds three 66 pt
    /// passage lines and a 40 pt drag; with the full serif title in four 60 pt lines, it doesn't. Stated sizes: the
    /// app-hosted test checks the drawn ones.
    func testOnePaneLineLeavesThreePassageLinesAtAccessibility5() throws {
        let pro = try split(Self.phones[2])
        let lineHeight: Double = 66
        for barBottom in Self.barBottoms {
            let pane = PlayerSplitLayout.paneContentHeight(pro, height: 402, barBottom: barBottom, safeBottom: 21)
            let paneLine = PlayerSplitLayout.nowPassageRoom(
                paneContent: pane, headerHeights: [43, 44], spacing: PlayerSplitLayout.nowHeaderSpacing)
            XCTAssertTrue(PlayerSplitLayout.nowStripHoldsDrag(passageRoom: paneLine, lineHeight: lineHeight),
                          "bar to \(barBottom): \(paneLine) pt of passage")
            let serifTitle = PlayerSplitLayout.nowPassageRoom(
                paneContent: pane, headerHeights: [4.0 * 60, 44], spacing: 12)
            XCTAssertFalse(PlayerSplitLayout.nowStripHoldsDrag(passageRoom: serifTitle, lineHeight: lineHeight),
                           "the full title leaves \(serifTitle) pt: the failing case")
        }
    }

    func testThePassageRoomRules() {
        XCTAssertEqual(PlayerSplitLayout.nowPassageRoom(paneContent: 300, headerHeights: [], spacing: 4), 300)
        XCTAssertEqual(PlayerSplitLayout.nowPassageRoom(paneContent: 300, headerHeights: [40, 0, 44], spacing: 4), 204)
        XCTAssertEqual(PlayerSplitLayout.nowPassageRoom(paneContent: 50, headerHeights: [43, 44], spacing: 4), 0)
        // Small lines still need the floor; big lines need three of them.
        XCTAssertFalse(PlayerSplitLayout.nowStripHoldsDrag(passageRoom: 100, lineHeight: 20))
        XCTAssertTrue(PlayerSplitLayout.nowStripHoldsDrag(passageRoom: 120, lineHeight: 20))
        XCTAssertFalse(PlayerSplitLayout.nowStripHoldsDrag(passageRoom: 197, lineHeight: 66))
        XCTAssertTrue(PlayerSplitLayout.nowStripHoldsDrag(passageRoom: 198, lineHeight: 66))
        XCTAssertFalse(PlayerSplitLayout.nowStripHoldsDrag(passageRoom: 500, lineHeight: 0))
    }

    /// What the stacked dock left the pane, measured by the Test Desk on #5458 at 2f00d2e (iPhone 17 Pro landscape,
    /// accessibility-large): about 130 pt from the top edge to the dock line, shared with the Back button. The split
    /// must give the pane's content well over twice that much.
    func testTheSplitGivesThePaneMoreThanTwiceWhatTheStackedDockLeft() throws {
        let pro = try split(Self.phones[2])
        let content = PlayerSplitLayout.paneContentHeight(pro, height: 402, barBottom: 44, safeBottom: 21)
        let stackedLeft: Double = 130
        XCTAssertGreaterThan(content, stackedLeft * 2 - 30)
        XCTAssertGreaterThan(content, Self.paneContentMinimum)
    }

    func testAPhoneWithNoHomeIndicatorKeepsRoomUnderTheControls() throws {
        let se = try split(Self.phones[0])
        XCTAssertEqual(se.extraBottom, PlayerSplitLayout.minimumBottom)
        let pro = try split(Self.phones[2])
        XCTAssertEqual(pro.extraBottom, 0)
    }

    /// The audit on 545e869: the switch sat under the bar, which cost the pane the bar's height. It is level with Back
    /// now, at the top of the window.
    func testTheSwitchIsLevelWithTheBarAndTheColumnStartsUnderIt() {
        for barBottom in Self.barBottoms {
            let top = PlayerSplitLayout.switchTop(barBottom: barBottom)
            XCTAssertLessThan(top, barBottom, "the switch row starts within the bar's row (bar to \(barBottom))")
            XCTAssertGreaterThanOrEqual(top, PlayerSplitLayout.topPadding)
        }
        // A tall inset centres the switch on its row; with the bar hidden (no inset) it sits `topPadding` from the top.
        XCTAssertEqual(PlayerSplitLayout.switchTop(barBottom: 96), 22)
        XCTAssertEqual(PlayerSplitLayout.switchTop(barBottom: 0), PlayerSplitLayout.topPadding)
    }

    /// The audit on 7ba8957: in the split a friend's card could take the whole pane (its only cap was 380 pt). It takes
    /// at most 75% of the pane's content, padding included, on every phone.
    func testAFriendsCardTakesAtMostThreeQuartersOfThePane() throws {
        for phone in Self.phones {
            let split = try split(phone)
            for barBottom in Self.barBottoms {
                let pane = PlayerSplitLayout.paneContentHeight(split, height: phone.height, barBottom: barBottom,
                                                               safeBottom: phone.bottom)
                let card = PlayerSplitLayout.pinnedCardMaxContentHeight(paneContent: pane) + PlayerSplitLayout.pinnedCardPadding
                let share: Double = card / pane
                XCTAssertLessThanOrEqual(share, PlayerSplitLayout.pinnedCardShare + 0.001, "\(phone.name), bar to \(barBottom)")
                XCTAssertLessThan(card, 380, "\(phone.name): under the portrait cap")
            }
        }
        XCTAssertEqual(PlayerSplitLayout.pinnedCardMaxContentHeight(paneContent: 100), PlayerSplitLayout.pinnedCardFloor)
    }

    /// #5707: upright, the card with its padding fits the room above the dock, so the dock never covers its words (an
    /// iPhone SE at xxxLarge left the pane about 300 pt). A short room still keeps the floor's headline and buttons.
    func testUprightAFriendsCardFitsAboveTheDock() {
        for room in [300.0, 420.0, 600.0] {
            let card = PlayerSplitLayout.pinnedCardMaxContentHeight(visiblePane: room) + PlayerSplitLayout.pinnedCardPadding
            XCTAssertEqual(card, room, accuracy: 0.001, "a \(room) pt room")
        }
        XCTAssertEqual(PlayerSplitLayout.pinnedCardMaxContentHeight(visiblePane: 100), PlayerSplitLayout.pinnedCardFloor)
    }

    /// #6490: upright, the card leaves the floating pill its room at the pane's bottom, so at accessibility5 a friend's
    /// "That was … last Margin" card can't cover "A good part next" (or any shape of the pill) and take its taps.
    func testUprightAFriendsCardLeavesTheFloatingPillItsRoom() {
        let pill = PlayerSplitLayout.pinnedCardPillRoom
        for room in [300.0, 420.0, 600.0] {
            let card = PlayerSplitLayout.pinnedCardMaxContentHeight(visiblePane: room, pillRoom: pill) + PlayerSplitLayout.pinnedCardPadding
            XCTAssertEqual(room - card, pill, accuracy: 0.001, "a \(room) pt room keeps the pill's \(pill) pt")
        }
        // Where the pill doesn't float over the pane, the card keeps the whole room, as before.
        XCTAssertEqual(PlayerSplitLayout.pinnedCardMaxContentHeight(visiblePane: 420, pillRoom: 0) + PlayerSplitLayout.pinnedCardPadding, 420, accuracy: 0.001)
        XCTAssertEqual(PlayerSplitLayout.pinnedCardMaxContentHeight(visiblePane: 150, pillRoom: pill), PlayerSplitLayout.pinnedCardFloor)
    }

    /// #6368: at accessibility5 the pinned first-Margin prompt took about a third of the screen and left a sliver of the
    /// article. It takes at most 35% of the page the listener sees, so at least 65% of the passage stays readable, and a
    /// short page still keeps the floor that shows its tap target and X.
    func testThePinnedFirstMarginPromptLeavesMostOfThePageReadable() {
        for room in [300.0, 420.0, 600.0, 760.0] {
            let prompt = PlayerSplitLayout.firstMarginPromptMaxHeight(visiblePane: room)
            XCTAssertLessThanOrEqual(prompt / room, PlayerSplitLayout.firstMarginPromptShare + 0.001, "a \(room) pt page")
            XCTAssertGreaterThanOrEqual(room - prompt, room * 0.65 - 0.001, "a \(room) pt page keeps its passage")
        }
        XCTAssertEqual(PlayerSplitLayout.firstMarginPromptMaxHeight(visiblePane: 120), PlayerSplitLayout.firstMarginPromptFloor)
        XCTAssertEqual(PlayerSplitLayout.firstMarginPromptMaxHeight(visiblePane: 0), PlayerSplitLayout.firstMarginPromptFloor)
    }

    /// #5968: on an iPhone SE on its side at accessibility5, Mark complete (from 75%) made the column's rows taller, and
    /// they rested at the bottom while the rows from play/pause down still fit, so the bar and times sat above the
    /// scroll's top. The column now keeps the bar's row in view; a bar that is the column's first row (top 0) counts.
    func testTheColumnRestsOnTheBarWhenTheRowsFromItDownDoNotFit() {
        // Everything from the bar down fits: rest at the bottom, Add a Margin under the thumb.
        XCTAssertFalse(PlayerSplitLayout.columnRestsOnKeptRow(content: 300, visible: 260, keepFrom: 50))
        XCTAssertFalse(PlayerSplitLayout.columnRestsOnKeptRow(content: 260, visible: 260, keepFrom: 0))
        // Mark complete makes them taller than the column: the bar at the top.
        XCTAssertTrue(PlayerSplitLayout.columnRestsOnKeptRow(content: 360, visible: 260, keepFrom: 50))
        // The bar as the first row (the title stands in for the Skim row): the bounded dock's rule reads 0 as unmeasured
        // and rested at the bottom, which is the fault again.
        XCTAssertTrue(PlayerSplitLayout.columnRestsOnKeptRow(content: 320, visible: 260, keepFrom: 0))
        // Half a point of rounding is not a scroll.
        XCTAssertFalse(PlayerSplitLayout.columnRestsOnKeptRow(content: 310.4, visible: 260, keepFrom: 50))
        // Not measured yet: the bottom, as before.
        XCTAssertFalse(PlayerSplitLayout.columnRestsOnKeptRow(content: 360, visible: 260, keepFrom: nil))
        XCTAssertFalse(PlayerSplitLayout.columnRestsOnKeptRow(content: 360, visible: 0, keepFrom: 50))
        XCTAssertFalse(PlayerSplitLayout.columnRestsOnKeptRow(content: 360, visible: 260, keepFrom: 400))
    }

    /// #5490 Design ruling, second amendment (2026-12-22): only a card whose Margin is sounding or about to sound holds the
    /// pane on its side; a resting card leaves the Now page showing under it.
    func testOnlyACardWhoseMarginSoundsHoldsThePane() {
        let holds: [PinnedMarginCard.Stage] = [.loading, .speaking, .reading, .voicePaused, .failed, .comingUp(msRemaining: 8_000),
                                               .comingUp(msRemaining: nil), .waitingForTap]
        let rests: [PinnedMarginCard.Stage] = [
            .silentHere(words: "A note", isApproximate: false), .upNext(msRemaining: 120_000, arrival: .playsByItself),
            .upNext(msRemaining: nil, arrival: .waitsForYou), .answerSaved(atMs: 65_000, sentTo: "Cole"), .savedHere(atMs: 65_000),
            .lastMargin(senders: 1), .lastMargin(senders: 3, intro: true),
            .caughtUp(stillNew: 0, allReplies: true, shareText: "Caught up", placeBack: nil),
        ]
        for stage in holds { XCTAssertTrue(stage.holdsThePane, "\(stage) sounds, so it holds the pane") }
        for stage in rests { XCTAssertFalse(stage.holdsThePane, "\(stage) rests, so the page shows under it") }
    }

    /// #5490 Design ruling, fifth amendment (2026-12-22): the page shows under a card only where one whole row fits clear
    /// of Next Margin, counted from where the pill is drawn.
    func testThePageShowsUnderACardOnlyWhereARowFitsClearOfNextMargin() {
        XCTAssertGreaterThanOrEqual(PlayerSplitLayout.pageRowUnderCard, 66, "never under one passage line at accessibility5")
        XCTAssertGreaterThanOrEqual(PlayerSplitLayout.splitPillRoom, NextMarginPillClearance.points,
                                    "the fallback never under NextMarginPillClearance")
        // Room above the pill as the Test Desk measured it on 49cbb30: iPhone SE 221 (pill top 231, slot top 10); an
        // iPhone 17 has more. The last-Margin card (about 120), the countdown (about 198), the waiting card (254).
        XCTAssertTrue(PlayerSplitLayout.pageShowsUnderCard(roomAbovePill: 221, slotHeight: 120), "SE, last-Margin card")
        XCTAssertFalse(PlayerSplitLayout.pageShowsUnderCard(roomAbovePill: 221, slotHeight: 198), "SE, countdown card")
        XCTAssertFalse(PlayerSplitLayout.pageShowsUnderCard(roomAbovePill: 221, slotHeight: 254), "SE, waiting card")
        XCTAssertTrue(PlayerSplitLayout.pageShowsUnderCard(roomAbovePill: 239, slotHeight: 120), "iPhone 17, last-Margin card")
        XCTAssertFalse(PlayerSplitLayout.pageShowsUnderCard(roomAbovePill: 239, slotHeight: 198), "iPhone 17, countdown card")
        // Exactly one row of room shows it; a point less hides it.
        let edge = 221 - PlayerSplitLayout.pageRowUnderCard
        XCTAssertTrue(PlayerSplitLayout.pageShowsUnderCard(roomAbovePill: 221, slotHeight: edge))
        XCTAssertFalse(PlayerSplitLayout.pageShowsUnderCard(roomAbovePill: 221, slotHeight: edge + 1))
    }

    /// #5490 Design ruling, eighth amendment (2026-12-22, comment 7947879513), rule 3: the pill a card counts its room for
    /// is read from the model's offer, never from a frame: one line while a Margin is ahead or Margins are off, the tall
    /// second-listen or share pill when nothing is ahead or no pill is offered yet.
    func testTheCountedPillComesFromTheOffer() {
        let skip = NextMarginSkip(marginTimeMs: 60_000, leadInStartMs: 55_000, msUntilMargin: 78_000, action: .seekToLeadIn)
        XCTAssertEqual(PlayerSplitLayout.countedPill(offer: .next(skip)), .oneLine)
        XCTAssertEqual(PlayerSplitLayout.countedPill(offer: .off), .oneLine)
        XCTAssertEqual(PlayerSplitLayout.countedPill(offer: .share(.yourMargins)), .tall)
        XCTAssertEqual(PlayerSplitLayout.countedPill(offer: .share(.paperBack)), .tall)
        XCTAssertEqual(PlayerSplitLayout.countedPill(offer: .taster), .tall)
        XCTAssertEqual(PlayerSplitLayout.countedPill(offer: .hidden), .tall)
        // On a paper that a pause turns into "Send the paper back", even a countdown counts the tall pill.
        XCTAssertEqual(PlayerSplitLayout.countedPill(offer: .next(skip), paperBackOnPause: true), .tall)
        XCTAssertEqual(PlayerSplitLayout.countedPill(offer: .off, paperBackOnPause: true), .tall)
    }

    /// Audit on 4f4fa0a: a last-Margin card that arrives while the listener's own Margin is ahead ("Next Margin in …") rests
    /// in that stage past it to the item's end, where the tall pill rises, so it counts the tall pill from the start. So do
    /// the other resting stages that can last to the end; a countdown and a sounding card count the pill offered now.
    func testACardThatCanRestUntilTheItemsEndCountsTheTallPillWhileAMarginIsAhead() {
        let skip = NextMarginSkip(marginTimeMs: 60_000, leadInStartMs: 55_000, msUntilMargin: 78_000, action: .seekToLeadIn)
        let resting: [PinnedMarginCard.Stage] = [
            .lastMargin(senders: 1), .caughtUp(stillNew: 0, allReplies: false, shareText: ""),
            .answerSaved(atMs: 1_000, sentTo: "Ben"), .savedHere(atMs: 1_000), .silentHere(words: nil, isApproximate: false),
        ]
        for stage in resting {
            XCTAssertEqual(PlayerSplitLayout.countedPill(offer: .next(skip), stage: stage), .tall, "\(stage)")
            XCTAssertEqual(PlayerSplitLayout.countedPill(offer: .off, stage: stage), .tall, "\(stage)")
        }
        let passing: [PinnedMarginCard.Stage] = [
            .upNext(msRemaining: 78_000, arrival: .playsByItself), .speaking, .reading, .voicePaused, .loading, .failed,
            .comingUp(msRemaining: 5_000), .waitingForTap,
        ]
        for stage in passing {
            XCTAssertEqual(PlayerSplitLayout.countedPill(offer: .next(skip), stage: stage), .oneLine, "\(stage)")
        }
    }

    /// #6917: the card floating under the pinned slot takes only the room the slot leaves, and isn't drawn when that is
    /// less than the smallest card.
    func testTheFloatingCardTakesTheRoomThePinnedSlotLeaves() {
        XCTAssertEqual(PlayerSplitLayout.floatingCardMaxHeight(slotCap: 282, slotHeight: 0), 282, "empty slot")
        XCTAssertNil(PlayerSplitLayout.floatingCardMaxHeight(slotCap: 282, slotHeight: 282), "slot at its cap")
        XCTAssertEqual(PlayerSplitLayout.floatingCardMaxHeight(slotCap: 282, slotHeight: 122), 160, "exactly 160 pt left")
        XCTAssertNil(PlayerSplitLayout.floatingCardMaxHeight(slotCap: 282, slotHeight: 124))
        XCTAssertEqual(PlayerSplitLayout.floatingCardMaxHeight(slotCap: 160, slotHeight: 0), 160, "the smallest slot, empty")
    }

    /// #6962: the floating card ends above the floating pill at every text size; an iPhone SE on its side leaves about
    /// 221 pt from the slot's top to Next Margin's.
    func testTheFloatingCardNeverReachesThePill() {
        func room(_ slot: Double, pill: Double?, cap: Double = 282, large: Bool) -> Double? {
            PlayerSplitLayout.floatingCardMaxHeight(slotCap: cap, slotHeight: slot, roomAbovePill: pill, accessibilitySize: large)
        }
        for large in [false, true] {
            XCTAssertNil(room(170, pill: 221, large: large), "a friend's card leaves 51 pt")
            XCTAssertEqual(room(40, pill: 221, large: large), 181, "what is left above the pill")
            XCTAssertEqual(room(0, pill: 400, large: large), 282, "the pill is out of reach: the slot's cap")
        }
        XCTAssertEqual(room(170, pill: nil, large: false), 282, "no pill, standard sizes: unchanged")
        XCTAssertNil(room(170, pill: nil, large: true), "no pill, accessibility sizes: the slot's room (#6917)")
        XCTAssertEqual(room(200, pill: 500, large: false), 282, "standard sizes may run past the slot's cap, up to the pill")
        XCTAssertNil(room(200, pill: 500, large: true))
    }

    /// #7112: a headline over smaller lines. No room ends inside a line of either size.
    func testAScrollUnderAHeadlineEndsOnAWholeLineOfEitherSize() {
        func height(_ room: Double) -> Double { ScrollLines.height(room: room, head: 40, headLine: 20, gap: 8, line: 15) }
        XCTAssertEqual(height(30), 20) // one headline line
        XCTAssertEqual(height(40), 40)
        XCTAssertEqual(height(62), 40) // the gap and 14 of a 15 pt line: none of it
        XCTAssertEqual(height(63), 63)
        XCTAssertEqual(height(77), 63)
        XCTAssertEqual(height(78), 78)
        XCTAssertEqual(ScrollLines.height(room: 50, head: 0, headLine: 20, gap: 8, line: 15), 40, "not measured yet")
    }

    /// #6917: a scroll of lines is a whole number of them, never less than one, and rests on a line.
    func testScrollLinesAreWhole() {
        XCTAssertEqual(ScrollLines.height(room: 190, line: 52.5), 157.5)
        XCTAssertEqual(ScrollLines.height(room: 157.5, line: 52.5), 157.5)
        XCTAssertEqual(ScrollLines.height(room: 20, line: 52.5), 52.5)
        XCTAssertEqual(ScrollLines.rest(offset: 80, line: 52.5, end: 210), 105)
        XCTAssertEqual(ScrollLines.rest(offset: 20, line: 52.5, end: 210), 0)
        XCTAssertEqual(ScrollLines.rest(offset: 200, line: 52.5, end: 210), 210)
        XCTAssertEqual(ScrollLines.rest(offset: 165, line: 52.5, end: 210), 157.5)
    }

    /// Test Desk on 789d36ec: scrolled to its end, the countdown's second line rested with its tails cut and the chevron up.
    /// The end was 24 pt down and the scroll stopped at the nearest 20 pt line.
    func testAScrollToTheEndRestsAtTheEnd() {
        for offset in [24, 21, 13] as [Double] {
            XCTAssertEqual(ScrollLines.rest(offset: offset, line: 20.3, end: 24), 24, "from \(offset)")
        }
        XCTAssertEqual(ScrollLines.rest(offset: 5, line: 20.3, end: 24), 0)
        func underHeadline(_ offset: Double, viewport: Double, lines: Double) -> Double {
            ScrollLines.rest(offset: offset, viewport: viewport, head: 40, headLine: 20, gap: 8, line: 15, end: 48 + 15 * lines - viewport)
        }
        XCTAssertEqual(underHeadline(23, viewport: 40, lines: 1), 23)
        XCTAssertEqual(underHeadline(20, viewport: 40, lines: 1), 23)
        XCTAssertEqual(underHeadline(20, viewport: 40, lines: 2), 23, "the first smaller line's end is at the bottom edge")
        XCTAssertEqual(underHeadline(36, viewport: 40, lines: 2), 38)
        XCTAssertEqual(underHeadline(19, viewport: 20, lines: 1), 20, "the headline's second line")
        XCTAssertEqual(ScrollLines.rest(offset: 30, line: 20, end: -5), 0, "nothing to scroll")
    }
}
