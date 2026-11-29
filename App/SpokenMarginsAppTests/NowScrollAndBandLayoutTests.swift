import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// The Test Desk saw PR #5479's build hang: the main thread spun in the lazy list's estimates and placements over the Now
/// scene's rows on a slow drag with the Back to playing band showing (#5457). The band then stood with the scroll view in
/// a `VStack`. These tests mount a long lazy list in a scroll view with a band under it and count how many rows are
/// measured: in a `VStack` (the cause), and in `NowScrollAndBandLayout` (the fix).
@MainActor
final class NowScrollAndBandLayoutTests: XCTestCase {
    private static let rowCount = 2_000
    private static let size = CGSize(width: 375, height: 667)

    /// The cause, kept as a test so the reason for the custom layout stays checked: a stack asks the scroll view for its
    /// size with unbounded height, and the scroll view answers with its content's, so far more rows are measured than
    /// fit on screen. If this ever fails, SwiftUI no longer does that, and the layout below may be simplified.
    func testAVStackMakesTheLazyListMeasureFarMoreThanTheScreen() async throws {
        let log = RowLog()
        let mounted = try mount(AnyView(VStack(spacing: 0) {
            Self.list(log)
            Text("Back to playing").frame(height: 60)
        }))
        defer { mounted.close() }
        let measured = try await settledCount(log, mounted)
        print("NowScrollAndBandLayout VStack: \(measured) of \(Self.rowCount) rows measured")
        XCTAssertGreaterThan(measured, 200, "in a VStack the lazy list measured only \(measured) rows")
    }

    func testTheBandLayoutMeasuresOnlyAboutAScreenOfRows() async throws {
        let log = RowLog()
        let proposals = ProposalLog()
        let layout = NowScrollAndBandLayout(minimumScrollHeight: 44) { proposals.all.append($0) }
        let mounted = try mount(AnyView(layout {
            Self.list(log)
            Text("Back to playing").frame(height: 60)
        }))
        defer { mounted.close() }
        let measured = try await settledCount(log, mounted)
        print("NowScrollAndBandLayout custom: \(measured) of \(Self.rowCount) rows measured")
        XCTAssertLessThan(measured, 100, "with the band layout the lazy list measured \(measured) rows")
        XCTAssertFalse(proposals.all.isEmpty, "the layout placed its scroll view")
        for proposal in proposals.all {
            let height = try XCTUnwrap(proposal.height, "the scroll view was offered no height")
            XCTAssertTrue(height.isFinite && height <= Self.size.height, "the scroll view was offered \(height) pt")
            XCTAssertEqual(height, Self.size.height - 60, accuracy: 0.5, "the scroll view gets all but the band")
        }

        // A scroll keeps it bounded too.
        let scroll = try XCTUnwrap(Self.find(UIScrollView.self, in: mounted.window))
        log.measured.removeAll()
        for step in 1...10 {
            scroll.setContentOffset(CGPoint(x: 0, y: CGFloat(step) * 300), animated: false)
            mounted.window.layoutIfNeeded()
        }
        let afterScroll = try await settledCount(log, mounted)
        XCTAssertLessThan(afterScroll, 300, "ten scrolls of 300 pt measured \(afterScroll) rows")
    }

    func testTheScrollViewKeepsItsMinimumWhenTheBandIsTall() async throws {
        let proposals = ProposalLog()
        let layout = NowScrollAndBandLayout(minimumScrollHeight: 44) { proposals.all.append($0) }
        let mounted = try mount(AnyView(layout {
            ScrollView { Text("Row") }
            Color.gray.frame(height: 700)
        }))
        defer { mounted.close() }
        mounted.window.layoutIfNeeded()
        XCTAssertEqual(try XCTUnwrap(proposals.all.last?.height), 44, accuracy: 0.5)
    }

    // MARK: - Helpers

    final class RowLog {
        var measured = Set<Int>()
    }

    final class ProposalLog {
        var all: [ProposedViewSize] = []
    }

    /// Records each row it is asked to size.
    private struct CountingRow: Layout {
        let index: Int
        let log: RowLog

        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            log.measured.insert(index)
            return subviews.first?.sizeThatFits(proposal) ?? .zero
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
        }
    }

    private static func list(_ log: RowLog) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                ForEach(0..<rowCount, id: \.self) { index in
                    CountingRow(index: index, log: log) {
                        Text("Sentence number \(index) of a long article that keeps going.")
                    }
                }
            }
        }
    }

    /// Lays out until the count holds still for a few passes; the deadline is only a ceiling.
    private func settledCount(_ log: RowLog, _ mounted: Mounted) async throws -> Int {
        var last = -1
        var steady = 0
        let deadline = ContinuousClock.now + .seconds(30)
        while ContinuousClock.now < deadline, steady < 5 {
            mounted.window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
            steady = log.measured.count == last ? steady + 1 : 0
            last = log.measured.count
        }
        return last
    }

    private func mount(_ view: AnyView) throws -> Mounted {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first { $0.isKeyWindow }
        let host = UIHostingController(rootView: view)
        host.safeAreaRegions = []
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: Self.size)
        window.rootViewController = host
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        return Mounted(window: window, previousKeyWindow: previousKeyWindow)
    }

    private static func find<T: UIView>(_ type: T.Type, in view: UIView) -> T? {
        if let match = view as? T { return match }
        for child in view.subviews {
            if let match = find(type, in: child) { return match }
        }
        return nil
    }

    @MainActor
    private struct Mounted {
        let window: UIWindow
        let previousKeyWindow: UIWindow?

        func close() {
            window.isHidden = true
            window.rootViewController = nil
            previousKeyWindow?.makeKeyAndVisible()
        }
    }
}
