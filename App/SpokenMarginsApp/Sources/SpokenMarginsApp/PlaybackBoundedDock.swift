import SwiftUI
import SessionKit

/// At accessibility text sizes the pinned playback dock scrolls inside a bounded height, so the Now view keeps its
/// room (#1933). At every other size the dock is returned untouched.
extension View {
    @ViewBuilder
    func boundedScrollDock(_ isActive: Bool) -> some View {
        if isActive {
            modifier(PlaybackBoundedDock())
        } else {
            self
        }
    }

    /// The same bounded dock with a header pinned above the scroll (#5458). At accessibility sizes the playback dock
    /// scrolled as one piece, anchored at the bottom, so the Now / Timeline / Margins switch at its top sat off screen
    /// and a listener with large text could not reach the other panes. Here `pinned` stays in view and only the rows
    /// under it (`self`) scroll; the header's height comes out of the dock's cap (`BoundedDockHeight.scrollingHeight`).
    /// `spacing` is the gap between the header and the rows, and `outsideHeight` any height the caller adds around the
    /// whole dock (its vertical padding), so the dock as drawn stays within the cap. `reserve` is the height the dock
    /// always leaves the screen above it, however tall its rows (`BoundedDockHeight.scrollingHeight`). At other sizes
    /// this is the header stacked over the rows, with nothing bounded.
    func boundedScrollDock<Pinned: View>(
        _ isActive: Bool, spacing: CGFloat, outsideHeight: CGFloat = 0, reserve: CGFloat = 0,
        @ViewBuilder pinned: () -> Pinned
    ) -> some View {
        PinnedHeaderBoundedDock(isActive: isActive, spacing: spacing, outsideHeight: outsideHeight, reserve: reserve,
                                pinned: pinned(), rows: self)
    }
}

private struct PinnedHeaderBoundedDock<Pinned: View, Rows: View>: View {
    let isActive: Bool
    let spacing: CGFloat
    let outsideHeight: CGFloat
    let reserve: CGFloat
    let pinned: Pinned
    let rows: Rows

    @State private var rowsHeight: CGFloat = 0
    @State private var pinnedHeight: CGFloat = 0
    @State private var keepInViewTop: CGFloat?
    @State private var visibleHeight: CGFloat = 0

    var body: some View {
        // Bottom while the rows from the transport down fit; otherwise the transport's top at the scroll's top (#5483).
        let anchor = UnitPoint(x: 0.5, y: CGFloat(BoundedDockHeight.scrollAnchorY(
            content: Double(rowsHeight), visible: Double(visibleHeight), keepFrom: keepInViewTop.map { Double($0) })))
        if isActive {
            VStack(spacing: spacing) {
                pinned
                    .background(
                        GeometryReader { proxy in
                            Color.clear.preference(key: PinnedDockHeaderHeightPreferenceKey.self, value: proxy.size.height)
                        }
                    )
                ScrollViewReader { scroller in
                    ScrollView(.vertical, showsIndicators: false) {
                        rows
                            .background(
                                GeometryReader { proxy in
                                    Color.clear.preference(key: PlaybackDockHeightPreferenceKey.self, value: proxy.size.height)
                                }
                            )
                            .coordinateSpace(.named(DockKeepInView.space))
                            .id(DockKeepInView.bottomID)
                    }
                    // When the rows are taller than what is left of the cap, the transport and Add a Margin rows (the
                    // last ones) stay in view and the chapter row and scrubber are a scroll up, as #1933 chose. When
                    // even the rows from the transport down don't fit, play/pause stays whole at the top (#5483).
                    .defaultScrollAnchor(anchor)
                    .onPreferenceChange(PlaybackDockHeightPreferenceKey.self) { rowsHeight = $0 }
                    .onPreferenceChange(DockKeepInViewTopPreferenceKey.self) { keepInViewTop = $0 }
                    .containerRelativeFrame(.vertical, alignment: .bottom) { container, _ in
                        // The rows from the one marked `dockKeepsInView()` down fit when they can, so the dock goes
                        // past the cap by what that takes; but it always leaves the screen above its reserve, and
                        // then those rows scroll with play/pause at the top (`anchor`).
                        let floor = BoundedDockHeight.keepInViewFloor(
                            content: Double(rowsHeight), keepFrom: keepInViewTop.map { Double($0) })
                        return CGFloat(BoundedDockHeight.scrollingHeight(
                            content: Double(rowsHeight), container: Double(container),
                            pinned: Double(pinnedHeight + spacing + outsideHeight), floor: floor,
                            reserve: Double(reserve)))
                    }
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { visibleHeight = $0 }
                    // A player opened already in landscape settles its heights after the first layout, which left
                    // play/pause at the bottom edge (#5458). Re-anchor when the scroll's own height or the resting
                    // place changes, never on a rows change that moves neither, so a listener who scrolled isn't
                    // snapped back for nothing; a change that does move them always re-shows play/pause.
                    .onChange(of: [visibleHeight, anchor.y], initial: true) {
                        scroller.scrollTo(DockKeepInView.bottomID, anchor: anchor)
                    }
                }
            }
            .onPreferenceChange(PinnedDockHeaderHeightPreferenceKey.self) { pinnedHeight = $0 }
        } else {
            VStack(spacing: spacing) {
                pinned
                rows
            }
        }
    }
}

extension View {
    /// Marks the row of a pinned-header bounded dock that must stay in view, with every row under it, however short
    /// the window (#5458 follow-up). Outside such a dock it does nothing.
    func dockKeepsInView() -> some View {
        background(
            GeometryReader { proxy in
                Color.clear.preference(key: DockKeepInViewTopPreferenceKey.self,
                                       value: proxy.frame(in: .named(DockKeepInView.space)).minY)
            }
        )
    }
}

private enum DockKeepInView {
    static let space = "boundedDock.rows"
    static let bottomID = "boundedDock.bottom"
}

private struct DockKeepInViewTopPreferenceKey: PreferenceKey {
    static let defaultValue: CGFloat? = nil

    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) {
        guard let next = nextValue() else { return }
        value = value.map { min($0, next) } ?? next
    }
}

private struct PinnedDockHeaderHeightPreferenceKey: PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct PlaybackBoundedDock: ViewModifier {
    @State private var contentHeight: CGFloat = 0

    func body(content: Content) -> some View {
        ScrollView(.vertical, showsIndicators: false) {
            content
                .background(
                    GeometryReader { proxy in
                        Color.clear.preference(key: PlaybackDockHeightPreferenceKey.self, value: proxy.size.height)
                    }
                )
        }
        // When the dock is taller than its cap, the transport and Add a Margin rows (the last ones) stay in view
        // and the pane switch scrolls off the top.
        .defaultScrollAnchor(.bottom)
        .onPreferenceChange(PlaybackDockHeightPreferenceKey.self) { contentHeight = $0 }
        .containerRelativeFrame(.vertical, alignment: .bottom) { container, _ in
            CGFloat(BoundedDockHeight.height(content: Double(contentHeight), container: Double(container)))
        }
        .background(AppColors.listeningBackground)
    }
}

private struct PlaybackDockHeightPreferenceKey: PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}
