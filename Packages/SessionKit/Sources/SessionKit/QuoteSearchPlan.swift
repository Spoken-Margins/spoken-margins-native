import Foundation

/// Which stretches of the listener's copy to listen to, in order, while looking for a quote (#6376,
/// `docs/quote-links.md`, "How far to listen"). Pure: the app transcribes each window, adds the words to what it heard,
/// and asks `QuoteHeardMatch` again after each one.
public struct QuoteSearchPlan: Equatable, Sendable {
    public enum Network: Equatable, Sendable {
        case wifi
        case cellular
        /// Low Data Mode or Save-Data: no listening, the link opens at the estimate.
        case constrained
    }

    public struct Window: Equatable, Sendable {
        public var startMs: Int
        public var lengthMs: Int

        public init(startMs: Int, lengthMs: Int) {
            self.startMs = startMs
            self.lengthMs = lengthMs
        }

        public var endMs: Int { startMs + lengthMs }
    }

    public static let windowMs = 30_000
    public static let leadMs = 15_000
    public static let wifiReachMs = 10 * 60_000
    public static let cellularReachMs = 3 * 60_000

    public let estimateMs: Int
    public let windows: [Window]

    public static func reach(for network: Network) -> Int {
        switch network {
        case .wifi: return wifiReachMs
        case .cellular: return cellularReachMs
        case .constrained: return 0
        }
    }

    /// `durationMs` nil when the episode's length isn't known yet: windows past the end come back empty and cost nothing.
    /// `forwardOnly` never listens before the first window: for a passage that can only be later than the estimate, as
    /// behind inserted ads (#6608).
    public init(estimateMs: Int, durationMs: Int?, network: Network, forwardOnly: Bool = false) {
        let estimate = max(0, durationMs.map { min(estimateMs, $0) } ?? estimateMs)
        self.estimateMs = estimate
        let reach = Self.reach(for: network)
        guard reach > 0 else {
            windows = []
            return
        }
        let low = max(0, estimate - (forwardOnly ? Self.leadMs : reach))
        let high = estimate + reach
        let end = durationMs.map { min(high, $0) } ?? high
        var plan: [Window] = []
        func add(_ start: Int, _ stop: Int) {
            let clippedStart = max(low, start), clippedStop = min(end, stop)
            if clippedStop > clippedStart { plan.append(Window(startMs: clippedStart, lengthMs: clippedStop - clippedStart)) }
        }
        let first = max(0, estimate - Self.leadMs)
        add(first, first + Self.windowMs)
        add(first + Self.windowMs, first + 2 * Self.windowMs)
        var after = first + 2 * Self.windowMs
        var before = first
        while after < end || before > low {
            if after < end {
                add(after, after + Self.windowMs)
                after += Self.windowMs
            }
            if before > low {
                add(before - Self.windowMs, before)
                before -= Self.windowMs
            }
        }
        windows = plan
    }

    /// The estimate before any listening: the quote's place in a timed transcript the item already has, else the AI's
    /// guess, else the start.
    public static func estimate(quote: String?, transcript: TranscriptTimeline?, guessMs: Int?) -> (ms: Int, fromTranscript: Bool) {
        if let quote, let transcript, case let .found(startMs, _) = QuoteHeardMatch.find(
            quote: quote, in: QuoteHeardMatch.words(of: transcript)) {
            return (startMs, true)
        }
        return (guessMs ?? 0, false)
    }
}
