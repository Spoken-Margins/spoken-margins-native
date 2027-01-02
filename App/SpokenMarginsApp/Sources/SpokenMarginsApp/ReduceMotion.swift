import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// `withAnimation` that does nothing but run the body while Reduce Motion is on (#1928). The Timeline
/// follows playback with a scroll on every entry change, so an animated scroll there repeats all session.
func withMotion<Result>(_ animation: Animation? = .default, _ body: () throws -> Result) rethrows -> Result {
    #if canImport(UIKit)
    if UIAccessibility.isReduceMotionEnabled { return try body() }
    #endif
    return try withAnimation(animation, body)
}

/// `withMotion` with a completion, which runs at once while Reduce Motion is on.
func withMotion(_ animation: Animation?, _ body: () -> Void, completion: @escaping () -> Void) {
    #if canImport(UIKit)
    if UIAccessibility.isReduceMotionEnabled {
        body()
        completion()
        return
    }
    #endif
    withAnimation(animation, body, completion: completion)
}

private struct MotionAnimation<Value: Equatable>: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let animation: Animation?
    let value: Value

    func body(content: Content) -> some View {
        content.animation(reduceMotion ? nil : animation, value: value)
    }
}

private struct ReduceMotionTransition: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let transition: AnyTransition

    func body(content: Content) -> some View {
        content.transition(reduceMotion ? .opacity : transition)
    }
}

private struct NumericTextTransition: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.contentTransition(reduceMotion ? .identity : .numericText())
    }
}

/// Rises 8 pt and fades in once, the first time it appears, after `delay` (#4050). Still under Reduce Motion.
private struct RiseIn: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let delay: Double
    @State private var risen = false

    func body(content: Content) -> some View {
        let shows = risen || reduceMotion
        content
            .opacity(shows ? 1 : 0)
            .offset(y: shows ? 0 : 8)
            .onAppear {
                guard !risen, !reduceMotion else { return }
                withAnimation(.timingCurve(0.2, 0.8, 0.2, 1, duration: 0.45).delay(delay)) { risen = true }
            }
    }
}

extension View {
    /// Rises into place once when it first appears, `delay` seconds late; a list staggers its rows by their index.
    func riseIn(delay: Double = 0) -> some View {
        modifier(RiseIn(delay: delay))
    }

    /// `.animation(_:value:)` that is off under Reduce Motion.
    func motionAnimation<Value: Equatable>(_ animation: Animation?, value: Value) -> some View {
        modifier(MotionAnimation(animation: animation, value: value))
    }

    /// A transition that becomes a plain fade under Reduce Motion, so a screen doesn't slide in.
    func motionTransition(_ transition: AnyTransition) -> some View {
        modifier(ReduceMotionTransition(transition: transition))
    }

    /// `.contentTransition(.numericText())` that is off under Reduce Motion.
    func numericTextTransition() -> some View {
        modifier(NumericTextTransition())
    }
}

extension AnyTransition {
    /// A row joining the end of a held list (#7114): it fades in and nothing slides. It goes without a fade.
    static var rowJoining: AnyTransition {
        .asymmetric(insertion: .opacity.animation(.easeIn(duration: 0.2)), removal: .identity)
    }
}
