import Foundation

/// How tall the pinned playback dock may grow at accessibility text sizes (#1933).
///
/// The dock pins the pane switch, chapter row, scrubber, transport and Margin row under every pane. At the
/// largest text sizes it reached about half a 6.1-inch screen, which left the Now view almost nothing. The dock
/// now scrolls inside a bounded height: its own height while that fits under the cap, the cap when it doesn't.
public enum BoundedDockHeight {
    /// The share of the container the dock may take. Half is enough for the pane switch, a chapter row of two lines,
    /// the scrubber and the transport at the largest size, and on an iPhone SE (667 pt) it leaves the Now view
    /// about 330 pt before its own header.
    public static let maxFraction: Double = 0.5

    /// The height to give the dock. `content` is the dock's full height as last measured (0 before the first
    /// measure) and `container` the height it may use a share of.
    public static func height(content: Double, container: Double, maxFraction: Double = BoundedDockHeight.maxFraction) -> Double {
        guard container > 0 else { return max(content, 0) }
        let cap = container * maxFraction
        guard content > 0 else { return cap }
        return min(content, cap)
    }

    /// The least height the scrolling rows get under a pinned header, so the transport's round buttons always fit fully
    /// in view (#5458). In landscape at the largest size the dock goes past the cap by up to this much.
    public static let scrollingFloor: Double = 96

    /// The height to give the dock's scrolling rows when a header (the pane switch, #5458) is pinned above them, outside
    /// the scroll. The pinned header's height comes out of the cap, so the Now view keeps the room #1933 gave it.
    /// `content` is the scrolling rows' full height as last measured (0 before the first measure), `pinned` the height
    /// the dock spends outside the scroll (the header, the gap under it and the dock's own padding).
    ///
    /// `keepClear` is any part of `container` that isn't really there (it is taller than the room measured under the
    /// navigation bar), which the dock never takes. `reserve` is height the floor may not take (a little of the Now
    /// pane, #5483), but only down to the fixed `scrollingFloor`, so play/pause still fits whole.
    public static func scrollingHeight(
        content: Double, container: Double, pinned: Double,
        floor: Double = BoundedDockHeight.scrollingFloor, reserve: Double = 0, keepClear: Double = 0,
        maxFraction: Double = BoundedDockHeight.maxFraction
    ) -> Double {
        guard container > 0 else { return max(content, 0) }
        // The floor may take the dock past the cap, but never past the container less the reserve: the pinned header
        // and the top of the screen stay in view even when the rows the floor keeps in view are taller than what is
        // left (landscape at the largest size). Those rows then scroll, with play/pause at the top (`scrollAnchorY`).
        let most = max(container - max(pinned, 0) - max(keepClear, 0), 0)
        let leavingTheReserve = max(most - max(reserve, 0), min(scrollingFloor, most))
        let room = min(max(container * maxFraction - max(pinned, 0), floor), leavingTheReserve)
        guard content > 0 else { return room }
        return min(content, room)
    }

    /// What the bounded dock leaves the Now pane at the least once the keep-in-view floor has taken it past the cap
    /// (#5483). On an iPhone SE in landscape at accessibility5 the rows from the transport down are taller than the
    /// whole window under the pinned switch, and without this the dock took every point and the Now pane got none.
    ///
    /// The Now pane must hold Back to playing's band with a row's tap target of page above it (#5457), so the reserve is
    /// the band at its tallest, a tap target and a little slack (#5514). At 72 pt the band covered the whole page on an
    /// iPhone SE in landscape at accessibility3 and 5 (branch-t3 on 408e714 and 4dc23f9: 6 pt of page above it).
    public static let nowPaneReserve: Double = backToPlayingBandMost + tapTarget + 6

    /// Back to playing's band in landscape at its tallest, as measured on branch-t3 (4dc23f9): a 58 pt button, whose
    /// text stops at accessibility3 there, and 4 pt above and below it (`NowBackToPlayingBand`, #5479).
    public static let backToPlayingBandMost: Double = 66

    /// The least height of a row a listener taps.
    public static let tapTarget: Double = 44

    /// Where the dock's scrolling rows rest, as a unit y for a scroll anchor (0 their top at the view's top, 1 their
    /// bottom at the view's bottom) (#5483). While every row from the marked one (`keepFrom`, the transport) down fits
    /// in `visible`, it is 1: the bottom rows show and the chapter row and scrubber are a scroll up, as #1933 chose.
    /// When they don't fit, the marked row's top sits at the view's top, so play/pause is whole and the rows under it
    /// (Add a Margin) are a short scroll down. Before the bottom anchor this hid play/pause under the pinned switch on an
    /// iPhone SE in landscape at accessibility3 and 5 (branch-t3 on 43d7cb4). With no mark or measure it is 1.
    public static func scrollAnchorY(content: Double, visible: Double, keepFrom: Double?) -> Double {
        let hidden = content - visible
        guard hidden > 0.5, visible > 0, let keepFrom, keepFrom > 0, keepFrom < content else { return 1 }
        return min(keepFrom / hidden, 1)
    }

    /// The floor for the scrolling rows when the caller marks a row that must stay in view, with every row under it
    /// (#5458 follow-up). In landscape at accessibility sizes the fixed 96 pt floor showed only the rows under the
    /// transport (the Library and speed row, Add a Margin), and play/pause sat above the scroll's visible top. `content`
    /// is the rows' full height and `keepFrom` the marked row's top within them; the floor is the height from that top
    /// to the bottom, never less than `scrollingFloor`. With no mark, or before the first measure, it is `scrollingFloor`.
    /// A `keepFrom` of 0 or less counts as not measured: the marked row sits under the chapter row and scrubber, so it is
    /// never the first row, and a player opened already in landscape read 0 on its first layout pass, which made the floor
    /// the whole content and left the dock taller than the screen with play/pause below its bottom edge.
    public static func keepInViewFloor(content: Double, keepFrom: Double?) -> Double {
        guard let keepFrom, content > 0, keepFrom > 0, keepFrom < content else { return scrollingFloor }
        return max(content - keepFrom, scrollingFloor)
    }

    /// The room a friend's card keeps while her Margin plays: its smallest words and buttons (Skip this Margin), its
    /// padding, and the floating pill's room under it (#7062).
    public static let playingCardRoom: Double =
        PlayerSplitLayout.pinnedCardFloor + PlayerSplitLayout.pinnedCardPadding + PlayerSplitLayout.pinnedCardPillRoom

    /// The floor for the scrolling rows from a row the dock would rather keep in view than the marked one (#7062): while
    /// a friend's Margin plays, play/pause (`preferredTop`) over Record and the pencil, which end at `neededBottom`. The
    /// marked row is Record's (#6157), so in a short window the dock still gives her card the room and keeps only that.
    /// But where play/pause through Record fit in `available` with the card's room and the dock's `pinned` height taken
    /// out, play/pause stays whole too: before, its top half slid under the time line (#7062, iPhone 17 at the largest
    /// size). The rows under Record (Return to Source) join while they fit. Nil where they don't fit, or before every
    /// height is measured, so the marked row decides as before. It never reads the card's height, so the two can't
    /// chase each other (#6910).
    public static func preferredFloor(
        content: Double, preferredTop: Double?, neededBottom: Double?, available: Double, pinned: Double
    ) -> Double? {
        guard let preferredTop, let neededBottom, available > 0, preferredTop > 0, preferredTop < content,
              neededBottom > preferredTop else { return nil }
        let room = available - max(pinned, 0) - playingCardRoom
        guard neededBottom - preferredTop <= room else { return nil }
        return min(content - preferredTop, room)
    }

    /// Turns the scrolling rows' `height` (`scrollingHeight`) into one that never rests with the chapter title half
    /// under the pinned progress bar (#7073). Where the screen above keeps `reserve`, every row shows. Otherwise the
    /// dock is cut back to the highest place a row starts that fits (`rowStarts`, from the top of the rows: the chapter
    /// row's arrows, the transport), so what is above it is wholly a scroll up, as #1933 chose. The rows rest at the
    /// bottom, so nothing under the cut moves. A cut never goes below `scrollingFloor`; with no row to cut at, or before
    /// the first measure, `height` stands. `reserve` is a friend's card's room whether or not one shows, so a card
    /// arriving never changes the dock's height for it (#6478). It never reads a card's height (#6910).
    public static func wholeRowsHeight(
        height: Double, content: Double, rowStarts: [Double], container: Double, pinned: Double,
        keepClear: Double = 0, reserve: Double = BoundedDockHeight.playingCardRoom
    ) -> Double {
        guard container > 0, content > 0, height < content - 0.5 else { return height }
        if content <= container - max(pinned, 0) - max(keepClear, 0) - reserve { return content }
        let cuts = rowStarts.filter { $0 > 0 && $0 < content }.map { content - $0 }
        return cuts.filter { $0 <= height + 0.5 && $0 >= scrollingFloor }.max() ?? height
    }

    /// Whether the dock gives way to a card pinned over the panes (a friend's Margin, a footnote, the speech ask, the
    /// failure tag) (#5483). It does when one is showing and the rows from the transport down (`rowsFromKeep`) don't fit
    /// under the cap less the pinned switch (`pinned`) in `available`, the room under the navigation bar: the window is
    /// too short for the switch, play/pause and the card at once. The dock is then only `scrollingFloor` high, with the
    /// switch scrolling above play/pause, so the card (whose words scroll, and whose buttons stack at large text) gets
    /// the rest. Where the rows fit, as in portrait, nothing changes.
    public static func yieldsToCard(
        cardShowing: Bool, rowsFromKeep: Double, available: Double, pinned: Double,
        maxFraction: Double = BoundedDockHeight.maxFraction
    ) -> Bool {
        guard cardShowing, available > 0, rowsFromKeep > 0 else { return false }
        return rowsFromKeep > available * maxFraction - max(pinned, 0)
    }
}

