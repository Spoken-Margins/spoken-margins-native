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

    /// What a decision is made for. Turning the phone, switching panes, a new text size or the column's title coming or
    /// going is a new key, which waits for the column's new heights (`Hold.begin`). A pill appearing, changing state or
    /// wrapping is not, and since the column's rows are measured without the lane it never changes the room either, so
    /// it never moves the pill between the column and the pane.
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

        /// Whether the placement depends on the column's room: on its side, on Timeline and Margins.
        var needsRoom: Bool { isSplit && pane != .now && dockIsCompact }
    }

    /// The held decision. A new key holds nothing at first (`begin`): the column is still laid out for the old one, so
    /// its heights would decide for the wrong pane, text size or title (review on 6706318: from Now to Timeline the full
    /// dock's height left no room, and the pill stayed over the pane after every visit to Now). The app then calls
    /// `settle` a main-loop turn later, once the column has its new heights, and again whenever they change. A placement
    /// that needs no room (upright, Now, the full dock) is decided at once.
    public struct Hold: Equatable, Sendable {
        public private(set) var key: Key?
        public private(set) var placement: PlayerPillPlacement?

        public init() {}

        /// The key changed, or is new: the held placement when it is the same key, the placement at once when it needs
        /// no room, and otherwise nil (draw no pill) until `settle`.
        public mutating func begin(key: Key) -> PlayerPillPlacement? {
            if key == self.key, let placement { return placement }
            self.key = key
            placement = key.needsRoom ? nil : PlayerPillPlacement.decide(
                pane: key.pane, isSplit: key.isSplit, dockIsCompact: key.dockIsCompact, columnRoom: 0)
            return placement
        }

        /// Decides for the key `begin` last saw, from heights laid out for it, and holds that. Under the same key a
        /// longer title, a sleep tag or "Preparing voice…" can still grow the rows (audit on eda0757): a held lane then
        /// pushed them into the column's scroll and the pill out of view, so every settle decides again from the room.
        /// A settle for an older key, or one with the column still unmeasured (its height or its rows' height 0),
        /// changes nothing.
        public mutating func settle(
            key: Key, columnHeight: Double, rowsHeight: Double, columnRoom: Double,
            laneHeight: Double = PlayerDockLayout.laneHeight
        ) -> PlayerPillPlacement? {
            guard key == self.key else { return placement }
            guard key.needsRoom, columnHeight > 0, rowsHeight > 0 else { return placement }
            let decided = PlayerPillPlacement.decide(
                pane: key.pane, isSplit: key.isSplit, dockIsCompact: key.dockIsCompact, columnRoom: columnRoom,
                laneHeight: laneHeight)
            placement = decided
            return decided
        }
    }
}
