import Foundation

/// When the Library's queue entry shows, and in which list row (#5360).
///
/// Adding the first item to an empty queue from a row's swipe used to grow the top of the Library by the queue
/// entry's height at the same moment the swiped row slid back, so the list jumped under the finger. The entry now
/// waits for the swipe to settle, then comes in on its own. It goes the same way: its words at once when the queue
/// empties, and its room, which moves the rows, once no row is swiped. A queue already
/// holding items when the Library appears shows its entry with no wait.
///
/// Where it goes matters as much as when. Animating the height of the row that holds the search box and chips made
/// SwiftUI draw that row's content centred in the new height and slide it back: everything in it dropped by half the
/// entry's height and returned (measured: 41 pt at the default text size, 82 pt at the largest). So an entry that
/// arrives while the top of the list is in view gets a row of its own, which the list inserts while everything above
/// holds still. Away from the top, a new row would push the rows under the listener (#1990), so the entry joins the
/// top row, which is out of view, and nothing is animated.
///
/// The view calls `appeared(isQueued:)` when the Library appears and `queueChanged(isQueued:)` when the queue goes
/// between empty and not, waits out a `.showAfter` or `.hideAfter` step with a `SwipeWait`, then calls
/// `settleFinished(generation:)`; a change in between makes that call a no-op, so a queue that empties again inside the
/// wait never shows the entry.
public struct QueueEntryReveal: Equatable, Sendable {
    /// Longer than UIKit takes to finish with a swiped row, not only to spring it back: a list row inserted before then
    /// leaves the swiped row blank, or draws rows over each other, while the list moves (#5360). The row looks closed by
    /// about 0.5 s, but UIKit kept its swipe backdrop on it until about 0.9 to 1.1 s after the tap (measured on a hosted
    /// iOS 26.5 simulator). Inserts at 0.45 to 0.65 s drew wrong; inserts after the backdrop had gone drew cleanly.
    /// `UICellConfigurationState.isSwiped` is false from the tap on, so it can't be waited on instead.
    public static let settleDelay: Duration = .milliseconds(1_200)

    /// A row swiped open when the entry arrives breaks apart too, even one nothing was tapped on: its title moved onto
    /// the row above while its buttons slid on their own (#5360). So the wait is for the list to have had no swiped row
    /// for the whole delay: a row held open holds the entry back, and closing it starts the delay again, since UIKit
    /// takes as long to finish with that row. The view samples every `interval`.
    public struct SwipeWait: Sendable {
        public static let interval: Duration = .milliseconds(100)
        private let needed: Duration
        private var quiet: Duration = .zero

        public init(quietFor needed: Duration) { self.needed = needed }

        /// Takes the sample one `interval` after the last. True once the entry may move the rows.
        public mutating func sampled(rowSwiped: Bool) -> Bool {
            quiet = rowSwiped ? .zero : quiet + Self.interval
            return quiet >= needed
        }
    }

    public enum Step: Equatable, Sendable {
        case hideNow
        case showNow
        case hideAfter(Duration, generation: Int)
        case showAfter(Duration, generation: Int)
    }

    /// True only while a first add's wait runs.
    private var isHeld = false
    /// True while an emptied entry still has its room, until no row is swiped.
    private var isLeaving = false
    private var generation = 0
    /// True while the entry has its own list row. It stays true after the queue empties away from the top, so the row
    /// is emptied rather than removed: a list keeps an off-screen row's height until it comes back into view (#1990).
    public private(set) var hasOwnRow = false
    /// The queue's state as the view last reported it; nil until the Library first appears.
    private var reported: Bool?

    public init() {}

    /// Whether the entry is on screen for a queue that is or isn't empty. A view draws its body with the new queue
    /// before its change handler runs, so a queue that turned non-empty and hasn't been reported yet stays hidden;
    /// otherwise that first draw would show the entry for a frame and bring the jump back.
    public func showsEntry(isQueued: Bool) -> Bool {
        isQueued && reported == true && !isHeld
    }

    /// Whether the emptied entry still takes its room, drawing nothing: the row swiped to take the last item out of the
    /// queue drew blank when the entry's room went at once (#5360). True too on the draw before the view reports it.
    public func keepsRoom(isQueued: Bool) -> Bool {
        !isQueued && (isLeaving || (reported == true && !isHeld))
    }

    /// The Library appeared: whatever the queue holds now shows with no wait, in the row it was already in.
    public mutating func appeared(isQueued: Bool) {
        generation += 1
        reported = isQueued
        isHeld = false
        isLeaving = false
    }

    /// The list's top came back into view: an emptied row of the entry's own, a point tall by now, is dropped, so the
    /// next first add finds the list as it was.
    public mutating func reachedTop(isQueued: Bool) {
        if !isQueued, !isLeaving { hasOwnRow = false }
    }

    /// The queue went from empty to holding items (`true`), or back (`false`).
    public mutating func queueChanged(isQueued: Bool, topInView: Bool) -> Step {
        generation += 1
        let wasShown = reported == true && !isHeld
        let wasLeaving = isLeaving
        reported = isQueued
        isHeld = false
        isLeaving = false
        if isQueued {
            // Back before its room went: nothing moves, so there is nothing to wait for.
            if wasLeaving { return .showNow }
            isHeld = true
            return .showAfter(Self.settleDelay, generation: generation)
        }
        // Off screen, its room moves nothing the listener sees.
        guard wasShown, topInView else {
            if topInView { hasOwnRow = false }
            return .hideNow
        }
        isLeaving = true
        return .hideAfter(Self.settleDelay, generation: generation)
    }

    /// Another item was queued while the first add's wait runs, maybe by a second swipe whose row UIKit still holds, so
    /// the wait starts again. Nil when nothing is waiting.
    public mutating func queuedAnother() -> Step? {
        guard isHeld else { return nil }
        generation += 1
        return .showAfter(Self.settleDelay, generation: generation)
    }

    /// Whether the wait that `generation` names still runs, so a view can stop sampling once it doesn't.
    public func isWaiting(generation asked: Int) -> Bool {
        (isHeld || isLeaving) && asked == generation
    }

    /// Ends a `.showAfter` or `.hideAfter` wait. Returns whether the entry moves now; false when the queue changed since.
    public mutating func settleFinished(generation finished: Int, topInView: Bool) -> Bool {
        guard finished == generation, isHeld || isLeaving else { return false }
        // Scrolled away since it emptied, its own row is left in place, empty.
        if topInView { hasOwnRow = isHeld }
        isHeld = false
        isLeaving = false
        return true
    }
}
