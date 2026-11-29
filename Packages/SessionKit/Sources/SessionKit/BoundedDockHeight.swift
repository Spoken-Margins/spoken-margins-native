import Foundation

/// How tall the pinned playback dock may grow at accessibility text sizes (#1933).
///
/// The dock pins the pane switch, chapter row, scrubber, transport and Margin row under every pane. At the
/// largest text sizes it reached about half a 6.1-inch screen, which left the Now view almost nothing. The dock
/// now scrolls inside a bounded height: its own height while that fits under the cap, the cap when it doesn't.
public enum BoundedDockHeight {
    /// The share of the container the dock may take. Half is enough for the pane switch, a chapter row of two lines,
    /// the scrubber and the transport at the largest size, and on an iPhone SE (667 pt) it leaves the Now view
    /// about 330 pt before its own header.
    public static let maxFraction: Double = 0.5

    /// The height to give the dock. `content` is the dock's full height as last measured (0 before the first
    /// measure) and `container` the height it may use a share of.
    public static func height(content: Double, container: Double, maxFraction: Double = BoundedDockHeight.maxFraction) -> Double {
        guard container > 0 else { return max(content, 0) }
        let cap = container * maxFraction
        guard content > 0 else { return cap }
        return min(content, cap)
    }

    /// The least height the scrolling rows get under a pinned header, so the transport's round buttons always fit fully
    /// in view (#5458). In landscape at the largest size the dock goes past the cap by up to this much.
    public static let scrollingFloor: Double = 96

    /// The height to give the dock's scrolling rows when a header (the pane switch, #5458) is pinned above them, outside
    /// the scroll. The pinned header's height comes out of the cap, so the Now view keeps the room #1933 gave it.
    /// `content` is the scrolling rows' full height as last measured (0 before the first measure), `pinned` the height
    /// the dock spends outside the scroll (the header, the gap under it and the dock's own padding).
    public static func scrollingHeight(
        content: Double, container: Double, pinned: Double,
        floor: Double = BoundedDockHeight.scrollingFloor, maxFraction: Double = BoundedDockHeight.maxFraction
    ) -> Double {
        guard container > 0 else { return max(content, 0) }
        // The floor may take the dock past the cap, but never past the container: the pinned header stays in view
        // even when the rows it keeps in view are taller than what is left (landscape at the largest size).
        let room = min(max(container * maxFraction - max(pinned, 0), floor), max(container - max(pinned, 0), 0))
        guard content > 0 else { return room }
        return min(content, room)
    }

    /// The floor for the scrolling rows when the caller marks a row that must stay in view, with every row under it
    /// (#5458 follow-up). In landscape at accessibility sizes the fixed 96 pt floor showed only the rows under the
    /// transport (the Library and speed row, Add a Margin), and play/pause sat above the scroll's visible top. `content`
    /// is the rows' full height and `keepFrom` the marked row's top within them; the floor is the height from that top
    /// to the bottom, never less than `scrollingFloor`. With no mark, or before the first measure, it is `scrollingFloor`.
    /// A `keepFrom` of 0 or less counts as not measured: the marked row sits under the chapter row and scrubber, so it is
    /// never the first row, and a player opened already in landscape read 0 on its first layout pass, which made the floor
    /// the whole content and left the dock taller than the screen with play/pause below its bottom edge.
    public static func keepInViewFloor(content: Double, keepFrom: Double?) -> Double {
        guard let keepFrom, content > 0, keepFrom > 0, keepFrom < content else { return scrollingFloor }
        return max(content - keepFrom, scrollingFloor)
    }
}
