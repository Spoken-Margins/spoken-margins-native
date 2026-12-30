import Foundation
import XCTest
@testable import SessionKit

/// #2099: Build 35 recorded no main-thread stall in normal use. These watch a private serial queue standing in
/// for the main queue (the test's own main thread would not run the probe's blocks while the test waits).
/// The Done-when tests run at the app's own pace (250 ms threshold, a check every 100 ms; see `HangTelemetry`).
final class MainThreadHangProbeTests: XCTestCase {
    private let watched = DispatchQueue(label: "test.watched")
    private let labels = MainThreadOperationLabels()

    private final class Hangs: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [MainThreadHangProbe.Hang] = []
        func add(_ hang: MainThreadHangProbe.Hang) { lock.lock(); all.append(hang); lock.unlock() }
        var value: [MainThreadHangProbe.Hang] { lock.lock(); defer { lock.unlock() }; return all }
    }

    private func makeProbe(into hangs: Hangs, thresholdMs: Int = 250) -> MainThreadHangProbe {
        MainThreadHangProbe(thresholdMs: thresholdMs, watched: watched, labels: labels) { hangs.add($0) }
    }

    /// Blocks `watched` for `ms` (under `label` if given), then waits until the queue has run what came after.
    private func block(_ ms: Int, label: String? = nil) {
        let done = expectation(description: "block over")
        let labels = labels
        watched.async {
            if let label { labels.scoped(label) { usleep(UInt32(ms) * 1000) } } else { usleep(UInt32(ms) * 1000) }
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
    }

    private func settle(_ ms: Int = 150) {
        let done = expectation(description: "settled")
        DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(ms)) { done.fulfill() }
        wait(for: [done], timeout: 5)
    }

    /// How late this host ran a 10 ms sleep, at worst, while a test was running (#2210). The probe measures the main
    /// queue against wall-clock time, so on a Mac under heavy load (load average above 40) its own timer fires late
    /// and every reading is off by more than the windows below allow, though the probe is right. Each timing test
    /// keeps its checks until it has seen how busy the host was: a busy host skips it, a calm one judges it.
    private final class SchedulerJitter: @unchecked Sendable {
        private let lock = NSLock()
        private var worstLateMs = 0.0
        private var running = true

        init() {
            let sampler = Thread { [self] in
                while isRunning {
                    let before = ProcessInfo.processInfo.systemUptime
                    usleep(10_000)
                    record((ProcessInfo.processInfo.systemUptime - before) * 1000 - 10)
                }
            }
            // Default quality of service, like the queues the probe is timed on: a busy host delays those most.
            sampler.start()
        }

        private var isRunning: Bool { lock.lock(); defer { lock.unlock() }; return running }

        private func record(_ lateMs: Double) {
            lock.lock()
            worstLateMs = max(worstLateMs, lateMs)
            lock.unlock()
        }

        /// Stops sampling and returns the worst lateness seen, in milliseconds.
        func stop() -> Double {
            lock.lock()
            defer { lock.unlock() }
            running = false
            return worstLateMs
        }
    }

    private func startJitterSampling() -> SchedulerJitter {
        let jitter = SchedulerJitter()
        addTeardownBlock { _ = jitter.stop() }  // a test that ends early must not leave the sampler running
        return jitter
    }

    /// A 10 ms sleep that ran this much late means the probe's timer was just as late. The probe's duration
    /// windows below are about 70 ms wide on each side, so past this the verdict would say nothing about the probe.
    private static let busyHostLateMs = 40.0

    /// Skips the test if the host was too busy to judge it, else runs the checks it kept.
    private func conclude(_ jitter: SchedulerJitter, _ checks: [() -> Void]) throws {
        let late = jitter.stop()
        try XCTSkipIf(late > Self.busyHostLateMs, "the host ran a 10 ms sleep \(Int(late)) ms late, too busy to time the probe")
        for check in checks { check() }
    }

    /// The check runs every 100 ms, so the same block lands at a different point of the cycle each time; the
    /// delays below walk it across the cycle.
    private let cyclePhases = [100, 130, 160, 190, 220, 250, 280, 310]

    func testAFourHundredMillisecondBlockRecordsOneHangWithItsLabel() throws {
        let jitter = startJitterSampling()
        let hangs = Hangs()
        let probe = makeProbe(into: hangs)
        probe.start(intervalMs: 100)
        defer { probe.stop() }
        var checks: [() -> Void] = []
        for (round, phase) in cyclePhases.enumerated() {
            settle(phase)
            block(400, label: "refreshLibraryRows")
            settle(250)
            let seen = hangs.value
            checks.append {
                XCTAssertEqual(seen.count, round + 1, "one hang per block (phase \(phase))")
                let hang = seen.last
                XCTAssertTrue((330...550).contains(hang?.durationMs ?? 0), "was \(String(describing: hang?.durationMs)) (phase \(phase))")
                XCTAssertEqual(hang?.operation, "refreshLibraryRows")
            }
        }
        try conclude(jitter, checks)
    }

    func testAThreeHundredFiftyMillisecondBlockIsStillRecorded() throws {
        let jitter = startJitterSampling()
        let hangs = Hangs()
        let probe = makeProbe(into: hangs)
        probe.start(intervalMs: 100)
        defer { probe.stop() }
        var checks: [() -> Void] = []
        for (round, phase) in cyclePhases.enumerated() {
            settle(phase)
            block(350)
            settle(250)
            let count = hangs.value.count
            checks.append { XCTAssertEqual(count, round + 1, "phase \(phase)") }
        }
        try conclude(jitter, checks)
    }

    func testAHundredMillisecondBlockRecordsNothing() throws {
        let jitter = startJitterSampling()
        let hangs = Hangs()
        let probe = makeProbe(into: hangs)
        probe.start(intervalMs: 100)
        defer { probe.stop() }
        for phase in cyclePhases {
            settle(phase)
            block(100, label: "run")
        }
        settle(250)
        let seen = hangs.value
        try conclude(jitter, [{ XCTAssertEqual(seen, []) }])
    }

    func testNestedLabelsReadOutermostFirstAndAnUnlabelledHangHasNone() throws {
        let jitter = startJitterSampling()
        let hangs = Hangs()
        let probe = makeProbe(into: hangs)
        probe.start(intervalMs: 100)
        defer { probe.stop() }
        settle(100)
        let done = expectation(description: "block over")
        let labels = labels
        watched.async {
            labels.scoped("run") { labels.scoped("refreshSelectedItem") { usleep(400_000) } }
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
        block(400)
        settle()
        let operations = hangs.value.map(\.operation)
        try conclude(jitter, [{ XCTAssertEqual(operations, ["run>refreshSelectedItem", ""]) }])
    }

    /// `operation` names the work a stall ended in. A long stall that spent most of its time earlier has to say so,
    /// or the label sends the reader to the wrong code (#2256).
    func testALongStallSaysWhereItsSamplesFellAsWellAsWhatItEndedIn() throws {
        let jitter = startJitterSampling()
        let hangs = Hangs()
        let probe = makeProbe(into: hangs)
        probe.start(intervalMs: 100)
        defer { probe.stop() }
        settle(100)
        let done = expectation(description: "block over")
        let labels = labels
        watched.async {
            labels.scoped("run") {
                labels.scoped("begin.recorder") { usleep(700_000) }
                labels.scoped("snapshotChanged") { usleep(250_000) }
            }
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
        settle()
        let hang = hangs.value.last
        try conclude(jitter, [{
            XCTAssertEqual(hang?.operation, "run>snapshotChanged", "the label still names what the stall ended in")
            let counts = Dictionary(uniqueKeysWithValues: (hang?.samples ?? []).map { ($0.label, $0.count) })
            XCTAssertGreaterThan(counts["begin.recorder"] ?? 0, counts["snapshotChanged"] ?? 0, "was \(counts)")
            XCTAssertGreaterThan(counts["snapshotChanged"] ?? 0, 0, "was \(counts)")
        }])
    }

    func testTheSamplesFieldReadsLabelEqualsCountAndIsEmptyWithoutSamples() {
        let samples: [MainThreadHangProbe.Hang.Sample] = [.init(label: "none", count: 1), .init(label: "begin.recorder", count: 7)]
        XCTAssertEqual(MainThreadHangProbe.Hang(durationMs: 800, operation: "run", samples: samples).samplesField, "none=1;begin.recorder=7")
        XCTAssertEqual(MainThreadHangProbe.Hang(durationMs: 800, operation: "run").samplesField, "")
    }

    func testAStoppedProbeRecordsNothingAndASecondHangAfterAFirstIsCounted() throws {
        let jitter = startJitterSampling()
        let hangs = Hangs()
        let probe = makeProbe(into: hangs)
        probe.start(intervalMs: 100)
        settle(100)
        block(350)
        settle(100)
        block(350)
        settle(100)
        let beforeStop = hangs.value.count
        probe.stop()
        let stopped = probe.isRunning
        block(400)
        settle()
        let afterStop = hangs.value.count
        try conclude(jitter, [
            { XCTAssertEqual(beforeStop, 2) },
            { XCTAssertFalse(stopped) },
            { XCTAssertEqual(afterStop, 2) },
        ])
    }

    private final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func add() { lock.lock(); count += 1; lock.unlock() }
        var value: Int { lock.lock(); defer { lock.unlock() }; return count }
    }

    /// #5741: the start-of-playback hangs on PR #5740's desk runs read `operation: none`, because the time went to
    /// SwiftUI's and UIKit's own layout, which no code label covers. A stall with no label now names the run loop's
    /// phase and carries the thread's frames, read once.
    func testAStallWithNoLabelNamesItsRunLoopPhaseAndCarriesTheThreadsFramesOnce() throws {
        let jitter = startJitterSampling()
        let hangs = Hangs()
        let calls = Calls()
        let frames = ["#0 SwiftUI ViewGraph.updateOutputs + 40", "#1 SpokenMargins+0x1234"]
        let probe = MainThreadHangProbe(watched: watched, labels: labels, stackSampler: {
            calls.add()
            return frames
        }) { hangs.add($0) }
        probe.start(intervalMs: 100)
        defer { probe.stop() }
        settle(100)
        let done = expectation(description: "block over")
        let labels = labels
        watched.async {
            labels.setPhase(MainRunLoopPhase.commit)
            usleep(600_000)
            labels.setPhase(nil)
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
        settle()
        let seen = hangs.value
        let sampled = calls.value
        try conclude(jitter, [{
            XCTAssertEqual(seen.map(\.operation), ["runloop.commit"])
            XCTAssertEqual(seen.first?.stack, frames)
            XCTAssertEqual(sampled, 1, "one read per stall, however long it lasts")
        }])
    }

    func testAStallACodeLabelNamesTakesNoStack() throws {
        let jitter = startJitterSampling()
        let hangs = Hangs()
        let calls = Calls()
        let probe = MainThreadHangProbe(watched: watched, labels: labels, stackSampler: {
            calls.add()
            return ["#0 frame"]
        }) { hangs.add($0) }
        probe.start(intervalMs: 100)
        defer { probe.stop() }
        settle(100)
        let done = expectation(description: "block over")
        let labels = labels
        watched.async {
            labels.setPhase(MainRunLoopPhase.wake)
            labels.scoped("playbackTick") { usleep(400_000) }
            labels.setPhase(nil)
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
        settle()
        let seen = hangs.value
        let sampled = calls.value
        try conclude(jitter, [{
            XCTAssertEqual(seen.map(\.operation), ["playbackTick"], "a code label wins over the phase it ran in")
            XCTAssertEqual(seen.first?.stack, [])
            XCTAssertEqual(sampled, 0)
        }])
    }

    /// #5741: a start of playback spends its stall in several places, under labels that name only some of them. The profile
    /// is read all through it, labelled or not, and the next stall starts from nothing.
    /// Each part of the stall lasts until the probe has read it three times, so a busy host only makes this slower.
    func testAStallsProfileIsReadOnItsTicksLabelledOrNotAndStartsAfreshForTheNext() {
        let hangs = Hangs()
        let reads = ProfileReads()
        let labels = labels
        let firstReported = expectation(description: "the first stall was reported")
        let secondReported = expectation(description: "the second stall was reported")
        // A long threshold also makes a long frozen-process gap (four times it), so a slow tick doesn't drop the stall.
        let probe = MainThreadHangProbe(thresholdMs: 500, watched: watched, labels: labels, profileSampler: {
            let labelled = !labels.current.isEmpty
            reads.add(labelled: labelled)
            return labelled ? ["#0 MediaPlayer read + 1", "#1 SpokenMarginsApp+0x1"] : ["#0 SwiftUI layout + 1", "#1 SpokenMarginsApp+0x2"]
        }) {
            hangs.add($0)
            (hangs.value.count == 1 ? firstReported : secondReported).fulfill()
        }
        probe.start(intervalMs: 50)
        defer { probe.stop() }
        watched.async {
            labels.scoped("start") { reads.waitForThree(labelled: true) }
            reads.waitForThree(labelled: false)
            usleep(500_000) // past the threshold, however early the reads came
        }
        wait(for: [firstReported], timeout: 60)
        watched.async {
            reads.waitForThree(labelled: false)
            usleep(500_000)
        }
        wait(for: [secondReported], timeout: 60)
        let first = hangs.value.first?.profile.field ?? ""
        XCTAssertTrue(first.contains("SpokenMarginsApp+0x1 > MediaPlayer read="), first)
        XCTAssertTrue(first.contains("SpokenMarginsApp+0x2 > SwiftUI layout="), first)
        let second = hangs.value.last?.profile
        XCTAssertFalse(second?.field.contains("MediaPlayer") ?? true, "the first stall's reads are not the second's: \(second?.field ?? "")")
        XCTAssertGreaterThan(second?.samples ?? 0, 0)
    }

    private final class ProfileReads: @unchecked Sendable {
        private let lock = NSLock()
        private var counts = [true: 0, false: 0]
        func add(labelled: Bool) { lock.withLock { counts[labelled, default: 0] += 1 } }
        /// Three more reads from now, or 20 s: the test then fails on what is missing instead of hanging.
        func waitForThree(labelled: Bool) {
            let target = lock.withLock { counts[labelled, default: 0] } + 3
            let deadline = Date().addingTimeInterval(20)
            while lock.withLock({ counts[labelled, default: 0] }) < target, Date() < deadline { usleep(5_000) }
        }
    }

    /// Review of #5741: the phase stays set for most of a pass, so a tick after a label popped must not replace the
    /// label the stall already found.
    func testAPhaseSeenAfterACodeLabelInTheSameStallDoesNotReplaceIt() throws {
        let jitter = startJitterSampling()
        let hangs = Hangs()
        let probe = makeProbe(into: hangs)
        probe.start(intervalMs: 100)
        defer { probe.stop() }
        settle(100)
        let done = expectation(description: "block over")
        let labels = labels
        watched.async {
            labels.setPhase(MainRunLoopPhase.wake)
            labels.scoped("playbackTick") { usleep(400_000) }
            labels.setPhase(MainRunLoopPhase.commit)
            usleep(300_000)
            labels.setPhase(nil)
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
        settle()
        let seen = hangs.value
        try conclude(jitter, [{
            XCTAssertEqual(seen.map(\.operation), ["playbackTick"])
            // A tick can land in the instant between the label popping and the next phase being set, or between the
            // phase clearing and the block's end, and rightly count `runloop.wake` or `none` once (#6670). The stall's
            // two stretches are what this checks: the label, then the phase, each on more than one tick.
            let samples = seen.first?.samples ?? []
            let long = samples.filter { $0.count > 1 }.map(\.label)
            XCTAssertEqual(long, ["playbackTick", "runloop.commit"], "was \(samples)")
            let order = samples.map(\.label)
            XCTAssertLessThan(order.firstIndex(of: "playbackTick") ?? .max, order.firstIndex(of: "runloop.commit") ?? .min,
                              "the label came first, was \(samples)")
        }])
    }

    /// Review of #6670: in the background the probe ticks once a second, so a stall's first tick is already past the
    /// threshold. An unnamed stall seen on that one tick still reads the stack; it must not wait for a second tick.
    func testAnUnnamedStallAtTheBackgroundPaceReadsTheStackOnItsFirstTick() throws {
        let jitter = startJitterSampling()
        let hangs = Hangs()
        let calls = Calls()
        let probe = MainThreadHangProbe(watched: watched, labels: labels, stackSampler: {
            calls.add()
            return ["#0 frame"]
        }) { hangs.add($0) }
        probe.start(intervalMs: 1000)  // HangTelemetry.backgroundIntervalMs
        defer { probe.stop() }
        settle(100)
        let done = expectation(description: "block over")
        let labels = labels
        // The stuck check is sent within a second of the block starting and first read a second later, so a 2.3 s
        // block is seen on one tick for sure and on a second only when the check went out in its first 0.3 s.
        watched.async {
            labels.setPhase(MainRunLoopPhase.commit)
            usleep(2_300_000)
            labels.setPhase(nil)
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
        settle()
        let seen = hangs.value
        let sampled = calls.value
        try conclude(jitter, [{
            XCTAssertEqual(seen.map(\.operation), ["runloop.commit"])
            XCTAssertEqual(sampled, 1)
        }])
    }

    /// #6670: a tick that lands in the moment between one code label and the next sees only the phase. The stall is
    /// still named by a code label, so that one tick must not read the stack. Four stalls, each with a 40 ms gap past
    /// the threshold where at most one tick fits: the old rule read the stack in most of them.
    func testAOneTickGapBetweenCodeLabelsTakesNoStack() throws {
        let jitter = startJitterSampling()
        let hangs = Hangs()
        let calls = Calls()
        let probe = MainThreadHangProbe(watched: watched, labels: labels, stackSampler: {
            calls.add()
            return ["#0 frame"]
        }) { hangs.add($0) }
        probe.start(intervalMs: 100)
        defer { probe.stop() }
        var checks: [() -> Void] = []
        for round in 0..<4 {
            settle(100 + round * 25)
            let done = expectation(description: "block over")
            let labels = labels
            watched.async {
                labels.setPhase(MainRunLoopPhase.wake)
                labels.scoped("playbackTick") { usleep(300_000) }
                usleep(40_000)
                labels.scoped("snapshotChanged") { usleep(200_000) }
                labels.setPhase(nil)
                done.fulfill()
            }
            wait(for: [done], timeout: 5)
            settle()
            let seen = hangs.value
            let sampled = calls.value
            checks.append {
                XCTAssertEqual(seen.count, round + 1, "round \(round)")
                XCTAssertEqual(seen.last?.stack, [], "round \(round)")
                XCTAssertEqual(sampled, 0, "round \(round)")
            }
        }
        try conclude(jitter, checks)
    }

    func testACodeLabelWinsOverThePhaseAndThePhaseFillsInWhenNoLabelIsSet() {
        let stack = MainThreadOperationLabels()
        XCTAssertEqual(stack.currentOrPhase, "")
        stack.setPhase(MainRunLoopPhase.events)
        XCTAssertEqual(stack.currentOrPhase, "runloop.events")
        XCTAssertEqual(stack.current, "", "the code stack itself is unchanged")
        let token = stack.push("playPauseTapped")
        XCTAssertEqual(stack.currentOrPhase, "playPauseTapped")
        stack.pop(token)
        stack.setPhase(nil)
        XCTAssertEqual(stack.currentOrPhase, "")
    }

    func testEachRunLoopActivityStartsItsPhaseAndSleepClearsIt() {
        XCTAssertEqual(MainRunLoopPhase.afterWaiting.phaseName, "runloop.wake")
        XCTAssertEqual(MainRunLoopPhase.beforeSources.phaseName, "runloop.events")
        XCTAssertEqual(MainRunLoopPhase.beforeWaitingFirst.phaseName, "runloop.commit")
        XCTAssertNil(MainRunLoopPhase.beforeWaitingLast.phaseName)
        XCTAssertTrue(MainRunLoopPhase.isPhaseOnly("runloop.commit"))
        XCTAssertFalse(MainRunLoopPhase.isPhaseOnly("snapshotChanged"))
    }

    func testLabelStackIgnoresAnEntryAlreadyGoneAndKeepsTheOthers() {
        let stack = MainThreadOperationLabels()
        let outer = stack.push("run")
        let inner = stack.push("refreshLibraryRows")
        XCTAssertEqual(stack.current, "run>refreshLibraryRows")
        stack.pop(outer)
        XCTAssertEqual(stack.current, "refreshLibraryRows")
        stack.pop(outer)
        stack.pop(inner)
        XCTAssertEqual(stack.current, "")
    }

    /// #842: the label stack is process-wide, so a call on a background queue must stay unlabelled. Otherwise the probe
    /// would name an audio-session call that ran off the main thread as the cause of a main-thread stall.
    func testScopedOnMainThreadLabelsOnlyOnTheMainThread() {
        let stack = MainThreadOperationLabels()
        var seenOnMain = ""
        var seenOffMain = "unset"
        let result: Int = stack.scopedOnMainThread("session.playbackCategory", onMainThread: true) {
            seenOnMain = stack.current
            return 7
        }
        stack.scopedOnMainThread("session.playbackCategory", onMainThread: false) { seenOffMain = stack.current }
        XCTAssertEqual(result, 7)
        XCTAssertEqual(seenOnMain, "session.playbackCategory")
        XCTAssertEqual(seenOffMain, "")
        XCTAssertEqual(stack.current, "")
    }

    func testScopedOnMainThreadPopsItsLabelWhenTheBodyThrowsAndKeepsAnOuterLabel() {
        struct Boom: Error {}
        let stack = MainThreadOperationLabels()
        let outer = stack.push("run")
        do {
            try stack.scopedOnMainThread("speech.sessionActivate", onMainThread: true) { throw Boom() }
            XCTFail("the body's error should come out")
        } catch is Boom {
            XCTAssertEqual(stack.current, "run")
        } catch {
            XCTFail("unexpected \(error)")
        }
        stack.pop(outer)
        XCTAssertEqual(stack.current, "")
    }

    /// Timer leeway is how far the system may postpone a check, and a late check widens the unknown stretch
    /// before a freeze. The Linux host never postpones, so the bound is asserted directly.
    func testTheTimersLeewayIsAtMostATenthOfItsInterval() {
        for interval in [10, 100, 250, 1000] {
            let leeway = MainThreadHangProbe.leewayMs(forInterval: interval)
            XCTAssertGreaterThanOrEqual(leeway, 1)
            XCTAssertLessThanOrEqual(leeway, max(1, interval / 10), "interval \(interval)")
        }
        XCTAssertEqual(MainThreadHangProbe.leewayMs(forInterval: 100), 10, "the app's pace")
    }

    // MARK: - A stall that has not ended (#5611)

    private final class StuckReports: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [MainThreadHangProbe.Stuck] = []
        private var threads: [Bool] = []
        func add(_ stuck: MainThreadHangProbe.Stuck, onWatched: Bool) {
            lock.lock(); all.append(stuck); threads.append(onWatched); lock.unlock()
        }
        var value: [MainThreadHangProbe.Stuck] { lock.lock(); defer { lock.unlock() }; return all }
        var ranOnWatched: [Bool] { lock.lock(); defer { lock.unlock() }; return threads }
    }

    /// On Build 39 the owner's main thread never answered again after Share, and the watchdog killed the app 27 s
    /// later. A hang is reported only when it ends, so nothing was written. The stuck marks must be heard while the
    /// queue is still blocked, each once, off the blocked queue, with the label it is in.
    func testAStallStillGoingOnIsReportedAtEachMarkWhileItLastsOffTheBlockedQueue() {
        let hangs = Hangs()
        let stuck = StuckReports()
        let key = DispatchSpecificKey<Bool>()
        watched.setSpecific(key: key, value: true)
        let probe = MainThreadHangProbe(
            thresholdMs: 250, watched: watched, labels: labels, stuckReportsAfterMs: [300, 700],
            onStuck: { [watched] report in
                _ = watched
                stuck.add(report, onWatched: DispatchQueue.getSpecific(key: key) == true)
            }
        ) { hangs.add($0) }
        probe.start(intervalMs: 20)
        defer { probe.stop() }
        settle(100)

        let release = DispatchSemaphore(value: 0)
        let blocked = expectation(description: "blocked queue let go")
        let labels = labels
        watched.async {
            labels.scoped("shareSheetOpen") { _ = release.wait(timeout: .now() + 5) }
            blocked.fulfill()
        }
        // Both marks while the queue is still blocked: neither waits for it to answer.
        let deadline = Date().addingTimeInterval(4)
        while stuck.value.count < 2, Date() < deadline { usleep(10_000) }
        let seenWhileBlocked = stuck.value
        XCTAssertTrue(hangs.value.isEmpty, "no hang is reported while the stall lasts")
        release.signal()
        wait(for: [blocked], timeout: 5)
        // The hang is reported once the queue answers: wait for that, not for a fixed time (#6075).
        let answered = Date().addingTimeInterval(8)
        while hangs.value.isEmpty, Date() < answered { usleep(10_000) }
        settle(200)

        XCTAssertEqual(seenWhileBlocked.map(\.report), [1, 2], "each mark once, while the queue was still blocked")
        XCTAssertEqual(seenWhileBlocked.map(\.operation), ["shareSheetOpen", "shareSheetOpen"])
        XCTAssertGreaterThanOrEqual(seenWhileBlocked.first?.waitedMs ?? 0, 300)
        XCTAssertGreaterThanOrEqual(seenWhileBlocked.last?.waitedMs ?? 0, 700)
        XCTAssertEqual(stuck.ranOnWatched, [false, false], "the blocked queue can't run the report")
        XCTAssertEqual(stuck.value.count, 2, "no third report for the same stall")
        XCTAssertEqual(hangs.value.count, 1, "the stall is still one hang once it ends")

        // A second stall gets its own marks. It lasts until its first mark is in (#6075): a fixed 450 ms stall left only
        // 150 ms past the 300 ms mark, and on a loaded Mac (this test took 15 s there) the mark never came.
        let releaseAgain = DispatchSemaphore(value: 0)
        let again = expectation(description: "second stall over")
        watched.async { _ = releaseAgain.wait(timeout: .now() + 10); again.fulfill() }
        let marked = Date().addingTimeInterval(8)
        while stuck.value.count < 3, Date() < marked { usleep(10_000) }
        releaseAgain.signal()
        wait(for: [again], timeout: 12)
        settle(200)
        // Its second mark may come too if this host is slow to let it go; the first is what shows the marks restart.
        XCTAssertEqual(Array(stuck.value.map(\.report).prefix(3)), [1, 2, 1], "the next stall starts its marks again")
    }

    func testAShortHangReachesNoStuckMark() {
        let hangs = Hangs()
        let stuck = StuckReports()
        let probe = MainThreadHangProbe(
            thresholdMs: 250, watched: watched, labels: labels, stuckReportsAfterMs: [2_000],
            onStuck: { stuck.add($0, onWatched: false) }
        ) { hangs.add($0) }
        probe.start(intervalMs: 20)
        defer { probe.stop() }
        settle(100)
        block(400)
        settle(200)
        XCTAssertEqual(hangs.value.count, 1)
        XCTAssertTrue(stuck.value.isEmpty, "a 400 ms hang is not a stuck main thread")
    }
}
