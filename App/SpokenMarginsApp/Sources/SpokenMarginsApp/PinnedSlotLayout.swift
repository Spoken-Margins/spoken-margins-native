import SessionKit
import SwiftUI

/// Offers its content no more than `maxHeight` and is as tall as the content then is. `.frame(maxHeight:)` would instead
/// stretch a short card to the whole height it is offered. With no `maxHeight` the content gets the proposal unchanged.
/// A card whose words scroll inside it (`PinnedMarginCardBody`, `SpeechAskCard`) is drawn inside one, so its buttons stay
/// whole and only its words give way.
struct PinnedCardHeightCap: Layout {
    let maxHeight: CGFloat?

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let maxHeight else { return subviews.first?.sizeThatFits(proposal) ?? .zero }
        let capped = ProposedViewSize(width: proposal.width, height: min(proposal.height ?? maxHeight, maxHeight))
        return subviews.first?.sizeThatFits(capped) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// The cards pinned over the player's Now pane (a friend's card, a footnote card, the speech ask), held to `maxHeight` as a
/// whole (#6352): as tall as the cards are, never taller than `maxHeight`, and the cards are offered no more than that.
/// Its content picks a scroll when the cards don't fit (`ViewThatFits`), so past the cap they scroll.
///
/// Each card had to keep its own cap, and the speech ask ("Want your Margins as text too?") had none: on an iPhone on
/// its side at accessibility-large it filled the pane and made the whole player taller than the window, so Library,
/// Share and ⋯ went above the top edge and the switch and Record below the bottom (Test Desk on 2d259c93c). Capped
/// here, no card in the slot, today's or a later one, can push the controls off the screen.
struct PinnedSlotHeightCap: Layout {
    let maxHeight: CGFloat?

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        guard let maxHeight else { return content.sizeThatFits(proposal) }
        let cap = max(maxHeight, 0)
        // Offered no height, the cards take their own; offered the cap, the content picks the scroll when they overflow.
        let natural = content.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        if natural.height <= cap { return natural }
        let capped = content.sizeThatFits(ProposedViewSize(width: proposal.width, height: min(proposal.height ?? cap, cap)))
        return CGSize(width: capped.width, height: min(capped.height, cap))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// As tall as it is offered, whatever its content asks for, while `bounded` (#6352); otherwise its content's own size. In
/// the landscape split the pane sits beside the controls column in one row, so anything in the pane that asked for more
/// height than the window made the whole row taller than the window, and the column's Back, Library, Share and ⋯ went
/// above the top edge with the pane's switch below the bottom. Bounded, the pane never moves the column; what doesn't fit
/// stays inside the pane. The layout is there upright too, unbounded, so turning the phone never rebuilds the pane and
/// its scroll position and state carry over.
struct ProposedHeightBound: Layout {
    let bounded: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let size = content.sizeThatFits(proposal)
        guard bounded, let height = proposal.height, height.isFinite else { return size }
        return CGSize(width: size.width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// `ProposedHeightBound` as a modifier: bounded around the landscape split's pane, unbounded upright.
struct SplitPaneHeightBound: ViewModifier {
    let bounded: Bool

    func body(content: Content) -> some View {
        ProposedHeightBound(bounded: bounded) { content }
    }
}

/// Floating content held to `cap` points (#6512): its own height while that fits, else the cap with the content
/// scrolling and its bottom in view. The Now pane's floating cards, follow card and feedback tag never rise past the
/// pane's top this way, whatever arrives together (audit on a3656c9: under the bar in a short window). One copy of the
/// content in a scroll view that stays put, so the cards' state is never drawn twice and never rebuilt when the stack
/// starts or stops scrolling.
///
/// Its height is worked out in the layout, from the content as it is now. It was a height measured earlier and kept in
/// state, and in the landscape split at accessibility5 it stayed 46 pt taller than the card: an empty opaque band over the
/// title (the look on 53db996).
struct FloatingStackCap<Content: View>: View {
    let cap: CGFloat?
    @ViewBuilder let content: () -> Content

    var body: some View {
        // Offered no height, a scroll view is as tall as its content, so the layout reads the content's own height. With no
        // cap yet the stack takes that height; a nil cap here would let the scroll view fill the pane.
        PinnedSlotHeightCap(maxHeight: cap ?? .greatestFiniteMagnitude) {
            ScrollView(.vertical) { content() }
                .scrollBounceBehavior(.basedOnSize)
                .defaultScrollAnchor(.bottom)
        }
    }
}

/// The least height a floating card's headline and its two stacked buttons take at a text size, from the fonts
/// `PinnedMarginCardBody` draws them in (`PlayerSplitLayout.pinnedCardFloor`, #6512).
@MainActor
enum PinnedCardTextFloor {
    static func points(at size: DynamicTypeSize) -> Double {
        let headline = Double(PlayerSplitColumnTitle.font(.headline, size: size, weight: .semibold, serif: false).lineHeight)
        let quiet = Double(PlayerSplitColumnTitle.font(.subheadline, size: size, weight: .semibold, serif: false).lineHeight)
        return PlayerSplitLayout.pinnedCardFloor(headlineLine: headline, loudLine: headline, quietLine: quiet)
    }
}
