import XCTest
import UIKit
import AppleOnly
@testable import SpokenMarginsApp
// The test target's own helpers for reading a drawn screen live in files left out here (build.py, TESTS_LEFT_OUT).
// These have the same shape and read nothing, so a test that uses one counts as "needs Apple".
enum PointSizeCheck { static let tolerance: CGFloat = 0.001; static func meets(_ m: CGFloat, atLeast n: CGFloat) -> Bool { m >= n - tolerance } }
func XCTAssertAtLeastPoints(_ m: CGFloat, _ n: CGFloat, _ message: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line) { XCTAssertTrue(PointSizeCheck.meets(m, atLeast: n), message(), file: file, line: line) }
enum AccessibilityAutomation { static func enable() -> Int32? { 0 }; static func set(_ v: Int32) {} }
@MainActor struct AccessibilityNode { let label: String?, identifier: String?, traits: UIAccessibilityTraits, frame: CGRect, inputLabels: [String] }
struct NothingDrawn: Error {}
@MainActor struct MountedTree {
    let window: UIWindow, previousKeyWindow: UIWindow?
    func close() {}
    func nodes() -> [AccessibilityNode] { AppleOnly.touch("a drawn screen"); return [] }
    func waitForNode(_ d: String, file: StaticString = #filePath, line: UInt = #line, _ m: (AccessibilityNode) -> Bool) async throws -> AccessibilityNode { AppleOnly.touch("a drawn screen"); throw NothingDrawn() }
    func activate(_ m: (AccessibilityNode) -> Bool) -> Bool { AppleOnly.touch("a drawn screen"); return false }
    func tap(_ m: (AccessibilityNode) -> Bool) -> Bool { activate(m) }
    func press(_ m: (AccessibilityNode) -> Bool) -> Bool { activate(m) }
}
@MainActor final class RootMount {
    let tree: MountedTree
    init(model: Gate1AppModel, splitProbe: PlaybackSplitProbe? = nil) throws { AppleOnly.touch("a drawn screen"); throw NothingDrawn() }
    func settle(until done: () -> Bool) {}; func resize(to: CGSize) {}; func close() {}
}
