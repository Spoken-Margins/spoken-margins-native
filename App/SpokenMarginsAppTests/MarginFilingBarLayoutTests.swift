import SessionKit
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// The File all bar (#6061) sits above the Margin rows, so it must never arrive or leave on its own while a screen is
/// open (AGENTS.md, "A button moves only when the listener moved it", #6478; audit on #6636). Each test mounts the bar's
/// content above a probe row, as the player's Margins tab and the Margins tab do, for each state `MarginFilingBarHold`
/// can give during one visit, and fails if the row's control moves. Only the listener's own File all may move it.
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

    private func bar(_ ids: [String]) -> MarginFilingBar {
        MarginFilingBar(marginIDs: ids, counts: [(name: "Spoken Margins", count: 1), (name: "House", count: ids.count - 1)])
    }

    /// The screen opened with no bar; the model then answered and a bar became due. The row stays where it was.
    func testABarThatBecomesDueLaterDoesNotPushTheRows() async throws {
        for size in [DynamicTypeSize.large, .accessibility5] {
            var hold = MarginFilingBarHold(appearing: nil)
            let before = try await rowFrame(hold.display(current: nil), size: size)
            hold.see(bar(["a", "b"]))
            let after = try await rowFrame(hold.display(current: bar(["a", "b"])), size: size)
            assertSame([before, after], "a bar due after the screen appeared", size)
        }
    }

    /// The screen opened with a bar; its suggestions then went away on their own (Apple Intelligence off, Low Power
    /// Mode). The room stays, so the row stays.
    func testABarWhoseSuggestionsGoAwayKeepsItsRoom() async throws {
        for size in [DynamicTypeSize.large, .accessibility5] {
            var hold = MarginFilingBarHold(appearing: bar(["a", "b"]))
            let shown = try await rowFrame(hold.display(current: bar(["a", "b"])), size: size)
            hold.see(nil)
            let gone = try await rowFrame(hold.display(current: nil), size: size)
            assertSame([shown, gone], "a bar whose suggestions went away", size)
        }
    }

    /// Sanity: the bar does take room, so the two tests above would fail if the hold let it come or go.
    func testTheBarTakesRoomAboveTheRows() async throws {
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
