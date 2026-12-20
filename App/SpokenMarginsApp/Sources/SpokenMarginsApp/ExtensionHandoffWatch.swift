import Foundation
import SessionKit
#if canImport(UIKit)
import UIKit
#endif

/// Reads the App Group's hand-off folders when the share extension says it wrote one, while the app is in front (#6529).
///
/// Launch and scene activation drain the folders too; this covers the case where neither happens: Spoken Margins on screen
/// beside Safari on an iPad (or in Slide Over), where the share card said "Sent" and the Library beside it didn't change.
/// In the background the app is suspended and its next activation drains, so a ping then is ignored. A ping while a drain
/// runs makes that drain go round once more (`pendingHandoffDrainGate`), never a second drain at once.
@MainActor
final class ExtensionHandoffWatch {
    static let shared = ExtensionHandoffWatch()

    private var observation: HandoffWrittenSignal.Observation?

    /// Starts once; later calls do nothing. `drain` runs on the main actor after each ping that arrives in front.
    func start(drain: @escaping @MainActor @Sendable () -> Void) {
        guard observation == nil else { return }
        observation = HandoffWrittenSignal.Observation {
            guard Self.isInFront else { return }
            drain()
        }
    }

    func stop() {
        observation?.cancel()
        observation = nil
    }

    private static var isInFront: Bool {
        #if canImport(UIKit)
        UIApplication.shared.applicationState != .background
        #else
        true
        #endif
    }
}

/// The Google Doc links a drain leaves alone while the share card may still swap them for the Word file, and the one later
/// drain that picks up what is left (#6529). The rule is `GoogleDocShareHold` in SessionKit.
@MainActor
final class GoogleDocShareHoldTimer {
    static let shared = GoogleDocShareHoldTimer()

    private var task: Task<Void, Never>?
    private var fireAt: Date?

    /// The pending ids to leave for now, each with when it may be fetched. Reads each hand-off: run it off the main thread.
    nonisolated static func held(
        _ listing: [(id: String, fileDate: Date)], store: SourceLinkHandoffStore, now: Date
    ) -> [String: Date] {
        var held: [String: Date] = [:]
        for entry in listing {
            guard let handoff = try? store.handoff(payloadID: entry.id),
                  let until = GoogleDocShareHold.heldUntil(
                    sourceSurface: handoff.sourceSurface, inputURL: handoff.inputURL, writtenAt: entry.fileDate, now: now)
            else { continue }
            held[entry.id] = until
        }
        return held
    }

    /// Drains once at `date` (a moment after), unless a drain is already set for no later. That drain sets the next.
    func drain(at date: Date, _ drain: @escaping @MainActor @Sendable () -> Void) {
        if task != nil, let fireAt, fireAt <= date { return }
        task?.cancel()
        fireAt = date
        let delay = max(0, date.timeIntervalSinceNow) + 0.25
        task = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.task = nil
            self?.fireAt = nil
            drain()
        }
    }
}
