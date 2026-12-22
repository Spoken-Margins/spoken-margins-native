import Foundation

/// "Hear what changed" (#6006): plays only a draft's changed passages, one after another, and pauses after the last. Pure.
///
/// The app reads the playhead's text offset on each progress tick and asks `observe(offset:)` what to do: keep playing,
/// go to the next change (seek there, after its asking Margin's voice), finish (pause), or leave (the listener moved the
/// playhead somewhere no change is, so the run ends and the draft plays on from there).
///
/// "Nothing hops by itself" (`MarginMomentSequence`, owner 2026-11-06) governs a review of Margins, where the item plays on
/// between them. This run hops only between passages the listener asked for by name, as catch-up plays only the new
/// Margins (#4785), and never past one.
public struct DraftChangesRun: Equatable, Sendable {
    /// How far before a change's start the playhead may sit and still count as in it: a seek may land at the sentence's
    /// start a little earlier than the run asked for.
    public static let startSlack = 40
    /// Ticks a seek the run made may take to show in the playhead before it counts as the listener's own move.
    static let seekTicks = 4

    public enum Step: Equatable, Sendable {
        case keepPlaying
        /// Seek to `offset` and play the change at `index` (its asking voice first).
        case goTo(index: Int, offset: Int)
        /// The last change has played: pause where it ended.
        case finish
        /// The listener went where no change is: end the run, keep playing.
        case leave
    }

    public let itemId: String
    public let changes: [DraftChange]
    public private(set) var index = 0
    public private(set) var isFinished = false
    private var pendingSeek: (offset: Int, ticksLeft: Int)?

    public static func == (lhs: DraftChangesRun, rhs: DraftChangesRun) -> Bool {
        lhs.itemId == rhs.itemId && lhs.changes == rhs.changes && lhs.index == rhs.index && lhs.isFinished == rhs.isFinished
            && lhs.pendingSeek?.offset == rhs.pendingSeek?.offset && lhs.pendingSeek?.ticksLeft == rhs.pendingSeek?.ticksLeft
    }

    /// Nil when there is nothing to play.
    public init?(itemId: String, changes: [DraftChange]) {
        let playable = changes.filter { $0.playLength > 0 }
        guard !playable.isEmpty else { return nil }
        self.itemId = itemId
        self.changes = playable
    }

    public var current: DraftChange { changes[index] }
    /// "What changed · 3 of 7".
    public var eyebrow: String { isFinished ? "What changed" : "What changed · \(index + 1) of \(changes.count)" }
    /// "That's all 7 changes", or the current change's kind.
    public var title: String {
        isFinished ? (changes.count == 1 ? "That's the one change" : "That's all \(changes.count) changes") : current.kind.title
    }
    /// What VoiceOver says when the run moves to a change: "Change 4 of 7, rewritten".
    public var announcement: String {
        isFinished ? title : "Change \(index + 1) of \(changes.count), \(current.kind.title.lowercased())"
    }

    /// The first step: go to the first change.
    public mutating func start() -> Step { go(to: 0) }

    /// "Next change": the next one now, or finish after the last.
    public mutating func next() -> Step {
        guard !isFinished else { return .keepPlaying }
        guard index + 1 < changes.count else {
            isFinished = true
            return .finish
        }
        return go(to: index + 1)
    }

    /// The draft reached its end while the last change played: the run is finished, with nothing to pause. True when
    /// that finished it.
    public mutating func sourceEnded() -> Bool {
        guard !isFinished, index == changes.count - 1 else { return false }
        isFinished = true
        return true
    }

    /// What to do at a progress tick with the playhead at `offset` characters.
    public mutating func observe(offset: Int) -> Step {
        guard !isFinished else { return .keepPlaying }
        if let seek = pendingSeek {
            if contains(current, offset) {
                pendingSeek = nil
            } else if seek.ticksLeft > 0 {
                pendingSeek = (seek.offset, seek.ticksLeft - 1)
                return .keepPlaying
            } else {
                pendingSeek = nil
            }
        }
        let change = current
        if offset >= change.playEnd {
            if index + 1 < changes.count, contains(changes[index + 1], offset) {
                index += 1 // the next change starts where this one ended
                return .keepPlaying
            }
            // Within a tick of this change's end: the run moves on. Further ahead the listener jumped.
            if offset < change.playEnd + Self.tickReach, index + 1 < changes.count { return go(to: index + 1) }
            if offset < change.playEnd + Self.tickReach {
                isFinished = true
                return .finish
            }
        } else if contains(change, offset) {
            return .keepPlaying
        }
        // A move the run didn't make: into another change, the run follows it; anywhere else, it ends.
        if let other = changes.firstIndex(where: { contains($0, offset) }) {
            index = other
            return .keepPlaying
        }
        return .leave
    }

    /// How far past a change's end one progress tick can carry the playhead at 3× (0.5 s at about 14 characters a second,
    /// with room to spare), so a tick that lands just past the end still counts as reaching it.
    static let tickReach = 60

    private func contains(_ change: DraftChange, _ offset: Int) -> Bool {
        offset >= change.playStart - Self.startSlack && offset < change.playEnd
    }

    private mutating func go(to target: Int) -> Step {
        index = target
        let offset = changes[target].playStart
        pendingSeek = (offset, Self.seekTicks)
        return .goTo(index: target, offset: offset)
    }
}
