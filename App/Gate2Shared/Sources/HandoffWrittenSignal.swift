import Foundation
#if canImport(Darwin)
import Darwin
#endif
// notify_post and friends live in the SDK's own `notify` module (<notify.h>); `import Darwin` doesn't bring them in.
// The calls below stay under canImport(Darwin), so a missing module fails the build instead of switching the ping off.
#if canImport(notify)
import notify
#endif

/// A ping from the share extension to the app: "a share was just handed off" (#6529).
///
/// An extension can't open the app, and before this the app read the App Group's hand-off folders only at launch and
/// when a scene became active. On an iPad with Spoken Margins beside Safari, the app stays in front while Safari's share
/// sheet runs, so the card said "Sent" and nothing arrived until the listener left the app and came back. The extension
/// now posts this Darwin notification after each hand-off it writes, and the app drains on it while it is in front.
///
/// A Darwin notification carries no data, only its name, so nothing about the share leaves the hand-off folder. Posts are
/// coalesced by the system and a drain request made while one runs goes round once more, so an extra post costs one read
/// of the folders. Compiled into the app, the share extension and the widget (`App/Gate2Shared/Sources`).
public enum HandoffWrittenSignal {
    /// Scoped to the App Group the hand-offs live in, so a debug and a legacy build never wake each other.
    public static let name = SourceLinkHandoffStore.appGroupIdentifier + ".handoff-written"

    /// Tells a running app that a hand-off is waiting. Never throws and never blocks; with no app running, nothing happens.
    public static func post() {
        #if canImport(Darwin)
        notify_post(name)
        #endif
    }

    /// Calls `handler` on the main queue after each `post()` from any process, this one included, until `cancel()`.
    public final class Observation: @unchecked Sendable {
        private var token: Int32 = 0
        private var registered = false

        public init(handler: @escaping @MainActor @Sendable () -> Void) {
            #if canImport(Darwin)
            let status = notify_register_dispatch(HandoffWrittenSignal.name, &token, DispatchQueue.main) { _ in
                MainActor.assumeIsolated { handler() }
            }
            registered = status == 0 // NOTIFY_STATUS_OK
            #endif
        }

        /// Whether the system took the registration; false leaves the app on launch and activation drains alone.
        public var isActive: Bool { registered }

        public func cancel() {
            #if canImport(Darwin)
            guard registered else { return }
            registered = false
            notify_cancel(token)
            #endif
        }

        deinit { cancel() }
    }
}
