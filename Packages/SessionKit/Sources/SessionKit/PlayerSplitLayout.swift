import Foundation

/// The player's arrangement on an iPhone held on its side (#5490, #5623).
///
/// In landscape the portrait dock (pane switch, chapter row, scrubber, transport, Library row, Add a Margin) took the
/// whole 402 pt height of an iPhone 17 Pro, and at accessibility-large it left the Now, Timeline or Margins pane about
/// 130 pt: one line of passage, no full Timeline or Margins row, and a strip too short for an ordinary drag. On a phone
/// that is wider than tall the player now splits in two: the controls in a column on the left, and the pane, with its
/// switch on top, taking the whole height on the right. Portrait and every iPad window keep the stacked layout.
///
/// This type only decides and measures; the app draws (`PlaybackScreen`). It never touches playback.
public enum PlayerSplitLayout {
    /// Where the column and the pane go, in points across the window.
    public struct Split: Equatable, Sendable {
        /// The space from each side of the window to the content: the safe area plus `safeAreaPadding`, never less than
        /// `minimumSideInset`.
        public let leadingInset: Double
        public let trailingInset: Double
        /// The controls column's width.
        public let columnWidth: Double
        /// The width between the column and the pane: a gutter, the hairline and another gutter.
        public let separation: Double
        /// The pane's width, the rest of the room.
        public let paneWidth: Double
        /// The pane switch's width. It is fixed for a given phone, so it never moves as Timeline's Find comes and goes,
        /// and it always leaves `findRoom` beside it.
        public let switchWidth: Double
        /// Room the arrangement keeps under its bottom edge beyond the window's own safe area, so the controls never sit
        /// on the bottom edge of a phone with no home indicator (an iPhone SE).
        public let extraBottom: Double
    }

    /// The least space between a side of the window and the content.
    public static let minimumSideInset: Double = 16
    /// Space added to a side's safe area (the island's side, the home indicator's corners).
    public static let safeAreaPadding: Double = 8
    /// The column's share of the width inside the side insets, then kept between `columnMinimum` and `columnMaximum`.
    public static let columnFraction: Double = 0.41
    /// The least column width: the transport, the Library row and the Margin buttons at accessibility sizes fit in it.
    /// It is a little under an iPhone SE's portrait dock (331 pt), which these rows already fit.
    public static let columnMinimum: Double = 300
    public static let columnMaximum: Double = 340
    /// Each gutter beside the hairline between the column and the pane.
    public static let gutter: Double = 16
    public static let hairline: Double = 1
    /// The pane switch's widest: three slots of words.
    public static let switchMaximum: Double = 276
    /// The least pane width beyond 120 pt for the split (`decide`'s guard). It once also sized the switch, for Timeline's
    /// two bar buttons, but since #5868 only Find is there, and the room it kept made the switch's words touch on an
    /// iPhone SE ("TimelineMargins", #5623).
    public static let switchTrailingRoom: Double = 106
    /// What the switch leaves beside it at the pane's bottom right: Find's 44 pt and a 16 pt gap (#5623).
    public static let findRoom: Double = 60
    /// The switch row's height: 44 pt slots inside its 4 pt padding.
    public static let switchRowHeight: Double = 52
    /// The least space between the top of the window and the switch; and between the switch and the pane's content.
    public static let topPadding: Double = 10
    public static let switchToContent: Double = 8
    /// The least space under the arrangement, counting the window's own bottom safe area.
    public static let minimumBottom: Double = 12

    /// The split for a window, or `nil` for the stacked layout. `width` and `height` are the whole window's, the safe
    /// areas its leading, trailing and bottom insets. Only a phone that is wider than tall splits: every iPhone in
    /// landscape, the largest included. An iPad never does, however short its window, since its own layout must not
    /// change (#5490 Must not break).
    public static func decide(
        width: Double, height: Double, safeLeading: Double, safeTrailing: Double, safeBottom: Double, isPhone: Bool
    ) -> Split? {
        guard isPhone, width > height, width > 0, height > 0 else { return nil }
        let leading = max(max(safeLeading, 0) + safeAreaPadding, minimumSideInset)
        let trailing = max(max(safeTrailing, 0) + safeAreaPadding, minimumSideInset)
        let inner = width - leading - trailing
        let column = min(max(inner * columnFraction, columnMinimum), columnMaximum)
        let separation = gutter * 2 + hairline
        let pane = inner - column - separation
        // A window too narrow for the column and a usable pane keeps the stacked layout.
        guard pane >= switchTrailingRoom + 120 else { return nil }
        return Split(
            leadingInset: leading, trailingInset: trailing, columnWidth: column, separation: separation, paneWidth: pane,
            switchWidth: min(switchMaximum, pane - findRoom),
            extraBottom: max(minimumBottom - max(safeBottom, 0), 0))
    }

    /// Where the pane switch's row starts, from the top of the window. `barBottom` is the window's top inset: in the split
    /// the navigation bar is hidden and its Back, Find and Export are drawn level with the switch (#5490 Design), so on
    /// an iPhone held on its side, which has no status bar, it is 0 and the switch is `topPadding` from the top. A bar
    /// left in place, only made clear, took the taps in its row (branch-t3 on 9b38435). With an inset, the row is
    /// centred on it and never closer than `topPadding` to the top edge.
    public static func switchTop(barBottom: Double) -> Double {
        max(topPadding, max(barBottom, 0) / 2 - switchRowHeight / 2)
    }

    /// The gap between the column's Back row and its next row.
    public static let columnGapUnderBack: Double = 6

    /// The height the pane's content gets under its switch row: what Now, Timeline and Margins scroll in.
    public static func paneContentHeight(_ split: Split, height: Double, barBottom: Double, safeBottom: Double) -> Double {
        let top = switchTop(barBottom: barBottom) + switchRowHeight + switchToContent
        return max(height - top - max(safeBottom, 0) - split.extraBottom, 0)
    }

    /// The gap between the Now pane's header and its passage on its side when the header is the one pane line (#5490
    /// Design, 2026-12-20). Upright and with the full title the page keeps its 20 pt.
    public static let nowHeaderToPassage: Double = 8

    /// The spacing between the Now pane's header lines on its side when the header is the one pane line (12 elsewhere).
    public static let nowHeaderSpacing: Double = 4

    /// The least passage room on its side, whatever the line height: enough for a drag that starts on text.
    public static let nowPassageFloor: Double = 120

    /// How far a short drag moves the passage (#5490 Done when 2).
    public static let nowShortDrag: Double = 40

    /// The height left for the passage in a Now pane whose content is `paneContent` tall, under header lines of
    /// `headerHeights` spaced `spacing` apart and the `nowHeaderToPassage` gap.
    public static func nowPassageRoom(paneContent: Double, headerHeights: [Double], spacing: Double) -> Double {
        let lines = headerHeights.filter { $0 > 0 }
        guard !lines.isEmpty else { return max(paneContent, 0) }
        let header = lines.reduce(0, +) + spacing * Double(lines.count - 1)
        return max(paneContent - header - nowHeaderToPassage, 0)
    }

    /// Whether the passage room shows at least three lines of `lineHeight` (and never under `nowPassageFloor`), so a
    /// 40 pt drag starts and ends on text with a line either side (#5490 Done when 1 and 2).
    public static func nowStripHoldsDrag(passageRoom: Double, lineHeight: Double) -> Bool {
        guard lineHeight > 0 else { return false }
        let needed = max(3 * lineHeight, nowPassageFloor, nowShortDrag + 2 * lineHeight)
        return passageRoom + 0.5 >= needed
    }

    /// Whether the controls column's rows rest with the kept row (the progress bar) at the scroll's top rather than at
    /// the column's bottom (#5968). They rest at the bottom, where the thumb finds Add a Margin, while every row from the
    /// kept one down fits in `visible`; otherwise the kept row's top sits at the top, so the bar, both times and
    /// play/pause are whole and the rows under them (Mark complete) are a short scroll down. Unlike the bounded dock's
    /// `BoundedDockHeight.scrollAnchorY`, a `keepFrom` of 0 is a real place: the bar is the column's first row whenever
    /// the title above it stands in for the Skim row. With no measure yet it rests at the bottom.
    public static func columnRestsOnKeptRow(content: Double, visible: Double, keepFrom: Double?) -> Bool {
        guard let keepFrom, visible > 0, keepFrom >= 0, keepFrom < content else { return false }
        return content - keepFrom > visible + 0.5
    }

    /// The most of the pane a card pinned over it (a friend's Margin with Listen and Dismiss) may take in the split: 75% of
    /// the pane's content height, so the passage keeps a quarter (#5490 Design, "Friend's card (J9)").
    public static let pinnedCardShare: Double = 0.75

    /// The pinned card's own vertical padding around its words and buttons (12 pt inside, 8 pt outside, top and bottom).
    public static let pinnedCardPadding: Double = 40

    /// The tallest the card's words and buttons may be inside its padding, for a pane whose content under the switch is
    /// `paneContent` tall. Never under a floor that keeps the headline and the buttons whole.
    public static func pinnedCardMaxContentHeight(paneContent: Double) -> Double {
        max(paneContent * pinnedCardShare - pinnedCardPadding, pinnedCardFloor)
    }

    /// One whole row of the Now page under a card on its side: the friend auto-play row (its two-line label at xLarge and
    /// the switch; no caption in that state) in an iPhone SE's 302 pt pane, never under one passage line at accessibility5
    /// (66 pt) (#5490 Design rulings of 2026-12-22, comments 7940859516 and 7941993719). The measured row:
    /// `PlaybackPaneSwitchReachTests` measured 89.5 pt from the card's bottom to the row's on an iPhone SE (its two-line
    /// label, 64.5 pt) and 67.5 on an iPhone 17 (Test Desk on 9be627b and 9d2f3af); the SE's, the larger, counts. At 76 the
    /// row showed at large text with its label within 2 pt of Next Margin. Counted from the slot's bottom, 8 pt under the
    /// card, it keeps the 4 pt of air above the pill. A larger value only hides the page sooner, never leaves a row under
    /// the pill.
    public static let pageRowUnderCard: Double = 89.5

    /// Next Margin's room at the bottom of the pane on its side, used only until the pill has been drawn at the current
    /// text size: the player measures where the pill really is and counts from that (`pageShowsUnderCard`). The Test
    /// Desk's app tests on 49cbb30 measured 64 pt on an iPhone SE at the default size (the 44 pt pill and its gap above
    /// the switch), where 62 had been assumed.
    public static let splitPillRoom: Double = 64

    /// The pill a friend's card on its side counts its room for (#5490 Design ruling, eighth amendment, comment 7947879513):
    /// the one-line Next Margin or "Margins off", or the tall second-listen or share pill, which wraps to three lines.
    public enum CountedPill: Equatable, Sendable {
        case oneLine
        case tall
    }

    /// The tallest pill the model can offer during a card's stage, from the offer when the card arrives or changes stage
    /// (rule 3). With a Margin ahead ("Next Margin in 1:18") or Margins off it stays one line for the stage. With nothing
    /// ahead it is, or may become at the item's end, the second-listen or share pill; with no pill at all (recording, or
    /// nothing to offer yet) one of those may still rise, so it counts the tall one. On a paper the listener may send back,
    /// any pause turns the pill into "Send the paper back" (`paperBackOnPause`, #5603), so every stage counts the tall one
    /// (audit on dbf8d25: the room flipped with each pause). A card that can rest until the item's end (`stage`'s
    /// `mayRestUntilItsEnd`, such as the last Margin) counts the tall one even while the listener's own Margin is ahead,
    /// since passing that Margin changes no stage (audit on 4f4fa0a).
    public static func countedPill(offer: NextMarginPillState, stage: PinnedMarginCard.Stage? = nil,
                                   paperBackOnPause: Bool = false) -> CountedPill {
        if paperBackOnPause || stage?.mayRestUntilItsEnd == true { return .tall }
        switch offer {
        case .next, .off: return .oneLine
        // A friend's item's end offers "A good part next" (#6490), drawn in the second listen's tall shape.
        case .secondListen, .share, .taster, .hidden: return .tall
        }
    }

    /// Whether the Now page shows under a card on its side that doesn't hold the pane: only when one whole row fits
    /// between the card (the pinned slot's measured height, `slotHeight`) and Next Margin's top, `roomAbovePill` from the
    /// slot's top as drawn (#5490 Design ruling, fifth amendment, 2026-12-22). Otherwise the page is hidden, by opacity
    /// only, so it never feeds back into the card. On an iPhone SE (about 221 pt above the pill) a 120 pt last-Margin card
    /// shows it; a 198 pt countdown card hides it.
    public static func pageShowsUnderCard(roomAbovePill: Double, slotHeight: Double) -> Bool {
        roomAbovePill - slotHeight >= pageRowUnderCard
    }

    /// The least height of the card's words and buttons: a headline line and a stacked pair of 44 pt buttons.
    public static let pinnedCardFloor: Double = 120

    /// Upright, the tallest the card's words and buttons may be when `visiblePane` is the height between the top of the
    /// panes and the top of the dock (#5707). The card is pinned in the pane's top safe-area inset, which SwiftUI offers
    /// the pane's whole height, the dock's part included, so the card's own 380 pt cap was the only limit: on an iPhone SE
    /// at xxxLarge the dock (not bounded below the accessibility sizes) left the pane about 300 pt, the run-up card's words
    /// fit in the 380 pt it was offered, and the dock covered its countdown and its detail line (Test Desk on 788e72c).
    /// Capped at the room above the dock, the words scroll inside the card once the buttons and the words don't both fit.
    /// Never under the same floor as the split's cap.
    ///
    /// `pillRoom` is the room the floating Margins pill keeps at the bottom of the pane (`pinnedCardPillRoom` where the
    /// pill floats over the pane at accessibility sizes, else 0). The card sits above the pill in the pane's stack, so a
    /// card that filled the whole room above the dock covered the pill: at accessibility5 "That was Dee's last Margin" hid "A good
    /// part next", which could not be tapped (#6490, Test Desk on bdacfd6). It is the same whether the pill shows or not,
    /// so the card never changes height when the pill comes and goes.
    public static func pinnedCardMaxContentHeight(visiblePane: Double, pillRoom: Double = 0) -> Double {
        max(visiblePane - pillRoom - pinnedCardPadding, pinnedCardFloor)
    }

    /// The room a pinned card leaves the floating pill (#6490): the pill's words stop growing at xxxLarge
    /// (`NextMarginPillFrame.textCap`), where a two-line "Share replies with …" is about 72 pt, plus its 6 pt bottom
    /// padding. Kept only at accessibility sizes, where the card can reach its cap; below them nothing changes.
    public static let pinnedCardPillRoom: Double = 80

    /// The tallest the card floating under the pinned slot may be, padding included; `slotCap` is the pinned slot's own
    /// cap and `slotHeight` what the slot already takes, since the floating card starts below it. Nil when that leaves less
    /// than the smallest card (the floor and its padding): it isn't drawn, and the player says the note is due another way.
    ///
    /// Its bottom never passes `roomAbovePill`, the room from the slot's top to the floating pill's top, at any text size:
    /// with a friend's card in the slot, a link note's card covered Next Margin (#6962). Nil where no pill floats over the
    /// pane. At the accessibility sizes it also stays inside `slotCap`, so it never runs behind the dock (#6917); below
    /// them, with no pill, nothing changes.
    public static func floatingCardMaxHeight(slotCap: Double, slotHeight: Double, roomAbovePill: Double? = nil,
                                             accessibilitySize: Bool = true) -> Double? {
        guard accessibilitySize || roomAbovePill != nil else { return slotCap }
        let bottom = min(accessibilitySize ? slotCap : .infinity, roomAbovePill ?? .infinity)
        let room = bottom - max(slotHeight, 0)
        // Half a point of measuring noise doesn't hide the card.
        return room >= pinnedCardFloor + pinnedCardPadding - 0.5 ? min(room, slotCap) : nil
    }

    /// The most of the page the first-Margin prompt ("Say what you're thinking") may take when it is pinned above a text
    /// item's page (#6368): 35%, its padding included, so the passage keeps nearly two thirds. At accessibility5 the
    /// card had no cap, took about a third of an iPhone's screen and cut off its own words, and left a sliver of the
    /// article above the dock (Test Desk on 2d259c93c, #5694 proof). Unlike a friend's card, it carries no words the
    /// listener came for: one line to tap or dismiss.
    public static let firstMarginPromptShare: Double = 0.35

    /// The least height the pinned prompt is given: one accessibility-size headline line, the card's 12 pt padding and
    /// the inset's 18 pt, so its tap target and X always show.
    public static let firstMarginPromptFloor: Double = 96

    /// The tallest the pinned first-Margin prompt may be, padding included, when `visiblePane` is the height of the page
    /// the listener can see (above the dock upright; the pane under the switch on its side). Past it the card's words
    /// scroll inside it.
    public static func firstMarginPromptMaxHeight(visiblePane: Double) -> Double {
        max(visiblePane * firstMarginPromptShare, firstMarginPromptFloor)
    }
}
