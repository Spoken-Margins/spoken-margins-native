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
        guard let size = subviews.first?.sizeThatFits(capped) else { return .zero }
        // Never taller than the cap, even if the content answers taller: it is placed in the capped height, where its
        // scrolling words give way (Test Desk app tests on 9be627b: cards answered their whole height under a smaller cap
        // and drew past the slot, under Next Margin).
        return CGSize(width: size.width, height: min(size.height, maxHeight))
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

/// As tall as it is offered, whatever its content asks for (#6352, #6910): the player's pane, whose height the caps on the
/// friend's card and the dock are counted from. What doesn't fit stays inside the pane.
///
/// - On its side the pane sits beside the controls column in one row, so a pane that asked for more height than the window
///   made the whole row taller than the window, and the column's Back, Library, Share and ⋯ went above the top edge with
///   the pane's switch below the bottom (#6352).
/// - Upright the pane used to take its content's height. When a friend's card and the dock together needed more than the
///   window, the pane grew to hold both, the caps were counted again from that larger height, and card, dock and pane went
///   round without end: the main thread never came back when the text size changed to the largest (#6910).
///
/// One layout for both shapes, so turning the phone never rebuilds the pane and its scroll position and state carry over.
struct ProposedHeightBound: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let size = content.sizeThatFits(proposal)
        guard let height = proposal.height, height.isFinite else { return size }
        return CGSize(width: size.width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// `ProposedHeightBound` as a modifier, around the player's pane.
struct PaneHeightBound: ViewModifier {
    func body(content: Content) -> some View {
        ProposedHeightBound { content }
    }
}
