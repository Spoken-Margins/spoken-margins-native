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
    /// gives up to the screen above it only down to the play/pause floor (`BoundedDockHeight.scrollingHeight`), within
    /// `availableHeight`, the measured height the dock and the screen above it share (0 when unknown). `cardShowing`
    /// says a card is pinned over the panes: in a short window the dock then gives way to it (`yieldsToCard`). At other
    /// sizes this is the header stacked over the rows, with nothing bounded. `footer` is pinned under the rows the same
    /// way (the pane switch, the dock's bottom row since #5803), and joins the scroll as its last row when the dock gives
    /// way to a card.
    func boundedScrollDock<Pinned: View, Footer: View>(
        _ isActive: Bool, spacing: CGFloat, outsideHeight: CGFloat = 0, cardShowing: Bool = false, reserve: CGFloat = 0,
        availableHeight: CGFloat = 0, @ViewBuilder pinned: () -> Pinned, @ViewBuilder footer: () -> Footer
    ) -> some View {
        PinnedHeaderBoundedDock(isActive: isActive, spacing: spacing, outsideHeight: outsideHeight, cardShowing: cardShowing,
                                reserve: reserve, availableHeight: availableHeight, pinned: pinned(), rows: self,
                                footer: footer())
    }
}

private struct PinnedHeaderBoundedDock<Pinned: View, Rows: View, Footer: View>: View {
    let isActive: Bool
    let spacing: CGFloat
    let outsideHeight: CGFloat
    let cardShowing: Bool
    let reserve: CGFloat
    let availableHeight: CGFloat
    let pinned: Pinned
    let rows: Rows
    let footer: Footer

    @State private var rowsHeight: CGFloat = 0
    @State private var pinnedHeight: CGFloat = 0
    @State private var footerHeight: CGFloat = 0
    @State private var pinnedUnderHeaderHeight: CGFloat = 0
    @State private var keepInViewTop: CGFloat?
    @State private var visibleHeight: CGFloat = 0
    @State private var rowStarts: [CGFloat] = []
    @State private var preferredTop: CGFloat?
    @State private var neededBottom: CGFloat?

    /// The floor from the row the dock would rather keep in view (`dockKeepsInView(preferred:)`), where it fits; nil otherwise.
    private var preferredFloor: Double? {
        guard !yieldsToCard else { return nil }
        return BoundedDockHeight.preferredFloor(
            content: Double(rowsHeight), preferredTop: preferredTop.map { Double($0) },
            neededBottom: neededBottom.map { Double($0) }, available: Double(availableHeight),
            pinned: Double(pinnedHeight + spacing + outsideHeight + footerHeight))
    }

    /// While a card is pinned over the panes in a window too short for the rows from the transport down, the dock gives
    /// way to the card (#5483): the switch scrolls with the rows and the dock is only play/pause's floor high, so the
    /// card's words and its Listen and Dismiss get the rest. The card's height is elastic (its words scroll), so it is
    /// never measured into the dock's height; only whether one is showing. A row pinned under the header
    /// (`dockPinnedUnderHeader()`, the progress bar, #5898) scrolls with the switch when the dock gives way, so it never
    /// decides whether it does: the dock gives way to a card exactly where it did before that row was pinned. The footer
    /// (the switch, moved from the header to the dock's bottom in #5803) counts as the switch did as the header, so the
    /// dock gives way in the same windows, and it then joins the scroll as its last row.
    private var yieldsToCard: Bool {
        BoundedDockHeight.yieldsToCard(
            cardShowing: cardShowing, rowsFromKeep: Double(rowsHeight - (keepInViewTop ?? rowsHeight)),
            available: Double(availableHeight),
            pinned: Double(max(pinnedHeight - pinnedUnderHeaderHeight, 0) + spacing + outsideHeight + footerHeight))
    }

    /// Where the transport's top sits in the scroll's content: under the switch too while the switch scrolls.
    private var keepFromInContent: CGFloat? {
        if preferredFloor != nil { return preferredTop }
        guard let keepInViewTop else { return nil }
        return yieldsToCard ? pinnedHeight + spacing + keepInViewTop : keepInViewTop
    }

    /// Rests the rows at the bottom while the rows from the transport down fit; otherwise scrolls the transport itself
    /// (the row marked `dockKeepsInView()`) to the scroll's top (#5483). The measured heights only decide which; the
    /// place comes from the transport's own frame. A scroll to a measured offset left play/pause 47 pt under the switch
    /// for the podcast at accessibility5 on branch-t3 (cdc3dc4, 7c32c41), while it reached the article and accessibility3.
    private func rest(_ scroller: ScrollViewProxy) {
        let rowsContent = yieldsToCard ? pinnedHeight + spacing + rowsHeight + footerHeight : rowsHeight
        let y = BoundedDockHeight.scrollAnchorY(
            content: Double(rowsContent), visible: Double(visibleHeight), keepFrom: keepFromInContent.map { Double($0) })
        if y < 1 {
            scroller.scrollTo(preferredFloor != nil ? DockKeepInView.preferredID : DockKeepInView.keepID, anchor: .top)
        } else {
            scroller.scrollTo(DockKeepInView.bottomID, anchor: .bottom)
        }
    }

    private var measuredPinned: some View {
        pinned.background(
            GeometryReader { proxy in
                Color.clear.preference(key: PinnedDockHeaderHeightPreferenceKey.self, value: proxy.size.height)
            }
        )
    }

    private var measuredFooter: some View {
        footer.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { footerHeight = $0 }
    }

    private var measuredRows: some View {
        rows
            .background(
                GeometryReader { proxy in
                    Color.clear.preference(key: PlaybackDockHeightPreferenceKey.self, value: proxy.size.height)
                }
            )
            .coordinateSpace(.named(DockKeepInView.space))
    }

    private func scrolling<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        let content = content()
        return ScrollViewReader { scroller in
            ScrollView(.vertical, showsIndicators: false) { content.id(DockKeepInView.bottomID) }
                .defaultScrollAnchor(.bottom)
                .onScrollGeometryChange(for: CGFloat.self) { $0.contentSize.height } action: { _, _ in
                    Task { @MainActor in rest(scroller) }
                }
                // A player opened already in landscape settles its heights after the first layout, which left play/pause at
                // the bottom edge (#5458). Rest the rows again whenever the scroll's own heights or the transport's place
                // change; a listener's own scroll changes none of them, so it isn't undone. On the next turn of the main
                // loop, not inside this update: a scroll asked for during the update was dropped (branch-t3 on 822d041
                // left the rows at the bottom), while a deferred one moved them (cdc3dc4).
                .onChange(of: [rowsHeight, pinnedHeight, visibleHeight, keepFromInContent ?? -1], initial: true) {
                    Task { @MainActor in rest(scroller) }
                }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            dock
            // One place for the footer whether or not the dock is bounded, so folding the dock between Now and the
            // compact panes never rebuilds the switch (a VoiceOver listener keeps focus on it, #5803). It leaves only
            // while the dock gives way to a card, as the scroll's last row.
            if !(isActive && yieldsToCard) { measuredFooter }
        }
    }

    @ViewBuilder
    private var dock: some View {
        if isActive {
            Group {
                if yieldsToCard {
                    scrolling {
                        VStack(spacing: spacing) {
                            measuredPinned
                            VStack(spacing: 0) {
                                measuredRows
                                measuredFooter
                            }
                        }
                    }
                    .frame(height: CGFloat(BoundedDockHeight.scrollingFloor))
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { visibleHeight = $0 }
                } else {
                    VStack(spacing: spacing) {
                        measuredPinned
                        scrolling { measuredRows }
                            .containerRelativeFrame(.vertical, alignment: .bottom) { container, _ in
                                // The rows from the one marked `dockKeepsInView()` down fit when they can, so the dock
                                // goes past the cap by what that takes; but it always leaves the screen above its
                                // reserve, and then those rows scroll with play/pause at the top (`rest()`). Any part
                                // of the container taller than the room measured under the navigation bar is kept
                                // clear too (branch-t3 on fba408a: the dock left 53 to 69 pt under a 116 pt bar).
                                let floor = preferredFloor ?? BoundedDockHeight.keepInViewFloor(
                                    content: Double(rowsHeight), keepFrom: keepInViewTop.map { Double($0) })
                                let keepClear = availableHeight > 0 ? max(Double(container - availableHeight), 0) : 0
                                let height = BoundedDockHeight.scrollingHeight(
                                    content: Double(rowsHeight), container: Double(container),
                                    pinned: Double(pinnedHeight + spacing + outsideHeight + footerHeight), floor: floor,
                                    reserve: Double(reserve), keepClear: keepClear)
                                // No row is left half under the pinned bar (#7073).
                                return CGFloat(BoundedDockHeight.wholeRowsHeight(
                                    height: height, content: Double(rowsHeight), rowStarts: rowStarts.map { Double($0) },
                                    container: Double(container),
                                    pinned: Double(pinnedHeight + spacing + outsideHeight + footerHeight), keepClear: keepClear))
                            }
                            // Measured outside the frame, so it is the height the rows are shown in.
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { visibleHeight = $0 }
                    }
                }
            }
            .onPreferenceChange(PlaybackDockHeightPreferenceKey.self) { rowsHeight = $0 }
            .onPreferenceChange(DockKeepInViewTopPreferenceKey.self) { keepInViewTop = $0 }
            .onPreferenceChange(DockRowStartsPreferenceKey.self) { rowStarts = $0 }
            .onPreferenceChange(DockPreferredTopPreferenceKey.self) { preferredTop = $0 }
            .onPreferenceChange(DockNeededBottomPreferenceKey.self) { neededBottom = $0 }
            .onPreferenceChange(PinnedDockHeaderHeightPreferenceKey.self) { pinnedHeight = $0 }
            .onPreferenceChange(DockPinnedUnderHeaderHeightPreferenceKey.self) { pinnedUnderHeaderHeight = $0 }
        } else {
            VStack(spacing: spacing) {
                pinned
                rows
            }
        }
    }
}

extension View {
    /// The landscape split's controls column (#5490): the dock's rows in a scroll as tall as the column, resting at its
    /// bottom while the rows from the one marked `dockKeepsInView()` (the progress bar, #5968) down fit, and otherwise
    /// with that row at the top, so the bar, both times and play/pause under them are whole and the rows under those are
    /// a short scroll down (`PlayerSplitLayout.columnRestsOnKeptRow`). The column has no cap, no pinned header, no card and
    /// no Now reserve. Resting at the bottom alone is what left play/pause above the scroll's top in #5480; keeping the
    /// transport rather than the bar left the bar and times there once Mark complete showed (#5968).
    /// `rowsHeight` reports the rows' own height, which the column uses to decide whether the title fits above them.
    func splitColumnScroll(rowsHeight: Binding<CGFloat>) -> some View {
        SplitColumnScroll(rows: self, reportedRowsHeight: rowsHeight)
    }
}

private struct SplitColumnScroll<Rows: View>: View {
    let rows: Rows
    @Binding var reportedRowsHeight: CGFloat

    @State private var rowsHeight: CGFloat = 0
    @State private var keepInViewTop: CGFloat?
    @State private var visibleHeight: CGFloat = 0

    private func rest(_ scroller: ScrollViewProxy) {
        // The kept row here is the progress bar (#5968), which is the first row when the title stands in for the Skim
        // row, so its top of 0 is a real place, not a missing measure as in the bounded dock.
        if PlayerSplitLayout.columnRestsOnKeptRow(
            content: Double(rowsHeight), visible: Double(visibleHeight), keepFrom: keepInViewTop.map { Double($0) }) {
            scroller.scrollTo(DockKeepInView.keepID, anchor: .top)
        } else {
            scroller.scrollTo(DockKeepInView.bottomID, anchor: .bottom)
        }
    }

    var body: some View {
        ScrollViewReader { scroller in
            ScrollView(.vertical, showsIndicators: false) {
                rows
                    .scrollTargetLayout()
                    .background(
                        GeometryReader { proxy in
                            Color.clear.preference(key: PlaybackDockHeightPreferenceKey.self, value: proxy.size.height)
                        }
                    )
                    .coordinateSpace(.named(DockKeepInView.space))
                    // As tall as the column at the least, with the rows at its bottom.
                    .frame(maxWidth: .infinity, minHeight: visibleHeight, alignment: .bottom)
                    .id(DockKeepInView.bottomID)
            }
            .defaultScrollAnchor(.bottom)
            .scrollBounceBehavior(.basedOnSize)
            // Whole rows only: no half row shows at the column's top (#5490 Design).
            .scrollTargetBehavior(.viewAligned)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { visibleHeight = $0 }
            // On the next turn of the main loop, as the bounded dock does: a scroll asked for during the update was
            // dropped (branch-t3 on 822d041). A listener's own scroll changes none of these, so it isn't undone.
            .onChange(of: [rowsHeight, visibleHeight, keepInViewTop ?? -1], initial: true) {
                Task { @MainActor in rest(scroller) }
            }
        }
        .onPreferenceChange(PlaybackDockHeightPreferenceKey.self) { height in
            rowsHeight = height
            reportedRowsHeight = height
        }
        .onPreferenceChange(DockKeepInViewTopPreferenceKey.self) { keepInViewTop = $0 }
    }
}

extension View {
    /// Marks the row of a pinned-header bounded dock that must stay in view, with every row under it, however short
    /// the window (#5458 follow-up): the transport in the stacked dock, the progress bar in the landscape split's column
    /// (#5968). Exactly one row is marked at a time; `active` false leaves a row unmarked. Outside such a dock it does
    /// nothing. `preferred` marks a row above that one which the dock keeps in view instead where it fits (#7062,
    /// `BoundedDockHeight.preferredFloor`), with the row marked `dockNeedsInView()` under it.
    func dockKeepsInView(_ active: Bool = true, preferred: Bool = false) -> some View {
        id(active ? DockKeepInView.keepID : preferred ? DockKeepInView.preferredID : DockKeepInView.unkeptID).background(
            GeometryReader { proxy in
                let top = proxy.frame(in: .named(DockKeepInView.space)).minY
                Color.clear
                    .preference(key: DockKeepInViewTopPreferenceKey.self, value: active ? top : nil)
                    .preference(key: DockPreferredTopPreferenceKey.self, value: preferred && !active ? top : nil)
            }
        )
    }

    /// Marks the lowest row that must show whole with the preferred one for the dock to keep that one in view (#7062).
    func dockNeedsInView() -> some View {
        background(
            GeometryReader { proxy in
                Color.clear.preference(key: DockNeededBottomPreferenceKey.self,
                                       value: proxy.frame(in: .named(DockKeepInView.space)).maxY)
            }
        )
    }
}

extension View {
    /// Marks a row of a pinned-header bounded dock that the dock may start at, leaving everything above it a scroll up
    /// (#7073, `BoundedDockHeight.wholeRowsHeight`). Outside such a dock it does nothing.
    func dockRowStartsHere() -> some View {
        background(
            GeometryReader { proxy in
                Color.clear.preference(key: DockRowStartsPreferenceKey.self,
                                       value: [proxy.frame(in: .named(DockKeepInView.space)).minY])
            }
        )
    }
}

private struct DockRowStartsPreferenceKey: PreferenceKey {
    static let defaultValue: [CGFloat] = []

    static func reduce(value: inout [CGFloat], nextValue: () -> [CGFloat]) {
        value += nextValue()
    }
}

extension View {
    /// Marks a row pinned in a bounded dock's header under its first row, as the progress bar is under the pane switch
    /// (#5898). Its height (with the gap above it) is left out of whether the dock gives way to a card (`yieldsToCard`).
    /// Outside such a dock it does nothing.
    func dockPinnedUnderHeader() -> some View {
        background(
            GeometryReader { proxy in
                Color.clear.preference(key: DockPinnedUnderHeaderHeightPreferenceKey.self,
                                       value: proxy.size.height + PlaybackPositionSlider.rowGapOverlap)
            }
        )
    }
}

private struct DockPinnedUnderHeaderHeightPreferenceKey: PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value += nextValue()
    }
}

private enum DockKeepInView {
    static let space = "boundedDock.rows"
    static let keepID = "boundedDock.keep"
    /// A row that could be the kept one but isn't in this layout, so no two rows share `keepID`.
    static let unkeptID = "boundedDock.unkept"
    static let preferredID = "boundedDock.preferred"
    static let bottomID = "boundedDock.bottom"
}

private struct DockKeepInViewTopPreferenceKey: PreferenceKey {
    static let defaultValue: CGFloat? = nil

    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) {
        guard let next = nextValue() else { return }
        value = value.map { min($0, next) } ?? next
    }
}

private struct DockPreferredTopPreferenceKey: PreferenceKey {
    static let defaultValue: CGFloat? = nil

    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) {
        value = value ?? nextValue()
    }
}

private struct DockNeededBottomPreferenceKey: PreferenceKey {
    static let defaultValue: CGFloat? = nil

    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) {
        value = value ?? nextValue()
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
