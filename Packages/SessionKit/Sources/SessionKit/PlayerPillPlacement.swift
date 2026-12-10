import Foundation

/// Where the Next Margin pill sits (#5623 Design).
///
/// Upright, over the compact dock on Timeline and Margins it has a lane of its own (#5803), and over Now's full dock it
/// floats over the pane's bottom right. On its side the controls column's middle was empty on Timeline and Margins while
/// the pill floated over the list's last rows, so there it takes a lane in the column, directly above the progress line,
/// whenever the column has room for a one-line pill. Without that room (an iPhone SE at accessibility sizes), and on Now,
/// it floats over the pane as before. On its side the column's plan decides it, with the title and Now's row, in one
/// order of giving way (`PlayerSplitColumnPlan`); this type decides upright.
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
}
