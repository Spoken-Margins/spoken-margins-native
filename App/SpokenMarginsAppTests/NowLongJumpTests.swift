import Combine
import Darwin
@testable import SessionKit
import SessionKitAudio
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

@_silgen_name("swift_demangle")
private func swiftDemangle(_ name: UnsafePointer<CChar>?, _ length: Int, _ out: UnsafeMutablePointer<CChar>?,
                           _ outSize: UnsafeMutablePointer<Int>?, _ flags: UInt32) -> UnsafeMutablePointer<CChar>?

/// TEMPORARY PROBE (#5741), never merged: a sampling profile of the main thread over one start of playback.
@MainActor
final class NowLongJumpTests: XCTestCase {
    func test1FirstStartInTheProcess() async throws { try await profile(round: 1) }
    func test2SecondStart() async throws { try await profile(round: 2) }
    func test3ThirdStart() async throws { try await profile(round: 3) }

    private func profile(round: Int) async throws {
        let model = Gate1AppModel()
        model.resetAndSeed()
        model.addSampleItem()
        model.openHome()
        let cue = PlaybackStartCue(model: model, pinned: PinnedDiagnostics(diagnostics: model.runtimeDiagnostics))
        let root = try RootMount(model: model)
        try await Task.sleep(for: .seconds(4)) // idle on Home, as a listener who has just looked at it

        let events = EventLog()
        let statuses = model.playbackClock.snapshots.sink { snapshot in
            events.add("status=\(snapshot.status.rawValue)@\(snapshot.currentPlaybackProgressPercent)", unlessLast: true)
        }
        let screens = model.$screen.sink { events.add("screen=\($0)") }
        let spoken = Self.hearFirstAudio(events)
        let passes = PassLog()
        passes.install()
        let probe = MainThreadHangProbe(thresholdMs: 250) { events.add("hang=\($0.durationMs) op=\($0.operation) samples=\($0.samplesField)") }
        probe.start(intervalMs: 100)
        let sampler = Sampler(thread: pthread_self())
        sampler.start()
        try await Task.sleep(for: .milliseconds(500))

        events.add("PLAY")
        _ = model.startItem(id: Gate1AppModel.welcomeSampleItemId)
        events.add("startItem returned")
        try await Task.sleep(for: .seconds(6))
        events.add("END")
        sampler.stop()
        probe.stop()
        passes.remove()
        let progress = model.snapshot.currentPlaybackProgressPercent
        let status = model.snapshot.status.rawValue
        model.pause()
        _ = (statuses, screens, spoken, cue)
        print("PROBE5741 round=\(round) status=\(status) progress=\(progress) item=\(model.snapshot.itemId ?? "-") voice=\(model.ttsVoiceSelection.rawValue)")
        events.all.forEach { print("PROBE5741E round=\(round) \(String(format: "%.3f", $0.0)) \($0.1)") }
        passes.all.filter { $0.1 - $0.0 > 0.03 }.forEach { print(String(format: "PROBE5741P round=\(round) %.3f %.0fms", $0.0, ($0.1 - $0.0) * 1000)) }
        let samples = sampler.samples
        let encoded = await Task.detached { Self.encode(samples) }.value
        var index = encoded.startIndex, part = 0
        while index < encoded.endIndex {
            let end = encoded.index(index, offsetBy: 3000, limitedBy: encoded.endIndex) ?? encoded.endIndex
            print("PROBE5741D \(round) \(part) \(encoded[index..<end])")
            index = end; part += 1
        }
        print("PROBE5741X round=\(round) parts=\(part) samples=\(samples.count)")
        root.close()
        XCTAssertGreaterThan(samples.count, 100)
    }

    /// Formed outside the main actor: the signal may arrive on the audio client's thread.
    nonisolated private static func hearFirstAudio(_ events: EventLog) -> AnyCancellable {
        FirstAudioSignals.shared.heard.sink { _ in events.add("firstAudioSignal") }
    }

    /// Samples as a symbol table and indexes into it, deflated, base64.
    nonisolated private static func encode(_ samples: [(Double, [UInt])]) -> String {
        let addresses = Array(Set(samples.flatMap { $0.1 }))
        var names = [String](repeating: "", count: addresses.count)
        names.withUnsafeMutableBufferPointer { buffer in
            nonisolated(unsafe) let out = buffer
            DispatchQueue.concurrentPerform(iterations: addresses.count) { out[$0] = name(addresses[$0]) }
        }
        var table: [String: Int] = [:], list: [String] = [], indexOf: [UInt: Int] = [:]
        for (address, name) in zip(addresses, names) {
            if let known = table[name] { indexOf[address] = known } else { table[name] = list.count; indexOf[address] = list.count; list.append(name) }
        }
        let body: [String: Any] = ["symbols": list, "samples": samples.map { [$0.0, $0.1.map { indexOf[$0]! }] as [Any] }]
        let data = try! JSONSerialization.data(withJSONObject: body)
        return try! (data as NSData).compressed(using: .zlib).base64EncodedString()
    }

    nonisolated private static func name(_ address: UInt) -> String {
        var info = Dl_info()
        guard dladdr(UnsafeRawPointer(bitPattern: address), &info) != 0 else { return "?" }
        let image = info.dli_fname.map { (String(cString: $0) as NSString).lastPathComponent } ?? "?"
        guard let symbol = info.dli_sname else { return "\(image)|?" }
        var text = String(cString: symbol)
        if let plain = swiftDemangle(symbol, strlen(symbol), nil, nil, 0) { text = String(cString: plain); free(plain) }
        return "\(image)|\(text.prefix(300))"
    }
}

private final class EventLog: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [(Double, String)] = []
    func add(_ text: String, unlessLast: Bool = false) {
        lock.lock(); defer { lock.unlock() }
        if unlessLast, entries.last?.1 == text { return }
        entries.append((ProcessInfo.processInfo.systemUptime, text))
    }
    var all: [(Double, String)] { lock.lock(); defer { lock.unlock() }; return entries }
}

@MainActor
private final class PassLog {
    private(set) var all: [(Double, Double)] = []
    private var began = ProcessInfo.processInfo.systemUptime
    private var observer: CFRunLoopObserver?
    func install() {
        let activities = CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue
        observer = CFRunLoopObserverCreateWithHandler(nil, activities, true, CFIndex.max) { [weak self] _, activity in
            MainActor.assumeIsolated {
                let now = ProcessInfo.processInfo.systemUptime
                if activity == .afterWaiting { self?.began = now } else if let self { self.all.append((self.began, now)) }
            }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    }
    func remove() { if let observer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) } }
}

private final class Sampler: @unchecked Sendable {
    private let target: pthread_t
    private let lock = NSLock()
    private var running = false
    private var kept: [(Double, [UInt])] = []
    init(thread: pthread_t) { target = thread }
    func start() {
        running = true
        kept.reserveCapacity(8000)
        let thread = Thread { [self] in
            while true {
                lock.lock(); let on = running; lock.unlock()
                guard on else { return }
                let stack = MainThreadStackSampler.probeAddresses(target, maxFrames: 1500)
                let now = ProcessInfo.processInfo.systemUptime
                lock.lock(); kept.append((now, stack)); lock.unlock()
                usleep(4000)
            }
        }
        thread.qualityOfService = .userInteractive
        thread.stackSize = 1 << 20
        thread.start()
    }
    func stop() { lock.lock(); running = false; lock.unlock() }
    var samples: [(Double, [UInt])] { lock.lock(); defer { lock.unlock() }; return kept }
}
