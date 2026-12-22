import SwiftUI
import SessionKit

/// The cue on a pinned card's scroll (#5707): the edge that has more words fades over about one line, and the scroll
/// bar flashes when the scroll appears and when there starts or stops being more below (not on a countdown tick). On an
/// iPhone SE at xxxLarge the run-up card's words scrolled above its whole buttons with only the tops of the detail
/// line's letters showing and no sign they scrolled (Test Desk on 2d259c93c). The Design draws scrolling words this way
/// (#5707 Design, AX5 mockup).
///
/// Only a mask and the system's own indicator: nothing is laid out differently, so no button moves (#6478).
struct ScrollOverflowCue: ViewModifier {
    @State private var overflow = ScrollOverflow.none
    /// One line of the card's smallest words (footnote), at the listener's text size.
    @ScaledMetric(relativeTo: .footnote) private var lineHeight: CGFloat = 18

    func body(content: Content) -> some View {
        let fade = CGFloat(overflow.fadeLength(lineHeight: Double(lineHeight)))
        content
            .scrollIndicatorsFlash(onAppear: true)
            .scrollIndicatorsFlash(trigger: overflow.below)
            .onScrollGeometryChange(for: ScrollOverflow.self) { geometry in
                ScrollOverflow(
                    contentHeight: Double(geometry.contentSize.height),
                    visibleMinY: Double(geometry.visibleRect.minY),
                    visibleHeight: Double(geometry.visibleRect.height))
            } action: { _, new in
                overflow = new
            }
            .mask {
                VStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                        .frame(height: overflow.above ? fade : 0)
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: overflow.below ? fade : 0)
                }
            }
    }
}

extension View {
    /// Fades the edge of a pinned card's scroll that has more words, and flashes its scroll bar (#5707).
    func scrollOverflowCue() -> some View { modifier(ScrollOverflowCue()) }
}
