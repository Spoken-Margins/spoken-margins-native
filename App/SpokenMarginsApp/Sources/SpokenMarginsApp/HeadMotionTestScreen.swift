import CoreMotion
import SessionKit
import SwiftUI

/// The AirPods head-motion phone test (#6854), in Help & Diagnostics. It counts and shows; it makes no marks and
/// sends nothing. It keeps running with the phone locked for as long as an episode is playing.
@MainActor
final class HeadMotionTestRecorder: ObservableObject {
    static let shared = HeadMotionTestRecorder()

    @Published private(set) var running = false
    @Published private(set) var report: [String] = []
    @Published private(set) var problem: String?

    private let manager = CMHeadphoneMotionManager()
    private let box = Box()
    private var started = Date()
    private var startBattery: Float = -1

    /// The tally, fed on the motion queue and read on the main one.
    private final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var tally = HeadMotionTally()

        func reset() { lock.withLock { tally = HeadMotionTally() } }
        func add(_ sample: HeadMotionSample) { lock.withLock { tally.add(sample) } }
        var current: HeadMotionTally { lock.withLock { tally } }
    }

    func start(run name: String) {
        guard !running else { return }
        problem = nil
        guard manager.isDeviceMotionAvailable else {
            problem = "This iPhone can't read head motion."
            return
        }
        guard CMHeadphoneMotionManager.authorizationStatus() != .denied else {
            problem = "Allow Motion for Spoken Margins in Settings."
            return
        }
        box.reset()
        report = ["Run \(name)"]
        started = Date()
        UIDevice.current.isBatteryMonitoringEnabled = true
        startBattery = UIDevice.current.batteryLevel
        let box = box
        manager.startDeviceMotionUpdates(to: OperationQueue()) { @Sendable motion, _ in
            guard let motion else { return }
            box.add(HeadMotionSample(time: motion.timestamp, pitch: motion.attitude.pitch,
                                     yaw: motion.attitude.yaw, roll: motion.attitude.roll))
        }
        running = true
    }

    func stop() {
        guard running else { return }
        manager.stopDeviceMotionUpdates()
        running = false
        let tally = box.current
        let battery = UIDevice.current.batteryLevel
        report += tally.lines(minutes: Date().timeIntervalSince(started) / 60)
        if startBattery >= 0, battery >= 0 {
            report.append("Battery: \(Int((startBattery * 100).rounded())) to \(Int((battery * 100).rounded())) percent")
        }
        if tally.samples == 0 { report.append("No readings. Are supported AirPods in your ears?") }
    }
}

struct HeadMotionTestScreen: View {
    @ObservedObject private var recorder = HeadMotionTestRecorder.shared

    private let runs = [
        ("A", "5 minutes. Lock the phone with an episode playing. Do five double nods, five double shakes and five tilts."),
        ("B", "20 minutes of dishes, with no gestures on purpose. Answer one announced message with a nod."),
        ("C", "10 minutes as a passenger on a train, bus or car."),
    ]

    var body: some View {
        List {
            Section {
                Text("Put supported AirPods in, start a run, then start an episode. Come back and tap Stop when the time is up. It only counts, and nothing leaves your phone.")
            }
            if let problem = recorder.problem {
                Section { Text(problem) }
            }
            if recorder.running {
                Section {
                    Button("Stop") { recorder.stop() }
                }
            } else {
                ForEach(runs, id: \.0) { run in
                    Section {
                        Text(run.1)
                        Button("Start run \(run.0)") { recorder.start(run: run.0) }
                    }
                }
            }
            if !recorder.running, recorder.report.count > 1 {
                Section("Result") {
                    ForEach(recorder.report, id: \.self) { Text($0) }
                    ShareLink("Share result", item: recorder.report.joined(separator: "\n"))
                }
            }
        }
        .navigationTitle("Head motion test")
        .navigationBarTitleDisplayMode(.inline)
    }
}
