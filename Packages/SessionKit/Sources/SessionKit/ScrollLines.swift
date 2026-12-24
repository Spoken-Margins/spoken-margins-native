/// A scroll of equal-height lines that never cuts one in half (#6917, the link note card's words at large text).
public enum ScrollLines {
    /// The height of the largest whole number of lines that fits in `room`, never less than one line.
    public static func height(room: Double, line: Double) -> Double {
        guard line > 0 else { return max(room, 0) }
        // The small allowance keeps a room of exactly n lines at n when the arithmetic lands a hair under.
        return max(((room + 0.001) / line).rounded(.down), 1) * line
    }

    /// Where a scroll comes to rest: the whole line nearest `offset`.
    public static func rest(offset: Double, line: Double) -> Double {
        line > 0 ? (offset / line).rounded() * line : offset
    }
}
