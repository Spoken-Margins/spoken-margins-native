import Foundation

/// A confirmed start whose player has gone silent without being asked to (#7196). The engine feeds it each sync while
/// the client says `.waiting`, and it says when to tell the listener and when to stop. It starts and resumes nothing.
public struct PlaybackWait: Equatable, Sendable {
    /// What is silent, which sets how long it may stay so.
    public enum Source: String, Equatable, Sendable {
        case stream, localFile, voice
        public var limit: TimeInterval {
            switch self {
            case .stream: 120
            case .localFile: 10
            case .voice: 150 // behind the client's own hand-over, which can take two minutes while its model loads
            }
        }
    }

    public enum Verdict: Equatable, Sendable { case waiting(PlaybackWaitPhase?), giveUp }

    /// A wait that lasted long enough to be told, for diagnostics.
    public struct Ended: Equatable, Sendable {
        public let source: Source
        public let seconds: Int
        public let outcome: String
    }

    public static let showsAfter: TimeInterval = 5
    /// How long a player may say it is playing, with its clock still, before it is believed.
    static let believesPlayingAfter: TimeInterval = 3
    /// The furthest the clock can move between two looks and still count as sound, not a jump to another place.
    static let furthestStepMs = 5_000
    /// The same for a look that came late: the clock's fastest pace, per millisecond since the last look.
    static let fastestClockPerElapsed = 4.0

    private var targetId: String?
    private var source: Source?
    private var since: Date?
    private var clockMs: Int?
    private var lookedAt: Date?
    private var playingSince: Date?

    public init() {}

    public var isActive: Bool { since != nil }

    /// The player says it is playing again. A player can say so for a moment while nothing sounds, after a seek into
    /// audio it doesn't have, so the wait ends only once the clock moves, or the claim has held. A voice has no clock.
    public mutating func soundReturned(clockMs: Int?, now: Date) -> Bool {
        guard let clockMs, let last = self.clockMs else { return true }
        // A busy app looks late, and sound that came back meanwhile has moved the clock further than one step.
        let late = lookedAt.map { Int(now.timeIntervalSince($0) * 1_000 * Self.fastestClockPerElapsed) } ?? 0
        if clockMs > last, clockMs - last < max(Self.furthestStepMs, late) { return true }
        guard let playingSince else {
            self.playingSince = now
            self.clockMs = clockMs
            lookedAt = now
            return false
        }
        return now.timeIntervalSince(playingSince) >= Self.believesPlayingAfter
    }

    /// Forgets the wait, and returns it when it had lasted `showsAfter`.
    @discardableResult
    public mutating func end(outcome: String, now: Date) -> Ended? {
        defer { targetId = nil; source = nil; since = nil; clockMs = nil; lookedAt = nil; playingSince = nil }
        guard let since, let source else { return nil }
        let waited = now.timeIntervalSince(since)
        return waited >= Self.showsAfter ? Ended(source: source, seconds: Int(waited), outcome: outcome) : nil
    }

    /// A silent look. `clockMs` is where the player's clock stands, nil for a voice.
    public mutating func observe(targetId: String, source: Source, clockMs: Int?, claimsPlaying: Bool = false, now: Date) -> Verdict {
        self.source = source
        lookedAt = now
        if !claimsPlaying {
            self.clockMs = clockMs
            playingSince = nil
        }
        let first: PlaybackWaitPhase? = source == .stream ? .brief : nil
        guard let since, self.targetId == targetId, now >= since else {
            self.targetId = targetId
            self.since = now
            return .waiting(first)
        }
        let waited = now.timeIntervalSince(since)
        if waited >= source.limit { return .giveUp }
        return .waiting(waited >= Self.showsAfter ? .shown : first)
    }
}
