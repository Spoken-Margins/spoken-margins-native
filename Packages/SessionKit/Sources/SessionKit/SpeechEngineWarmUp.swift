import Foundation

/// Loads a speech engine once, off the main thread, and holds the first `speak` until it is loaded (#5620).
///
/// The system speech engine's first `speak` after launch waits on a semaphore inside TextToSpeech while the engine
/// loads. Called from the main thread, that wait froze the app for about 25 s on a fresh simulator install (Test Desk
/// run 1 for #5611, `SystemSpeechPlaybackClient.play` → `AVSpeechSynthesizer.speak` → `semaphore_wait_trap`). On a phone a
/// wait that long trips the watchdog if the app goes to the background meanwhile. The warm-up runs the loading work on
/// its own queue, and each `whenWarm` body runs on `deliver` (the main queue in the app) once that work has answered or
/// `cap` has passed, whichever comes first, so a stalled engine still lets playback try rather than wait forever.
///
/// Pure Foundation, so the ordering is host-tested on Linux; the AVFoundation work is `SystemSpeechEngineWarmUp`.
public final class SpeechEngineWarmUp: @unchecked Sendable {
    public enum State: Equatable, Sendable {
        case cold
        case warming
        case warm
    }

    /// Does the loading on the warm-up's queue and calls `done` when the engine has answered (any thread, at most once
    /// counts).
    public typealias Work = @Sendable (_ done: @escaping @Sendable () -> Void) -> Void
    public typealias Deliver = @Sendable (_ body: @escaping @Sendable () -> Void) -> Void

    private let lock = NSLock()
    private var state: State = .cold
    private var waiters: [@Sendable () -> Void] = []
    private let queue: DispatchQueue
    private let cap: TimeInterval
    private let deliver: Deliver
    private let work: Work

    public init(
        cap: TimeInterval = 20,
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
        let finish: @Sendable () -> Void = { [weak self] in self?.finish() }
        queue.async { [work] in work(finish) }
        // Not on `queue`: the load can hold that queue for as long as the engine takes, and the cap must still fire.
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + cap, execute: finish)
    }

    /// Runs `body` now when the engine is warm (on the caller's thread), otherwise starts the warm-up and runs `body`
    /// through `deliver` once it is done. Returns whether `body` already ran.
    @discardableResult
    public func whenWarm(_ body: @escaping @Sendable () -> Void) -> Bool {
        lock.lock()
        if state == .warm {
            lock.unlock()
            body()
            return true
        }
        waiters.append(body)
        lock.unlock()
        warm()
        return false
    }

    private func finish() {
        lock.lock()
        guard state != .warm else {
            lock.unlock()
            return
        }
        state = .warm
        let ready = waiters
        waiters.removeAll()
        lock.unlock()
        for body in ready { deliver(body) }
    }
}
