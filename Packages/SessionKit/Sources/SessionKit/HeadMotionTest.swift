import Foundation

// The AirPods head-motion phone test (#6854). It only counts: nothing here makes a mark. Whether gestures are built
// at all depends on what these counts show on a real iPhone and AirPods.

public enum HeadGesture: String, CaseIterable, Sendable {
    case nod, shake, tilt

    public var title: String {
        switch self {
        case .nod: "Double nods"
        case .shake: "Double shakes"
        case .tilt: "Side to side tilts"
        }
    }
}

/// One reading of the head's attitude, in radians, with its time in seconds.
public struct HeadMotionSample: Sendable, Equatable {
    public var time: Double
    public var pitch: Double
    public var yaw: Double
    public var roll: Double

    public init(time: Double, pitch: Double, yaw: Double, roll: Double) {
        self.time = time
        self.pitch = pitch
        self.yaw = yaw
        self.roll = roll
    }
}

public struct HeadMotionTally: Sendable, Equatable {
    /// How far the head has to turn back before it counts as a swing: about twelve degrees.
    static let swing = 0.21
    static let window = 2.0
    /// The same gesture, or another, is not counted again this soon after one.
    static let refractory = 3.0
    /// A silence between readings longer than this is a gap: the motion stopped.
    public static let gapLimit = 2.0

    public private(set) var counts: [HeadGesture: Int] = [:]
    public private(set) var samples = 0
    public private(set) var gaps = 0
    public private(set) var longestGap = 0.0

    private struct Axis: Sendable, Equatable {
        var extreme: Double?
        var rising = 0
        var swings: [Double] = []

        /// Registers a swing each time the signal turns back by more than `swing`.
        mutating func add(_ value: Double, at time: Double) {
            guard let extreme else {
                self.extreme = value
                return
            }
            let delta = value - extreme
            if rising != 0, delta * Double(rising) > 0 {
                self.extreme = value
            } else if abs(delta) >= HeadMotionTally.swing {
                rising = delta > 0 ? 1 : -1
                self.extreme = value
                swings.append(time)
            }
            swings.removeAll { time - $0 > HeadMotionTally.window }
        }
    }

    private var pitch = Axis()
    private var yaw = Axis()
    private var roll = Axis()
    private var lastTime: Double?
    private var lastYaw: Double?
    private var turned = 0.0
    private var quietUntil = 0.0

    public init() {}

    public mutating func add(_ sample: HeadMotionSample) {
        if let lastTime, sample.time - lastTime > Self.gapLimit {
            gaps += 1
            pitch = Axis()
            yaw = Axis()
            roll = Axis()
        }
        if let lastTime { longestGap = max(longestGap, sample.time - lastTime) }
        lastTime = sample.time
        samples += 1
        // Yaw jumps from one end of its range to the other as the head passes straight back: follow the turn instead.
        if let lastYaw {
            var step = sample.yaw - lastYaw
            if step > .pi { step -= 2 * .pi }
            if step < -.pi { step += 2 * .pi }
            turned += step
        }
        lastYaw = sample.yaw
        pitch.add(sample.pitch, at: sample.time)
        yaw.add(turned, at: sample.time)
        roll.add(sample.roll, at: sample.time)
        guard sample.time >= quietUntil else { return }
        // A double nod or shake is four swings; a tilt side to side is three. The busiest axis wins; a tie is noise.
        let found: [(HeadGesture, Int)] = [(.nod, pitch.swings.count - 3), (.shake, yaw.swings.count - 3),
                                           (.tilt, roll.swings.count - 2)]
        let best = found.map(\.1).max() ?? 0
        let winners = found.filter { $0.1 == best }
        guard best > 0, winners.count == 1, let gesture = winners.first?.0 else { return }
        counts[gesture, default: 0] += 1
        quietUntil = sample.time + Self.refractory
        pitch.swings = []
        yaw.swings = []
        roll.swings = []
    }

    /// The plain lines the listener can read or share. Counts and times only.
    public func lines(minutes: Double) -> [String] {
        HeadGesture.allCases.map { "\($0.title): \(counts[$0] ?? 0)" }
            + ["Minutes: \(String(format: "%.1f", minutes))", "Readings: \(samples)",
               "Gaps over 2 seconds: \(gaps)", "Longest gap: \(String(format: "%.1f", longestGap)) seconds"]
    }
}
