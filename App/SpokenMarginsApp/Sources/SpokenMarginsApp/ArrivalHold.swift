import SessionKit
import SwiftUI

/// One visit to a screen, for `HoldsArrival` (#6512). Only `generation` is observed: a new visit redraws every hold, so
/// what waited shows even on a screen that redraws nothing else (an `Equatable` screen). The ledger and the heights are
/// written while the holds' bodies run, so they are left unobserved, or each write would start another redraw.
@MainActor
@Observable
final class ArrivalVisit {
    private(set) var generation = 0
    @ObservationIgnored private var ledger = ArrivalHoldLedger()
    @ObservationIgnored private var heights: [String: CGFloat] = [:]
    private let now: () -> Date

    /// `now` is the clock; a test passes its own, so the opening window passes without a wait.
    init(now: @escaping () -> Date = Date.init) {
        self.now = now
    }

    func begin() {
        ledger.begin(at: now())
        heights = [:]
        generation += 1
    }

    func end() {
        ledger.end()
        heights = [:]
    }

    func decide(_ key: String, isPresent: Bool, keepsRoomWhenGone: Bool, holdsArrivals: Bool) -> ArrivalHoldLedger.Decision {
        ledger.decide(key, isPresent: isPresent, keepsRoomWhenGone: keepsRoomWhenGone, holdsArrivals: holdsArrivals, at: now())
    }

    func height(_ key: String) -> CGFloat { heights[key] ?? 0 }
    /// The tallest `key` has been this visit: a line that keeps its room never gives any of it back before the visit
    /// ends, so a shorter state (fewer words, a preparing line done) moves nothing under it either.
    func measured(_ key: String, _ height: CGFloat) { heights[key] = max(heights[key] ?? 0, height) }
}

extension EnvironmentValues {
    /// The screen visit the holds under it belong to; nil shows every arrival as it comes, as before #6512.
    @Entry var arrivalVisit: ArrivalVisit? = nil
}

extension View {
    /// Starts a visit when this screen appears and ends it when it goes, for every `HoldsArrival` under it (#6512).
    /// Put it on the screen's root, outside anything that comes and goes.
    func arrivalVisit() -> some View {
        modifier(ArrivalVisitModifier(restartKey: 0))
    }

    /// As `arrivalVisit()`, starting the visit again whenever `restartKey` changes: the item a screen shows, or the end
    /// of an edge swipe's preview (#6276), where the screen runs what the preview skipped.
    func arrivalVisit(restartingOn restartKey: some Hashable) -> some View {
        modifier(ArrivalVisitModifier(restartKey: AnyHashable(restartKey)))
    }
}

private struct ArrivalVisitModifier: ViewModifier {
    let restartKey: AnyHashable
    @State private var visit = ArrivalVisit()

    func body(content: Content) -> some View {
        content
            .environment(\.arrivalVisit, visit)
            .onAppear { visit.begin() }
            .onDisappear { visit.end() }
            .onChange(of: restartKey) { visit.begin() }
    }
}

/// A card or line that arrives on its own at the top of a screen (#6512; the owner, 2026-12-18: "never, ever have a
/// button shift underneath someone's finger"). Present when the screen opens, it shows; arriving while the listener is
/// on the screen, it waits for their next visit (`ArrivalHoldLedger`). With `keepsRoomWhenGone`, a line that leaves on
/// its own leaves its room empty until then, and never gives back room it took this visit. A card the listener
/// dismisses collapses at once.
///
/// Draws nothing at all while hidden, so it adds no gap to the stack around it.
struct HoldsArrival<Content: View>: View {
    @Environment(\.arrivalVisit) private var visit
    let key: String
    let isPresent: Bool
    var keepsRoomWhenGone = false
    /// False: nothing waits, only the room rule applies (`ArrivalHoldLedger.decide`).
    var holdsArrivals = true
    @ViewBuilder let content: () -> Content

    var body: some View {
        // Read, so a new visit redraws this hold and what waited shows.
        let _ = visit?.generation
        switch visit?.decide(key, isPresent: isPresent, keepsRoomWhenGone: keepsRoomWhenGone, holdsArrivals: holdsArrivals)
            ?? (isPresent ? .show : .hide) {
        case .show:
            content()
                .frame(minHeight: keepsRoomWhenGone ? visit?.height(key) : nil, alignment: .top)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                    visit?.measured(key, height)
                }
        case .keepRoom:
            Color.clear
                .frame(height: visit?.height(key) ?? 0)
                .accessibilityHidden(true)
        case .hide:
            EmptyView()
        }
    }
}
