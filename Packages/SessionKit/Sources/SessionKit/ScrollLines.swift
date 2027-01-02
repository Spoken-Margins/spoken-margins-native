/// A scroll of equal-height lines that never cuts one in half (#6917, the link note card's words at large text).
public enum ScrollLines {
    /// The height of the largest whole number of lines that fits in `room`, never less than one line.
    public static func height(room: Double, line: Double) -> Double {
        guard line > 0 else { return max(room, 0) }
        // The small allowance keeps a room of exactly n lines at n when the arithmetic lands a hair under.
        return max(((room + 0.001) / line).rounded(.down), 1) * line
    }

    /// The same under a headline in larger type: `head` tall, `gap` above the lines. A room the headline alone fills past
    /// shows whole lines of it (`headLine`); any other ends at the headline's end or at the end of a line under it, so no line
    /// of either size is cut (#7112).
    public static func height(room: Double, head: Double, headLine: Double, gap: Double, line: Double) -> Double {
        guard head > 0, line > 0, room + 0.001 >= head else { return height(room: room, line: headLine) }
        let lines = ((room + 0.001 - head - gap) / line).rounded(.down)
        return lines >= 1 ? head + gap + lines * line : head
    }

    /// Where a scroll comes to rest: the whole line nearest `offset`.
    public static func rest(offset: Double, line: Double) -> Double {
        line > 0 ? (offset / line).rounded() * line : offset
    }
}
