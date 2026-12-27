import XCTest

/// Temporary (#7049): a deliberately failing test, to show the required check goes red. Removed in the next commit.
final class DeliberateFailureProbeTests: XCTestCase {
    func testDeliberatelyFails() { XCTFail("#7049 probe: this failure is on purpose") }
}
