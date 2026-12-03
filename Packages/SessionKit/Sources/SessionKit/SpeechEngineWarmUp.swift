import Foundation

/// Loads a speech engine once, off the main thread, and holds the first `speak` until it is loaded (#5620).
///
/// The system speech engine's first `speak` after launch waits on a semaphore inside TextToSpeech while the engine
/// loads. Called from the main thread, that wait froze the app for about 25 s on a fresh simulator install (Test Desk
/// run 1 for #5611, `SystemSpeechPlaybackClient.play` → `AVSpeechSynthesizer.speak` → `semaphore_wait_trap`). On a phone a
/// wait that long trips the watchdog if the app goes to the background meanwhile. The warm-up runs the loading work on
/// its own queue, and each `whenWarm` body runs on `deliver` (the main queue in the app) with `true` once that work has
/// answered. A body still waiting `cap` after it asked runs with `false` instead: the engine is not loaded, so the
/// caller must not speak (that would block the main thread on the rest of the load, the #5620 audit on PR #5740). Only
/// the load's own answer makes the engine warm; a later body waits again, with its own cap.
///
/// Pure Foundation, so the ordering is host-tested on Linux; the AVFoundation work is `SystemSpeechEngineWarmUp`.
public final class SpeechEngineWarmUp: @unchecked Sendable {
    public enum State: Equatable, Sendable {
        case cold
        case warming
        case warm
    }

    /// Does the loading on the warm-up's queue and calls `done` when the engine has answered (any thread; only the
    /// first call counts).
    public typealias Work = @Sendable (_ done: @escaping @Sendable () -> Void) -> Void
    public typealias Deliver = @Sendable (_ body: @escaping @Sendable () -> Void) -> Void
    /// `loaded` is true when the engine answered, false when the body's cap passed first.
    public typealias Body = @Sendable (_ loaded: Bool) -> Void

    /// Above the ~25 s load the Test Desk measured on a fresh simulator install, and below the 40 s at which the
    /// session engine's start watchdog gives up (`PlaybackStartAttempt`, 10 s timeout × 4), so a load that never
    /// answers ends as this client's own failure rather than the watchdog's.
    public static let defaultCap: TimeInterval = 35

    private let lock = NSLock()
    private var state: State = .cold
    private var waiters: [Int: Body] = [:]
    private var nextWaiter = 0
    private let queue: DispatchQueue
    private let cap: TimeInterval
    private let deliver: Deliver
    private let work: Work

    public init(
        cap: TimeInterval = SpeechEngineWarmUp.defaultCap,
        queue: DispatchQueue = DispatchQueue(label: "SessionKit.SpeechEngineWarmUp", qos: .userInitiated),
        deliver: @escaping Deliver = { body in DispatchQueue.main.async(execute: body) },
        work: @escaping Work
    ) {
        self.cap = cap
        self.queue = queue
        self.deliver = deliver
        self.work = work
    }

    /// A warm-up with nothing to load: every body runs at once. For clients whose engine needs no warming, and tests.
    public static func alreadyWarm() -> SpeechEngineWarmUp {
        let warmUp = SpeechEngineWarmUp(work: { done in done() })
        warmUp.state = .warm
        return warmUp
    }

    public var currentState: State {
        lock.lock()
        defer { lock.unlock() }
        return state
    }

    public var isWarm: Bool { currentState == .warm }

    /// Starts loading if nothing has yet. Returns at once; never blocks the caller.
    public func warm() {
        lock.lock()
        guard state == .cold else {
            lock.unlock()
            return
        }
        state = .warming
        lock.unlock()
        let loaded: @Sendable () -> Void = { [weak self] in self?.loaded() }
        queue.async { [work] in work(loaded) }
    }

    /// Runs `body(true)` now when the engine is warm (on the caller's thread). Otherwise starts the warm-up and runs
    /// `body` through `deliver`: with `true` once the load answers, or with `false` if `cap` passes first. Returns
    /// whether `body` already ran.
    @discardableResult
    public func whenWarm(_ body: @escaping Body) -> Bool {
        lock.lock()
        if state == .warm {
            lock.unlock()
            body(true)
            return true
        }
        let id = nextWaiter
        nextWaiter += 1
        waiters[id] = body
        lock.unlock()
        warm()
        // Not on `queue`: the load can hold that queue for as long as the engine takes, and the cap must still fire.
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + cap) { [weak self] in self?.expire(id) }
        return false
    }

    private func loaded() {
        lock.lock()
        guard state != .warm else {
            lock.unlock()
            return
        }
        state = .warm
        let ready = waiters.sorted { $0.key < $1.key }.map(\.value)
        waiters.removeAll()
        lock.unlock()
        for body in ready { deliver { body(true) } }
    }

    private func expire(_ id: Int) {
        lock.lock()
        let body = waiters.removeValue(forKey: id)
        lock.unlock()
        if let body { deliver { body(false) } }
    }
}
