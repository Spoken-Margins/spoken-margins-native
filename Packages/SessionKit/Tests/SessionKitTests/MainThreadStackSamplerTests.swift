#if arch(arm64)
import CThreadStackSampler
import Darwin
import Foundation
import SessionKit
import XCTest

/// The hang probe's stack read must never freeze the app (#7120). On the Test Desk it paused the main thread while that
/// thread held malloc's lock, then asked the Swift runtime for type metadata, which allocates: nothing ever resumed the
/// main thread.
final class MainThreadStackSamplerTests: XCTestCase {
    /// A thread that holds every malloc zone's lock is read and let go: nothing in the paused read allocates. (Before
    /// #7120 the read allocated only when Swift's metadata cache needed a new block, so this alone didn't catch it; the
    /// source check below does.)
    func testReadingAThreadThatHoldsMallocsLockReturns() throws {
        let held = MallocLockHolder()
        defer { held.stop() }
        let buffer = UnsafeMutablePointer<UInt>.allocate(capacity: 64)
        defer { buffer.deallocate() }
        let readerReady = DispatchSemaphore(value: 0)
        let go = DispatchSemaphore(value: 0)
        let done = DispatchSemaphore(value: 0)
        let found = UnsafeMutablePointer<Int32>.allocate(capacity: 1)
        defer { found.deallocate() }
        found.pointee = -1
        let target = held.thread
        // Started before malloc is locked, so nothing it does after `go` needs to allocate.
        let reader = Thread {
            readerReady.signal()
            go.wait()
            found.pointee = MallocLockHolder.readFrames(of: target, into: buffer, max: 64)
            done.signal()
        }
        reader.start()
        readerReady.wait()

        held.lockMalloc()
        go.signal()
        let returned = done.wait(timeout: .now() + 5) == .success
        held.unlockMalloc()
        if !returned { _ = done.wait(timeout: .now() + 30) } // let it finish before reporting
        XCTAssertTrue(returned, "the stack read waited on a lock the paused thread holds")
        XCTAssertGreaterThanOrEqual(found.pointee, 2, "the read found the paused thread's pc and lr")
    }

    /// Many reads from two threads at once, while the read thread allocates as fast as it can, all come back with frames
    /// and the thread keeps running.
    func testManyReadsWhileTheThreadAllocatesAllReturn() {
        let worker = AllocatingThread()
        defer { worker.stop() }
        let group = DispatchGroup()
        let emptyReads = Counter()
        for _ in 0..<2 {
            DispatchQueue.global(qos: .userInitiated).async(group: group) {
                for _ in 0..<300 {
                    let frames = MainThreadStackSampler.sample(worker.thread, maxFrames: 64)
                    if frames.count < 2 { emptyReads.add() }
                }
            }
        }
        XCTAssertEqual(group.wait(timeout: .now() + 60), .success, "a stack read never came back")
        XCTAssertEqual(emptyReads.value, 0)
        // Waits on the worker's own count, with a ceiling only (docs/testing.md, Waiting in tests).
        let before = worker.allocations
        let ceiling = Date().addingTimeInterval(10)
        while worker.allocations <= before, Date() < ceiling { usleep(1_000) }
        XCTAssertGreaterThan(worker.allocations, before, "the read thread was left paused")
    }

    /// Frames name system symbols in the `#<n> <image> <symbol> + <offset>` form the hang record's `stack` field keeps.
    func testFramesNameTheThreadsCode() {
        let worker = AllocatingThread()
        defer { worker.stop() }
        let frames = MainThreadStackSampler.sample(worker.thread, maxFrames: 64)
        XCTAssertGreaterThanOrEqual(frames.count, 2)
        XCTAssertTrue(frames.first?.hasPrefix("#0 ") == true, frames.first ?? "")
    }

    /// No Swift code pauses a thread (#7120). The freeze on the desk needed Swift's metadata cache to want a new block of
    /// memory at the moment of the pause, which a test can't arrange; this is the check that fails for the code before
    /// the fix. Pausing goes through `sm_sample_thread_stack`, in C.
    func testNoSwiftCodePausesAThread() throws {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent() // Tests/SessionKitTests
            .deletingLastPathComponent().deletingLastPathComponent() // Packages/SessionKit
            .deletingLastPathComponent().deletingLastPathComponent()
        let roots = ["App", "Packages/SessionKit/Sources"].map { repo.appendingPathComponent($0) }
        var offenders: [String] = []
        for root in roots {
            let files = try XCTUnwrap(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
            for case let file as URL in files where file.pathExtension == "swift" {
                let text = try String(contentsOf: file, encoding: .utf8)
                if text.contains("thread_suspend(") { offenders.append(file.path.replacingOccurrences(of: repo.path + "/", with: "")) }
            }
        }
        XCTAssertFalse(roots.isEmpty)
        XCTAssertEqual(offenders, [], "pause threads only in CThreadStackSampler, where nothing can allocate while paused")
    }

    /// Reading the caller's own thread would pause it for good; it reads nothing instead.
    func testReadingTheCallersOwnThreadReadsNothing() {
        XCTAssertEqual(MainThreadStackSampler.sample(pthread_self()), [])
    }
}

/// A thread that takes every malloc zone's lock on request and holds it until told to let go, as the main thread did on
/// the desk. `os_unfair_lock` must be unlocked by the thread that locked it, so this thread does both.
private final class MallocLockHolder: @unchecked Sendable {
    private let lockRequest = DispatchSemaphore(value: 0)
    private let locked = DispatchSemaphore(value: 0)
    private let unlockRequest = DispatchSemaphore(value: 0)
    private let unlocked = DispatchSemaphore(value: 0)
    private let started = DispatchSemaphore(value: 0)
    private var running = true
    private var handle: pthread_t?
    // A raw buffer, not an array: while malloc is locked, even an array's iterator can allocate at `-Onone`.
    private let zones: UnsafeMutablePointer<UnsafeMutablePointer<malloc_zone_t>?>
    private let zoneCount: Int

    var thread: pthread_t { handle! }

    init() {
        var addresses: UnsafeMutablePointer<vm_address_t>?
        var count: UInt32 = 0
        malloc_get_all_zones(mach_task_self_, nil, &addresses, &count)
        zoneCount = Int(count)
        zones = .allocate(capacity: max(1, zoneCount))
        for index in 0..<zoneCount { zones[index] = UnsafeMutablePointer(bitPattern: addresses![index]) }
        let thread = Thread { [self] in
            handle = pthread_self()
            started.signal()
            while true {
                lockRequest.wait()
                guard running else { return }
                var index = 0
                while index < zoneCount { if let zone = zones[index] { zone.pointee.introspect.pointee.force_lock?(zone) }; index += 1 }
                locked.signal()
                unlockRequest.wait()
                index = 0
                while index < zoneCount { if let zone = zones[index] { zone.pointee.introspect.pointee.force_unlock?(zone) }; index += 1 }
                unlocked.signal()
            }
        }
        thread.start()
        started.wait()
    }

    func lockMalloc() { lockRequest.signal(); locked.wait() }
    func unlockMalloc() { unlockRequest.signal(); unlocked.wait() }
    func stop() { running = false; lockRequest.signal() }

    /// The paused part only: naming frames allocates, which would wait on the held lock.
    static func readFrames(of thread: pthread_t, into buffer: UnsafeMutablePointer<UInt>, max: Int32) -> Int32 {
        sm_sample_thread_stack(thread, buffer, max, 0x0000_7FFF_FFFF_FFFF)
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func add() { lock.withLock { count += 1 } }
}

/// A thread that allocates and frees in a loop until stopped.
private final class AllocatingThread: @unchecked Sendable {
    private let lock = NSLock()
    private var running = true
    private var count = 0
    private var handle: pthread_t?
    private let started = DispatchSemaphore(value: 0)

    var thread: pthread_t { handle! }
    var allocations: Int { lock.withLock { count } }

    init() {
        let thread = Thread { [self] in
            handle = pthread_self()
            started.signal()
            while lock.withLock({ running }) {
                for size in [16, 256, 4096, 70_000] { free(malloc(size)) }
                _ = [Int](repeating: 1, count: 64)
                lock.withLock { count += 1 }
            }
        }
        thread.start()
        started.wait()
    }

    func stop() { lock.withLock { running = false } }
}
#endif
