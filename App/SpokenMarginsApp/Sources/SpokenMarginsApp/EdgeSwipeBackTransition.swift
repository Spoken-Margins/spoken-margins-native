import SwiftUI
import UIKit
import SessionKit

/// Where an edge swipe back to Library stands (#106), shared by the screen that moves (`edgeSwipeBack`) and the Library
/// drawn under it (`edgeSwipeUnderlay`).
///
/// The Library under the swipe is the Library the swipe lands on, not a copy (#6276). A copy was dropped when the swipe
/// landed and the real tabs were built from nothing, so the listener saw a blank frame and the list widen a second
/// time. The root view keeps one Library in the layer under the screen: drawn as a preview while the swipe is under
/// way, and the same view, no longer a preview, once it lands.
@MainActor @Observable
final class EdgeSwipeBackState {
    var tracker = EdgeSwipeBackTracker()
    /// The whole screen's width. The commit rule measures against this, not against the 32 pt strip.
    var width: CGFloat = 0
    /// The moving screen's opacity: only Reduce Motion changes it, to cross-fade instead of slide.
    var fade = 1.0
    /// Bumped by every reset, so a finished animation from an earlier swipe can't reset a newer one.
    var generation = 0
    /// True once the Library under the swipe has been laid out at its full size. A quick flick can end before that
    /// first layout, and a layout inside the slide's animation grew the Library from a narrow card (#6276).
    var underlayLaidOut = false
    /// A commit that waits for `underlayLaidOut`, tagged with the swipe's generation.
    var pendingCommit: Int?

    /// 0 to 1: how much of Library shows through, from the drag, or from the fade under Reduce Motion.
    func revealed(reduceMotion: Bool) -> Double {
        reduceMotion ? 1 - fade : EdgeSwipeBackRule.progress(horizontal: tracker.offset, containerWidth: Double(width))
    }

    func showsUnderlay(reduceMotion: Bool) -> Bool { reduceMotion ? fade < 1 : tracker.showsUnderlay }
}

/// Library and the screen over it, as two layers (#6276). The tabs' layer is drawn when Library is the screen, and under
/// a swipe back from another screen (#106); it is one view in both cases, so the Library a swipe reveals is the Library
/// it lands on. `home` is told whether it is a swipe's preview.
struct EdgeSwipeBackLayers<Home: View, Screen: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let state: EdgeSwipeBackState
    /// Library is the listener's screen, with nothing over it.
    let homeIsScreen: Bool
    let canSwipe: Bool
    /// Asked again when the screen has finished moving, in case a Margin started recording meanwhile.
    let canCommit: () -> Bool
    let goHome: () -> Void
    /// Library has started to show under a swipe.
    let swipeStarted: () -> Void
    @ViewBuilder let home: (_ isPreview: Bool) -> Home
    @ViewBuilder let screen: () -> Screen

    var body: some View {
        let showsUnderlay = state.showsUnderlay(reduceMotion: reduceMotion)
        ZStack {
            if homeIsScreen || showsUnderlay {
                home(!homeIsScreen).edgeSwipeUnderlay(state, isPreview: !homeIsScreen)
            }
            if !homeIsScreen {
                screen()
                    .background(AppColors.background.ignoresSafeArea())
                    .edgeSwipeBack(state: state, enabled: canSwipe, canCommit: canCommit, action: goHome)
                    .onChange(of: showsUnderlay) { _, shows in if shows { swipeStarted() } }
            }
        }
    }
}

/// The edge swipe back to Library (#106): the screen slides with the finger and Library is drawn underneath, dimmed.
/// Nothing is navigated until a release commits (`EdgeSwipeBackRule`); a cancelled drag springs back and leaves the
/// screen, the selected item and playback untouched.
///
/// The gesture only takes touches that start in a 32 pt strip below the navigation bar, so it never competes
/// with the scrubber (Build 26, #84). It is a UIKit pan recognizer on the whole screen that leaves touches
/// alone (`EdgePanGesture`), not a view over the strip: a view over the strip took every tap there and left
/// the leading 6 pt of the Now button dead (#2917). The recognizer is not part of what moves, so the finger
/// keeps it.
private struct EdgeSwipeBackModifier: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let state: EdgeSwipeBackState
    let enabled: Bool
    /// Asked again when the screen has finished moving, in case a Margin started recording meanwhile.
    let canCommit: () -> Bool
    let action: () -> Void

    private var revealed: Double { state.revealed(reduceMotion: reduceMotion) }

    func body(content: Content) -> some View {
        content
            .opacity(state.fade)
            .offset(x: state.tracker.offset)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { state.width = $0 }
            .gesture(EdgePanGesture(enabled: enabled, stripWidth: Self.stripWidth, topClearance: Self.topClearance) { handle($0) })
            .onChange(of: enabled) { _, isEnabled in
                if !isEnabled { resetImmediately() }
            }
            .onChange(of: state.underlayLaidOut) { _, laidOut in
                guard laidOut, let waiting = state.pendingCommit else { return }
                // The next turn, so the Library's first layout is drawn before the slide's animation starts.
                Task { @MainActor in runPendingCommit(waiting) }
            }
            .onDisappear { resetImmediately() }
    }

    /// The strip's width, and how far below the top safe area it starts. Native back buttons can overlap the
    /// leading edge on iOS 18, so the strip stays below the navigation bar and those buttons get ordinary taps.
    private static var stripWidth: CGFloat { 32 }
    private static var topClearance: CGFloat { 64 }
    /// The longest a commit waits for the Library's first layout before it slides anyway.
    private static var layoutWaitCeiling: Duration { .milliseconds(150) }

    private func handle(_ event: EdgePanGesture.Event) {
        switch event {
        case let .moved(translation):
            state.tracker.changed(
                horizontal: translation.width,
                vertical: translation.height,
                containerWidth: Double(state.width),
                followsFinger: !reduceMotion
            )
        case let .ended(translation, velocity):
            guard let outcome = state.tracker.ended(
                horizontal: translation.width,
                vertical: translation.height,
                velocity: velocity,
                containerWidth: Double(state.width)
            ) else { return }
            finish(outcome)
        case .cancelled:
            // The system took the touch away without ending it: go back as if the drag was abandoned.
            guard state.tracker.phase == .dragging else { return }
            _ = state.tracker.ended(horizontal: state.tracker.offset, vertical: 0, velocity: 0, containerWidth: Double(state.width))
            finish(.cancel)
        }
    }

    /// Carries out a release from wherever the screen is now.
    private func finish(_ outcome: EdgeSwipeBackRule.Outcome) {
        let containerWidth = Double(state.width)
        switch (outcome == .commit && canCommit() ? EdgeSwipeBackRule.Outcome.commit : .cancel, reduceMotion) {
        case (.commit, false):
            guard state.underlayLaidOut else {
                // A quick flick: the Library under the screen has not had its first layout yet. Slide once it has.
                let waiting = state.generation
                state.pendingCommit = waiting
                Task { @MainActor in
                    try? await Task.sleep(for: Self.layoutWaitCeiling)
                    runPendingCommit(waiting)
                }
                return
            }
            let remaining = 1 - revealed
            withAnimation(.easeOut(duration: 0.12 + 0.18 * remaining)) {
                state.tracker.settle(.commit, containerWidth: containerWidth)
            } completion: { [generation = state.generation] in
                complete(generation)
            }
        case (.commit, true):
            withAnimation(.easeInOut(duration: 0.18)) { state.fade = 0 } completion: { [generation = state.generation] in complete(generation) }
        case (.cancel, false) where state.tracker.offset > 0:
            withAnimation(.spring(duration: 0.3, bounce: 0)) {
                state.tracker.settle(.cancel, containerWidth: containerWidth)
            } completion: { [generation = state.generation] in
                resetImmediately(ifGeneration: generation)
            }
        case (.cancel, _):
            resetImmediately()
        }
    }

    /// Starts the slide a quick flick's commit held back, once, and only for the swipe that asked.
    private func runPendingCommit(_ waiting: Int) {
        guard state.pendingCommit == waiting, waiting == state.generation, state.tracker.phase == .settling else { return }
        state.pendingCommit = nil
        state.underlayLaidOut = true
        finish(.commit)
    }

    /// The screen has left the display: go to Library. The reset and the navigation land in the same update, so the
    /// Library under the screen stays where it is and becomes the Library (#6276).
    private func complete(_ startedIn: Int) {
        guard startedIn == state.generation, state.tracker.phase == .settling else { return }
        guard canCommit() else {
            // A Margin started recording while the screen was moving away: stay where we were.
            withAnimation(.spring(duration: 0.3, bounce: 0)) {
                state.tracker.settle(.cancel, containerWidth: Double(state.width))
                state.fade = 1
            } completion: { [generation = state.generation] in
                resetImmediately(ifGeneration: generation)
            }
            return
        }
        resetImmediately()
        action()
    }

    private func resetImmediately(ifGeneration expected: Int? = nil) {
        if let expected, expected != state.generation { return }
        state.generation += 1
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            state.tracker.reset()
            state.fade = 1
            state.pendingCommit = nil
            state.underlayLaidOut = false
        }
    }
}

/// The Library layer under the screen that `edgeSwipeBack` moves (#106, #6276). While `isPreview` it follows the
/// swipe: shifted a quarter width to the left at first and dimmed, never interactive or read by VoiceOver, and its
/// screens start no fetch or refresh (`isEdgeSwipePreview`). Its own layout never animates while it is a preview, so
/// a first layout that lands inside the slide's animation can't grow the list from a narrow card. When the swipe
/// lands, `isPreview` turns false on the same view, which is then the Library.
private struct EdgeSwipeUnderlayModifier: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let state: EdgeSwipeBackState
    let isPreview: Bool

    func body(content: Content) -> some View {
        let revealed = isPreview ? state.revealed(reduceMotion: reduceMotion) : 1
        let width = isPreview ? state.width : 0
        content
            .environment(\.isEdgeSwipePreview, isPreview)
            .transaction { if isPreview { $0.animation = nil } }
            .onGeometryChange(for: Bool.self) { $0.size.width > 0 } action: { laidOut in
                if isPreview, laidOut, !state.underlayLaidOut { state.underlayLaidOut = true }
            }
            // A layer drawn again later in the same drag has its own first layout to wait for.
            .onDisappear { state.underlayLaidOut = false }
            .offset(x: reduceMotion ? 0 : -width * 0.25 * CGFloat(1 - revealed))
            .overlay {
                if isPreview { Color.black.opacity(0.22 * (1 - revealed)).ignoresSafeArea().allowsHitTesting(false) }
            }
            .allowsHitTesting(!isPreview)
            .accessibilityHidden(isPreview)
            .transition(.identity)
    }
}

/// A pan recognizer for the edge swipe. It receives a touch only if it starts inside the strip, never cancels
/// the touch for the views under it, and only runs alongside a scroll view's pan, so a tap or a drag that the
/// control under the finger wants still reaches it (#2917) and the scrubber keeps its own drags (#84).
private struct EdgePanGesture: UIGestureRecognizerRepresentable {
    enum Event {
        case moved(translation: CGSize)
        case ended(translation: CGSize, velocity: Double)
        case cancelled
    }

    /// DragGesture's old minimum distance: smaller movements are taps and wobble, not the start of a swipe.
    private static let minimumDistance: CGFloat = 18

    let enabled: Bool
    let stripWidth: CGFloat
    let topClearance: CGFloat
    let send: (Event) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator(enabled: enabled, stripWidth: stripWidth, topClearance: topClearance)
    }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let recognizer = UIPanGestureRecognizer()
        recognizer.maximumNumberOfTouches = 1
        recognizer.cancelsTouchesInView = false
        recognizer.delaysTouchesBegan = false
        recognizer.delaysTouchesEnded = false
        recognizer.delegate = context.coordinator
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        recognizer.isEnabled = enabled
        context.coordinator.enabled = enabled
        context.coordinator.stripWidth = stripWidth
        context.coordinator.topClearance = topClearance
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        // Window coordinates (`nil`): the view the recognizer sits on moves with the screen while it follows the finger.
        let point = recognizer.translation(in: nil)
        let translation = CGSize(width: point.x, height: point.y)
        switch recognizer.state {
        case .began, .changed:
            guard hypot(point.x, point.y) >= Self.minimumDistance else { return }
            send(.moved(translation: translation))
        case .ended:
            send(.ended(translation: translation, velocity: Double(recognizer.velocity(in: nil).x)))
        case .cancelled, .failed:
            send(.cancelled)
        default:
            break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var enabled: Bool
        var stripWidth: CGFloat
        var topClearance: CGFloat

        init(enabled: Bool, stripWidth: CGFloat, topClearance: CGFloat) {
            self.enabled = enabled
            self.stripWidth = stripWidth
            self.topClearance = topClearance
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard enabled, let window = gestureRecognizer.view?.window else { return false }
            let point = touch.location(in: nil)
            return point.x >= 0 && point.x < stripWidth && point.y >= window.safeAreaInsets.top + topClearance
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
        ) -> Bool {
            other.view is UIScrollView
        }
    }
}

extension View {
    /// Swipe in from the leading edge to go back to Library. `state` is shared with the Library layer underneath,
    /// which the root view draws with `edgeSwipeUnderlay` while `state.showsUnderlay(reduceMotion:)`.
    func edgeSwipeBack(
        state: EdgeSwipeBackState,
        enabled: Bool,
        canCommit: @escaping () -> Bool,
        action: @escaping () -> Void
    ) -> some View {
        modifier(EdgeSwipeBackModifier(state: state, enabled: enabled, canCommit: canCommit, action: action))
    }

    /// The Library under an edge swipe: a preview that follows `state` while `isPreview`, the Library itself after.
    func edgeSwipeUnderlay(_ state: EdgeSwipeBackState, isPreview: Bool) -> some View {
        modifier(EdgeSwipeUnderlayModifier(state: state, isPreview: isPreview))
    }

    /// Runs `action` when this view appears as the listener's screen: on appear, unless it is a swipe's preview, and
    /// when a preview becomes the screen because the swipe landed (#6276). For the screens of the Library's tabs.
    func onAppearAsScreen(perform action: @escaping () -> Void) -> some View {
        modifier(AppearsAsScreen(action: action))
    }

    /// `task(id:)` that runs only when this view is the listener's screen, never in a swipe's preview, and runs again
    /// when a preview becomes the screen (#106, #6276).
    func taskAsScreen<ID: Equatable>(id: ID, _ action: @escaping @MainActor @Sendable () async -> Void) -> some View {
        modifier(ScreenTask(id: id, action: action))
    }

    /// `task` that runs only when this view is the listener's screen (see `taskAsScreen(id:_:)`).
    func taskAsScreen(_ action: @escaping @MainActor @Sendable () async -> Void) -> some View {
        modifier(ScreenTask(id: 0, action: action))
    }
}

private struct AppearsAsScreen: ViewModifier {
    @Environment(\.isEdgeSwipePreview) private var isEdgeSwipePreview
    let action: () -> Void

    func body(content: Content) -> some View {
        content
            .onAppear { if !isEdgeSwipePreview { action() } }
            .onChange(of: isEdgeSwipePreview) { wasPreview, isPreview in
                if wasPreview, !isPreview { action() }
            }
    }
}

private struct ScreenTask<ID: Equatable>: ViewModifier {
    @Environment(\.isEdgeSwipePreview) private var isEdgeSwipePreview
    let id: ID
    let action: @MainActor @Sendable () async -> Void

    func body(content: Content) -> some View {
        content.task(id: ScreenTaskKey(id: id, isPreview: isEdgeSwipePreview)) {
            guard !isEdgeSwipePreview else { return }
            await action()
        }
    }
}

private struct ScreenTaskKey<ID: Equatable>: Equatable {
    let id: ID
    let isPreview: Bool
}

extension AppNavigationState {
    /// Library as the swipe will land on it: the same tab and scroll position, with no sheet or task over it.
    var edgeSwipePreview: AppNavigationState {
        var preview = self
        preview.addSourceRoute = nil
        preview.taskRoute = nil
        return preview
    }
}

extension EnvironmentValues {
    /// True inside the Library drawn under a swipe (#106), so the preview starts no fetch, refresh or
    /// pasteboard check: a swipe that may not navigate does not act for the listener.
    @Entry var isEdgeSwipePreview = false
}
