// The honesty rule of the stand-ins. A stand-in that has no real answer (a layout size, a drawn picture, a playing
// sound) calls `AppleOnly.touch`. A test that touches one is reported as "needs Apple", never as a pass.
import Foundation

public enum AppleOnly {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var names: [String] = []

    /// Told at once, so a test that then waits for an answer forever is known by what it waited for.
    nonisolated(unsafe) public static var heard: (@Sendable (String) -> Void)?

    public static func touch(_ name: String) {
        lock.lock(); defer { lock.unlock() }
        if !names.contains(name) { names.append(name); heard?(name) }
    }

    /// What was touched since the last call, for the test run to read after each test.
    public static func drain() -> [String] {
        lock.lock(); defer { lock.unlock() }
        defer { names = [] }
        return names
    }
}
