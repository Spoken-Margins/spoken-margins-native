import Foundation

/// What the player's dock draws where Add a Margin sits (#6157).
///
/// Since the first sharing build the dock drew one full-width "Return to Source" in place of Record and the Write pencil
/// while a friend's Margin played, so a listener who heard a friend's Margin at the end of an item had no way to answer
/// it. The owner's standing call (2026-10-25, #473) is that a Margin recorded during a friend's Margin is a reply to it,
/// and on Build 39 he called the missing row "purposely done, and it's bad" (2026-12-11). So the Margin row is drawn
/// whenever a Margin can be made, and Return to Source becomes a smaller line under it. Skim still swaps the row for its
/// own Return to Source: Margins are refused while a scene summary plays.
///
/// This type only decides; `PlaybackScreen` draws.
public enum PlayerDockMarginRows {
    public enum Row: Equatable, Sendable {
        /// Record and the Write pencil.
        case addMargin
        /// "Return to Source" as a smaller line, under the Margin row, while a friend's Margin plays.
        case returnToSourceLine
        /// "Return to Source" as the full-width button, in the Margin row's place: Skim only.
        case returnFromSkimButton
        /// Mark complete under the row, on Now's full dock, when it is offered.
        case markComplete
    }

    public static func rows(friendMarginPlaying: Bool, skimPlaying: Bool, finished: Bool, compact: Bool) -> [Row] {
        if friendMarginPlaying { return [.addMargin, .returnToSourceLine] }
        if skimPlaying { return [.returnFromSkimButton] }
        if finished || compact { return [.addMargin] }
        return [.addMargin, .markComplete]
    }
}
