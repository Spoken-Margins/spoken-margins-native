import Foundation

/// The server's `clubs` switch as this phone reads it (#1799). Start's offers ("A book club" in "Where should this go?",
/// the Follow sheet's card) show only once it reads as on, so it has to be read before they are drawn:
///
/// - Coming to the front reads it, for every build with clubs. It is the config every listener reads the same way: no
///   consent, no identifier and no club data, and the network only when the config is missing or stale.
/// - Following and the Follow sheet read it again each time they show while it is unread, so a first look while offline
///   doesn't hide Start for the rest of the launch (audit on dc9d695, finding 5).
/// - Two reads at once share one config fetch.
public actor ClubSwitch {
    public struct Reading: Equatable, Sendable {
        /// Nil when the config couldn't be fetched (offline): unread, not off. Nothing is offered, and a check's own answer
        /// from the server says "offline", not "paused".
        public let isOn: Bool?
        public let state: ServerFeatureState
    }

    private let state: @Sendable () async -> ServerFeatureState
    private let refreshConfig: @Sendable () async -> Void
    private var inFlight: Task<Reading, Never>?
    public private(set) var last: Reading?
    /// Reads that joined one already running, so a test can tell a second read is waiting before the first finishes.
    private(set) var joinedReads = 0

    public init(
        state: @escaping @Sendable () async -> ServerFeatureState,
        refreshConfig: @escaping @Sendable () async -> Void
    ) {
        self.state = state
        self.refreshConfig = refreshConfig
    }

    /// Reads the switch, fetching the config once when there is none or it's stale (as Share as Link does). Joins a read
    /// already running.
    public func read() async -> Reading {
        if let inFlight {
            joinedReads += 1
            return await inFlight.value
        }
        let state = self.state, refreshConfig = self.refreshConfig
        let task = Task {
            var current = await state()
            guard Self.needsConfig(current) else { return Reading(isOn: current.isOn, state: current) }
            await refreshConfig()
            current = await state()
            return Reading(isOn: Self.needsConfig(current) ? nil : current.isOn, state: current)
        }
        inFlight = task
        let reading = await task.value
        inFlight = nil
        last = reading
        return reading
    }

    /// Reads only while the switch is unread: never read, or the config couldn't be fetched. Nil when it was read already.
    public func readIfUnread() async -> Reading? {
        if let last, last.isOn != nil { return nil }
        return await read()
    }

    private static func needsConfig(_ state: ServerFeatureState) -> Bool {
        if case .off(let reason) = state { return reason == .noConfig || reason == .staleConfig }
        return false
    }
}
