import SessionKit
import SwiftUI

/// The cards above Following's rows (#4046): the change card for lists whose address changed (PR 7b), then the strongest
/// rule suggestion (PR 12). At most two, change card first. Following draws this only when `hasCards` says one is due, so
/// an empty row never shows. The words are SessionKit's (`ListChangeCard`, `ListLinkWords`, `RuleSuggestionWords`).
struct FollowingListCards: View {
    let model: Gate1AppModel
    let subscriptions: [FeedSubscription]

    @ObservedObject private var linksState = ListLinksState.shared
    @ObservedObject private var listsState = FollowListsState.shared
    @ObservedObject private var suggestionsState = RuleSuggestionsState.shared
    /// The links already opened in this round of **Review**, so the next one opens after each sheet closes. An object,
    /// so the round goes on when the card itself has gone: the card disappears once the last change is reviewed.
    @State private var round = ReviewRound()
    @State private var isTurningOn = false
    /// The "Changes to <list>" sheet and the refusal alert open from Following, outside its List (#5615): on this card,
    /// a List row, they closed whenever the List re-hosted it, and when the card went away with the last change.
    @Environment(\.listRowPresenter) private var presenter

    /// Whether Following should draw the cards at all.
    @MainActor
    static var hasCards: Bool {
        ListChangeCard.text(links: ListLinksState.shared.links, lists: FollowListsState.shared.lists) != nil
            || !RuleSuggestionsState.shared.suggestions.isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Both arrive on their own (a list's links change, a suggestion is worked out): one that comes while
            // Following shows waits for the next visit, so it never pushes the rows under it (#6512).
            let changeText = ListChangeCard.text(links: linksState.links, lists: listsState.lists)
            HoldsArrival(key: "following.changeCard", isPresent: changeText != nil) {
                if let changeText { changeCard(changeText) }
            }
            HoldsArrival(key: "following.ruleSuggestion", isPresent: !suggestionsState.suggestions.isEmpty) {
                suggestionCard
            }
        }
    }

    @ViewBuilder
    private var suggestionCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let suggestion = suggestionsState.suggestions.first {
                RuleSuggestionCard(suggestion: suggestion, isBusy: isTurningOn) {
                    turnOn(suggestion)
                } notNow: {
                    Task { await model.putOffSuggestion(suggestion) }
                } never: {
                    Task { await model.refuseSuggestion(suggestion) }
                }
            }
        }
    }

    private func changeCard(_ text: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "link")
                .foregroundStyle(AppColors.secondaryText)
                .accessibilityHidden(true)
            Text(text)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppColors.text)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                round.reviewed = []
                Self.reviewNext(round: round, presenter: presenter, model: model, subscriptions: subscriptions)
            } label: {
                Text(ListLinkWords.review).minimumTapTarget()
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("following.listChange.review")
        }
        .padding(12)
        .background(AppColors.panel, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 14).stroke(AppColors.border) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("following.listChange.card")
    }

    /// Opens the next list with a change, in the chips' order, skipping those already opened this round. Static, so the
    /// sheet's `onDismiss` reads nothing of a card that may have gone.
    private static func reviewNext(
        round: ReviewRound, presenter: ListRowPresenter?, model: Gate1AppModel, subscriptions: [FeedSubscription]
    ) {
        let links = ListLinksState.shared.links, lists = FollowListsState.shared.lists
        let next = ListChangeCard.waiting(links: links, lists: lists).first { !round.reviewed.contains($0.id) }
        guard let next, let presenter else { return }
        round.reviewed.insert(next.id)
        presenter.present(id: next.id, onDismiss: {
            reviewNext(round: round, presenter: presenter, model: model, subscriptions: subscriptions)
        }) {
            ListChangesSheet(
                model: model, link: next,
                listName: FollowListsState.shared.lists.first { $0.id == next.listId }?.name ?? next.title,
                subscriptions: subscriptions)
        }
    }

    private func turnOn(_ suggestion: RuleSuggestion) {
        guard !isTurningOn else { return }
        isTurningOn = true
        Task {
            let change = await model.turnOnSuggestion(suggestion)
            var refusal = change?.refusal
            if change?.isFull == true { refusal = ListeningRuleScreens.fullRefusal }
            if let refusal { presenter?.alert(refusal.title, message: refusal.message) }
            isTurningOn = false
        }
    }
}

/// The links opened in one round of Review on Following's change card.
@MainActor
final class ReviewRound {
    var reviewed: Set<String> = []
}

/// One suggested rule (#4046 PR 12), on Following and in the Rules screen's Suggested section: the eyebrow, the question,
/// why it is offered, **Turn on**, **Not now**, and **Don’t suggest this** in the `…` menu.
struct RuleSuggestionCard: View {
    let suggestion: RuleSuggestion
    var isBusy = false
    /// The "Suggestion" eyebrow. The Rules screen hides it (#4050), since its cards sit under the "Suggested" header.
    var showsEyebrow = true
    let turnOn: () -> Void
    let notNow: () -> Void
    let never: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                if showsEyebrow {
                    Text(RuleSuggestionWords.eyebrow)
                        .font(.caption.weight(.semibold))
                        .textCase(.uppercase)
                        .foregroundStyle(AppColors.secondaryText)
                }
                Spacer()
                Menu {
                    Button(RuleSuggestionWords.never, systemImage: "hand.raised", action: never)
                } label: {
                    Image(systemName: "ellipsis").minimumTapTarget()
                }
                .accessibilityLabel("More")
                .accessibilityIdentifier("ruleSuggestion.menu")
            }
            Text(RuleSuggestionWords.title(suggestion))
                .font(.headline)
                .foregroundStyle(AppColors.text)
                .fixedSize(horizontal: false, vertical: true)
            Text(suggestion.reasonLine)
                .font(.subheadline)
                .foregroundStyle(AppColors.secondaryText)
            HStack(spacing: 12) {
                Button(action: turnOn) {
                    Text(RuleSuggestionWords.turnOn).frame(minHeight: 36)
                }
                .filledActionButton()
                .disabled(isBusy)
                .accessibilityIdentifier("ruleSuggestion.turnOn")
                Button(action: notNow) {
                    Text(RuleSuggestionWords.notNow).frame(minHeight: 36)
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("ruleSuggestion.notNow")
            }
        }
        .padding(12)
        .background(AppColors.panel, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 14).stroke(AppColors.border) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ruleSuggestion.card.\(suggestion.key)")
    }
}
