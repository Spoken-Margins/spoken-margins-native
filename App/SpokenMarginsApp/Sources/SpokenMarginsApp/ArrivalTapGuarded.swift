import SessionKit
import SwiftUI

/// The guard's clock, kept by the view that draws the card and told of the listener's own presses before they act, so the
/// change a press brings about is never taken for one that came by itself.
@MainActor
final class ArrivalTapClock {
    fileprivate(set) var tapGuard = ArrivalTapGuard()
    fileprivate static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    func listenerPressed() { tapGuard.listenerPressed(at: Self.now) }
}

/// `ArrivalTapGuard` on a card (#7112): for its first half second touches go to what it covers, and when its buttons change
/// in place they are taken and ignored. Touches only: an accessibility action goes to the button itself.
private struct ArrivalGuarded<Key: Equatable>: ViewModifier {
    let key: Key
    let clock: ArrivalTapClock
    @State private var treatment = ArrivalTapGuard.Treatment.passesThrough
    /// Bumped by each arrival, so a second one restarts the wait.
    @State private var arrivals = 0

    func body(content: Content) -> some View {
        content
            .allowsHitTesting(treatment != .passesThrough)
            .overlay {
                if treatment == .swallows {
                    Color.clear.contentShape(Rectangle()).onTapGesture {}.accessibilityHidden(true)
                }
            }
            .onAppear {
                clock.tapGuard.appeared(at: ArrivalTapClock.now)
                settle()
            }
            .onChange(of: key) { _, _ in
                clock.tapGuard.changed(at: ArrivalTapClock.now)
                settle()
            }
            .task(id: arrivals) {
                while treatment != .live {
                    try? await Task.sleep(for: .seconds(max(clock.tapGuard.remaining(at: ArrivalTapClock.now), 0.01)))
                    guard !Task.isCancelled else { return }
                    treatment = clock.tapGuard.treatment(at: ArrivalTapClock.now)
                }
            }
    }

    private func settle() {
        treatment = clock.tapGuard.treatment(at: ArrivalTapClock.now)
        arrivals += 1
    }
}

/// The same for a card that only ever appears whole: its own clock, no changes in place.
private struct GuardedOnArrival: ViewModifier {
    @State private var clock = ArrivalTapClock()

    func body(content: Content) -> some View {
        content.modifier(ArrivalGuarded(key: 0, clock: clock))
    }
}

extension View {
    func arrivalGuarded<Key: Equatable>(key: Key, clock: ArrivalTapClock) -> some View {
        modifier(ArrivalGuarded(key: key, clock: clock))
    }

    /// Takes no touches for its first half second on screen.
    func guardedOnArrival() -> some View { modifier(GuardedOnArrival()) }
}

/// What makes a card over the page opaque: itself and 8 pt round it with a soft edge, never a bar across the pane.
struct SoftCardBacking: View {
    var cornerRadius: CGFloat = 16

    var body: some View {
        ZStack {
            // Inset outwards, not padded: the backing's own frame stays the card's.
            RoundedRectangle(cornerRadius: cornerRadius)
                .inset(by: -6)
                .fill(AppColors.listeningBackground)
                .blur(radius: 3)
            RoundedRectangle(cornerRadius: cornerRadius).fill(AppColors.listeningBackground)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A card over the page fades in with an 8 pt rise; under Reduce Motion it is there at once.
struct RisesIn: ViewModifier {
    var applies = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var risen = false

    func body(content: Content) -> some View {
        content
            .opacity(risen || !applies ? 1 : 0)
            .offset(y: risen || !applies || reduceMotion ? 0 : 8)
            .onAppear { withMotion(.easeOut(duration: 0.25)) { risen = true } }
    }
}

extension View {
    /// The place and backing of a card over the player's page, whether in the friend's card's room or floating above Next
    /// Margin's place: 22 pt sides, at most 620 wide, 4 pt above and 8 below, opaque only under and just round itself, its
    /// type no larger than xxxLarge (#7112).
    func cardOverPage(cornerRadius: CGFloat = 16) -> some View {
        background { SoftCardBacking(cornerRadius: cornerRadius) }
            .padding(.horizontal, 22)
            .padding(.top, CGFloat(NowCardRoom.gapAbove))
            .padding(.bottom, CGFloat(NowCardRoom.gapAbovePill))
            .frame(maxWidth: 620)
            .frame(maxWidth: .infinity)
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }
}
