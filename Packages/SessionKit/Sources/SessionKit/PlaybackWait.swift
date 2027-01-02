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

    private var targetId: String?
    private var source: Source?
    private var since: Date?

    public init() {}

    /// Forgets the wait, and returns it when it had lasted `showsAfter`.
    @discardableResult
    public mutating func end(outcome: String, now: Date) -> Ended? {
        defer { targetId = nil; source = nil; since = nil }
        guard let since, let source else { return nil }
        let waited = now.timeIntervalSince(since)
        return waited >= Self.showsAfter ? Ended(source: source, seconds: Int(waited), outcome: outcome) : nil
    }

    public mutating func observe(targetId: String, source: Source, now: Date) -> Verdict {
        self.source = source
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
