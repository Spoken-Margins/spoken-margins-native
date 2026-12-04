import Darwin
import Foundation
@testable import SpokenMarginsApp

/// Prints the main thread's stack every half second until `finish()` is called, at most four times (#2195).
final class MainThreadStallWatch: @unchecked Sendable {
    private let lock = NSLock()
    private var finished = false
    private let label: String
    private let start = Date()
    private let mainThread: pthread_t

    /// Call on the main thread.
    init(label: String) {
        dispatchPrecondition(condition: .onQueue(.main))
        self.label = label
        mainThread = pthread_self()
        schedule(after: 0.5, remaining: 4)
    }

    func finish() { lock.withLock { finished = true } }

    private func schedule(after delay: TimeInterval, remaining: Int) {
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + delay) { [self] in
            guard remaining > 0, !lock.withLock({ finished }) else { return }
            let frames = MainThreadStackSampler.sample(mainThread)
            let elapsed = String(format: "%.2f", Date().timeIntervalSince(start))
            print("Main thread stack \(elapsed) s into the drain \(label) (#2195):\n" + frames.joined(separator: "\n"))
            schedule(after: 0.5, remaining: remaining - 1)
        }
    }
}
