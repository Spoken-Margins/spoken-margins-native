import XCTest
@testable import SessionKit

/// #6854: the phone test's counting. A gesture that is counted wrong would pass or fail the whole nodding mode.
final class HeadMotionTallyTests: XCTestCase {
    private func run(_ seconds: Double, from start: Double = 0, into tally: inout HeadMotionTally,
                     pose: (Double) -> (pitch: Double, yaw: Double, roll: Double)) {
        for step in 0..<Int(seconds * 25) {
            let time = Double(step) / 25
            let p = pose(time)
            tally.add(HeadMotionSample(time: start + time, pitch: p.pitch, yaw: p.yaw, roll: p.roll))
        }
    }

    private func wave(_ time: Double, cycles: Double = 2, over seconds: Double = 1.2) -> Double {
        time < seconds ? 0.3 * sin(2 * .pi * cycles * time / seconds) : 0
    }

    func testEachGestureIsCountedOnceAsItself() {
        for (gesture, pose) in [
            (HeadGesture.nod, { (t: Double) in (self.wave(t), 0.0, 0.0) }),
            (.shake, { t in (0.0, self.wave(t), 0.0) }),
            (.tilt, { t in (0.0, 0.0, self.wave(t)) }),
        ] {
            var tally = HeadMotionTally()
            run(4, into: &tally, pose: pose)
            XCTAssertEqual(tally.counts, [gesture: 1], gesture.rawValue)
        }
    }

    func testOneNodASlowLookAroundAndSmallJitterCountNothing() {
        var tally = HeadMotionTally()
        run(3, into: &tally) { (self.wave($0, cycles: 1, over: 0.6), 0, 0) }
        run(20, from: 3, into: &tally) { (0, 0.8 * sin($0 / 3), 0) }
        run(5, from: 23, into: &tally) { (0.05 * sin($0 * 30), 0.05 * cos($0 * 30), 0) }
        XCTAssertEqual(tally.counts, [:])
    }

    func testAShakeAcrossTheBackOfTheYawRangeIsStillOneShake() {
        var tally = HeadMotionTally()
        run(4, into: &tally) { t in
            let yaw = .pi + self.wave(t)
            return (0, yaw > .pi ? yaw - 2 * .pi : yaw, 0)
        }
        XCTAssertEqual(tally.counts, [.shake: 1])
    }

    func testAStopInTheReadingsIsAGap() {
        var tally = HeadMotionTally()
        run(1, into: &tally) { _ in (0, 0, 0) }
        run(1, from: 10, into: &tally) { _ in (0, 0, 0) }
        XCTAssertEqual(tally.gaps, 1)
        XCTAssertEqual(tally.longestGap, 9.04, accuracy: 0.01)
    }
}
