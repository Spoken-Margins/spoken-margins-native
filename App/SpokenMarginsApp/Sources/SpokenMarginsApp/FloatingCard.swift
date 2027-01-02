import SwiftUI

/// A card that comes and goes by itself, drawn over the top of the content instead of in a slot that takes room (#6653
/// audit; the owner's rule of 2026-12-18, #6478: a button moves only when the listener moved it). The content keeps its
/// place whether the card is there or not: the card covers its top while it shows, on an opaque background so the words
/// under it never show through, and the card itself carries the Dismiss that takes it away. `ButtonsStayPutTests` checks
/// that nothing under it moves.
struct FloatingCard<Card: View>: ViewModifier {
    let maxHeight: CGFloat?
    /// How far under the content's top the card starts: past a taller card drawn over that top (#7112).
    var topOffset: CGFloat = 0
    @ViewBuilder let card: () -> Card

    func body(content: Content) -> some View {
        content.overlay(alignment: .top) {
            // Held to the slot's cap like the pinned cards (#6352), scrolling past it, so at the largest text sizes it never
            // covers more of the pane than a pinned card could take.
            PinnedSlotHeightCap(maxHeight: maxHeight) {
                if maxHeight == nil {
                    // No cap, so nothing to scroll past. Offered the whole pane with no card to draw, `ViewThatFits`
                    // fell to its scroll view, which then filled the pane on an opaque background: on its side under a
                    // friend's waiting card at accessibility sizes it covered the page as a "Vertical scroll bar" (Test
                    // Desk on 9eadad8, where the player draws no floating card and passes no cap).
                    AnyView(card())
                } else {
                    ViewThatFits(in: .vertical) {
                        AnyView(card())
                        ScrollView { AnyView(card()) }
                            .scrollBounceBehavior(.basedOnSize)
                    }
                }
            }
            .background(AppColors.listeningBackground)
            .compositingGroup()
            .shadow(color: .black.opacity(0.18), radius: 6, y: 3)
            .padding(.top, topOffset)
        }
    }
}

extension View {
    /// `card` floats over this view's top; this view never moves for it (`FloatingCard`).
    func floatingCard<Card: View>(
        maxHeight: CGFloat?, topOffset: CGFloat = 0, @ViewBuilder _ card: @escaping () -> Card
    ) -> some View {
        modifier(FloatingCard(maxHeight: maxHeight, topOffset: topOffset, card: card))
    }
}
