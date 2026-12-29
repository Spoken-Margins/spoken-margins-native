import SwiftUI
import SessionKit

/// The offer to follow the show of the item a friend's file or link opened on a first launch (#4672, rule 5), once that
/// item has finished. The decision of when it is due is `FirstLaunchArrival`; `ArrivalFollowWatcher` asks for it and
/// `ArrivalFollowCard` draws it, wherever the player puts it (#7112).
@MainActor
final class ArrivalFollowOffer: ObservableObject {
    @Published fileprivate(set) var candidate: SourceCandidateEvidence?
    @Published fileprivate(set) var tappedFollow = false
    @Published fileprivate(set) var dismissed = false

    /// The card is due. It stays so once it has appeared: following makes the show no longer followable, and turns the card
    /// into "Following <show>" instead of making it vanish under the listener's finger.
    var isShowing: Bool { candidate != nil && !dismissed }

    fileprivate func reset() {
        guard candidate != nil || tappedFollow || dismissed else { return }
        candidate = nil
        tappedFollow = false
        dismissed = false
    }
}

/// Asks for the offer. It draws nothing and is mounted on every pane, so an item that changes while Timeline shows puts the
/// last one's offer away: the watchers used to hang on the "Finished" row, and
/// on a `Group` whose only child was the hidden card they never ran, so the card never came (#6255).
struct ArrivalFollowWatcher: View {
    @EnvironmentObject private var model: Gate1AppModel
    let follow: ArrivalFollowOffer
    /// Whether the card's place is free. Asking spends the offer, so it waits until the card can be drawn.
    let placeIsFree: @MainActor () -> Bool
    /// What is offered; the model's arrival rule when nil. A test's own answer, so it can show the card appears.
    var offer: (@MainActor () async -> SourceCandidateEvidence?)? = nil

    private var isFinished: Bool { model.snapshot.phase == .finished }

    var body: some View {
        Color.clear.frame(width: 0, height: 0)
            .accessibilityHidden(true)
            // Re-asked when the listener's item changes and when discovery lands, never once the card is up.
            .task(id: "\(model.snapshot.itemId ?? "")|\(model.canManuallyFollowSelectedSource)|\(isFinished)") {
                guard isFinished, follow.candidate == nil else { return }
                // A card in the way can leave with nothing published, so the wait looks again each second.
                while !placeIsFree() {
                    guard (try? await Task.sleep(for: .seconds(1))) != nil else { return }
                }
                // The offer is spent inside `arrivalFollowCandidateToOffer`, with no await after its last check.
                let offered = if let offer { await offer() } else { await model.arrivalFollowCandidateToOffer() }
                guard let offered else { return }
                follow.candidate = offered
            }
            .onChange(of: model.snapshot.itemId) { follow.reset() }
            // Listening again from the start puts it away, as leaving the finished page did.
            .onChange(of: isFinished) { _, finished in if !finished { follow.reset() } }
    }
}

/// "Follow <show>?", in the look of a friend's card: white on the slot's fill, with Follow in the quiet style Skip has, so
/// Next Margin's pill stays the one accent (#7112). It looks like `SourceFollowSuggestionCard` in words but has no "Don't
/// suggest": it shows once.
struct ArrivalFollowCard: View {
    @EnvironmentObject private var model: Gate1AppModel
    @ObservedObject var follow: ArrivalFollowOffer

    private var isFollowed: Bool {
        follow.tappedFollow && !model.isFollowingSelectedSource && !model.canManuallyFollowSelectedSource
    }

    var body: some View {
        if let candidate = follow.candidate, !follow.dismissed {
            card(for: candidate.displayName).guardedOnArrival()
        }
    }

    private func card(for name: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Follow \(name)?", systemImage: "dot.radiowaves.left.and.right")
                .font(.headline)
                .fixedSize(horizontal: false, vertical: true)
            Text("New episodes show up in Following.")
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.85))
                .fixedSize(horizontal: false, vertical: true)
            if isFollowed {
                // A tick and words, never a colour change alone.
                HStack(spacing: 8) {
                    Label("Following \(name)", systemImage: "checkmark")
                        .font(.body.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .accessibilityIdentifier("arrival.followCard.following")
                    // It lies over the page now, so it can be put away (#7112).
                    Button { follow.dismissed = true } label: {
                        Image(systemName: "xmark").font(.footnote.weight(.semibold)).frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Close")
                    .accessibilityIdentifier("arrival.followCard.close")
                }
            } else {
                // One row where both titles fit on one line, else stacked, where they may wrap and stay whole.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { followButton(name).lineLimit(1); notNowButton.lineLimit(1) }
                    VStack(alignment: .leading, spacing: 8) { followButton(name); notNowButton }
                }
            }
        }
        .foregroundStyle(.white)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 16))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(isFollowed ? "Following \(name)" : "Follow \(name)? New episodes show up in Following.")
        .accessibilityIdentifier("arrival.followCard")
        .cardOverPage()
    }

    private func followButton(_ name: String) -> some View {
        Button {
            follow.tappedFollow = true
            model.followSelectedSource()
        } label: {
            Text("Follow \(name)").fixedSize(horizontal: false, vertical: true)
        }
        .buttonStyle(ListeningSecondaryButtonStyle())
        .disabled(model.isFollowingSelectedSource)
        .accessibilityIdentifier("arrival.followCard.follow")
    }

    private var notNowButton: some View {
        Button {
            model.declineArrivalFollow()
            follow.dismissed = true
        } label: {
            Text("Not now")
                .fixedSize(horizontal: false, vertical: true)
                .minimumTapTarget()
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white.opacity(0.85))
        .accessibilityIdentifier("arrival.followCard.notNow")
    }
}
