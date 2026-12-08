import SwiftUI

/// The Watch's copy of the app's Reduce Motion helper (#3725, #5621): the Watch target doesn't compile
/// `ReduceMotion.swift`, so its animations go through this instead of a bare `.animation(`.
private struct WatchMotionAnimation<Value: Equatable>: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let animation: Animation?
    let value: Value

    func body(content: Content) -> some View {
        content.animation(reduceMotion ? nil : animation, value: value)
    }
}

extension View {
    /// `.animation(_:value:)` that is off under Reduce Motion.
    func motionAnimation<Value: Equatable>(_ animation: Animation?, value: Value) -> some View {
        modifier(WatchMotionAnimation(animation: animation, value: value))
    }
}
