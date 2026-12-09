import Foundation

/// Retries links that were waiting for a connection as soon as the network comes back (#1546). It listens to
/// the app's one connectivity monitor and fires only on a change from offline to online, never on the first
/// report, so a link that timed out on a working connection waits for the next activation instead of looping.
///
/// One exception (#5640): a link that waited only because the network hadn't reported yet (`undecidedCount`) is
/// retried once when the first report says online, so the drain can tell a missing host from an offline phone.
@MainActor
public final class PendingHandoffNetworkRetry {
    private var observer: UUID?
    private var lastTransport: PodcastNetworkTransport?
    private var isWaiting = false
    private var hasUndecided = false
    private var retry: (() -> Void)?

    public init() {}

    /// Call after each drain with the number of links still waiting. Starts listening the first time one waits.
    public func update(
        waitingCount: Int,
        undecidedCount: Int = 0,
        connectivity: any ConnectivityProviding,
        retry: @escaping () -> Void
    ) {
        isWaiting = waitingCount > 0
        hasUndecided = isWaiting && undecidedCount > 0
        self.retry = retry
        guard isWaiting, observer == nil else { return }
        connectivity.start()
        observer = connectivity.addObserver { [weak self] transport in
            self?.transportChanged(to: transport)
        }
    }

    public func transportChanged(to transport: PodcastNetworkTransport) {
        let cameBack = lastTransport == .unavailable && transport != .unavailable
        let firstReportOnline = lastTransport == nil && transport != .unavailable && hasUndecided
        lastTransport = transport
        if firstReportOnline { hasUndecided = false }
        if (cameBack || firstReportOnline), isWaiting { retry?() }
    }
}
