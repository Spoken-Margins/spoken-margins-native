@testable import SessionKit
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// #6512, audit on a3656c9: the pieces every floating card shares. The Now pane's follow card and feedback tag and the
/// Library's copied-link card come and go on their own (discovery landing, a failure, Paste's list read out); each test
/// mounts a list in the screens' shape with such a card absent, present and gone, scrolled to the list's end.
/// 1. With the end room taken live (the code before the audit) a card leaving moves the rows: the case is real.
/// 2. With `FloatingEndRoom` it moves none, under a `ScrollView` page (Now) and a `List` with a content margin (Library).
/// 3. `FloatingStackCap` keeps a stack taller than its cap inside the cap, its bottom in view.
@MainActor
final class FloatingEndRoomProbeTests: XCTestCase {
    private static let phone = CGSize(width: 393, height: 852)
    private var automationWasEnabled: Int32?

    override func setUp() async throws {
        try await super.setUp()
        automationWasEnabled = AccessibilityAutomation.enable()
    }

    override func tearDown() async throws {
        if let automationWasEnabled { AccessibilityAutomation.set(automationWasEnabled) }
        try await super.tearDown()
    }

    // MARK: - 1 and 2. A card leaving at the list's end

    func testWithTheLiveHeightACardLeavingAtTheEndMovesTheRows() async throws {
        let moved = try await rowShiftWhenTheCardLeaves(shape: .page, held: false)
        XCTAssertGreaterThan(abs(moved), 20, "the live end room must move the rows, or the held room's test proves nothing")
    }

    func testOnAPageACardLeavingAtTheEndMovesNoRow() async throws {
        let moved = try await rowShiftWhenTheCardLeaves(shape: .page, held: true)
        XCTAssertEqual(moved, 0, accuracy: 0.5, "a row moved \(moved) pt when the floating card left on its own")
    }

    func testInAListWithAContentMarginACardLeavingAtTheEndMovesNoRow() async throws {
        let moved = try await rowShiftWhenTheCardLeaves(shape: .list, held: true)
        XCTAssertEqual(moved, 0, accuracy: 0.5, "a Library row moved \(moved) pt when the copied-link card left on its own")
    }

    // MARK: - 3. The stack's cap

    func testAStackTallerThanItsCapStaysInsideItWithItsBottomInView() async throws {
        let mounted = try mount(CapProbe(cap: 200, cardHeight: 420))
        defer { mounted.close() }
        let bottom = try await steadyFrame(of: "probe.cap.bottom", in: mounted)
        let stack = try await steadyFrame(of: "probe.cap.stack", in: mounted)
        XCTAssertEqual(stack.height, 200, accuracy: 0.5, "the stack is \(stack.height) pt, over its 200 pt cap")
        XCTAssertGreaterThanOrEqual(bottom.minY, stack.minY - 0.5, "the stack's last row is scrolled out of view")
        XCTAssertLessThanOrEqual(bottom.maxY, stack.maxY + 0.5, "the stack's last row is under the stack's bottom")
    }

    func testAStackUnderItsCapKeepsItsOwnHeight() async throws {
        let mounted = try mount(CapProbe(cap: 400, cardHeight: 120))
        defer { mounted.close() }
        let stack = try await steadyFrame(of: "probe.cap.stack", in: mounted)
        XCTAssertEqual(stack.height, 164, accuracy: 0.5, "the stack is \(stack.height) pt, not its own 120 + 44 pt")
    }

    // MARK: - Probes

    private enum Shape { case page, list }

    private final class Arrivals: ObservableObject {
        @Published var present = true
    }

    /// A list in the screens' shape with a card floating over its bottom and room at its end for it.
    private struct EndRoomProbe: View {
        @ObservedObject var arrivals: Arrivals
        let shape: Shape
        let held: Bool
        @State private var room = FloatingEndRoom()
        @State private var live: CGFloat = 0

        private var endRoom: CGFloat { held ? CGFloat(room.points) : live }

        var body: some View {
            content
                .overlay(alignment: .bottom) {
                    FloatingStackCap(cap: 400) {
                        VStack(spacing: 0) {
                            if arrivals.present {
                                Text("Follow the harbour show?")
                                    .frame(maxWidth: .infinity, minHeight: 180)
                                    .accessibilityIdentifier("probe.card")
                            }
                        }
                    }
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                        room.measured(Double($0))
                        live = $0
                    }
                }
        }

        @ViewBuilder
        private var content: some View {
            switch shape {
            case .page:
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(0..<30, id: \.self) { index in
                            Text("Row \(index)").frame(maxWidth: .infinity, minHeight: 44).accessibilityIdentifier("probe.row.\(index)")
                        }
                    }
                    .padding(.bottom, endRoom)
                }
            case .list:
                List(0..<30, id: \.self) { index in
                    Text("Row \(index)").frame(minHeight: 44).accessibilityIdentifier("probe.row.\(index)")
                }
                .listStyle(.plain)
                .contentMargins(.bottom, endRoom > 0 ? endRoom + 12 : 0, for: .scrollContent)
            }
        }
    }

    private struct CapProbe: View {
        let cap: CGFloat
        let cardHeight: CGFloat

        var body: some View {
            Color.clear.overlay(alignment: .bottom) {
                FloatingStackCap(cap: cap) {
                    VStack(spacing: 0) {
                        Text("A friend's card").frame(maxWidth: .infinity, minHeight: cardHeight)
                        Text("The tag").frame(maxWidth: .infinity, minHeight: 44).accessibilityIdentifier("probe.cap.bottom")
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("probe.cap.stack")
            }
        }
    }

    /// Scrolls the probe to its end with the card up, takes the card away, and says how far the last whole row moved.
    private func rowShiftWhenTheCardLeaves(shape: Shape, held: Bool) async throws -> CGFloat {
        let arrivals = Arrivals()
        let mounted = try mount(EndRoomProbe(arrivals: arrivals, shape: shape, held: held))
        defer { mounted.close() }
        _ = try await steadyFrame(of: "probe.card", in: mounted)
        let scroll = try XCTUnwrap(Self.largestScrollView(in: mounted.window))
        let end = scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height
        XCTAssertGreaterThan(end, 0)
        scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: end), animated: false)
        mounted.window.layoutIfNeeded()
        let row = "probe.row.25"
        let before = try await steadyFrame(of: row, in: mounted)
        arrivals.present = false
        try await pollUntil(timeout: .seconds(10)) { !mounted.nodes().contains { $0.identifier == "probe.card" } }
        let after = try await steadyFrame(of: row, in: mounted)
        return after.minY - before.minY
    }

    private static func largestScrollView(in window: UIWindow) -> UIScrollView? {
        var best: UIScrollView?
        var stack: [UIView] = [window]
        while let view = stack.popLast() {
            if let scroll = view as? UIScrollView, !scroll.isHidden, scroll.bounds.height > (best?.bounds.height ?? 0) {
                best = scroll
            }
            stack.append(contentsOf: view.subviews)
        }
        return best
    }

    // MARK: - Mounting

    private struct ControlMissing: Error {}

    private func mount(_ view: some View) throws -> MountedTree {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: Self.phone)
        let host = UIHostingController(rootView: AnyView(view))
        host.safeAreaRegions = []
        window.rootViewController = host
        window.makeKeyAndVisible()
        return MountedTree(window: window, previousKeyWindow: previousKeyWindow)
    }

    /// The control's frame once it holds still for three polls.
    private func steadyFrame(of id: String, in mounted: MountedTree) async throws -> CGRect {
        var last: CGRect?
        var steady = 0
        try await pollUntil(timeout: .seconds(20), pollEvery: .milliseconds(50)) {
            mounted.window.layoutIfNeeded()
            let found = mounted.nodes().first { $0.identifier == id }?.frame
            guard let found else { steady = 0; last = nil; return false }
            steady = found == last ? steady + 1 : 0
            last = found
            return steady >= 3
        }
        guard let last else {
            XCTFail("never found \(id) on screen")
            throw ControlMissing()
        }
        return last
    }
}
