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
    /// whole dock (its vertical padding), so the dock as drawn stays within the cap. `keepClear` is the height the
    /// dock never takes from the screen above it (cards pinned there), and `reserve` the further height it gives up
    /// only down to the play/pause floor (`BoundedDockHeight.scrollingHeight`). Both are within `availableHeight`, the
    /// measured height the dock and the screen above it share (0 when unknown). The container `containerRelativeFrame`
    /// offers can be taller than that (branch-t3 on fba408a: the dock left 53 to 69 pt under a 116 pt navigation bar at
    /// accessibility sizes, not the 72 pt asked), so the difference is kept clear too. At other sizes this is the header
    /// stacked over the rows, with nothing bounded.
    func boundedScrollDock<Pinned: View>(
        _ isActive: Bool, spacing: CGFloat, outsideHeight: CGFloat = 0, keepClear: CGFloat = 0, reserve: CGFloat = 0,
        availableHeight: CGFloat = 0, @ViewBuilder pinned: () -> Pinned
    ) -> some View {
        PinnedHeaderBoundedDock(isActive: isActive, spacing: spacing, outsideHeight: outsideHeight, keepClear: keepClear,
                                reserve: reserve, availableHeight: availableHeight, pinned: pinned(), rows: self)
    }
}

private struct PinnedHeaderBoundedDock<Pinned: View, Rows: View>: View {
    let isActive: Bool
    let spacing: CGFloat
    let outsideHeight: CGFloat
    let keepClear: CGFloat
    let reserve: CGFloat
    let availableHeight: CGFloat
    let pinned: Pinned
    let rows: Rows

    @State private var rowsHeight: CGFloat = 0
    @State private var pinnedHeight: CGFloat = 0
    @State private var keepInViewTop: CGFloat?
    @State private var visibleHeight: CGFloat = 0
    @State private var position = ScrollPosition(edge: .bottom)

    /// Rests the rows at the bottom while the rows from the transport down fit; otherwise puts the transport's top at the
    /// scroll's top, by a scroll to that offset in points (#5483). A unit-point `scrollTo` and `defaultScrollAnchor`
    /// left the rows at the bottom on branch-t3 (fba408a), with play/pause still under the switch.
    private func rest() {
        let content = Double(rowsHeight), visible = Double(visibleHeight)
        let y = BoundedDockHeight.scrollAnchorY(content: content, visible: visible, keepFrom: keepInViewTop.map { Double($0) })
        if y < 1 {
            position.scrollTo(y: CGFloat(y * (content - visible)))
        } else {
            position.scrollTo(edge: .bottom)
        }
    }

    var body: some View {
        if isActive {
            VStack(spacing: spacing) {
                pinned
                    .background(
                        GeometryReader { proxy in
                            Color.clear.preference(key: PinnedDockHeaderHeightPreferenceKey.self, value: proxy.size.height)
                        }
                    )
                ScrollView(.vertical, showsIndicators: false) {
                    rows
                        .background(
                            GeometryReader { proxy in
                                Color.clear.preference(key: PlaybackDockHeightPreferenceKey.self, value: proxy.size.height)
                            }
                        )
                        .coordinateSpace(.named(DockKeepInView.space))
                }
                // When the rows are taller than what is left of the cap, the transport and Add a Margin rows (the
                // last ones) stay in view and the chapter row and scrubber are a scroll up, as #1933 chose. When
                // even the rows from the transport down don't fit, play/pause stays whole at the top (#5483).
                .scrollPosition($position)
                .onPreferenceChange(PlaybackDockHeightPreferenceKey.self) { rowsHeight = $0 }
                .onPreferenceChange(DockKeepInViewTopPreferenceKey.self) { keepInViewTop = $0 }
                .containerRelativeFrame(.vertical, alignment: .bottom) { container, _ in
                    // The rows from the one marked `dockKeepsInView()` down fit when they can, so the dock goes
                    // past the cap by what that takes; but it always leaves the screen above its reserve, and
                    // then those rows scroll with play/pause at the top (`rest()`).
                    let floor = BoundedDockHeight.keepInViewFloor(
                        content: Double(rowsHeight), keepFrom: keepInViewTop.map { Double($0) })
                    return CGFloat(BoundedDockHeight.scrollingHeight(
                        content: Double(rowsHeight), container: Double(container),
                        pinned: Double(pinnedHeight + spacing + outsideHeight), floor: floor,
                        reserve: Double(reserve),
                        keepClear: Double(keepClear) + (availableHeight > 0 ? max(Double(container - availableHeight), 0) : 0)))
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { visibleHeight = $0 }
                // A player opened already in landscape settles its heights after the first layout, which left
                // play/pause at the bottom edge (#5458). Rest the rows again whenever a height they depend on
                // changes; a listener's own scroll changes none of them, so it isn't undone.
                // Deferred to the next turn of the main loop, so the scroll has taken its new height and content
                // before it moves and the offset isn't clamped to the old ones.
                .onChange(of: [visibleHeight, rowsHeight, keepInViewTop ?? -1], initial: true) {
                    Task { @MainActor in rest() }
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
