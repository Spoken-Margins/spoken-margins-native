import Foundation

/// Where a running sleep timer will stop, as the sleep popover shows it when reopened (#5736): one line of words, and a
/// strip of the item playing and the next queued items with the stop marked on it. Pure; the app passes the time left
/// in the item playing and the queued items' lengths, all at the listener's speed.
public enum SleepTimerStopPreview {
    /// A queued item as the preview counts it: its title and its full length at the listener's speed, or nil when the
    /// length isn't known. A queued item counts at its full length, not from a saved place.
    public struct QueuedItem: Equatable, Sendable {
        public var title: String
        public var seconds: Double?

        public init(title: String, seconds: Double?) {
            self.title = title
            self.seconds = seconds
        }
    }

    /// At most this many queued items are drawn on the strip.
    public static let maximumQueuedSegments = 3

    /// The popover's width (Design, Screens): 345 pt, and at accessibility sizes the window's width less 16 pt each side,
    /// so it grows on a wide phone instead of staying at 345. An iPad window stops it at 540 pt, a form sheet's width.
    public static func popoverWidth(windowWidth: Double?, accessibilitySize: Bool) -> Double {
        guard accessibilitySize, let windowWidth, windowWidth > 0 else { return 345 }
        return min(windowWidth - 32, 540)
    }

    /// The stop line under the readout, or nil when nothing true can be said (a minutes timer in an item whose time
    /// left isn't known, with nothing queued).
    /// - Parameters:
    ///   - currentRemainingSeconds: the item playing's time left at the listener's speed, if known.
    ///   - queued: the available queued items in the order they would start.
    public static func line(
        state: SleepTimerState, now: Date, noun: SourceNoun, currentRemainingSeconds: Double?, queued: [QueuedItem]
    ) -> String? {
        switch state {
        case .inactive:
            return nil
        case .expiryDeferred:
            return "Pauses after recording"
        case .armed(.endOfItem, _, _):
            return "Stops when this \(noun.inSentence) ends"
        case .armed(.endOfChapter, _, _):
            return "Stops when this chapter ends"
        case .armed(_, nil, _):
            return nil
        case .armed(_, let deadline?, _):
            let secondsLeft = max(0, deadline.timeIntervalSince(now))
            guard let current = known(currentRemainingSeconds) else {
                return queued.isEmpty ? nil : "Plays on into the queue"
            }
            if secondsLeft <= current { return "Stops during this \(noun.inSentence)" }
            var left = secondsLeft - current
            for item in queued {
                guard let length = known(item.seconds) else { return "Plays on into the queue" }
                if left <= length {
                    let minutes = max(1, Int((left / 60).rounded(.up)))
                    return "Stops \(minutes) min into \(item.title)"
                }
                left -= length
            }
            return queued.isEmpty ? "This \(noun.inSentence) ends first" : "Everything queued ends first"
        }
    }

    /// The strip: the item playing's time left, then up to three queued items, and where the timer stops among them.
    public struct Strip: Equatable, Sendable {
        public struct Segment: Equatable, Sendable {
            /// The segment's length in seconds at the listener's speed.
            public var seconds: Double
            /// How much of it will still play before the stop, 0...1: 1 is drawn as an outline, 0 as solid faint, and
            /// anything between is split at that point.
            public var playsFraction: Double
        }

        public var segments: [Segment]
        /// The segment the stop falls in, and how far into it, 0...1. A stop after every drawn segment sits at the end
        /// of the last one.
        public var stopIndex: Int
        public var stopFraction: Double

        /// Each segment's drawn width: proportional to its length, never under `minimum`, filling `totalWidth` less a
        /// `gap` between segments.
        public func widths(totalWidth: Double, gap: Double, minimum: Double) -> [Double] {
            SleepTimerStopPreview.widths(seconds: segments.map(\.seconds), totalWidth: totalWidth, gap: gap, minimum: minimum)
        }

        /// The stop's x position along the strip, for the moon over it.
        public func stopX(totalWidth: Double, gap: Double, minimum: Double) -> Double {
            let drawn = widths(totalWidth: totalWidth, gap: gap, minimum: minimum)
            guard drawn.indices.contains(stopIndex) else { return totalWidth }
            let before = drawn[..<stopIndex].reduce(0, +) + Double(stopIndex) * gap
            return before + drawn[stopIndex] * stopFraction
        }
    }

    /// The strip, or nil when it isn't shown: nothing queued, a timer with no stop point on the strip (a deferred expiry,
    /// End of Chapter whose chapter time left isn't known), or a segment before the stop with no known length.
    /// - Parameter chapterRemainingSeconds: for End of Chapter, the chapter's time left at the listener's speed; the stop
    ///   falls that far into the item playing.
    public static func strip(
        state: SleepTimerState, now: Date, currentRemainingSeconds: Double?, queued: [QueuedItem],
        chapterRemainingSeconds: Double? = nil
    ) -> Strip? {
        guard !queued.isEmpty, let current = known(currentRemainingSeconds) else { return nil }
        let shown = Array(queued.prefix(maximumQueuedSegments))
        switch state {
        case .armed(.endOfItem, _, _):
            // Every queued segment is after the stop, so their lengths must be known to draw them in proportion.
            guard let lengths = knownLengths(shown) else { return nil }
            let segments = [Strip.Segment(seconds: current, playsFraction: 1)]
                + lengths.map { Strip.Segment(seconds: $0, playsFraction: 0) }
            return Strip(segments: segments, stopIndex: 0, stopFraction: 1)
        case .armed(.endOfChapter, _, _):
            // The chapter ends inside the item playing (End of Chapter never applies in the last chapter), so the stop is
            // in segment 0 and every queued segment is after it.
            guard let chapter = known(chapterRemainingSeconds), let lengths = knownLengths(shown) else { return nil }
            let fraction = current > 0 ? min(1, chapter / current) : 1
            let segments = [Strip.Segment(seconds: current, playsFraction: fraction)]
                + lengths.map { Strip.Segment(seconds: $0, playsFraction: 0) }
            return Strip(segments: segments, stopIndex: 0, stopFraction: fraction)
        case .armed(let mode, let deadline?, _) where mode != .endOfChapter:
            guard let lengths = knownLengths(shown) else { return nil }
            var left = max(0, deadline.timeIntervalSince(now))
            var segments: [Strip.Segment] = []
            var stop: (index: Int, fraction: Double)?
            for (index, length) in ([current] + lengths).enumerated() {
                if stop != nil {
                    segments.append(.init(seconds: length, playsFraction: 0))
                } else if left <= length {
                    let fraction = length > 0 ? left / length : 1
                    segments.append(.init(seconds: length, playsFraction: fraction))
                    stop = (index, fraction)
                } else {
                    segments.append(.init(seconds: length, playsFraction: 1))
                    left -= length
                }
            }
            let resolved = stop ?? (segments.count - 1, 1)
            return Strip(segments: segments, stopIndex: resolved.index, stopFraction: resolved.fraction)
        default:
            return nil
        }
    }

    static func widths(seconds: [Double], totalWidth: Double, gap: Double, minimum: Double) -> [Double] {
        guard !seconds.isEmpty else { return [] }
        let available = max(0, totalWidth - gap * Double(seconds.count - 1))
        let floor = min(minimum, available / Double(seconds.count))
        var pinned = Set<Int>()
        var widths = Array(repeating: floor, count: seconds.count)
        // Pin any segment that would fall under the minimum, then share the rest in proportion; repeat until stable.
        while true {
            let free = seconds.indices.filter { !pinned.contains($0) }
            let room = available - Double(pinned.count) * floor
            let total = free.reduce(0.0) { $0 + max(0, seconds[$1]) }
            var changed = false
            for index in free {
                let share = total > 0 ? max(0, seconds[index]) / total * room : room / Double(free.count)
                if share < floor {
                    pinned.insert(index)
                    widths[index] = floor
                    changed = true
                } else {
                    widths[index] = share
                }
            }
            if !changed || free.isEmpty { break }
        }
        return widths
    }

    private static func known(_ seconds: Double?) -> Double? {
        guard let seconds, seconds.isFinite, seconds >= 0 else { return nil }
        return seconds
    }

    private static func knownLengths(_ items: [QueuedItem]) -> [Double]? {
        let lengths = items.compactMap { known($0.seconds) }
        return lengths.count == items.count ? lengths : nil
    }
}
