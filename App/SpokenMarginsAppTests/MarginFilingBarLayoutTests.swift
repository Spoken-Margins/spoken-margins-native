import SessionKit
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// The File all bar (#6061) sits above the Margin rows, so it must never arrive or leave on its own while a screen is
/// open (AGENTS.md, "A button moves only when the listener moved it", #6478; audit on #6636). Each test mounts the bar's
/// content above a probe row, as the player's Margins tab and the Margins tab do, for each state `MarginFilingBarHold`
/// can give during one visit and for short and long content, and fails if the row's control moves. Only the listener's
/// own File all may move it.
@MainActor
final class MarginFilingBarLayoutTests: XCTestCase {
    private static let phone = CGSize(width: 393, height: 852)
    private static let row = "probe.marginRow.play"
    private var automationWasEnabled: Int32?

    override func setUp() async throws {
        try await super.setUp()
        automationWasEnabled = AccessibilityAutomation.enable()
    }

    override func tearDown() async throws {
        if let automationWasEnabled { AccessibilityAutomation.set(automationWasEnabled) }
        try await super.tearDown()
    }

    private func bar(_ ids: [String], projects: [String] = ["Spoken Margins", "House"]) -> MarginFilingBar {
        MarginFilingBar(marginIDs: ids, counts: projects.enumerated().map { (name: $1, count: $0 == 0 ? 1 : max(1, ids.count - 1)) })
    }

    /// Every state one visit can show in the room, from the phone still suggesting to nothing left to file, with short and
    /// long content: the row under the card never moves (audit on 6b28604, finding 2: a counts line that wrapped).
    func testTheCardKeepsOneHeightWhateverItSays() async throws {
        let ids = (1...12).map { "m\($0)" }
        let states: [(String, MarginFilingBarHold.Display)] = [
            ("finding 2", .finding(waiting: 2)),
            ("finding 12", .finding(waiting: 12)),
            ("short bar", .bar(bar(["a", "b"]))),
            ("long bar", .bar(bar(ids, projects: ["Quarterly planning and roadmap review", "House renovation notes"]))),
            ("many projects", .bar(bar(ids, projects: ["Spoken Margins", "House", "Quarterly planning"]))),
            ("settled", .settled),
        ]
        for size in [DynamicTypeSize.large, .accessibility5] {
            var frames: [CGRect] = []
            for (_, state) in states { frames.append(try await rowFrame(state, size: size)) }
            assertSame(frames, states.map(\.0).joined(separator: ", "), size)
        }
    }

    /// The hold's own path through one visit: the room kept while suggestions come in, the bar, nothing left.
    func testAVisitThatOpensWhileSuggestionsComeInNeverMovesTheRow() async throws {
        for size in [DynamicTypeSize.large, .accessibility5] {
            let hold = MarginFilingBarHold(appearing: nil, waiting: 3)
            let frames = [
                try await rowFrame(hold.display(current: nil, waiting: 3), size: size),
                try await rowFrame(hold.display(current: bar(["a", "b"]), waiting: 1), size: size),
                try await rowFrame(hold.display(current: nil, waiting: 0), size: size),
            ]
            assertSame(frames, "suggesting, then the bar, then nothing to file", size)
        }
    }

    /// Sanity: the card does take room, so the tests above would fail if a state drew nothing.
    func testTheCardTakesRoomAboveTheRows() async throws {
        let without = try await rowFrame(.none, size: .large)
        let with = try await rowFrame(.bar(bar(["a", "b"])), size: .large)
        XCTAssertGreaterThan(with.minY - without.minY, 40, "the bar should sit above the rows and take room")
    }

    // MARK: - Mounting

    private struct ControlsMissing: Error {}

    private func assertSame(_ frames: [CGRect], _ name: String, _ size: DynamicTypeSize,
                            file: StaticString = #filePath, line: UInt = #line) {
        guard let first = frames.first else { return }
        for other in frames.dropFirst() {
            XCTAssertEqual(first.minY, other.minY, accuracy: 0.5, "row moved from \(first) to \(other): \(name) (\(size))",
                           file: file, line: line)
            XCTAssertEqual(first.minX, other.minX, accuracy: 0.5, "row moved from \(first) to \(other): \(name) (\(size))",
                           file: file, line: line)
        }
    }

    /// Mounts the bar's content above a probe row, pinned to the top as a list is, and reads the row's frame once it
    /// holds still (the bar's rise is an offset, so it never moves the row).
    private func rowFrame(_ display: MarginFilingBarHold.Display, size: DynamicTypeSize) async throws -> CGRect {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: Self.phone)
        window.rootViewController = UIHostingController(rootView: AnyView(
            VStack(alignment: .leading, spacing: 8) {
                Text("Margins: 3").font(.footnote)
                MarginFilingBarContent(display: display, surface: .listening) { _ in }
                Button("Play this Margin") {}.accessibilityIdentifier(Self.row)
                Spacer(minLength: 0)
            }
            .padding(16)
            .background(AppColors.listeningBackground)
            .environment(\.dynamicTypeSize, size)))
        window.makeKeyAndVisible()
        let mounted = MountedTree(window: window, previousKeyWindow: previousKeyWindow)
        defer { mounted.close() }
        var last: CGRect?
        var steady = 0
        try await pollUntil(timeout: .seconds(20), pollEvery: .milliseconds(50)) {
            window.layoutIfNeeded()
            guard let node = mounted.nodes().first(where: { $0.identifier == Self.row }) else { return false }
            let frame = window.convert(node.frame, from: nil)
            steady = frame == last ? steady + 1 : 0
            last = frame
            return steady >= 2
        }
        guard let last else { throw ControlsMissing() }
        return last
    }
}
