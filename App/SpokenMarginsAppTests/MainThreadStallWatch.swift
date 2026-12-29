import Darwin
import Foundation
import SessionKit
@testable import SpokenMarginsApp

/// Prints the main thread's stack every half second until `finish()` is called, at most four times (#2195). `after` delays
/// the first print, so a step that normally ends sooner prints nothing and only a stuck one leaves its stack (#6511).
final class MainThreadStallWatch: @unchecked Sendable {
    private let lock = NSLock()
    private var finished = false
    private let label: String
    private let start = Date()
    private let mainThread: pthread_t

    /// Call on the main thread.
    init(label: String, after delay: TimeInterval = 0.5) {
        dispatchPrecondition(condition: .onQueue(.main))
        self.label = label
        mainThread = pthread_self()
        schedule(after: delay, remaining: 4)
    }

    func finish() { lock.withLock { finished = true } }

    private func schedule(after delay: TimeInterval, remaining: Int) {
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + delay) { [self] in
            guard remaining > 0, !lock.withLock({ finished }) else { return }
            let frames = MainThreadStackSampler.sample(mainThread)
            let elapsed = String(format: "%.2f", Date().timeIntervalSince(start))
            print("Main thread stack \(elapsed) s into \(label) (#2195):\n" + frames.joined(separator: "\n"))
            schedule(after: 0.5, remaining: remaining - 1)
        }
    }
}
