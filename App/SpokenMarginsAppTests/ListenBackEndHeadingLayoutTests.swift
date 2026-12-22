import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// #6501: at AX5 the pinned "Make a note" band covered the end screen's "5 heard · 1 kept" line. The Test Desk look on
/// 6ebb5d4 (iPhone 17 size, 402 pt wide) saw the eyebrow and "That's your week" whole above the band and the line cut at its
/// lower edge. So the end heading fits above the band when the whole of it, line included, is no taller than the eyebrow
/// and the title were before the fix.
@MainActor
final class ListenBackEndHeadingLayoutTests: XCTestCase {
    /// The Now pane's page on a 402 pt iPhone: 22 pt padding either side (`PlaybackScreen.nowScrollView`).
    private static let pageWidth: CGFloat = 402 - 2 * 22
    /// The desk's week, and the longest the heading gets: a week across two months (`ListenBackItem.dateRange`) with thoughts.
    private static let cases: [(eyebrow: String, line: String)] = [
        ("LISTEN BACK · DEC 12–18", "5 heard · 1 kept"),
        ("LISTEN BACK · NOV 28 – DEC 4", "12 heard · 10 kept · 2 thoughts added"),
    ]
    private static let eyebrow = cases[0].eyebrow
    private static let line = cases[0].line

    func testAtAX5TheWholeHeadingFitsInTheRoomTheEyebrowAndTitleTookBefore() {
        // The room is the desk's week's eyebrow and title as they were; the longest heading must fit it too.
        let before = Self.height(Self.eyebrowAndTitleBefore, .accessibility5)
        for (eyebrow, line) in Self.cases {
            let now = Self.height(ListenBackEndHeading(eyebrowText: eyebrow, line: line), .accessibility5)
            XCTAssertLessThanOrEqual(now, before + 0.5,
                                     "\"\(eyebrow)\" / \"\(line)\": the heading (\(now) pt) is taller than the eyebrow and title were (\(before) pt), so the band can cover the line")
        }
    }

    func testBelowTheAccessibilitySizesNothingChanges() {
        for size in [DynamicTypeSize.large, .xxxLarge] {
            let now = Self.height(ListenBackEndHeading(eyebrowText: Self.eyebrow, line: Self.line), size)
            let before = Self.height(Self.headingBefore, size)
            XCTAssertEqual(now, before, accuracy: 0.5, "the heading changed height at \(size)")
        }
    }

    // MARK: The heading as it was on 6ebb5d4

    private static func eyebrowBefore() -> some View {
        Text(eyebrow).font(.caption.weight(.bold)).tracking(1.15)
    }

    private static func titleBefore() -> some View {
        Text("That's your week")
            .font(.system(.largeTitle, design: .serif).weight(.bold))
            .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }

    private static var eyebrowAndTitleBefore: some View {
        VStack(alignment: .leading, spacing: 16) { eyebrowBefore(); titleBefore() }
    }

    private static var headingBefore: some View {
        VStack(alignment: .leading, spacing: 16) {
            eyebrowBefore()
            titleBefore()
            Text(line).font(.subheadline)
        }
    }

    private static func height(_ view: some View, _ size: DynamicTypeSize) -> CGFloat {
        let host = UIHostingController(rootView: view
            .frame(width: pageWidth, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .environment(\.dynamicTypeSize, size))
        return host.sizeThatFits(in: CGSize(width: pageWidth, height: 10_000)).height
    }
}
