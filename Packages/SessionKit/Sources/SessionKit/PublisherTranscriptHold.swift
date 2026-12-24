import Foundation

/// Items whose publisher transcript is being looked up or downloaded. Listening for an episode's words costs battery and
/// data, and the publisher's file makes it needless, so the line-up waits here until every look-up and download of the
/// item has ended (#6883).
@MainActor
public final class PublisherTranscriptHold {
    private var pending: [String: Int] = [:]
    private var waiters: [String: [CheckedContinuation<Void, Never>]] = [:]

    public init() {}

    public func isHeld(_ itemId: String) -> Bool { pending[itemId] != nil }

    /// Counted: a look-up that finds a file starts its download before it ends.
    public func begin(_ itemId: String) { pending[itemId, default: 0] += 1 }

    /// Ends one `begin`, however it went: found, not there or failed.
    public func end(_ itemId: String) {
        guard let count = pending[itemId] else { return }
        guard count <= 1 else {
            pending[itemId] = count - 1
            return
        }
        pending[itemId] = nil
        for waiter in waiters.removeValue(forKey: itemId) ?? [] { waiter.resume() }
    }

    /// Returns once nothing is on its way for the item; at once when nothing is.
    public func wait(_ itemId: String) async {
        while isHeld(itemId) {
            await withCheckedContinuation { waiters[itemId, default: []].append($0) }
        }
    }
}
