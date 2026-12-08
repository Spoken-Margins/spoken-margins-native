import Foundation

/// Where the Next Margin pill sits (#5623 Design).
///
/// Upright, over the compact dock on Timeline and Margins it has a lane of its own (#5803), and over Now's full dock it
/// floats over the pane's bottom right. On its side the controls column's middle was empty on Timeline and Margins while
/// the pill floated over the list's last rows, so there it takes a lane in the column, directly above the progress line,
/// whenever the column has room for a one-line pill. Without that room (an iPhone SE at accessibility sizes, a long
/// title), and on Now, it floats over the pane as before, so the column's rows never move for it.
///
/// This type only decides; the app draws (`PlaybackScreen`). It never touches playback.
public enum PlayerPillPlacement: Equatable, Sendable {
    /// Its lane above the compact dock, upright.
    case dockLane
    /// Its lane in the landscape split's controls column, above the progress line.
    case columnLane
    /// Floating over the pane's bottom right.
    case overPane

    /// The placement for a pane. `columnRoom` is the column's height left under its title for the lane, after the
    /// guided-start line and the rows (never counting the lane itself); `laneHeight` is a one-line pill's lane
    /// (`PlayerDockLayout.laneHeight`). An exact tie goes to the lane.
    public static func decide(
        pane: PlayerDockLayout.Pane, isSplit: Bool, dockIsCompact: Bool, columnRoom: Double,
        laneHeight: Double = PlayerDockLayout.laneHeight
    ) -> PlayerPillPlacement {
        guard isSplit else { return dockIsCompact ? .dockLane : .overPane }
        guard pane != .now, columnRoom >= laneHeight else { return .overPane }
        return .columnLane
    }

    /// What the decision is held for. A pill appearing, changing state or wrapping is none of these, so it never moves
    /// the pill between the column and the pane; turning the phone, switching panes, a new text size or the column's
    /// title coming or going decides again.
    public struct Key: Equatable, Sendable {
        public var pane: PlayerDockLayout.Pane
        public var isSplit: Bool
        public var dockIsCompact: Bool
        public var textSize: Int
        public var columnShowsTitle: Bool

        public init(pane: PlayerDockLayout.Pane, isSplit: Bool, dockIsCompact: Bool, textSize: Int, columnShowsTitle: Bool) {
            self.pane = pane
            self.isSplit = isSplit
            self.dockIsCompact = dockIsCompact
            self.textSize = textSize
            self.columnShowsTitle = columnShowsTitle
        }
    }

    /// The held decision. It decides again only when the key changes, and while the column is still unmeasured (its
    /// height or its rows' height 0, the first layout pass), when it floats the pill and holds nothing, so a decision
    /// made from a column not yet laid out is never kept.
    public struct Hold: Equatable, Sendable {
        public private(set) var key: Key?
        public private(set) var placement: PlayerPillPlacement?

        public init() {}

        /// The placement to draw for `key`, holding it once the column is measured.
        public mutating func resolve(
            key: Key, columnHeight: Double, rowsHeight: Double, columnRoom: Double,
            laneHeight: Double = PlayerDockLayout.laneHeight
        ) -> PlayerPillPlacement {
            if key == self.key, let placement { return placement }
            let fresh = PlayerPillPlacement.decide(
                pane: key.pane, isSplit: key.isSplit, dockIsCompact: key.dockIsCompact, columnRoom: columnRoom,
                laneHeight: laneHeight)
            let measured = !key.isSplit || (columnHeight > 0 && rowsHeight > 0)
            if measured {
                self.key = key
                placement = fresh
                return fresh
            }
            self.key = nil
            placement = nil
            return .overPane
        }
    }
}
