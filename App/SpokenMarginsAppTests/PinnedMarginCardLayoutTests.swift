import SessionKit
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// Verification of #3597's last Done-when item: the pinned Margin card is checked for each stage, at the default and at a
/// large Dynamic Type size (#1933). `PinnedMarginCardBody` is drawn with no model, one card per stage `PinnedMarginCard`
/// can produce, at the 393 pt phone's width and the 375 pt iPhone SE's. For each:
///
/// - the buttons' accessibility labels are the actions' titles (the words and the buttons agree on screen too);
/// - the headline and the detail are not empty;
/// - the card stays under a height budget that leaves room for the rest of the Now screen;
/// - every button is whole inside the card, so a capped card never hides a button below its edge;
/// - every button is at least 44 pt tall;
/// - no button title and no headline is cut or shrunk (#5707).
///
/// SwiftUI vends its accessibility tree only when an assistive client runs, so the class turns accessibility automation
/// on first, as `AccessibilityFixProofTests` does. The test runs in a simulator only.
@MainActor
final class PinnedMarginCardLayoutTests: XCTestCase {
    private static let widths: [CGFloat] = [393, 375]
    private static let windowHeight: CGFloat = 852
    /// The card's padding on each side: 22 pt outside its background and 12 pt inside it. A button row is the width less twice this.
    private static let cardInset: CGFloat = 34
    /// The card sits above the title, the transport and the Auto-play row, which together need about half the 852 pt screen
    /// at the largest sizes it is meant to hold (the transport is two 44 pt rows with a scrubber, the Auto-play row about 60 pt,
    /// the title block and the safe areas the rest). At the default size the card was one headline line, two detail lines
    /// and one 44 pt row in 200 pt; since #5707 nothing is cut, so a friend's run-up takes two rows of buttons and a long
    /// name three, under a headline that wraps: 320 pt, about 38% of the 852 pt screen and 48%
    /// of the 667 pt iPhone SE's. At accessibility3, where the buttons stack
    /// and the words wrap, it gets 430 pt (half the screen). Uncapped, a long name there drew the card 920 pt tall (first
    /// lane run, 2026-11-10); the words now scroll inside `PinnedMarginCardBody.maxContentHeight`.
    private static let budgets: [(size: DynamicTypeSize, label: String, maxHeight: CGFloat)] = [
        (.large, "large", 320),
        (.accessibility3, "accessibility3", 430),
    ]
    private static let minimumTap: CGFloat = 44
    private static let longName = "Alexandria Bartholomew-Featherstonehaugh the Third"
    private static var automationWasEnabled: Int32?

    override class func setUp() {
        super.setUp()
        automationWasEnabled = AccessibilityAutomation.enable()
    }

    override class func tearDown() {
        if let automationWasEnabled { AccessibilityAutomation.set(automationWasEnabled) }
        super.tearDown()
    }

    /// Every stage, for the friend's Margin with a short name, for a long name, for a review and for the listener's own.
    private static func cards(name: String = "Cole") -> [(name: String, card: PinnedMarginCard, isReview: Bool)] {
        let seek = NextMarginPress.seekToLeadIn(mediaTimeMs: 60_000)
        var found: [(String, PinnedMarginCard, Bool)] = []
        for (who, subject) in [("short", PinnedMarginCard.Subject.friend(name)), ("long", .friend(longName)), ("own", .yours)] {
            let stages: [(String, PinnedMarginCard.Stage, PinnedMarginCard.Run, NextMarginPress)] = [
                ("speaking", .speaking, .none, .unavailable),
                ("reading", .reading, .none, .unavailable),
                ("voicePaused", .voicePaused, .none, .unavailable),
                ("loading", .loading, .none, .unavailable),
                ("failed", .failed, .none, .unavailable),
                ("comingUp", .comingUp(msRemaining: 8_000), .none, .unavailable),
                ("waitingForTap", .waitingForTap, .none, .unavailable),
                ("upNext playsByItself", .upNext(msRemaining: 120_000, arrival: .playsByItself), .none, seek),
                ("upNext toneThenTap", .upNext(msRemaining: 120_000, arrival: .toneThenTap), .none, seek),
                ("upNext onRequest", .upNext(msRemaining: 120_000, arrival: .onRequest), .none, .playMarginNow),
                ("upNext announcedUnheard", .upNext(msRemaining: 120_000, arrival: .announcedUnheard), .none, .playMarginNow),
                ("upNext waitsForYou", .upNext(msRemaining: 120_000, arrival: .waitsForYou), .none, .playMarginNow),
                ("upNext no button", .upNext(msRemaining: nil, arrival: .playsByItself), .none, .unavailable),
                ("answerSaved", .answerSaved(atMs: 65_000, sentTo: "Cole"), .none, .unavailable),
                // The saved-answer card with a long name, which draws the inline share icon (#3905). The height budgets above
                // bound it at accessibility3; the icon itself is proved by the Test Desk's screenshots, not by this table.
                ("answerSaved long name", .answerSaved(atMs: 65_000, sentTo: longName), .none, .unavailable),
                ("savedHere", .savedHere(atMs: 65_000), .none, .unavailable),
                ("hearItLand comingUp", .comingUp(msRemaining: 5_000), .hearItLand, .unavailable),
                ("lastMargin", .lastMargin(senders: 1), .none, .unavailable),
                ("lastMargin many", .lastMargin(senders: 3), .none, .unavailable),
                ("moment comingUp", .comingUp(msRemaining: 8_000), .moment, .unavailable),
                ("review speaking", .speaking, .review, .skipVoice),
                ("review comingUp far", .comingUp(msRemaining: 8_000), .review, seek),
                ("review comingUp near", .comingUp(msRemaining: 8_000), .review, .playMarginNow),
            ]
            for (stageName, stage, run, press) in stages {
                let card = PinnedMarginCard(
                    subject: subject, stage: stage, position: "2 of 3", voiceTime: "0:14 of 0:41", noun: .episode,
                    nextPress: press, run: run)
                found.append(("\(who) \(stageName)", card, run == .review))
            }
        }
        return found.map { (name: $0.0, card: $0.1, isReview: $0.2) } + startEarlierCards(name: name)
    }

    /// The stages that carry "Start a minute earlier" (#4171), for a friend with a short and a long name. The listener's own
    /// Margin never has it, so it has no rows here.
    private static func startEarlierCards(name: String = "Cole") -> [(name: String, card: PinnedMarginCard, isReview: Bool)] {
        var found: [(name: String, card: PinnedMarginCard, isReview: Bool)] = []
        for (who, subject) in [("short", PinnedMarginCard.Subject.friend(name)), ("long", .friend(longName))] {
            let stages: [(String, PinnedMarginCard.Stage, PinnedMarginCard.Run, NextMarginPress)] = [
                ("speaking", .speaking, .none, .unavailable),
                ("moment speaking", .speaking, .moment, .skipVoice),
                ("review speaking", .speaking, .review, .skipVoice),
                ("moment comingUp", .comingUp(msRemaining: 8_000), .moment, .unavailable),
                ("review comingUp near", .comingUp(msRemaining: 8_000), .review, .playMarginNow),
            ]
            for (stageName, stage, run, press) in stages {
                let card = PinnedMarginCard(
                    subject: subject, stage: stage, position: "2 of 3", voiceTime: "0:14 of 0:41", noun: .episode,
                    nextPress: press, run: run, canStartEarlier: true)
                found.append((name: "\(who) \(stageName) with Start a minute earlier", card: card, isReview: run == .review))
            }
        }
        return found
    }

    func testEveryStageHoldsItsWordsButtonsAndHeightAtDefaultAndLargeText() async throws {
        let cards = Self.cards()
        XCTAssertGreaterThan(cards.count, 40, "the stage table shrank")
        for width in Self.widths {
            for (size, sizeLabel, maxHeight) in Self.budgets {
                for (name, card, isReview) in cards {
                    let context = "\(name) at \(sizeLabel), \(Int(width)) pt"
                    let detail = card.detail
                    XCTAssertFalse(card.headline.isEmpty, "\(context): the headline is empty")
                    XCTAssertFalse(detail.isEmpty, "\(context): the detail is empty")
                    let body = PinnedMarginCardBody(
                        card: card, detail: detail, isReview: isReview, navigationLocked: false, perform: { _ in })
                    let height = Self.height(of: body, size: size, width: width)
                    XCTAssertLessThanOrEqual(height, maxHeight, "\(context): the card is \(height) pt tall; the budget is \(maxHeight) pt")

                    let mounted = try mount(body, size: size, width: width)
                    defer { mounted.close() }
                    let detailNode = try await mounted.waitForNode("\(context): the detail line") { $0.identifier == "marginCard.detail" }
                    // The saved-answer card draws an inline share icon in its detail (#3905); VoiceOver still reads the shipped words.
                    XCTAssertEqual(detailNode.label, detail, "\(context): the detail's spoken label is not the card's plain words")
                    let buttons = mounted.nodes().filter { $0.traits.contains(.button) }
                        // Side by side, two buttons' tops differ by a rounding error.
                        .sorted { ($0.frame.midY.rounded(), $0.frame.minX) < ($1.frame.midY.rounded(), $1.frame.minX) }
                    // At accessibility3 "Start a minute earlier" is left off (#4171): the card draws `shownActions`, not every action.
                    // The rows can put a quiet exit beside the main button (#5707), so the order on screen may differ from
                    // `shownActions`, but the main button always comes first.
                    let shown = card.shownActions(atAccessibility3OrLarger: size >= .accessibility3).map(\.title)
                    XCTAssertEqual(buttons.map { $0.label ?? "" }.sorted(), shown.sorted(),
                                   "\(context): the buttons' labels differ from the actions' titles")
                    XCTAssertEqual(buttons.first?.label, shown.first, "\(context): the first button drawn is not the card's main one")
                    for button in buttons {
                        // `mount` draws the card from the window's top, so the card spans 0 to `height`.
                        XCTAssertLessThanOrEqual(button.frame.maxY, height + 1,
                                                 "\(context): \"\(button.label ?? "")\" ends at \(button.frame.maxY) pt, below the \(height) pt card")
                        XCTAssertAtLeastPoints(button.frame.height, Self.minimumTap,
                                               "\(context): \"\(button.label ?? "")\" is \(button.frame.height) pt tall")
                        XCTAssertAtLeastPoints(button.frame.width, Self.minimumTap,
                                               "\(context): \"\(button.label ?? "")\" is \(button.frame.width) pt wide")
                    }
                }
            }
        }
    }

    /// #4175: the countdown card's detail can now be the copy-length note, about 85 characters against the generic
    /// caution's 53. The longest note (a 14-character name, the biggest difference said in seconds) must keep every
    /// countdown stage under the same height budgets. If this breaks the `.large` budget, the fix is the short wording
    /// the Design on #4175 names: "Your copy is about 35 seconds shorter than Cole's." and, far apart, "Your copy is about
    /// 20 minutes shorter than Cole's; Margins may not line up.", not a taller budget.
    func testTheLongestCopyLengthNoteKeepsTheCountdownCardUnderItsBudgets() throws {
        let note = try XCTUnwrap(SharedMarginPlacementWording.pinnedCardLine(
            for: .roughly(mediaTimeMs: 300_000), atSenderClock: true, senderCopyMs: 1_800_000, listenerCopyMs: 1_915_000,
            subject: .friend("Fourteen chars")))
        XCTAssertTrue(note.contains("about 115 seconds longer than Fourteen chars's"), note)
        let cards = Self.cards().filter {
            !$0.name.hasPrefix("own") && ($0.name.hasSuffix("upNext playsByItself") || $0.name.hasSuffix("upNext toneThenTap"))
        }
        XCTAssertEqual(cards.count, 4, "the countdown stages the note can appear on")
        for width in Self.widths {
            for (size, sizeLabel, maxHeight) in Self.budgets {
                for (name, card, isReview) in cards {
                    let body = PinnedMarginCardBody(
                        card: card, detail: note, isReview: isReview, navigationLocked: false, perform: { _ in })
                    let height = Self.height(of: body, size: size, width: width)
                    XCTAssertLessThanOrEqual(height, maxHeight, "\(name) at \(sizeLabel), \(Int(width)) pt, with the longest note: \(height) pt; the budget is \(maxHeight) pt")
                }
            }
        }
    }

    /// #4171 Design: the stages with "Start a minute earlier" also hold at the largest size below the accessibility sizes,
    /// where it is still drawn (three stacked buttons in the run-up). The budget there is the accessibility3 one, half the
    /// screen. If a row goes over, the Design says to stop and report it, not to trim the other buttons.
    func testTheStartEarlierRowsFitAtTheLargestTextSizeThatStillShowsIt() throws {
        let cards = Self.startEarlierCards()
        XCTAssertEqual(cards.count, 10)
        for width in Self.widths {
            for (name, card, isReview) in cards {
                XCTAssertTrue(card.shownActions(atAccessibility3OrLarger: false).contains { $0.job == .startEarlier }, name)
                XCTAssertFalse(card.shownActions(atAccessibility3OrLarger: true).contains { $0.job == .startEarlier }, name)
                let body = PinnedMarginCardBody(card: card, detail: card.detail, isReview: isReview, navigationLocked: false, perform: { _ in })
                let height = Self.height(of: body, size: .xxxLarge, width: width)
                XCTAssertLessThanOrEqual(height, 430, "\(name) at xxxLarge, \(Int(width)) pt: \(height) pt; the budget is 430 pt")
            }
        }
    }

    /// #5707: in a friend's run-up the one row cut "Skip to Cole now" and "Start a minute earlier" to "Skip t…" and
    /// "Start…", and a long name cut the headline. For every stage, three names, both widths, the default size, the
    /// largest non-accessibility size and accessibility3, where titles wrap: each button is as wide as its title on one line, or spans its row and is as tall as
    /// its title wrapped to that width; the headline is as tall as its words wrapped to its width. A shrunk title fails too.
    func testNoButtonOrHeadlineIsCut() async throws {
        let cards = Self.cards(name: "Sam") + Self.cards(name: "Sam (synthetic)").filter { $0.name.hasPrefix("short") }
        for width in Self.widths {
            for (size, sizeLabel) in [(DynamicTypeSize.large, "large"), (.xxxLarge, "xxxLarge"), (.accessibility3, "accessibility3")] {
                // Upright at the accessibility sizes the card's type stops at xxxLarge, its sides are 16 + 10 pt, and Dismiss
                // may share the first main button's row (#6798, #6771).
                let isTight = PinnedMarginCardBody.isTight(textSize: size, onItsSide: false)
                let drawn = isTight ? DynamicTypeSize.xxxLarge : size
                let rowWidth = width - 2 * (isTight ? 26 : Self.cardInset)
                for (name, card, isReview) in cards {
                    let context = "\(name), \"\(card.headline)\", at \(sizeLabel), \(Int(width)) pt"
                    let body = PinnedMarginCardBody(
                        card: card, detail: card.detail, isReview: isReview, navigationLocked: false, perform: { _ in })
                    let mounted = try mount(body, size: size, width: width)
                    defer { mounted.close() }
                    let headline = try await mounted.waitForNode("\(context): the headline") { $0.label == card.headline }
                    let wrappedHeadline = Self.size(of: Text(card.headline).font(.headline), size: drawn, width: headline.frame.width + 1)
                    XCTAssertAtLeastPoints(headline.frame.height + 0.5, wrappedHeadline.height,
                                           "\(context): the headline is \(headline.frame.height) pt tall; its words need \(wrappedHeadline.height) pt: cut")

                    let actions = card.shownActions(atAccessibility3OrLarger: size >= .accessibility3)
                    let buttons = mounted.nodes().filter { $0.traits.contains(.button) }
                    for button in buttons {
                        let title = button.label ?? ""
                        guard let action = actions.first(where: { $0.title == title }) else {
                            XCTFail("\(context): a button \"\(title)\" that is not one of the card's actions")
                            continue
                        }
                        let oneLine = Self.size(of: Self.title(action), size: drawn).width
                        if PointSizeCheck.meets(button.frame.width + 0.5, atLeast: oneLine) { continue }
                        if isTight, action.prominence != .quiet,
                           buttons.contains(where: { $0.label != title && abs($0.frame.midY - button.frame.midY) < 1 }) {
                            // The shared row's title on two lines, without its picture.
                            let twoLines = Self.size(of: Self.words(action), size: drawn, width: button.frame.width).height
                            XCTAssertAtLeastPoints(button.frame.height + 0.5, twoLines,
                                                   "\(context): \"\(title)\" beside another button is \(button.frame.height) pt tall; its title wrapped needs \(twoLines) pt: cut")
                            continue
                        }
                        XCTAssertAtLeastPoints(button.frame.width + 0.5, rowWidth,
                                               "\(context): \"\(title)\" is \(button.frame.width) pt wide, its title needs \(oneLine) pt, and it does not span its \(rowWidth) pt row: cut")
                        let wrapped = Self.size(of: Self.title(action), size: drawn, width: button.frame.width).height
                        XCTAssertAtLeastPoints(button.frame.height + 0.5, wrapped,
                                               "\(context): \"\(title)\" is \(button.frame.height) pt tall; its title wrapped needs \(wrapped) pt: cut")
                    }
                }
            }
        }
    }

    /// #5707 Design: "Start a minute earlier" stays in one place when the run-up becomes the voice, so the listener's finger
    /// finds it in both. The two cards get the same detail line, so only the buttons can move it.
    func testStartEarlierKeepsItsPlaceFromTheRunUpToTheVoice() async throws {
        let sam = PinnedMarginCard.Subject.friend("Sam")
        let runUp = PinnedMarginCard(
            subject: sam, stage: .comingUp(msRemaining: 18_000), position: "2 of 3", voiceTime: "0:14 of 0:41", noun: .episode,
            nextPress: .playMarginNow, run: .review, canStartEarlier: true)
        let speaking = PinnedMarginCard(
            subject: sam, stage: .speaking, position: "2 of 3", voiceTime: "0:14 of 0:41", noun: .episode,
            nextPress: .skipVoice, run: .review, canStartEarlier: true)
        var frames: [CGRect] = []
        for card in [runUp, speaking] {
            let body = PinnedMarginCardBody(card: card, detail: speaking.detail, isReview: true, navigationLocked: false, perform: { _ in })
            let mounted = try mount(body, size: .large, width: 393)
            defer { mounted.close() }
            frames.append(try await mounted.waitForNode("Start a minute earlier on \"\(card.headline)\"") {
                $0.identifier == "marginCard.startEarlier"
            }.frame)
        }
        XCTAssertEqual(frames[0].minY, frames[1].minY, accuracy: 1, "the run-up's \(frames[0]) and the voice's \(frames[1])")
        XCTAssertEqual(frames[0].minX, frames[1].minX, accuracy: 1, "the run-up's \(frames[0]) and the voice's \(frames[1])")
        XCTAssertEqual(frames[0].width, frames[1].width, accuracy: 1, "the run-up's \(frames[0]) and the voice's \(frames[1])")
    }

    /// #3984: iOS 26.5 measured a 44 pt button as 43.999999999999986. The check forgives that rounding and nothing more.
    func testTheTapSizeCheckForgivesRoundingAndStillFailsAShortButton() {
        XCTAssertTrue(PointSizeCheck.meets(44, atLeast: 44))
        XCTAssertTrue(PointSizeCheck.meets(43.999999999999986, atLeast: 44), "the iOS 26.5 reading")
        XCTAssertTrue(PointSizeCheck.meets(44.5, atLeast: 44))
        XCTAssertFalse(PointSizeCheck.meets(43.99, atLeast: 44), "0.01 pt short is short")
        XCTAssertFalse(PointSizeCheck.meets(43.5, atLeast: 44))
        XCTAssertFalse(PointSizeCheck.meets(43, atLeast: 44))
        XCTAssertFalse(PointSizeCheck.meets(0, atLeast: 44))
    }

    // MARK: - The link note card at large text (#6917)

    private static let linkNoteWords = String(
        String(repeating: "Storage only pays when prices swing, and here they barely do. ", count: 3).prefix(140))

    private static func linkNoteBody() throws -> PinnedMarginCardBody {
        let note = QuoteLinkNotes.Note(
            id: QuoteLinkNotes.arrivingId(2), number: 2, note: linkNoteWords, quote: nil, timeMs: 1_865_000, heard: false)
        let card = try XCTUnwrap(QuoteLinkNotes.landing(note, itemId: "item-1")).card(noun: .episode)
        return PinnedMarginCardBody(card: card, detail: card.detail, isReview: false, navigationLocked: false, perform: { _ in })
    }

    /// The frame of the first scroll view drawn under `view`, in window coordinates.
    private static func scrollFrame(in view: UIView) -> CGRect? {
        if view is UIScrollView { return view.convert(view.bounds, to: nil) }
        return view.subviews.lazy.compactMap { scrollFrame(in: $0) }.first
    }

    /// At accessibility5 "Link note · about 31:05" and a Dismiss row filled the card, and the note's scroll got nothing.
    /// The caps are the player's on an iPhone 17 (about 242 pt), an iPhone SE (about 163) and its floor.
    func testTheLinkNoteCardShowsTheNotesFirstLineAtTheLargestSize() async throws {
        let body = try Self.linkNoteBody()
        let line = UIFont.preferredFont(
            forTextStyle: .footnote,
            compatibleWith: UITraitCollection(preferredContentSizeCategory: .accessibilityExtraExtraExtraLarge)).lineHeight
        for width in [CGFloat(375), 402] {
            for cap in [CGFloat(120), 163, 242] {
                let context = "cap \(Int(cap)), \(Int(width)) pt"
                let mounted = try mount(body.environment(\.pinnedCardCap, cap), size: .accessibility5, width: width)
                defer { mounted.close() }
                let detail = try await mounted.waitForNode("\(context): the note") { $0.identifier == "marginCard.detail" }
                let dismiss = try await mounted.waitForNode("\(context): Dismiss") { $0.identifier == "marginCard.silent.dismiss" }
                // The part of the note on screen: inside the scroll view's own frame. An accessibility frame would
                // include the words scrolled out of sight.
                let area = try XCTUnwrap(Self.scrollFrame(in: mounted.window), "\(context): the note has no scroll")
                let seen = detail.frame.intersection(area)
                XCTAssertFalse(seen.isNull, "\(context): none of the note shows")
                XCTAssertAtLeastPoints((seen.isNull ? 0 : seen.height) + 0.5, line, "\(context): less than a line of the note shows")
                XCTAssertEqual(seen.isNull ? -1 : seen.minY, detail.frame.minY, accuracy: 1, "\(context): the note doesn't start at its first line")

                let height = UIHostingController(rootView: body.environment(\.pinnedCardCap, cap).environment(\.dynamicTypeSize, .accessibility5))
                    .sizeThatFits(in: CGSize(width: width, height: 4_000)).height
                XCTAssertLessThanOrEqual(height, cap + 40 + 1, "\(context): the card is \(height) pt tall")
                XCTAssertAtLeastPoints(dismiss.frame.width, Self.minimumTap, "\(context): Dismiss is narrow")
                XCTAssertAtLeastPoints(dismiss.frame.height, Self.minimumTap, "\(context): Dismiss is short")
                XCTAssertLessThanOrEqual(dismiss.frame.maxY, height + 1, "\(context): Dismiss is cut")
                XCTAssertGreaterThanOrEqual(dismiss.frame.minY, 0, "\(context): Dismiss is cut")
            }
        }
    }

    /// Under a card in the pinned slot the floating card has only what is left, here 200 pt: ✕ stays whole inside it.
    func testTheFloatingLinkNoteCardKeepsDismissWholeInAShorterRoom() async throws {
        let body = try Self.linkNoteBody()
        let floating = Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
            .floatingCard(maxHeight: 200) { body.environment(\.pinnedCardCap, 160) }
        let mounted = try mount(floating, size: .accessibility5, width: 375)
        defer { mounted.close() }
        let dismiss = try await mounted.waitForNode("Dismiss") { $0.identifier == "marginCard.silent.dismiss" }
        XCTAssertAtLeastPoints(dismiss.frame.height, Self.minimumTap, "Dismiss is short")
        XCTAssertLessThanOrEqual(dismiss.frame.maxY, 200, "Dismiss is below the room")
        let scroll = try XCTUnwrap(Self.scrollFrame(in: mounted.window), "the note has no scroll")
        XCTAssertLessThanOrEqual(scroll.maxY, 200, "the note runs past the room")
    }

    /// Test Desk on #6730's 9eadad8: where the player draws no floating card (a friend's card fills the slot at an
    /// accessibility size) it passes no cap, and the empty card fell to its scroll view, which filled the pane under the
    /// friend's card as a "Vertical scroll bar" on the card's background. With nothing to draw, nothing is drawn.
    func testAFloatingCardWithNothingToDrawDrawsNoScrollOverThePane() async throws {
        let drawsNothing = false
        let page = Text("The page").accessibilityIdentifier("page").frame(maxWidth: .infinity, maxHeight: .infinity)
            .floatingCard(maxHeight: nil) { if drawsNothing { Text("A card") } }
        let mounted = try mount(page, size: .accessibility5, width: 302)
        defer { mounted.close() }
        _ = try await mounted.waitForNode("the page") { $0.identifier == "page" }
        XCTAssertNil(Self.scrollFrame(in: mounted.window), "a scroll view is drawn over the pane")
        XCTAssertFalse(mounted.nodes().contains { ($0.label ?? "").contains("scroll bar") }, "a scroll bar is in the accessibility tree")
    }

    /// Below the accessibility sizes the card is as it was: the "Dismiss" button and the full headline.
    func testTheLinkNoteCardKeepsItsShapeBelowTheAccessibilitySizes() async throws {
        let body = try Self.linkNoteBody()
        for size in [DynamicTypeSize.large, .xxxLarge] {
            let mounted = try mount(body, size: size, width: 375)
            defer { mounted.close() }
            let dismiss = try await mounted.waitForNode("Dismiss at \(size)") { $0.label == "Dismiss" && $0.traits.contains(.button) }
            let headline = try await mounted.waitForNode("the headline at \(size)") { $0.label == "Link note · about 31:05" }
            // The large-text card's ✕ is beside its heading; this one's Dismiss is a row under the words, which may scroll.
            XCTAssertGreaterThanOrEqual(dismiss.frame.minY, headline.frame.maxY, "Dismiss is beside the headline at \(size)")
            XCTAssertLessThanOrEqual(Self.height(of: body, size: size, width: 375), 430)
        }
    }

    /// #6917 Design rule 7 and #6959: on its side the link note card's words take the pane's type cap, as every other card
    /// there does. At accessibility5 on an iPhone SE on its side the desk saw its label cut to "Link n…" (on #6933's
    /// 4d8524b75), drawn at the label's own accessibility3 cap in the 302 pt pane.
    func testOnItsSideTheLinkNoteCardTakesThePanesTypeCapAndKeepsItsLabelWhole() async throws {
        let body = try Self.linkNoteBody()
        let capped = UIFont.preferredFont(
            forTextStyle: .footnote,
            compatibleWith: UITraitCollection(preferredContentSizeCategory: .extraExtraExtraLarge))
        let labelWidth = (QuoteLinkNotes.name as NSString)
            .size(withAttributes: [.font: UIFont.systemFont(ofSize: capped.pointSize, weight: .semibold)]).width
        let mounted = try mount(body.environment(\.playerSplitPane, true).environment(\.pinnedCardCap, 163), size: .accessibility5, width: 302)
        defer { mounted.close() }
        let label = try await mounted.waitForNode("the label") { $0.identifier == "marginCard.headline" }
        XCTAssertLessThanOrEqual(label.frame.height, capped.lineHeight + 1, "the label is drawn past the pane's cap: \(label.frame)")
        XCTAssertAtLeastPoints(label.frame.width + 0.5, labelWidth, "the label is cut: \(label.frame)")
        _ = try await mounted.waitForNode("Dismiss") { $0.identifier == "marginCard.silent.dismiss" }
    }

    // MARK: - Drawing

    /// #5490, Test Desk on fb442ee: on an iPhone SE on its side at accessibility2 and accessibility5, Ben (synthetic
    /// test)'s countdown card ("Margin from Ben (synthetic test) in 2:53", "3 of 3") showed its headline cut by its own
    /// "Skip to just before Ben": the words scrolled inside the card's cap and only "Margin / from Ben" showed, because "3 of
    /// 3" beside the headline left it 120 pt and three lines. The count now starts the detail line (2026-12-22 ruling). The card is
    /// drawn here as the player draws it on its side: the SE pane's width, the 75% rule's cap, and `playerSplitPane` on.
    ///
    /// #5490 Design ruling, fifth amendment and its addendum (2026-12-22, answering the audit on 0687557): the card never
    /// cuts its headline or buttons, and it stays above Next Margin. Ben's countdown is checked at xxxLarge and at
    /// accessibility sizes: the headline whole (as tall as with no cap) and above the first button, every button inside
    /// the card, and the card above Next Margin's top as the Test Desk measured it. A failure reports the heights. The
    /// cards with Listen and Dismiss are in `testOnItsSideOnAnIPhoneSEACardWithDismissKeepsItsButtonsOnOneRowUnderEveryPill`.
    func testOnItsSideOnAnIPhoneSEAFriendsCountdownCardShowsItsWholeHeadline() async throws {
        // The SE on its side: the pane beside the column is 302 pt wide and 293 pt tall under the switch (#5490 Design).
        let paneWidth: CGFloat = 302
        let paneContent = 293.0
        let cap = CGFloat(PlayerSplitLayout.pinnedCardMaxContentHeight(paneContent: paneContent))
        // Ben's card as the desk saw it, and the ruling's longer case: a long name and a two-digit count (2026-12-22).
        let cards = [("Ben (synthetic test)", 173_000, "3 of 3"), ("Christopher Alexander", 773_000, "12 of 14")].map { name, ms, count in
            (name: "\(name)'s countdown card", card: PinnedMarginCard(
                subject: .friend(name), stage: .upNext(msRemaining: ms, arrival: .playsByItself),
                position: count, noun: .episode, nextPress: NextMarginPress.seekToLeadIn(mediaTimeMs: 60_000)))
        }
        for (name, card) in cards { for size in [DynamicTypeSize.xxxLarge, .accessibility2, .accessibility5] {
            let context = "\(name) on an iPhone SE on its side at \(size), cap \(Int(cap)) pt"
            let body = PinnedMarginCardBody(card: card, detail: card.detail, isReview: false, navigationLocked: false, perform: { _ in })
            let words = UIHostingController(rootView: body.environment(\.dynamicTypeSize, size).environment(\.playerSplitPane, true))
                .sizeThatFits(in: CGSize(width: paneWidth, height: .greatestFiniteMagnitude)).height
            let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            func mount(cap: CGFloat?) -> MountedTree {
                let previousKeyWindow = scene.windows.first { $0.isKeyWindow }
                let host = UIHostingController(rootView: AnyView(
                    body.environment(\.dynamicTypeSize, size).environment(\.playerSplitPane, true).environment(\.pinnedCardCap, cap)
                        .frame(maxHeight: .infinity, alignment: .top)))
                host.safeAreaRegions = []
                let window = UIWindow(windowScene: scene)
                window.frame = CGRect(x: 0, y: 0, width: paneWidth, height: cap == nil ? 2_000 : CGFloat(paneContent))
                window.rootViewController = host
                window.makeKeyAndVisible()
                return MountedTree(window: window, previousKeyWindow: previousKeyWindow)
            }
            let whole = mount(cap: nil)
            let wholeHeadline = try await whole.waitForNode("\(context): the uncapped headline") { Self.isHeadline($0) }.frame
            whole.close()
            let mounted = mount(cap: cap)
            defer { mounted.close() }
            let headline = try await mounted.waitForNode("\(context): the headline") { Self.isHeadline($0) }.frame
            let nodes = mounted.nodes()
            let cardFrame = nodes.first { $0.identifier == "marginCard" }?.frame ?? .null
            let buttons = nodes.filter { $0.traits.contains(.button) }.map(\.frame)
            let buttonTop = buttons.map(\.minY).min() ?? .infinity
            let measured = "measured: uncapped card \(Int(words.rounded(.up))) pt; card \(cardFrame); headline \(headline); "
                + "buttons \(buttons.map { "\($0)" }.joined(separator: ", "))"
            XCTAssertLessThanOrEqual(headline.maxY, buttonTop + 0.5,
                                     "\(context): the headline at \(headline) runs under the first button at y \(buttonTop); \(measured)")
            XCTAssertGreaterThanOrEqual(headline.height, wholeHeadline.height - 0.5,
                                        "\(context): the headline is \(headline.height) pt under the cap, \(wholeHeadline.height) pt whole; \(measured)")
            XCTAssertFalse(buttons.isEmpty, "\(context): no button is drawn; \(measured)")
            for button in buttons where !cardFrame.insetBy(dx: -0.5, dy: -0.5).contains(button) {
                XCTFail("\(context): the button at \(button) is not whole in the card \(cardFrame); \(measured)")
            }
            // The `marginCard` node is the card inside its outer 8 pt top and bottom: with them it stays above Next
            // Margin's top, the most the slot may take.
            XCTAssertLessThanOrEqual(cardFrame.height + 16, Self.seRoomAbovePill + 0.5,
                                     "\(context): the card reaches Next Margin; \(measured)")
            // The count starts the line under the headline, not beside it, so the headline has the card's width (#5490
            // rulings: at every size on its side, fifth amendment's addendum).
            let position = nodes.first { $0.identifier == "marginCard.position" }?.frame
            if card.position != nil { XCTAssertNotNil(position, "\(context): the count is not drawn; \(measured)") }
            if let position {
                XCTAssertGreaterThanOrEqual(position.minY, headline.maxY - 0.5,
                                            "\(context): the count at \(position) is not under the headline at \(headline)")
            }
        } }
    }

    /// #6771: Dismiss sits beside Listen, so on an iPhone SE on its side a waiting card, a caught-up card and a stop trail's
    /// silent card fit under the pills that can float there. The rooms are the Design's table: the words and buttons get 181,
    /// 158 or 132 pt under a one, two or three-line pill, and 168, 143 or 117 at accessibility5. Where the headline and the
    /// buttons are taller than the room together, the buttons are whole, the headline's first line shows and the rest
    /// scrolls (`checkCapped`). The resting cards draw the fold chevron, which takes headline width.
    func testOnItsSideOnAnIPhoneSEACardWithDismissKeepsItsButtonsOnOneRowUnderEveryPill() async throws {
        func caughtUp(_ name: String, tell: String) -> PinnedMarginCard {
            PinnedMarginCard(subject: .friend(name), stage: .caughtUp(stillNew: 0, allReplies: false, shareText: tell), noun: .episode)
        }
        func silent(_ name: String) -> PinnedMarginCard {
            PinnedMarginCard(subject: .friend(name), stage: .silentHere(words: "A note at this stop", isApproximate: false),
                             position: "2 of 5", noun: .episode, stopTrailNext: "Next stop")
        }
        func waiting(_ name: String) -> PinnedMarginCard {
            PinnedMarginCard(subject: .friend(name), stage: .waitingForTap, position: "3 of 3", noun: .episode)
        }
        /// `needs`: the room its whole headline and its buttons take, from the Design's table; nil for a longer name.
        let rows: [(name: String, card: PinnedMarginCard, needs: CGFloat?)] = [
            ("Ben's waiting card", waiting("Ben"), 109),
            ("the waiting card with a longer name", waiting("Ben (synthetic test)"), 138),
            ("the caught-up card", caughtUp("Ben", tell: "Tell Ben"), 130),
            ("the caught-up card with a long name", caughtUp("Benjamin Oyelaran-Whitfield", tell: "Tell Benjamin"), nil),
            ("a stop trail's silent card", silent("Ben"), 130),
            ("a stop trail's silent card with a longer name", silent("Ben (synthetic test)"), nil),
        ]
        for (name, card, needs) in rows { for size in [DynamicTypeSize.xxxLarge, .accessibility2, .accessibility5] {
            let whole = try await wholeCard(card, size: size, width: 302, onItsSide: true)
            if let needs {
                XCTAssertLessThanOrEqual(whole.headline + 8 + whole.buttons, needs + 1,
                                         "\(name) at \(size): a \(whole.headline) pt headline and \(whole.buttons) pt of buttons; the Design's table has \(needs)")
            }
            for room in size == .accessibility5 ? [168, 143, 117] as [CGFloat] : [181, 158, 132] {
                let context = "\(name) on an iPhone SE on its side at \(size), \(Int(room)) pt for its words and buttons"
                try await checkCapped(card, size: size, width: 302, cap: room, onItsSide: true, whole: whole, context: context)
            }
        } }
    }

    /// #6798: upright at the accessibility sizes the card takes the same type cap and count line as on its side. In the room
    /// an iPhone SE (375 pt wide, 176 pt for words and buttons) and an iPhone 17 (402 wide, 233 pt) leave it, "Margin from
    /// Ada" is whole, a long name's first line is, and every button is whole inside the card.
    func testUprightAtTheAccessibilitySizesTheCardKeepsItsHeadlineAndButtonsInItsRoom() async throws {
        for (name, isShort) in [("Ada", true), ("Benjamin Oyelaran-Whitfield", false)] {
            let subject = PinnedMarginCard.Subject.friend(name)
            func card(_ stage: PinnedMarginCard.Stage, press: NextMarginPress, run: PinnedMarginCard.Run = .none,
                      startEarlier: Bool = false) -> PinnedMarginCard {
                PinnedMarginCard(subject: subject, stage: stage, position: "3 of 4", voiceTime: "0:14 of 0:41", noun: .episode,
                                 nextPress: press, run: run, canStartEarlier: startEarlier)
            }
            let seek = NextMarginPress.seekToLeadIn(mediaTimeMs: 60_000)
            let rows: [(name: String, card: PinnedMarginCard, fits: Bool)] = [
                ("coming up", card(.comingUp(msRemaining: 42_000), press: seek), isShort),
                ("coming up with Start a minute earlier",
                 card(.comingUp(msRemaining: 8_000), press: .playMarginNow, run: .review, startEarlier: true), false),
                ("speaking", card(.speaking, press: .skipVoice), isShort),
                ("waiting for a tap", card(.waitingForTap, press: .unavailable), isShort),
                ("between Margins", card(.upNext(msRemaining: 120_000, arrival: .playsByItself), press: seek), isShort),
            ]
            for row in rows { for size in [DynamicTypeSize.accessibility1, .accessibility5] {
                for (width, cap) in [(375, 176), (402, 233)] as [(CGFloat, CGFloat)] {
                    let context = "\(name)'s card \(row.name) at \(size), \(Int(width)) pt wide, \(Int(cap)) pt for its words and buttons"
                    let whole = try await wholeCard(row.card, size: size, width: width, onItsSide: false)
                    if row.fits {
                        XCTAssertLessThanOrEqual(whole.headline + 6 + whole.buttons, cap, "\(context): its headline and buttons don't fit")
                    }
                    try await checkCapped(row.card, size: size, width: width, cap: cap, onItsSide: false, whole: whole, context: context)
                }
            } }
        }
    }

    /// Test Desk on 831a5e4d, iPhone SE at the default size: a button cut through the countdown's second line. In a room a
    /// few points too short for the words, the ones that don't fit are a whole line away, and a scroll says so.
    func testAtTheDefaultSizeNoButtonCutsALineOfTheWords() async throws {
        let card = PinnedMarginCard(
            subject: .friend("Ada"), stage: .comingUp(msRemaining: 42_000), position: "1 of 4", voiceTime: nil, noun: .episode,
            nextPress: .seekToLeadIn(mediaTimeMs: 60_000), run: .review, canStartEarlier: true)
        let size = DynamicTypeSize.large, width: CGFloat = 375, gap: CGFloat = 8
        let uncapped = try mountCard(card, size: size, width: width, cap: nil, onItsSide: false)
        _ = try await uncapped.waitForNode("the uncapped detail") { $0.identifier == "marginCard.detail" }
        let whole = uncapped.nodes()
        uncapped.close()
        let head = try XCTUnwrap(whole.first { Self.isHeadline($0) }).frame
        let bottom = try XCTUnwrap(Self.buttons(of: card, size: size, in: whole).map(\.frame.maxY).max())
        let line = UIFont.preferredFont(
            forTextStyle: .footnote, compatibleWith: UITraitCollection(preferredContentSizeCategory: .large)).lineHeight
        for short in [4, 9, 15] as [CGFloat] {
            let mounted = try mountCard(card, size: size, width: width, cap: bottom - head.minY - short, onItsSide: false)
            defer { mounted.close() }
            let scroll = try await mounted.waitForNode("\(short) pt short: the scroll") { $0.identifier == "marginCard.noteScroll" }.frame
            let nodes = mounted.nodes()
            let buttonsTop = try XCTUnwrap(Self.buttons(of: card, size: size, in: nodes).map(\.frame.minY).min())
            XCTAssertLessThanOrEqual(scroll.maxY, buttonsTop + 0.5, "\(short) pt short: the words run under a button")
            // The scroll holds the detail alone, under a headline that stays put, or both. Past the headline it ends on a whole
            // detail line, or before the first, with up to 8 pt of clear room under it.
            let holdsHeadline = scroll.minY < head.maxY - 1
            let detail = scroll.height - (holdsHeadline ? head.height + gap : 0)
            let over = detail.truncatingRemainder(dividingBy: line)
            XCTAssertTrue(detail <= 0.5 || over <= 8.5 || over >= line - 0.5,
                          "\(short) pt short: \(detail) pt of \(line) pt detail lines show, in a scroll at \(scroll)")
        }
    }

    /// Test Desk on 789d36ec, iPhone SE: a flick to the end of the countdown's words rested short of it, with the last line's
    /// tails cut and the chevron still up. Ends the drag through the scroll view's delegate, as a finger leaving does.
    func testWordsScrolledToTheirEndShowTheLastLineWholeAndNoChevron() async throws {
        let card = PinnedMarginCard(
            subject: .friend("Ada"), stage: .comingUp(msRemaining: 42_000), position: "1 of 4", voiceTime: nil, noun: .episode,
            nextPress: .seekToLeadIn(mediaTimeMs: 60_000), run: .review, canStartEarlier: true)
        let size = DynamicTypeSize.large, width: CGFloat = 375
        let uncapped = try mountCard(card, size: size, width: width, cap: nil, onItsSide: false)
        _ = try await uncapped.waitForNode("the uncapped detail") { $0.identifier == "marginCard.detail" }
        let bottom = try XCTUnwrap(Self.buttons(of: card, size: size, in: uncapped.nodes()).map(\.frame.maxY).max())
        let top = try XCTUnwrap(uncapped.nodes().first { Self.isHeadline($0) }).frame.minY
        uncapped.close()
        for short in [4, 9, 15] as [CGFloat] {
            PlayerSplitRoomProbe.moreWordsBelow = true
            let mounted = try mountCard(card, size: size, width: width, cap: bottom - top - short, onItsSide: false)
            defer { mounted.close() }
            _ = try await mounted.waitForNode("\(short) pt short: the scroll") { $0.identifier == "marginCard.noteScroll" }
            let scroll = try XCTUnwrap(Self.scrollView(in: mounted.window), "\(short) pt short: no scroll view")
            let end = scroll.contentSize.height - scroll.bounds.height
            XCTAssertGreaterThan(end, 1, "\(short) pt short: nothing to scroll")
            var rest = CGPoint(x: 0, y: end)
            let delegate = try XCTUnwrap(scroll.delegate)
            XCTAssertTrue(delegate.responds(to: #selector(UIScrollViewDelegate.scrollViewWillEndDragging(_:withVelocity:targetContentOffset:))),
                          "the scroll's resting place can't be asked for")
            delegate.scrollViewWillEndDragging?(scroll, withVelocity: .zero, targetContentOffset: &rest)
            XCTAssertEqual(rest.y, end, accuracy: 0.5, "\(short) pt short: it rests \(end - rest.y) pt before its end")
            scroll.setContentOffset(rest, animated: false)
            let deadline = ContinuousClock.now + .seconds(10)
            while PlayerSplitRoomProbe.moreWordsBelow, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(30)) }
            XCTAssertFalse(PlayerSplitRoomProbe.moreWordsBelow, "\(short) pt short: the chevron still says there is more")
        }
    }

    /// The Footnote card scrolls its note with the same view (#7112). A long note let go at, or a little before, its end
    /// rests at the end with its last line whole, the chevron goes, and the close button stays where it was.
    func testALongFootnoteScrolledToItsEndShowsItsLastLineWholeAndNoChevron() async throws {
        let note = FootnoteCard(
            label: "1", body: String(repeating: "A long note about where the figure came from and who counted it. ", count: 8))
        let line = UIFont.preferredFont(
            forTextStyle: .footnote, compatibleWith: UITraitCollection(preferredContentSizeCategory: .large)).lineHeight
        for width in [343, 370] as [CGFloat] {
            PlayerSplitRoomProbe.moreWordsBelow = true
            let mounted = try mount(FootnoteCardBody(card: note, reading: true), size: .large, width: width)
            defer { mounted.close() }
            let close = try await mounted.waitForNode("\(width) pt wide: the close button") { $0.identifier == "footnoteCard.close" }.frame
            let scroll = try XCTUnwrap(Self.scrollView(in: mounted.window), "\(width) pt wide: no scroll view")
            let end = scroll.contentSize.height - scroll.bounds.height
            XCTAssertGreaterThan(end, line, "\(width) pt wide: nothing to scroll")
            XCTAssertGreaterThanOrEqual(scroll.bounds.height, line, "\(width) pt wide: no room for a whole line")
            let delegate = try XCTUnwrap(scroll.delegate)
            XCTAssertTrue(delegate.responds(to: #selector(UIScrollViewDelegate.scrollViewWillEndDragging(_:withVelocity:targetContentOffset:))),
                          "the scroll's resting place can't be asked for")
            for short in [0, 5] as [CGFloat] {
                var rest = CGPoint(x: 0, y: end - short)
                delegate.scrollViewWillEndDragging?(scroll, withVelocity: .zero, targetContentOffset: &rest)
                XCTAssertEqual(rest.y, end, accuracy: 0.5, "\(width) pt wide, let go \(short) pt early: it rests \(end - rest.y) pt before its end")
            }
            scroll.setContentOffset(CGPoint(x: 0, y: end), animated: false)
            let deadline = ContinuousClock.now + .seconds(10)
            while PlayerSplitRoomProbe.moreWordsBelow, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(30)) }
            XCTAssertFalse(PlayerSplitRoomProbe.moreWordsBelow, "\(width) pt wide: the chevron still says there is more")
            let after = try XCTUnwrap(mounted.nodes().first { $0.identifier == "footnoteCard.close" }, "the close button went").frame
            XCTAssertEqual(after.minY, close.minY, accuracy: 0.5, "\(width) pt wide: the close button moved")
        }
    }

    private static func scrollView(in view: UIView) -> UIScrollView? {
        if let scroll = view as? UIScrollView { return scroll }
        for child in view.subviews { if let found = scrollView(in: child) { return found } }
        return nil
    }

    /// #7247, Test Desk on 831a5e4d: at the largest size on an iPhone SE "Want your Margins as text too?" showed only the tops
    /// of its first line above Yes. In the player's room the question is whole and both answers are on the card.
    func testTheSpeechQuestionIsWholeInAShortRoomAtTheLargestSize() async throws {
        for (width, cap) in [(375, 138), (402, 190)] as [(CGFloat, CGFloat)] {
            let card = SpeechAskCard(controller: .shared, gutter: 0).cardOverPage(cornerRadius: 12)
                .environment(\.pinnedCardCap, cap)
                .environmentObject(Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient()))
            let mounted = try mount(card, size: .accessibility5, width: width)
            defer { mounted.close() }
            let question = try await mounted.waitForNode("the question, \(Int(width)) pt wide") { $0.label == "Want your Margins as text too?" }.frame
            for id in ["speechAsk.yes", "speechAsk.notNow"] {
                let button = try XCTUnwrap(mounted.nodes().first { $0.identifier == id }, "\(Int(width)) pt: no \(id)").frame
                XCTAssertLessThanOrEqual(question.maxY, button.minY + 0.5, "\(Int(width)) pt: the question at \(question) runs under \(id) at \(button)")
                XCTAssertAtLeastPoints(button.height, Self.minimumTap, "\(Int(width)) pt: \(id) is short")
                XCTAssertTrue(button.minX >= 0 && button.maxX <= width, "\(Int(width)) pt: \(id) at \(button) runs off the screen")
            }
        }
    }

    /// #7112: while the player opens, its pane is narrow for a moment. The card kept the height its words had then, so it
    /// was drawn with a gap above its button, and the Now page hid because the room measured from the card was too tall.
    /// Widened, the card is as tall as one that was never narrow.
    func testACardThatWasNarrowForAMomentKeepsNoneOfThatHeight() async throws {
        let card = PinnedMarginCard(
            subject: .friend("Ben"), stage: .upNext(msRemaining: 120_000, arrival: .toneThenTap), position: "1 of 2",
            noun: .episode, nextPress: .seekToLeadIn(mediaTimeMs: 60_000))
        for onItsSide in [false, true] {
            func settled(_ mounted: MountedTree) async throws -> CGFloat {
                _ = try await mounted.waitForNode("the card") { $0.identifier == "marginCard" }
                var last: CGFloat = -1
                var same = 0
                let deadline = ContinuousClock.now + .seconds(10)
                while same < 4, ContinuousClock.now < deadline {
                    let now = mounted.nodes().first { $0.identifier == "marginCard" }?.frame.height ?? 0
                    same = now == last ? same + 1 : 0
                    last = now
                    try await Task.sleep(for: .milliseconds(40))
                }
                return last
            }
            let fresh = try mountCard(card, size: .large, width: 393, cap: 294, onItsSide: onItsSide)
            let expected = try await settled(fresh)
            fresh.close()
            let mounted = try mountCard(card, size: .large, width: 150, cap: 294, onItsSide: onItsSide)
            defer { mounted.close() }
            let narrow = try await settled(mounted)
            XCTAssertGreaterThan(narrow, expected + 20, "the narrow card is no taller, so this proves nothing")
            mounted.window.frame.size.width = 393
            let widened = try await settled(mounted)
            XCTAssertEqual(widened, expected, accuracy: 0.5, "on its side \(onItsSide): it was \(narrow) pt tall while narrow")
        }
    }

    /// The card as the player draws it, in a window as tall as an iPhone SE's.
    private func mountCard(_ card: PinnedMarginCard, size: DynamicTypeSize, width: CGFloat, cap: CGFloat?, onItsSide: Bool) throws -> MountedTree {
        let rests = !card.stage.holdsThePane
        return try mount(
            PinnedMarginCardBody(card: card, detail: card.detail, isReview: card.run == .review, navigationLocked: false, perform: { _ in })
                .environment(\.playerSplitPane, onItsSide)
                .environment(\.pinnedCardCap, cap)
                .environment(\.pinnedCardFold, PinnedCardFold(offersFold: rests && onItsSide, isFolded: false) { _ in }),
            size: size, width: width)
    }

    /// The uncapped card's headline and buttons, top of the first to bottom of the last.
    private func wholeCard(_ card: PinnedMarginCard, size: DynamicTypeSize, width: CGFloat, onItsSide: Bool) async throws
        -> (headline: CGFloat, buttons: CGFloat) {
        let mounted = try mountCard(card, size: size, width: width, cap: nil, onItsSide: onItsSide)
        defer { mounted.close() }
        let headline = try await mounted.waitForNode("the uncapped headline of \"\(card.headline)\"") { Self.isHeadline($0) }.frame.height
        let buttons = Self.buttons(of: card, size: size, in: mounted.nodes()).map(\.frame)
        let top = try XCTUnwrap(buttons.map(\.minY).min(), "\(card.headline): no button is drawn")
        return (headline, try XCTUnwrap(buttons.map(\.maxY).max()) - top)
    }

    private static func buttons(of card: PinnedMarginCard, size: DynamicTypeSize, in nodes: [AccessibilityNode]) -> [AccessibilityNode] {
        let titles = Set(card.shownActions(atAccessibility3OrLarger: size >= .accessibility3).map(\.title))
        return nodes.filter { $0.traits.contains(.button) && titles.contains($0.label ?? "") }
    }

    private func checkCapped(_ card: PinnedMarginCard, size: DynamicTypeSize, width: CGFloat, cap: CGFloat, onItsSide: Bool,
                             whole: (headline: CGFloat, buttons: CGFloat), context: String) async throws {
        PlayerSplitRoomProbe.cardDrawn = .null
        let mounted = try mountCard(card, size: size, width: width, cap: cap, onItsSide: onItsSide)
        defer { mounted.close() }
        _ = try await mounted.waitForNode("\(context): the headline") { Self.isHeadline($0) }
        // The card's own measurements choose between its forms, so let it come to rest.
        var nodes = mounted.nodes()
        var same = 0
        let deadline = ContinuousClock.now + .seconds(10)
        while same < 3, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(30))
            let now = mounted.nodes()
            same = now.map(\.frame) == nodes.map(\.frame) ? same + 1 : 0
            nodes = now
        }
        let headline = try XCTUnwrap(nodes.first { Self.isHeadline($0) }, "\(context): the headline went").frame
        // As drawn: where the whole card scrolls, its one child is the scroll, and VoiceOver's frame is that, not its padding.
        let frame = PlayerSplitRoomProbe.cardDrawn
        XCTAssertFalse(frame.isNull, "\(context): the card was never drawn")
        let voiceOver = nodes.first { $0.identifier == "marginCard" }?.frame ?? .null
        XCTAssertTrue(frame.insetBy(dx: -0.5, dy: -0.5).contains(voiceOver), "\(context): VoiceOver's frame \(voiceOver) leaves the card \(frame)")
        let padding = PinnedMarginCardBody.innerPadding(textSize: size, onItsSide: onItsSide)
        let spacing: CGFloat = onItsSide ? 8 : 6
        let buttons = Self.buttons(of: card, size: size, in: nodes)
        let measured = "card \(frame); headline \(headline), \(whole.headline) pt whole; buttons \(buttons.map { "\($0.label ?? "") \($0.frame)" }), \(whole.buttons) pt whole"
        XCTAssertFalse(buttons.isEmpty, "\(context): no button is drawn; \(measured)")
        XCTAssertLessThanOrEqual(frame.height, cap + 2 * padding + 0.5, "\(context): the card is taller than its room; \(measured)")
        // The words stop at xxxLarge, so a headline line is that size's.
        let line = UIFont.preferredFont(
            forTextStyle: .headline, compatibleWith: UITraitCollection(preferredContentSizeCategory: .extraExtraExtraLarge)).lineHeight
        XCTAssertEqual(headline.minY, frame.minY + padding, accuracy: 1.5, "\(context): the headline doesn't start at the card's top; \(measured)")
        // Where the buttons leave no whole line, the card scrolls whole, headline first, as the Design allows.
        guard line + spacing + whole.buttons <= cap + 0.5 else {
            XCTAssertLessThanOrEqual(headline.minY + line, frame.maxY + 0.5, "\(context): the headline's first line is cut; \(measured)")
            return
        }
        for button in buttons {
            XCTAssertTrue(frame.insetBy(dx: -0.5, dy: -0.5).contains(button.frame), "\(context): a button isn't whole in the card; \(measured)")
            XCTAssertLessThanOrEqual(button.frame.maxY, frame.maxY - padding + 0.5, "\(context): a button runs into the card's padding; \(measured)")
            XCTAssertAtLeastPoints(button.frame.height, Self.minimumTap, "\(context): a button is short; \(measured)")
        }
        let top = buttons.map(\.frame.minY).min() ?? .infinity
        XCTAssertLessThanOrEqual(headline.minY + line, top + 0.5, "\(context): the headline's first line runs under a button; \(measured)")
        if whole.headline + spacing + whole.buttons <= cap {
            XCTAssertLessThanOrEqual(headline.maxY, top + 0.5, "\(context): the headline runs under a button; \(measured)")
            XCTAssertGreaterThanOrEqual(headline.height, whole.headline - 0.5, "\(context): the headline is cut; \(measured)")
        }
        if onItsSide, buttons.count > 1, buttons.contains(where: { $0.label == "Listen" || $0.label == "Next stop" || $0.label == "Let Ben know" }) {
            let middles = buttons.map(\.frame.midY)
            XCTAssertEqual(middles.min() ?? 0, middles.max() ?? 1, accuracy: 1, "\(context): Dismiss is not beside the first button; \(measured)")
        }
    }

    /// On an iPhone SE on its side, the room from the pinned slot's top to Next Margin's top: the Test Desk's app tests on
    /// 49cbb30 measured the slot's top at y 10 and the pill's at y 231, at the default size and at accessibility2.
    private static let seRoomAbovePill: CGFloat = 221

    /// The card's headline, under a review's and the caught-up card's own names too.
    private static func isHeadline(_ node: AccessibilityNode) -> Bool {
        ["marginCard.headline", "pinnedCard.caughtUp", "review.comingUp", "review.playing"].contains(node.identifier ?? "")
    }

    private static func height(of body: PinnedMarginCardBody, size: DynamicTypeSize, width: CGFloat) -> CGFloat {
        UIHostingController(rootView: body.environment(\.dynamicTypeSize, size))
            .sizeThatFits(in: CGSize(width: width, height: 4_000)).height
    }

    /// The size a view takes when offered `width` (or, by default, all the room it wants: its one-line size).
    private static func size(of view: some View, size: DynamicTypeSize, width: CGFloat = 10_000) -> CGSize {
        UIHostingController(rootView: view.environment(\.dynamicTypeSize, size))
            .sizeThatFits(in: CGSize(width: width, height: 10_000))
    }

    /// A button's title as its style draws it, padding included: what has to fit for the title to be whole.
    @ViewBuilder
    private static func title(_ action: PinnedMarginCard.Action) -> some View {
        switch action.prominence {
        case .quiet:
            Text(action.title).font(PinnedMarginCardBody.quietFont)
        case .primary, .secondary:
            Label(action.title, systemImage: PinnedMarginCardBody.symbol(action.job))
                .font(.body.weight(.semibold))
                .padding(.horizontal, action.prominence == .primary
                         ? ListeningButtonMetrics.primarySidePadding : ListeningButtonMetrics.secondarySidePadding)
        }
    }

    /// A shared row's main button drawn without its picture.
    private static func words(_ action: PinnedMarginCard.Action) -> some View {
        Text(action.title).font(.body.weight(.semibold)).multilineTextAlignment(.center)
            .padding(.horizontal, action.prominence == .primary
                     ? ListeningButtonMetrics.primarySidePadding : ListeningButtonMetrics.secondarySidePadding)
    }

    private func mount(_ body: some View, size: DynamicTypeSize, width: CGFloat) throws -> MountedTree {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first { $0.isKeyWindow }
        let host = UIHostingController(rootView: AnyView(
            body.environment(\.dynamicTypeSize, size).frame(maxHeight: .infinity, alignment: .top)))
        host.safeAreaRegions = []
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: width, height: Self.windowHeight)
        window.rootViewController = host
        window.makeKeyAndVisible()
        return MountedTree(window: window, previousKeyWindow: previousKeyWindow)
    }
}
