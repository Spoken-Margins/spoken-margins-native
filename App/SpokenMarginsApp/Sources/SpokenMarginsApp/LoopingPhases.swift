import SwiftUI

/// A small picture that steps through phases on its own, for as long as it is on screen (#5991).
///
/// SwiftUI's `PhaseAnimator` changes its phase inside an animated transaction, so every change that lands in the same
/// update is animated with it, the picture's own position included. On "Before you listen" the sheet settled its layout
/// in the moment the first step started: the paragraph moved straight to its place, while the picture slid there with
/// the step's 0.75 s delay and sat on top of the paragraph's first line for about a second (#5991, seen on three
/// openings in the #5547 desk run).
///
/// Here the phase changes with no animation in the transaction. Each caller animates only what a step changes
/// (opacity, scale, offset) with a scoped `.animation(_:body:)`, which never reaches the layout around it. `animation`
/// gives the animation into a phase and `duration` how long that phase lasts before the next one, delay included, so a
/// caller keeps the timing it had under `PhaseAnimator`, which moved on when each animation finished.
///
/// Callers branch on Reduce Motion before using this: under it they draw the still picture instead.
struct LoopingPhases<Phase: Equatable, Content: View>: View {
    let phases: [Phase]
    let duration: (Phase) -> Duration
    @ViewBuilder let content: (Phase) -> Content

    @State private var index = 0

    init(_ phases: [Phase], duration: @escaping (Phase) -> Duration, @ViewBuilder content: @escaping (Phase) -> Content) {
        precondition(!phases.isEmpty, "LoopingPhases needs at least one phase")
        self.phases = phases
        self.duration = duration
        self.content = content
    }

    var body: some View {
        content(phases[index])
            .task {
                // As PhaseAnimator does: show the first phase, move to the next at once, and move on each time the
                // phase's own animation has run. The task ends when the picture leaves the screen.
                guard phases.count > 1 else { return }
                while !Task.isCancelled {
                    index = (index + 1) % phases.count
                    do {
                        try await Task.sleep(for: duration(phases[index]))
                    } catch {
                        return
                    }
                }
            }
    }
}

extension View {
    /// Animates only what `body` changes, never this view's place in the layout around it (#5991). For a
    /// `LoopingPhases` step, which only runs while Reduce Motion is off.
    func phaseStep<Modified: View>(
        _ animation: Animation,
        @ViewBuilder body: (PlaceholderContentView<Self>) -> Modified
    ) -> some View {
        self.animation(animation, body: body)
    }
}
