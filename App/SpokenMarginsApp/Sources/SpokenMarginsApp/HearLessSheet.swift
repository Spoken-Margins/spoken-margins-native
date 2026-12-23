import SessionKit
import SwiftUI

/// The Hear less sheet (#5875): one control instead of Show less, Not for me, Mute and the rule card. Four results,
/// smallest first: *Not this episode*, *Skip episodes about* (word chips), *Quiet <show>*, *No more <show>*. Every row
/// and every chip is one tap that acts and closes; the top banner names the result with **Undo**. What it offers and
/// its words are SessionKit's (`HearLessChoices`, `HearLessWords`); what each tap writes is `Gate1AppModel+HearLess`.
///
/// It opens from a row through the screen's `ListRowPresenter` (#5615), from the Item screen's menu and from the show
/// screen's Hear less row. A refusal from the rule guard comes back through `onRefusal`, called once the sheet has
/// closed, so the asking screen shows today's alert.
struct HearLessSheet: View {
    let model: Gate1AppModel
    let subject: HearLessSubject
    var artworkURL: URL?
    /// Following's show artwork, for Rules pushed from **See all in Rules**.
    var artwork = FollowingArtworkCache()
    var onRefusal: @MainActor (ListeningRuleScreens.Refusal) -> Void = { _ in }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ObservedObject private var rulesState = ListeningRulesState.shared
    @ObservedObject private var suggestionsState = RuleSuggestionsState.shared
    @ObservedObject private var listsState = FollowListsState.shared
    @State private var isConfirmingNoMore = false
    /// What the sheet's own navigation has pushed: today's New rule form or Rules.
    @State private var path: [HearLessRoute] = []
    @State private var isBusy = false

    var body: some View {
        let choices = model.hearLessChoices(for: subject)
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    header(choices)
                    VStack(spacing: 10) {
                        if choices.offersEpisode { notThisEpisodeRow }
                        skipRow(choices)
                        quietRow(choices)
                        noMoreRow(choices)
                        if case .show = subject { seeAllRow }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 20)
                }
            }
            .background(AppColors.bone)
            .toolbar(.hidden, for: .navigationBar)
            .confirmationDialog(
                FollowingRowActions.unfollowQuestion(showTitle: choices.showTitle),
                isPresented: $isConfirmingNoMore,
                titleVisibility: .visible
            ) {
                Button(HearLessWords.noMoreConfirm, role: .destructive) { noMore() }
                Button(HearLessWords.cancel, role: .cancel) {}
            } message: {
                Text(HearLessWords.noMoreConfirmMessage(collections: choices.collections))
            }
            .navigationDestination(for: HearLessRoute.self) { route in
                switch route {
                case .rules:
                    RulesScreen(model: model, subscriptions: model.feedSubscriptions, artwork: artwork)
                case .newRule:
                    // Today's New rule form, show preset, pushed inside the sheet; saving it closes Hear less.
                    NewRuleSheet(
                        model: model, subscriptions: model.feedSubscriptions, initialScope: .show(choices.member),
                        embedded: true, onSaved: { dismiss() })
                }
            }
        }
        .presentationDetents(dynamicTypeSize.isAccessibilitySize ? [.large] : [.medium, .large])
        .presentationDragIndicator(.visible)
        .accessibilityIdentifier("hearLess.sheet")
    }

    // MARK: Header

    private func header(_ choices: HearLessChoices) -> some View {
        HStack(alignment: .top, spacing: 12) {
            if !dynamicTypeSize.isAccessibilitySize {
                ShowArtworkView(url: artworkURL, title: choices.showTitle, size: 44, cornerRadius: 10)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(HearLessWords.sheetTitle)
                    .font(.system(.title3, design: .serif).weight(.bold))
                    .foregroundStyle(AppColors.text)
                    .accessibilityAddTraits(.isHeader)
                if !dynamicTypeSize.isAccessibilitySize {
                    Text(subject.episodeTitle ?? choices.showTitle)
                        .font(.footnote)
                        .foregroundStyle(AppColors.secondaryText)
                        .lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(AppColors.secondaryText)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(HearLessWords.close)
            .accessibilityIdentifier("hearLess.close")
        }
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .padding(.bottom, 12)
    }

    // MARK: Rows

    private var notThisEpisodeRow: some View {
        HearLessRow(
            title: HearLessWords.notThisEpisode, line: nil, symbol: HearLessWords.notThisEpisodeSymbol,
            style: .plain, isOn: false, identifier: "hearLess.episode"
        ) {
            act { await notThisEpisode() }
        }
    }

    @ViewBuilder
    private func skipRow(_ choices: HearLessChoices) -> some View {
        if choices.words.isEmpty {
            HearLessRow(
                title: HearLessWords.skipAboutWord, line: nil, symbol: HearLessWords.skipAboutSymbol,
                style: .plain, isOn: false, identifier: "hearLess.skipWord", showsChevron: true
            ) {
                path.append(.newRule)
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    HearLessGlyph(symbol: HearLessWords.skipAboutSymbol, style: .plain)
                    Text(HearLessWords.skipAbout)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(AppColors.text)
                        .accessibilityAddTraits(.isHeader)
                }
                HearLessChipFlow(spacing: 8) {
                    ForEach(choices.words) { word in
                        Button {
                            act {
                                if let refusal = await model.hearLessSkip(word, choices: choices) {
                                    onRefusal(refusal)
                                }
                            }
                        } label: {
                            HearLessChip(word: word)
                        }
                        .buttonStyle(.plain)
                        .disabled(isBusy)
                        .accessibilityLabel(HearLessWords.chipLabel(word: word.word, isSkipped: word.isSkipped))
                        .accessibilityValue(word.isSkipped ? HearLessWords.on : "")
                        .accessibilityIdentifier("hearLess.word.\(word.word)")
                    }
                }
                if let line = choices.suggestionLine {
                    Text(line)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(AppColors.ochreText)
                        .accessibilityIdentifier("hearLess.suggestionLine")
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(AppColors.panel, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 14).stroke(AppColors.border) }
            .accessibilityElement(children: .contain)
        }
    }

    private func quietRow(_ choices: HearLessChoices) -> some View {
        HearLessRow(
            title: HearLessWords.quiet(choices.showTitle),
            line: choices.isQuiet ? HearLessWords.quietOnLine : HearLessWords.quietLine,
            symbol: HearLessWords.quietSymbol, style: .plain, isOn: choices.isQuiet, identifier: "hearLess.quiet"
        ) {
            let subscription = subject.subscription
            act {
                await model.hearLessSetQuiet(
                    subscriptionId: subscription.id, quiet: !choices.isQuiet, showTitle: choices.showTitle)
            }
        }
    }

    private func noMoreRow(_ choices: HearLessChoices) -> some View {
        HearLessRow(
            title: HearLessWords.noMore(choices.showTitle), line: HearLessWords.noMoreLine,
            symbol: HearLessWords.noMoreSymbol, style: .danger, isOn: false, identifier: "hearLess.noMore"
        ) {
            if choices.collections.isEmpty { noMore() } else { isConfirmingNoMore = true }
        }
    }

    private var seeAllRow: some View {
        NavigationLink(value: HearLessRoute.rules) {
            HStack {
                Text(HearLessWords.seeAllInRules)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(AppColors.text)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(AppColors.secondaryText)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 44)
            .padding(.horizontal, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("hearLess.seeAll")
    }

    // MARK: Acting

    /// Acts once, then closes. A second tap while the first is writing does nothing.
    private func act(_ work: @escaping @MainActor () async -> Void) {
        guard !isBusy else { return }
        isBusy = true
        dismiss()
        Task { @MainActor in await work() }
    }

    private func notThisEpisode() async {
        switch subject {
        case .entry(let entry, _): model.hearLessNotThisEpisode(entry)
        case .item(let target): await model.hearLessNotThisItem(target)
        case .show: break
        }
    }

    private func noMore() {
        let subscription = model.feedSubscriptions.first { $0.id == subject.subscription.id } ?? subject.subscription
        act { model.hearLessNoMore(subscription) }
    }
}

/// What the sheet pushes: **See all in Rules**, or the New rule form from **Skip episodes about a word…**.
enum HearLessRoute: Hashable {
    case rules
    case newRule
}

/// One result row: a glyph in a soft circle, the title, an optional line, ✓ when on. One button, at least 44 pt; VoiceOver
/// reads the title and its line.
private struct HearLessRow: View {
    enum Style { case plain, danger }
    let title: String
    let line: String?
    let symbol: String
    let style: Style
    let isOn: Bool
    let identifier: String
    var showsChevron = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                HearLessGlyph(symbol: symbol, style: style == .danger ? .danger : .plain)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        if isOn {
                            Image(systemName: "checkmark")
                                .font(.body.weight(.bold))
                                .foregroundStyle(AppColors.evergreen)
                                .accessibilityHidden(true)
                        }
                        Text(title)
                            .font(.body.weight(.semibold))
                            .foregroundStyle(style == .danger ? AppColors.dangerText : AppColors.text)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let line {
                        Text(line)
                            .font(.footnote)
                            .foregroundStyle(AppColors.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if showsChevron {
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(AppColors.secondaryText)
                        .accessibilityHidden(true)
                }
            }
            .padding(12)
            .frame(minHeight: 44)
            .background(AppColors.panel, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 14).stroke(AppColors.border) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([title, line].compactMap { $0 }.joined(separator: ". "))
        .accessibilityValue(isOn ? HearLessWords.on : "")
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier(identifier)
    }
}

/// The row's glyph: soft green, or danger for No more, so *Not this episode*'s minus never reads as the close ✕.
private struct HearLessGlyph: View {
    enum Style { case plain, danger }
    let symbol: String
    let style: Style
    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 32

    var body: some View {
        Image(systemName: symbol)
            .font(.body.weight(.semibold))
            .foregroundStyle(style == .danger ? AppColors.dangerText : AppColors.evergreen)
            .frame(width: size, height: size)
            .background(style == .danger ? AppColors.dangerBackground : AppColors.softGreen, in: Circle())
            .accessibilityHidden(true)
    }
}

/// A word chip: an outline capsule, ✓ when the show already skips it, the ochre dot when the learner suggests it.
private struct HearLessChip: View {
    let word: HearLessWord

    var body: some View {
        HStack(spacing: 6) {
            if word.isSkipped {
                Image(systemName: "checkmark").font(.footnote.weight(.bold)).foregroundStyle(AppColors.evergreen)
                    .accessibilityHidden(true)
            }
            Text(word.word)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppColors.text)
            if word.suggestion != nil {
                Circle().fill(AppColors.ochreText).frame(width: 7, height: 7)
            }
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 44)
        .overlay { Capsule().stroke(word.isSkipped ? AppColors.evergreen : AppColors.border, lineWidth: 1.5) }
        .contentShape(Capsule())
    }
}

/// Lays chips out left to right and wraps them, so three long words at accessibility sizes stay on screen.
private struct HearLessChipFlow: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
            if x > 0, x + size.width > width {
                y += rowHeight + spacing
                x = 0
                rowHeight = 0
            }
            x += size.width + spacing
            widest = max(widest, x - spacing)
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: proposal.width ?? widest, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
            if x > bounds.minX, x + size.width > bounds.maxX {
                y += rowHeight + spacing
                x = bounds.minX
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
