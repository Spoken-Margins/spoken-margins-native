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
        /// The pane switch's width. It is fixed for a given phone, so it never moves as Timeline's buttons come and go,
        /// and it always leaves `switchTrailingRoom` beside it.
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
    /// What the switch leaves beside it at the pane's top right: Timeline's two bar buttons and a gap.
    public static let switchTrailingRoom: Double = 106
    /// The switch row's height: 44 pt slots inside its 4 pt padding.
    public static let switchRowHeight: Double = 52
    /// The space between the window's top content edge and the switch, and between the switch and the pane's content.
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
            switchWidth: min(switchMaximum, pane - switchTrailingRoom),
            extraBottom: max(minimumBottom - max(safeBottom, 0), 0))
    }

    /// The column's and the pane's height: from `contentTop` (the bottom of the navigation bar, in window points) to the
    /// bottom of the window less its safe area and `extraBottom`, less `topPadding`.
    public static func columnHeight(_ split: Split, height: Double, contentTop: Double, safeBottom: Double) -> Double {
        max(height - max(contentTop, 0) - max(safeBottom, 0) - split.extraBottom - topPadding, 0)
    }

    /// The height the pane's content gets under its switch row: what Now, Timeline and Margins scroll in.
    public static func paneContentHeight(_ split: Split, height: Double, contentTop: Double, safeBottom: Double) -> Double {
        max(columnHeight(split, height: height, contentTop: contentTop, safeBottom: safeBottom)
            - switchRowHeight - switchToContent, 0)
    }
}
