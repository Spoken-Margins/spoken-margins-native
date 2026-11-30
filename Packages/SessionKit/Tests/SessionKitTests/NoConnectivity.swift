import Foundation
import SessionKit

/// A network that never reports, like the app's `ConnectivityMonitor` before `start()`. The podcast download tests
/// turn network monitoring off, so the coordinator never reads it; on the simulator they got an unstarted real monitor.
@MainActor
final class NoConnectivity: ConnectivityProviding {
    let transport: PodcastNetworkTransport = .other
    let isOffline = false

    func start() {}

    @discardableResult
    func addObserver(_ handler: @escaping (PodcastNetworkTransport) -> Void) -> UUID { UUID() }

    func removeObserver(_ id: UUID) {}
}
