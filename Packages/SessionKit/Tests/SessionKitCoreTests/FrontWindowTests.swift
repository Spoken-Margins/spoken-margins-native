import XCTest
@testable import SessionKit

/// #5402: with two windows side by side, a sheet in the one the listener isn't using held banner C in the one they are,
/// because the lookup took whichever foreground scene the set listed first.
final class FrontWindowTests: XCTestCase {
    private typealias Scene = FrontWindow.Scene<String>
    private typealias Window = FrontWindow.Window<String>

    func testTheKeyWindowIsInFrontWhenBothScenesAreForeground() {
        // B, listed first, has the sheet; A has the listener's attention.
        let scenes = [
            Scene(isForegroundActive: true, windows: [Window(isKey: false, root: "B")]),
            Scene(isForegroundActive: true, windows: [Window(isKey: true, root: "A")]),
        ]

        XCTAssertEqual(FrontWindow.root(of: scenes), "A")
    }

    func testTheKeyWindowWinsOverAForegroundSceneListedFirst() {
        let scenes = [
            Scene(isForegroundActive: true, windows: [Window(isKey: false, root: "B")]),
            Scene(isForegroundActive: false, windows: [Window(isKey: true, root: "A")]),
        ]

        XCTAssertEqual(FrontWindow.root(of: scenes), "A")
    }

    func testTheKeyWindowOfASceneWithSeveralWindows() {
        let scenes = [
            Scene(isForegroundActive: true, windows: [Window(isKey: false, root: "B1"), Window(isKey: true, root: "B2")]),
        ]

        XCTAssertEqual(FrontWindow.root(of: scenes), "B2")
    }

    func testWithNoKeyWindowTheFirstForegroundSceneIsInFront() {
        let scenes = [
            Scene(isForegroundActive: false, windows: [Window(isKey: false, root: "background")]),
            Scene(isForegroundActive: true, windows: [Window(isKey: false, root: "front"), Window(isKey: false, root: "other")]),
        ]

        XCTAssertEqual(FrontWindow.root(of: scenes), "front")
    }

    func testWithNoForegroundSceneTheFirstSceneIsUsed() {
        let scenes = [
            Scene(isForegroundActive: false, windows: [Window(isKey: false, root: "first")]),
            Scene(isForegroundActive: false, windows: [Window(isKey: false, root: "second")]),
        ]

        XCTAssertEqual(FrontWindow.root(of: scenes), "first")
    }

    func testNoScenesHaveNoWindow() {
        XCTAssertNil(FrontWindow.root(of: [Scene]()))
        XCTAssertNil(FrontWindow.root(of: [Scene(isForegroundActive: true, windows: [])]))
    }
}
