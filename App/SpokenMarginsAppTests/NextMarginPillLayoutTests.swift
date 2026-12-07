import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// The floating pill at the largest text sizes on an iPhone SE in portrait (#5896).
///
/// The Test Desk saw "Skip to your Margins" at accessibility5 fill the screen's width and three lines, run "your" past
/// its rounded right edge, touch the left screen edge and cover all but a strip of the item's title. Its words now stop
/// growing at `NextMarginPillFrame.textCap` (a long press shows them full size), it keeps 16 pt from both edges, and its
/// shape is a rounded rectangle once the words wrap, so no end cuts into a line.
@MainActor
final class NextMarginPillLayoutTests: XCTestCase {
    private static let seWidth: CGFloat = 375
    /// Two lines of the capped text with the pill's padding are about 68 pt; a third line passes this.
    private static let twoLinePillHeight: CGFloat = 88
    private static let longTitle = "Skip to Alexandra's Margins · 12 min"

    private func fitted<V: View>(_ view: V, size: DynamicTypeSize, width: CGFloat = seWidth) -> CGSize {
        UIHostingController(rootView: view.environment(\.dynamicTypeSize, size))
            .sizeThatFits(in: CGSize(width: width, height: 2_000))
    }

    func testSecondListenPillStaysWithinTwoLinesAndTheScreenAtAccessibility5() {
        for size in [DynamicTypeSize.accessibility3, .accessibility5] {
            let pill = fitted(SecondListenPillLabel(title: Self.longTitle).modifier(NextMarginPillFrame()), size: size)
            XCTAssertLessThanOrEqual(pill.width, Self.seWidth + 0.5, "at \(size) the pill is no wider than the screen")
            XCTAssertLessThanOrEqual(pill.height, Self.twoLinePillHeight,
                                     "at \(size) the pill takes at most two lines, leaving the item's title readable")
            XCTAssertEqual(pill.height, fitted(SecondListenPillLabel(title: Self.longTitle).modifier(NextMarginPillFrame()),
                                               size: NextMarginPillFrame.textCap).height,
                           accuracy: 1, "at \(size) the words stop growing at the cap")
        }
        // The control row: the same words uncapped at accessibility5, as the pill drew them before #5896, take more than
        // two lines, so the bound above catches the bug.
        let uncapped = fitted(SecondListenPillLabel(title: Self.longTitle).padding(.horizontal, NextMarginPillFrame.edgeMargin),
                              size: .accessibility5)
        XCTAssertGreaterThan(uncapped.height, Self.twoLinePillHeight, "uncapped AX5 text is taller than the bound")
    }

    func testSecondListenPillKeepsItsDefaultLook() {
        let pill = fitted(SecondListenPillLabel(title: "Skip to Sam's Margins · 2 min").modifier(NextMarginPillFrame()),
                          size: .large)
        XCTAssertEqual(pill.height, 44, accuracy: 1, "one line in its 44 pt target at the default size")
        // At one line the shape is still a capsule: its radius is half of the 36 pt pill.
        XCTAssertEqual(NextMarginPillShape.cornerRadius * 2, 36)
    }

    /// Done when 3: "Next Margin in 12:34" with its 45 pt Margins segment stays on one line inside the screen's margins.
    func testNextMarginPillFitsOneLineAtAccessibility5() {
        for size in [DynamicTypeSize.accessibility3, .accessibility5] {
            let label = NextMarginCountdownLabel(countdown: "12:34")
                .font(.subheadline.weight(.semibold))
                .dynamicTypeSize(...NextMarginPillFrame.textCap)
                .fixedSize()
            let ideal = fitted(label, size: size, width: .infinity)
            let segment: CGFloat = 45 // the 44 pt bubble button and its 1 pt divider
            XCTAssertLessThanOrEqual(ideal.width + segment + 2 * NextMarginPillFrame.edgeMargin, Self.seWidth,
                                     "at \(size) the Next Margin pill fits the SE's width on one line")
        }
    }
}
