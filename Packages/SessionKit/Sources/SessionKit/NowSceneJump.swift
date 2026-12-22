import Foundation

/// Playing from a sentence on the Now tab (#5936): a rewind or fast-forward mark in the gutter beside each sentence, and a
/// tap on that strip plays from the sentence's start. These are the rules the view only draws.
public enum NowSceneJump {
    /// Which way a jump to a row moves playback, which picks the mark: ◀◀ for a sentence behind the playing place, ▶▶ for
    /// one ahead of it.
    public enum Direction: Sendable, Equatable {
        case behind
        case ahead
    }

    /// The row's direction from where playback is, never from where the listener has scrolled. `playingSentenceStart` is
    /// the start of the sentence playback is in, whichever scene is on screen: in an older scene every row is behind it, in
    /// a later one every row is ahead. Nil for the playing sentence itself, which offers no jump, and when nothing plays.
    public static func direction(rowStart: Int, playingSentenceStart: Int?) -> Direction? {
        guard let playingSentenceStart, rowStart != playingSentenceStart else { return nil }
        return rowStart < playingSentenceStart ? .behind : .ahead
    }

    /// Whether the scene shows marks at all. None while a Margin is recorded or written (the listener's place is held),
    /// none while something other than the source plays (no source offset; a Margin's voice, which plays beside the held
    /// source; a Skim or chapter summary; a Margin moment), and none on a spoken note, whose rows already play from a
    /// tapped sentence (#4780).
    public static func marksShown(sourcePlaying: Bool, voiceOrSummaryPlaying: Bool, capturing: Bool, isNote: Bool) -> Bool {
        sourcePlaying && !voiceOrSummaryPlaying && !capturing && !isNote
    }

    /// What the view compares rows against: the playing sentence's start while it is in the scene on screen. While the
    /// listener reads another scene every row has the same direction, so the pivot is a fixed value past the scene's
    /// edge and a sentence playing on elsewhere redraws no row.
    public static func pivot(playingSentenceStart: Int?, shownSceneStart: Int?, shownIsPlaying: Bool) -> Int? {
        guard let playingSentenceStart else { return nil }
        guard !shownIsPlaying, let shownSceneStart else { return playingSentenceStart }
        return playingSentenceStart > shownSceneStart ? Int.max : Int.min
    }

    /// The VoiceOver action on a row with a mark; the strip itself is hidden from VoiceOver.
    public static func actionName(_ direction: Direction) -> String {
        switch direction {
        case .behind: "Play from here, earlier"
        case .ahead: "Play from here, later"
        }
    }

    /// The mark's SF Symbol.
    public static func symbol(_ direction: Direction) -> String {
        switch direction {
        case .behind: "backward.fill"
        case .ahead: "forward.fill"
        }
    }
}
