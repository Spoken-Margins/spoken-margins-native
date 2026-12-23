import SessionKit
import SwiftUI
import XCTest
@testable import SpokenMarginsApp

/// #6368: pinned above an article at accessibility5, "Say what you're thinking" took about a third of the screen, cut off
/// its own words and left a sliver of the article (Test Desk on 2d259c93c). These draw the real card at the width an
/// upright iPhone gives it (393 pt less the inset's 22 pt each side) and read its height.
@MainActor
final class FirstMarginPromptCardLayoutTests: XCTestCase {
    private static let width: CGFloat = 393 - 44
    /// The inset's own padding above and below the card (10 + 8).
    private static let insetPadding: CGFloat = 18

    // A default argument can't name `Self` in a class (covariant Self), so the width is optional and falls back here.
    private func height(_ size: DynamicTypeSize, width: CGFloat? = nil) -> CGFloat {
        let width = width ?? Self.width
        let card = FirstMarginPromptCardBody(onTap: {}, onDismiss: {})
            .environment(\.dynamicTypeSize, size)
        let renderer = ImageRenderer(content: card)
        renderer.proposedSize = ProposedViewSize(width: width, height: nil)
        renderer.scale = 1
        return renderer.uiImage?.size.height ?? 0
    }

    /// Pinned, the card is drawn no larger than its cap, and there it fits, padding included, in the share of a short
    /// page (an iPhone SE upright at accessibility sizes leaves about 380 pt above the dock), so it never needs its scroll.
    func testPinnedAtItsLargestTheCardFitsItsShareOfAShortPage() {
        let pinned = height(FirstMarginPromptCardBody.largestPinnedTypeSize)
        XCTAssertGreaterThan(pinned, 44)
        let share = CGFloat(PlayerSplitLayout.firstMarginPromptMaxHeight(visiblePane: 380))
        XCTAssertLessThanOrEqual(pinned + Self.insetPadding, share, "the pinned card at its largest text is \(pinned) pt")
    }

    /// At accessibility sizes the card is one line to tap: no disc, no second line. Before the fix the headline shared a
    /// narrow column with the disc and the second line under it, so the card was far taller than the headline alone.
    func testAtAccessibilitySizesTheCardIsTheHeadlineAlone() {
        let card = height(.accessibility5)
        let headline = headlineHeight(.accessibility5, width: Self.width - 14 - 12 - 4 - 44)
        // The card's 12 pt padding above and below, and the headline's own lines; no second line, which at
        // accessibility5 alone is taller than 44 pt.
        XCTAssertLessThanOrEqual(card, headline + 24 + 1, "card \(card) pt, headline \(headline) pt")
    }

    /// The headline is never cut off: at every size its lines are as tall as the words need at the width they get.
    func testTheHeadlineWrapsWholeAtEverySize() {
        for size in [DynamicTypeSize.large, .xxxLarge, .accessibility1, .accessibility3, .accessibility5] {
            let card = height(size)
            let textWidth = Self.width - 14 - 12 - 4 - 44 - (size.isAccessibilitySize ? 0 : 38 + 12)
            XCTAssertGreaterThanOrEqual(card, headlineHeight(size, width: textWidth) + 24 - 1, "\(size)")
        }
    }

    private func headlineHeight(_ size: DynamicTypeSize, width: CGFloat) -> CGFloat {
        let text = Text(FirstMarginPromptCardBody.headline)
            .font(.headline)
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: width, alignment: .leading)
            .environment(\.dynamicTypeSize, size)
        let renderer = ImageRenderer(content: text)
        renderer.proposedSize = ProposedViewSize(width: width, height: nil)
        renderer.scale = 1
        return renderer.uiImage?.size.height ?? 0
    }
}
