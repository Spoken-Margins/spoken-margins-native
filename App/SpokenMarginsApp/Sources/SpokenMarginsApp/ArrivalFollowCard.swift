import SwiftUI
import SessionKit

/// "Finished", then "Follow <show>?" at the end of the item a friend's file or link opened on a first launch (#4672, rule 5). The
/// decision of when it shows is `FirstLaunchArrival`; this view only draws it. It looks like `SourceFollowSuggestionCard`
/// but has no "Don't suggest": it shows once.
///
/// The card latches once it has appeared, so following (which makes the show no longer followable) turns it into
/// "Following <show>" instead of making it vanish under the listener's finger.
struct ArrivalFollowCard: View {
    @EnvironmentObject private var model: Gate1AppModel
    @State private var candidate: SourceCandidateEvidence?
    @State private var tappedFollow = false
    @State private var dismissed = false
    /// What the card offers; the model's arrival rule when nil. A test's own answer, so it can show the card appears.
    var offer: (@MainActor () async -> SourceCandidateEvidence?)? = nil

    private var isFollowed: Bool {
        tappedFollow && !model.isFollowingSelectedSource && !model.canManuallyFollowSelectedSource
    }

    var body: some View {
        // An always-present, zero-height first row, so the watchers below run while the card is hidden: on a `Group`
        // whose only child was the hidden card they never ran, so the card never came (#6255). It was the "Finished"
        // line until #6512 moved that line into the Now status line and floated this card above the dock, where it
        // arrives from async discovery without moving the page's rows.
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(height: 0).accessibilityHidden(true)
            if let candidate, !dismissed {
                card(for: candidate.displayName)
            }
        }
        // Re-asked when the listener's item changes and when discovery lands, never once the card is up.
        .task(id: "\(model.snapshot.itemId ?? "")|\(model.canManuallyFollowSelectedSource)") {
            // The offer is spent inside `arrivalFollowCandidateToOffer`, with no await after its last check.
            guard candidate == nil else { return }
            let offered = if let offer { await offer() } else { await model.arrivalFollowCandidateToOffer() }
            guard let found = offered else { return }
            candidate = found
        }
        .onChange(of: model.snapshot.itemId) {
            candidate = nil
            tappedFollow = false
            dismissed = false
        }
    }

    private func card(for name: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Follow \(name)?", systemImage: "dot.radiowaves.left.and.right")
                .font(.headline)
                .fixedSize(horizontal: false, vertical: true)
            Text("New episodes show up in Following.")
                .font(.subheadline)
                .foregroundStyle(AppColors.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            if isFollowed {
                // A tick and words, never a colour change alone.
                Label("Following \(name)", systemImage: "checkmark")
                    .font(.body.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("arrival.followCard.following")
            } else {
                // Stacked, not side by side: at the largest text sizes both labels wrap and stay whole.
                Button {
                    tappedFollow = true
                    model.followSelectedSource()
                } label: {
                    Text("Follow \(name)").fixedSize(horizontal: false, vertical: true)
                }
                .buttonStyle(SecondaryButtonStyle())
                .disabled(model.isFollowingSelectedSource)
                .accessibilityIdentifier("arrival.followCard.follow")
                Button {
                    model.declineArrivalFollow()
                    dismissed = true
                } label: {
                    Text("Not now")
                        .foregroundStyle(AppColors.evergreen)
                        .fixedSize(horizontal: false, vertical: true)
                        .minimumTapTarget()
                }
                .accessibilityIdentifier("arrival.followCard.notNow")
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(AppColors.text)
        .background(AppColors.panel)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(AppColors.border, lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(isFollowed ? "Following \(name)" : "Follow \(name)? New episodes show up in Following.")
        .accessibilityIdentifier("arrival.followCard")
    }
}
