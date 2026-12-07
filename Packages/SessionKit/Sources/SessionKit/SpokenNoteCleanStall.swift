import Foundation

/// What to do when a spoken note's made version (Shorter pauses, Without ums) stops moving while the note plays (#5879).
///
/// The owner saw "Removing ums… 80%" sit still while the note played and move again only once he paused. At 80% the
/// job is in its render (the transcripts are at most 70% of the count, `SpokenNoteCleanPipeline.run`), and once the
/// render exports it reports progress every tenth of a second (opening the takes before that takes a moment), so 20 s
/// with no report there is a stall, never slow work. The cause
/// was not reproduced; the job now runs at the listener's priority, and this rule keeps the line honest whatever the
/// cause: a fresh start once, then the listener is told to pause. A transcript reports only when a whole take is read,
/// so the clock starts when the render starts, never before.
public enum SpokenNoteCleanStall {
    /// A render that hasn't moved for this long is stuck.
    public static let quietSeconds: TimeInterval = 20

    public enum Verdict: Equatable, Sendable {
        /// Nothing to do: it is moving, it hasn't reached its render, or the note is paused (a paused note's render
        /// gets the phone to itself, so it is left to finish).
        case moving
        /// Start the job again from its saved cuts, keeping the percent shown.
        case restart
        /// Say it is stuck while the note plays, and ask for a pause.
        case askToPause
    }

    /// - Parameters:
    ///   - secondsSinceAdvance: since the render started or last moved; nil before the render starts.
    ///   - isPlaying: the note is playing.
    ///   - restarts: fresh starts this version of this note has had for a stall.
    public static func verdict(secondsSinceAdvance: TimeInterval?, isPlaying: Bool, restarts: Int) -> Verdict {
        guard let secondsSinceAdvance, isPlaying, secondsSinceAdvance >= quietSeconds else { return .moving }
        return restarts == 0 ? .restart : .askToPause
    }
}
