import Foundation

/// What the player's dock draws where Add a Margin sits (#6157).
///
/// Since the first sharing build the dock drew one full-width "Return to Source" in place of Record and the Write pencil
/// while a friend's Margin played, so a listener who heard a friend's Margin at the end of an item had no way to answer
/// it. The owner's standing call (2026-10-25, #473) is that a Margin recorded during a friend's Margin is a reply to it,
/// and on Build 39 he called the missing row "purposely done, and it's bad" (2026-12-11). So the Margin row is drawn
/// whenever a Margin can be made, and Return to Source becomes a smaller line beside it. Skim still swaps the row for its
/// own Return to Source: Margins are refused while a scene summary plays.
///
/// Return to Source never moves Add a Margin (#6349): the owner reached for it as a friend's Margin started, the line
/// came in under it and pushed it, and he hit the wrong button. On Now's full dock the line takes the room the end line
/// already keeps under the row (#6479). The compact docks and the split's column have no such room, so there it is drawn
/// away from the rows, above the dock upright and in Back's row on its side, where it moves no control (#6478).
///
/// This type only decides; `PlaybackScreen` draws.
public enum PlayerDockMarginRows {
    public enum Row: Equatable, Sendable {
        /// Record and the Write pencil.
        case addMargin
        /// "Return to Source" as a smaller line in the end line's kept room, under the Margin row, on Now's full dock.
        case returnToSourceLine
        /// "Return to Source" as the full-width button, in the Margin row's place: Skim only.
        case returnFromSkimButton
        /// Mark complete under the row, on Now's full dock, when it is offered.
        case markComplete
    }

    public static func rows(friendMarginPlaying: Bool, skimPlaying: Bool, finished: Bool, compact: Bool) -> [Row] {
        if friendMarginPlaying { return compact ? [.addMargin] : [.addMargin, .returnToSourceLine] }
        if skimPlaying { return [.returnFromSkimButton] }
        if finished || compact { return [.addMargin] }
        return [.addMargin, .markComplete]
    }

    /// Whether Return to Source is drawn above a compact dock (upright Timeline and Margins, and every pane on its side).
    public static func returnsToSourceAboveDock(friendMarginPlaying: Bool, compact: Bool) -> Bool {
        friendMarginPlaying && compact
    }
}
