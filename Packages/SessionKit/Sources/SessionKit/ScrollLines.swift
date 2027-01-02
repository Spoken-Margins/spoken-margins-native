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

    /// Where a scroll comes to rest: the nearest of its stops, which are whole lines down from the top and the `end`. A stop
    /// less than a line short of the end is none: resting there cut the last line's tails and kept the chevron up (#7112).
    public static func rest(offset: Double, line: Double, end: Double) -> Double {
        let end = max(end, 0)
        guard line > 0 else { return min(max(offset, 0), end) }
        let lastLine: Double = max(((end + 0.5) / line - 1).rounded(.down), 0)
        let stop: Double = min(max((offset / line).rounded(), 0), lastLine) * line
        return nearest(to: offset, [stop, end])
    }

    /// The same under a headline in larger type, in a scroll `viewport` tall: each stop puts the end of a line, of either
    /// size, at the scroll's bottom edge.
    public static func rest(
        offset: Double, viewport: Double, head: Double, headLine: Double, gap: Double, line: Double, end: Double
    ) -> Double {
        let end = max(end, 0)
        guard head > 0, headLine > 0, line > 0 else { return rest(offset: offset, line: headLine, end: end) }
        let last: Double = end - min(line, headLine) + 0.5
        var ends: [Double] = Array(stride(from: headLine, through: head + 0.5, by: headLine))
        ends += Array(stride(from: head + gap + line, through: viewport + end, by: line))
        var stops: [Double] = [0, end]
        for lineEnd in ends {
            let stop: Double = lineEnd - viewport
            if stop > 0, stop <= last { stops.append(stop) }
        }
        return nearest(to: offset, stops)
    }

    private static func nearest(to offset: Double, _ stops: [Double]) -> Double {
        stops.min { abs($0 - offset) < abs($1 - offset) } ?? 0
    }
}
