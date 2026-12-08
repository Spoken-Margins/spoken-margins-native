import XCTest
@testable import SessionKit

/// The stack measurement the screen budget tests read (#5993): deeper work must read deeper, by about what it used.
final class StackHighWaterTests: XCTestCase {
    func testScanFindsTheDeepestWrite() {
        let pattern = StackHighWater.pattern
        var words = [UInt64](repeating: pattern, count: 10)
        words.withUnsafeBufferPointer { XCTAssertEqual(StackHighWater.untouchedWordsFromBottom($0), 10) }
        words[7] = 0
        words.withUnsafeBufferPointer { XCTAssertEqual(StackHighWater.untouchedWordsFromBottom($0), 7) }
        // A stale word deep down counts: the scan never skips past a write, so it can't under-report.
        words[2] = 1
        words.withUnsafeBufferPointer { XCTAssertEqual(StackHighWater.untouchedWordsFromBottom($0), 2) }
        words[0] = 1
        words.withUnsafeBufferPointer { XCTAssertEqual(StackHighWater.untouchedWordsFromBottom($0), 0) }
        [UInt64]().withUnsafeBufferPointer { XCTAssertEqual(StackHighWater.untouchedWordsFromBottom($0), 0) }
    }

    #if canImport(Darwin)
    func testDeeperWorkReadsDeeperByWhatItUsed() {
        let shallow = StackHighWater.measure { XCTAssertEqual(burnStack(depth: 1), 1) }
        let deep = StackHighWater.measure { XCTAssertEqual(burnStack(depth: 300), 300) }
        // 299 more frames, each holding a 1 KB buffer, go at least 280 KB deeper than one frame.
        XCTAssertGreaterThan(deep.deepestBytes - shallow.deepestBytes, 280 * 1024,
                             "shallow \(shallow.deepestBytes) B, deep \(deep.deepestBytes) B")
        XCTAssertFalse(deep.reachedWindowBottom)
    }

    func testWorkPastTheWindowSaysSo() {
        let reading = StackHighWater.measure(window: 64 * 1024) { XCTAssertEqual(burnStack(depth: 200), 200) }
        XCTAssertTrue(reading.reachedWindowBottom)
    }
    #endif
}

#if canImport(Darwin)
/// Recurses `depth` frames, each holding a 1 KB stack buffer it writes, so the frames can't be folded away.
/// `withUnsafeTemporaryAllocation` keeps buffers of up to 1,024 bytes on the stack.
@inline(never)
private func burnStack(depth: Int) -> Int {
    withUnsafeTemporaryAllocation(byteCount: 1024, alignment: 16) { buffer in
        buffer.initializeMemory(as: UInt8.self, repeating: UInt8(truncatingIfNeeded: depth))
        let below = depth > 1 ? burnStack(depth: depth - 1) : 0
        return below + (buffer[depth % 1024] == UInt8(truncatingIfNeeded: depth) ? 1 : 0)
    }
}
#endif
