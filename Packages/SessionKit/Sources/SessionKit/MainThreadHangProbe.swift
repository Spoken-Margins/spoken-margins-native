import Foundation

/// A stack of short names for the synchronous work the main thread is doing right now (#2099), such as
/// `run` or `refreshLibraryRows`. The hang probe reads it from its own thread while the main thread is stuck,
/// so a hang record can say what the main thread was in the middle of. Labels are fixed names written in
/// code; they hold no item titles, text or ids.
public final class MainThreadOperationLabels: @unchecked Sendable {
    public static let shared = MainThreadOperationLabels()

    private let lock = NSLock()
    private var entries: [(token: UInt64, label: String)] = []
    private var nextToken: UInt64 = 0
    private var phase: String?

    public init() {}

    /// Puts `label` on top of the stack. Hand the returned token to `pop`.
    @discardableResult
    public func push(_ label: String) -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        nextToken += 1
        entries.append((nextToken, String(label.prefix(40))))
        return nextToken
    }

    /// Takes the entry for `token` off the stack. An entry already gone is ignored.
    public func pop(_ token: UInt64) {
        lock.lock()
        defer { lock.unlock() }
        if let index = entries.lastIndex(where: { $0.token == token }) { entries.remove(at: index) }
    }

    /// Runs `body` with `label` on the stack.
    public func scoped<T>(_ label: String, _ body: () throws -> T) rethrows -> T {
        let token = push(label)
        defer { pop(token) }
        return try body()
    }

    /// Runs `body`, with `label` on the stack only when this is the main thread. The stack is one for the whole
    /// process, not one per thread, so a call made on a background queue must never be labelled: the hang probe would
    /// blame it for a stall it didn't cause (#842). `onMainThread` is there for tests.
    public func scopedOnMainThread<T>(
        _ label: String,
        onMainThread: Bool = Thread.isMainThread,
        _ body: () throws -> T
    ) rethrows -> T {
        guard onMainThread else { return try body() }
        return try scoped(label, body)
    }

    /// The stack from the outermost label to the innermost, joined by `>`; empty when nothing is in flight.
    public var current: String {
        lock.lock()
        defer { lock.unlock() }
        return entries.map(\.label).joined(separator: ">")
    }

    /// Names the part of the main run loop's pass the thread is in, such as `runloop.commit` while the run loop's
    /// observers lay out and draw the screens (#5741). Work no code label covers (SwiftUI's and UIKit's own layout, a
    /// main-queue block nobody named) read `none` before, which says nothing. `nil` clears it. Set by the app's run-loop
    /// observer (`MainRunLoopPhase`) only.
    public func setPhase(_ name: String?) {
        lock.lock()
        defer { lock.unlock() }
        phase = name.map { String($0.prefix(40)) }
    }

    /// `current`, or when no label is on the stack, the run-loop phase; empty when neither is set. What the hang probe
    /// reads: a code label always wins over the phase it ran in.
    public var currentOrPhase: String {
        lock.lock()
        defer { lock.unlock() }
        if entries.isEmpty { return phase ?? "" }
        return entries.map(\.label).joined(separator: ">")
    }
}

/// The parts of one pass of the main run loop that `MainThreadOperationLabels.setPhase` names (#5741). The app's
/// observer reports each `CFRunLoopActivity` it hears; this says which phase name that starts. The run loop wakes
/// (`afterWaiting`) and runs what woke it (timers, the main queue's blocks, Swift tasks on the main actor), handles its
/// input sources (`beforeSources`: touches and other events), then, before it sleeps (`beforeWaiting`), runs the
/// observers that lay out, draw and commit the screens. The observer at the start of `beforeWaiting` is ordered first
/// and the one at its end last, so everything the other observers do there reads `runloop.commit`.
///
/// The names are a guide, not a proof: a pass that finds a port message waiting skips the sleep, so its main-queue
/// blocks and any layout in it read `runloop.events`. A hang's `stack` field says which code it was.
public enum MainRunLoopPhase: Equatable, Sendable {
    case afterWaiting
    case beforeSources
    case beforeWaitingFirst
    case beforeWaitingLast

    public static let wake = "runloop.wake"
    public static let events = "runloop.events"
    public static let commit = "runloop.commit"

    /// The phase name this activity starts; `nil` while the run loop sleeps.
    public var phaseName: String? {
        switch self {
        case .afterWaiting: return Self.wake
        case .beforeSources: return Self.events
        case .beforeWaitingFirst: return Self.commit
        case .beforeWaitingLast: return nil
        }
    }

    /// Whether a label names only the run-loop phase, not code.
    public static func isPhaseOnly(_ operation: String) -> Bool { operation.hasPrefix("runloop.") }
}

/// Tells when the main thread answers late (#2099). A timer on its own queue sends an empty block to the main
/// queue every `intervalMs`. If the block runs `thresholdMs` or more after it was sent, the main thread was
/// stuck for about that long, and `onHang` is told once, on the main queue, after it comes free.
///
/// While a block waits, the probe's own thread reads `MainThreadOperationLabels`, so the hang names the work
/// the main thread was in. The stall began somewhere between the previous block's answer and this block's
/// send, so the duration is the wait plus half that gap (see `estimateMs`), right to within half a check
/// interval. Nothing runs on the main thread except that empty block, and the report when there is a hang.
///
/// A phone that suspends the app freezes the probe's timer too. The probe notices a long gap between its own
/// ticks (when it ticks next, or when the late block finally runs) and drops the block in flight, so a
/// suspension is never reported as a hang.
public final class MainThreadHangProbe: @unchecked Sendable {
    public struct Hang: Sendable, Equatable {
        /// How long the main thread took to answer, in milliseconds.
        public let durationMs: Int
        /// `MainThreadOperationLabels.current` as seen while the main thread was stuck; empty if no label was set.
        public let operation: String
        /// Where the stall's samples fell, by innermost label in the order first seen: `operation` names only the
        /// work the stall ended in, and a long stall can spend most of its time before that (#2256). Empty when the
        /// stall was all one label. `none` counts samples that found no label at all.
        public let samples: [Sample]
        /// The main thread's frames, innermost first, read once while the stall went on and no code label was set
        /// (#5741), so a stall in SwiftUI's or UIKit's own work still names the code it ran in. Empty when a code label
        /// was set on the tick the stall reached the threshold or the one before it, when the stall ended before the
        /// read came back, or when the probe has no `stackSampler`. A stall that is named later may carry both.
        public let stack: [String]
        /// What the thread was doing on each tick of the stall, counted (#5741). Empty when the probe has no `profileSampler`.
        public let profile: HangProfile

        public struct Sample: Sendable, Equatable {
            public let label: String
            public let count: Int

            public init(label: String, count: Int) {
                self.label = label
                self.count = count
            }
        }

        public init(durationMs: Int, operation: String, samples: [Sample] = [], stack: [String] = [], profile: HangProfile = HangProfile()) {
            self.durationMs = durationMs
            self.operation = operation
            self.samples = samples
            self.stack = stack
            self.profile = profile
        }

        /// `label=count` pairs joined by `;`, for the hang's Diagnostics record. Empty when `samples` is.
        public var samplesField: String { samples.map { "\($0.label)=\($0.count)" }.joined(separator: ";") }
    }

    /// A stall still going on (#5611). A hang is only reported once the main thread answers, and a freeze that ends in
    /// a watchdog kill never does, so the Diagnostics of the owner's Build 39 freeze held nothing after the tap.
    public struct Stuck: Sendable, Equatable {
        /// How long the block has waited so far, in milliseconds.
        public let waitedMs: Int
        /// `MainThreadOperationLabels.current` as seen now; empty if no label is set.
        public let operation: String
        /// Which of `stuckReportsAfterMs` this is, from 1.
        public let report: Int

        public init(waitedMs: Int, operation: String, report: Int) {
            self.waitedMs = waitedMs
            self.operation = operation
            self.report = report
        }
    }

    public let thresholdMs: Int
    /// The waits after which a stall still going on is reported to `onStuck`, once each per stall.
    public let stuckReportsAfterMs: [Int]

    private let watched: DispatchQueue
    private let labels: MainThreadOperationLabels
    private let onHang: @Sendable (Hang) -> Void
    private let onStuck: (@Sendable (Stuck) -> Void)?
    private let stackSampler: (@Sendable () -> [String])?
    private let profileSampler: (@Sendable () -> [String])?
    // Above the work it watches for, so a busy phone does not hold the probe back with it.
    private let probeQueue = DispatchQueue(label: "spoken-margins.hang-probe", qos: .userInitiated)
    private let stuckQueue = DispatchQueue(label: "spoken-margins.hang-probe.stuck", qos: .userInitiated)
    private let profileQueue = DispatchQueue(label: "spoken-margins.hang-probe.profile", qos: .userInitiated)
    private let stackQueue = DispatchQueue(label: "spoken-margins.hang-probe.stack", qos: .userInitiated)

    private let lock = NSLock()
    private var timer: DispatchSourceTimer?
    private var intervalMs = 0
    private var epoch: UInt64 = 0
    private var pendingSince: TimeInterval?
    private var stalledOperation = ""
    private var stalledSamples = StallSamples()
    private var lastTick: TimeInterval?
    private var lastAnsweredSent: TimeInterval?
    private var stuckReportsSent = 0
    private var stackTaken = false
    /// Whether the stall's previous tick found no code label; nil before the stall's first tick. The stack is read only
    /// when that tick found none too, so a tick that lands in the instant between one label popping and the next phase
    /// or label starting (#6670) does not read frames for a stall a code label names. A stall's first tick has nothing
    /// before it and may read at once: in the background (1 s ticks) it is already past the threshold.
    private var previousSampleUnnamed: Bool?
    private var stalledStack: [String] = []
    private var stalledProfile = HangProfile()
    /// One profile read at a time: a read that outlasts a tick is not piled on.
    private var profileReadRunning = false

    /// - Parameters:
    ///   - thresholdMs: the lateness that counts as a hang.
    ///   - watched: the queue whose liveness is checked; the main queue in the app, a private queue in tests.
    ///   - labels: where the in-flight work is named.
    ///   - onHang: called on `watched` once the hang is over.
    ///   - stuckReportsAfterMs: the waits at which `onStuck` hears of a stall that has not ended.
    ///   - onStuck: called on a queue of the probe's own while `watched` is still stuck, never on `watched`, which can't
    ///     run it. A freeze that ends in a kill is seen only this way.
    ///   - stackSampler: reads the watched thread's frames, on the probe's queue, once per stall that has waited
    ///     `thresholdMs` with no code label set on two ticks running, or on the stall's first tick (#5741, #6670).
    ///     The frames go in the hang's `stack`.
    ///   - profileSampler: reads the watched thread's frames on each tick of a stall from half of
    ///     `thresholdMs` on, labelled or not, on a queue of the
    ///     probe's own. One stack shows one instant, and a stall made of many parts named a different one each time (#5741).
    public init(
        thresholdMs: Int = 250,
        watched: DispatchQueue = .main,
        labels: MainThreadOperationLabels = .shared,
        stuckReportsAfterMs: [Int] = [5_000, 15_000],
        onStuck: (@Sendable (Stuck) -> Void)? = nil,
        stackSampler: (@Sendable () -> [String])? = nil,
        profileSampler: (@Sendable () -> [String])? = nil,
        onHang: @escaping @Sendable (Hang) -> Void
    ) {
        self.thresholdMs = thresholdMs
        self.watched = watched
        self.labels = labels
        self.stuckReportsAfterMs = stuckReportsAfterMs.sorted()
        self.onStuck = onStuck
        self.stackSampler = stackSampler
        self.profileSampler = profileSampler
        self.onHang = onHang
    }

    deinit { timer?.cancel() }

    public var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return timer != nil
    }

    /// Starts checking every `intervalMs`, or changes the interval if the probe is already running.
    public func start(intervalMs: Int = 100) {
        let interval = max(10, intervalMs)
        lock.lock()
        defer { lock.unlock() }
        if timer != nil, self.intervalMs == interval { return }
        timer?.cancel()
        epoch &+= 1
        pendingSince = nil
        stalledOperation = ""
        stalledSamples = StallSamples()
        stackTaken = false
        previousSampleUnnamed = nil
        stalledStack = []
        stalledProfile = HangProfile()
        lastTick = nil
        lastAnsweredSent = nil
        stuckReportsSent = 0
        self.intervalMs = interval
        let source = DispatchSource.makeTimerSource(queue: probeQueue)
        source.schedule(deadline: .now() + .milliseconds(interval), repeating: .milliseconds(interval), leeway: .milliseconds(Self.leewayMs(forInterval: interval)))
        source.setEventHandler { [weak self] in self?.tick() }
        timer = source
        source.resume()
    }

    public func stop() {
        lock.lock()
        defer { lock.unlock() }
        timer?.cancel()
        timer = nil
        epoch &+= 1
        pendingSince = nil
        stalledOperation = ""
        stalledSamples = StallSamples()
        stackTaken = false
        previousSampleUnnamed = nil
        stalledStack = []
        stalledProfile = HangProfile()
        lastTick = nil
        lastAnsweredSent = nil
        stuckReportsSent = 0
    }

    private static func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

    /// How late the system may fire a check. The duration estimate (`estimateMs`) is right to within half the
    /// gap between checks, and leeway widens that gap, so it stays small: a tenth of the interval. A wider
    /// leeway let a 400 ms freeze read 314 ms at the app's pace (audit of #2111, 4f8387b).
    static func leewayMs(forInterval interval: Int) -> Int { max(1, interval / 10) }

    /// A gap between the probe's own ticks longer than this means the process was frozen, not just the main thread.
    private var frozenGapMs: Double { Double(max(intervalMs * 4, thresholdMs * 4)) }

    /// How long the main thread was stuck, as far as the probe can tell. The block was sent at `sent` and
    /// answered at `now`, so the stall lasted at least that long. It began after the previous block was
    /// answered, which was sent at `previousSent`, so it can be that much longer. The estimate takes the middle
    /// of the two, with the room capped at half the threshold: at a slow pace the unknown stretch is mostly
    /// idle time, and counting all of it would report every wait.
    private func estimateMs(now: TimeInterval, sent: TimeInterval, previousSent: TimeInterval?) -> Double {
        let room = min(max(0, sent - (previousSent ?? sent)) * 1000, Double(thresholdMs) / 2)
        return (now - sent) * 1000 + room / 2
    }

    private func tick() {
        let now = Self.now()
        lock.lock()
        guard timer != nil else { lock.unlock(); return }
        if let last = lastTick, (now - last) * 1000 > frozenGapMs {
            // The whole process was frozen, not just the main thread. The block in flight is stale.
            epoch &+= 1
            pendingSince = nil
            stalledOperation = ""
            stalledSamples = StallSamples()
            stackTaken = false
            previousSampleUnnamed = nil
            stalledStack = []
            stalledProfile = HangProfile()
            lastAnsweredSent = nil
            stuckReportsSent = 0
        }
        lastTick = now
        if let sent = pendingSince {
            // Every tick while the block waits: a stall shorter than a few ticks must still be named. The newest
            // non-empty sample wins, so a long stall made of several operations names the one it ended in.
            let sample = labels.currentOrPhase
            // A code label beats a run-loop phase: the phase only fills in until a label is seen (#5741 review).
            if !sample.isEmpty, !MainRunLoopPhase.isPhaseOnly(sample) || stalledOperation.isEmpty
                || MainRunLoopPhase.isPhaseOnly(stalledOperation) {
                stalledOperation = sample
            }
            stalledSamples.note(stack: sample)
            let waitedMs = Int(((now - sent) * 1000).rounded())
            var stuck: Stuck?
            if onStuck != nil, stuckReportsSent < stuckReportsAfterMs.count,
               waitedMs >= stuckReportsAfterMs[stuckReportsSent] {
                stuckReportsSent += 1
                stuck = Stuck(waitedMs: waitedMs, operation: sample, report: stuckReportsSent)
            }
            // Once a stall counts as a hang and no code label names it, read where the thread is (#5741). Two ticks
            // running must find no label: one tick can land in the gap between a label popping and the next starting.
            let unnamed = sample.isEmpty || MainRunLoopPhase.isPhaseOnly(sample)
            let takeStack = stackSampler != nil && !stackTaken && waitedMs >= thresholdMs
                && unnamed && (previousSampleUnnamed ?? true)
            previousSampleUnnamed = unnamed
            if takeStack { stackTaken = true }
            // From half the threshold on: a hang still gets a read before it counts as one, and the short busy stretches of
            // ordinary use are never read.
            let takeProfile = profileSampler != nil && !profileReadRunning && waitedMs * 2 >= thresholdMs
                && stalledProfile.samples < HangProfile.maxSamples
            if takeProfile { profileReadRunning = true }
            let stallEpoch = epoch
            lock.unlock()
            // On its own queue: reading the stack and writing the file can take longer than the probe's frozen-process
            // gap, and a late tick would then drop the stall it is reporting (review on #5611).
            if let stuck, let onStuck { stuckQueue.async { onStuck(stuck) } }
            if takeStack, let stackSampler {
                // On a queue of its own and outside the lock: naming the frames can outlast the frozen-process gap, which
                // would drop this stall if the tick waited for it (as for `onStuck`, #5611), and the watched thread may be
                // in `answered`, which takes the lock.
                stackQueue.async { [weak self] in
                    let frames = stackSampler()
                    guard let self else { return }
                    self.lock.lock()
                    if stallEpoch == self.epoch, self.pendingSince == sent { self.stalledStack = frames }
                    self.lock.unlock()
                }
            }
            if takeProfile, let profileSampler {
                profileQueue.async { [weak self] in
                    let frames = profileSampler()
                    guard let self else { return }
                    self.lock.lock()
                    self.profileReadRunning = false
                    // A read that came back after the stall ended says nothing about this one or the next.
                    if stallEpoch == self.epoch, self.pendingSince == sent { self.stalledProfile.note(frames) }
                    self.lock.unlock()
                }
            }
            return
        }
        pendingSince = now
        stuckReportsSent = 0
        let sentEpoch = epoch
        lock.unlock()
        watched.async { [weak self] in self?.answered(sentAt: now, epoch: sentEpoch) }
    }

    private func answered(sentAt sent: TimeInterval, epoch sentEpoch: UInt64) {
        let now = Self.now()
        lock.lock()
        guard sentEpoch == epoch else { lock.unlock(); return }
        pendingSince = nil
        // The probe's thread keeps ticking through a real hang. If it has not ticked lately, the app was
        // suspended with this block in flight, and the wait is the suspension.
        if let last = lastTick, (now - last) * 1000 > frozenGapMs {
            stalledOperation = ""
            stalledSamples = StallSamples()
            stackTaken = false
            previousSampleUnnamed = nil
            stalledStack = []
            stalledProfile = HangProfile()
            lastAnsweredSent = nil
            lock.unlock()
            return
        }
        var operation = stalledOperation
        stalledOperation = ""
        let samples = stalledSamples.reported
        stalledSamples = StallSamples()
        let stack = stalledStack
        let profile = stalledProfile
        stackTaken = false
        previousSampleUnnamed = nil
        stalledStack = []
        stalledProfile = HangProfile()
        let estimate = estimateMs(now: now, sent: sent, previousSent: lastAnsweredSent)
        lastAnsweredSent = sent
        lock.unlock()
        guard estimate >= Double(thresholdMs) else { return }
        if operation.isEmpty { operation = labels.currentOrPhase }
        onHang(Hang(durationMs: Int(estimate.rounded()), operation: operation, samples: samples, stack: stack, profile: profile))
    }
}

/// What the probe's ticks saw during one stall. It holds fixed names only, and a few of them.
private struct StallSamples {
    private static let maxLabels = 8
    private var counts: [(label: String, count: Int)] = []

    mutating func note(stack: String) {
        let innermost = stack.split(separator: ">").last.map(String.init) ?? "none"
        if let index = counts.firstIndex(where: { $0.label == innermost }) {
            counts[index].count += 1
        } else if counts.count < Self.maxLabels {
            counts.append((innermost, 1))
        } else if let index = counts.firstIndex(where: { $0.label == "other" }) {
            counts[index].count += 1
        } else {
            counts[counts.count - 1] = ("other", counts[counts.count - 1].count + 1)
        }
    }

    /// Nothing when one label saw the whole stall: `operation` already says it.
    var reported: [MainThreadHangProbe.Hang.Sample] {
        counts.count > 1 ? counts.map { .init(label: $0.label, count: $0.count) } : []
    }
}
