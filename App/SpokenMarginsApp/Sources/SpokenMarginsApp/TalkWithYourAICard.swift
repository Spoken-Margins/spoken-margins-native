import SessionKit
import SwiftUI

/// The top of the Rules screen for the AI round trip (#4050): the Talk card, its waiting state and the Talk it over again
/// row. One tinted card, the only one on the screen. The words are in `AIRulesWords`.
struct TalkWithYourAICard: View {
    enum Stage: Equatable {
        case talk
        case waiting
        case again
    }

    let stage: Stage
    var isReading = false
    var refusal: String?
    let send: () -> Void
    let paste: () -> Void

    var body: some View {
        Group {
            switch stage {
            case .talk: talk
            case .waiting: waiting
            case .again: again
            }
        }
        .padding(.vertical, 14)
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppColors.softGreen, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("rules.talk.\(stage)")
    }

    private var talk: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(AIRulesWords.talkTitle)
                .font(.headline)
                .foregroundStyle(AppColors.text)
                .accessibilityAddTraits(.isHeader)
            LoopStrip()
            capsuleButton(AIRulesWords.sendMyListening, systemImage: "arrow.up", action: send)
                .accessibilityIdentifier("rules.talk.send")
        }
    }

    private var waiting: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(AIRulesWords.waitingTitle)
                .font(.headline)
                .foregroundStyle(AppColors.text)
                .accessibilityAddTraits(.isHeader)
            Text(AIRulesWords.waitingSubline)
                .font(.subheadline)
                .foregroundStyle(AppColors.secondaryText)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) { pasteButton; sendAgainButton }
                VStack(alignment: .leading, spacing: 8) { pasteButton; sendAgainButton }
            }
            if let refusal {
                AIRulesRefusal(message: refusal)
            }
        }
    }

    private var pasteButton: some View {
        capsuleButton(isReading ? AIRulesWords.reading : AIRulesWords.pasteReply, systemImage: "doc.on.clipboard",
                      showsProgress: isReading, action: paste)
            .disabled(isReading)
            .accessibilityLabel(isReading ? AIRulesWords.readingSpoken : AIRulesWords.pasteReply)
            .accessibilityIdentifier("rules.talk.paste")
    }

    private var sendAgainButton: some View {
        Button(action: send) {
            Text(AIRulesWords.sendAgain).frame(minHeight: 44)
        }
        .buttonStyle(.borderless)
        .foregroundStyle(AppColors.evergreen)
        .accessibilityIdentifier("rules.talk.sendAgain")
    }

    private var again: some View {
        Button(action: send) {
            HStack(spacing: 12) {
                Image(systemName: "bubble.left.and.text.bubble.right")
                    .font(.footnote)
                    .foregroundStyle(AppColors.text)
                    .frame(width: 30, height: 30)
                    .background(AppColors.panel, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay { RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(AppColors.evergreen, lineWidth: 1.5) }
                    .accessibilityHidden(true)
                Text(AIRulesWords.talkAgain)
                    .font(.headline)
                    .foregroundStyle(AppColors.text)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(AppColors.secondaryText)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("rules.talk.again")
    }

    /// A 40 pt capsule with a panel fill and an evergreen label, so it doesn't compete with a card's filled Turn on.
    private func capsuleButton(_ title: String, systemImage: String, showsProgress: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if showsProgress {
                    ProgressView().accessibilityHidden(true)
                } else {
                    Image(systemName: systemImage).accessibilityHidden(true)
                }
                Text(title).fixedSize(horizontal: false, vertical: true)
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(AppColors.evergreen)
            .padding(.horizontal, 16)
            .frame(minHeight: 40)
            .background(AppColors.panel, in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// The loop strip: your listening, your AI, rules here, three tiles joined by dotted lines. One element for VoiceOver.
private struct LoopStrip: View {
    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            tile(caption: AIRulesWords.stripListening) {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach([18.0, 14, 18, 10], id: \.self) { width in
                        Capsule().fill(AppColors.evergreen).frame(width: width, height: 3)
                    }
                }
            }
            dots
            tile(caption: AIRulesWords.stripAI) {
                Image(systemName: "bubble.left.and.text.bubble.right").foregroundStyle(AppColors.text)
            }
            dots
            tile(caption: AIRulesWords.stripRules, stroked: true) {
                Image(systemName: "line.3.horizontal.decrease").foregroundStyle(AppColors.evergreen)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(AIRulesWords.stripSpoken)
    }

    private var dots: some View {
        Line()
            .stroke(AppColors.border, style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [0.1, 5]))
            .frame(height: 2)
            .frame(maxWidth: .infinity)
            .padding(.top, 19)
    }

    private func tile<Content: View>(caption: String, stroked: Bool = false, @ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 4) {
            content()
                .frame(width: 40, height: 40)
                .background(AppColors.panel, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    if stroked { RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(AppColors.evergreen, lineWidth: 1.5) }
                }
            Text(caption)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(AppColors.secondaryText)
                .fixedSize()
        }
    }

    private struct Line: Shape {
        func path(in rect: CGRect) -> Path {
            var path = Path()
            path.move(to: CGPoint(x: rect.minX + 4, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.maxX - 4, y: rect.midY))
            return path
        }
    }
}

/// A refusal under the AI round trip's buttons: attention, not danger, since nothing was lost (#4050).
struct AIRulesRefusal: View {
    let message: String

    var body: some View {
        Label(message, systemImage: "exclamationmark.triangle")
            .font(.subheadline)
            .foregroundStyle(AppColors.ochreText)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("rules.talk.refusal")
    }
}

/// One rule from the listener's AI (#4050): its sentence, the AI's reason, what it would really change, **Turn on** and
/// **No thanks**. The shell is the suggestion card's, with no menu.
struct AIRuleProposalCard: View {
    let usable: AIRuleProposalCheck.Usable
    let preview: AIRulePreview?
    var isBusy = false
    let turnOn: () -> Void
    let noThanks: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(usable.sentence)
                .font(.headline)
                .foregroundStyle(AppColors.text)
                .fixedSize(horizontal: false, vertical: true)
            if dynamicTypeSize.isAccessibilitySize {
                buttons
                why
                previewLines
            } else {
                why
                previewLines
                buttons
            }
        }
        .padding(12)
        .background(AppColors.panel, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 14).stroke(AppColors.border) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("rules.ai.card.\(usable.id)")
    }

    @ViewBuilder private var why: some View {
        if let why = usable.proposal.draft.why, !why.isEmpty {
            Text(why)
                .font(.subheadline)
                .foregroundStyle(AppColors.secondaryText)
                .lineLimit(2)
        }
    }

    @ViewBuilder private var previewLines: some View {
        if let preview {
            VStack(alignment: .leading, spacing: 2) {
                Rectangle().fill(AppColors.border).frame(height: 0.5).padding(.bottom, 4)
                Label(preview.headline, systemImage: preview.action == .skip ? "eye.slash" : "star")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(AppColors.text)
                ForEach(Array(preview.titleLines.enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .font(.footnote)
                        .foregroundStyle(AppColors.secondaryText)
                        .lineLimit(1)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("rules.ai.preview.\(usable.id)")
        }
    }

    @ViewBuilder private var buttons: some View {
        let stacked = dynamicTypeSize.isAccessibilitySize
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 12))
        layout {
            Button(action: turnOn) {
                Text(AIRulesWords.turnOn).frame(maxWidth: stacked ? .infinity : nil, minHeight: 36)
            }
            .filledActionButton()
            .disabled(isBusy)
            .accessibilityIdentifier("rules.ai.turnOn")
            Button(action: noThanks) {
                Text(AIRulesWords.noThanks).frame(maxWidth: stacked ? .infinity : nil, minHeight: 36)
            }
            .buttonStyle(.bordered)
            .disabled(isBusy)
            .accessibilityIdentifier("rules.ai.noThanks")
        }
    }
}

/// "<n> couldn’t be used", one row per rule with its reason, under the last rule card (#4050).
struct AIRulesLeftOutRows: View {
    let leftOut: [AIRuleProposalCheck.LeftOut]
    @State private var isExpanded = false

    var body: some View {
        DisclosureGroup(AIRulesWords.leftOutTitle(count: leftOut.count), isExpanded: $isExpanded) {
            AIRulesLeftOutList(leftOut: leftOut)
        }
        .font(.subheadline)
        .foregroundStyle(AppColors.text)
        .accessibilityIdentifier("rules.ai.leftOut")
    }
}

private struct AIRulesLeftOutList: View {
    let leftOut: [AIRuleProposalCheck.LeftOut]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(leftOut) { item in
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.text).font(.subheadline).foregroundStyle(AppColors.text)
                    Text(item.reason.message).font(.footnote).foregroundStyle(AppColors.secondaryText)
                }
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.top, 4)
    }
}

/// When no rule in the reply can be used: every rule with its reason, already open, and **Dismiss** (#4050).
struct AIRulesNoneUsableCard: View {
    let leftOut: [AIRuleProposalCheck.LeftOut]
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(AIRulesWords.noneUsableTitle)
                .font(.headline)
                .foregroundStyle(AppColors.text)
            AIRulesLeftOutList(leftOut: leftOut)
            Button(AIRulesWords.dismiss, action: dismiss)
                .buttonStyle(.bordered)
                .accessibilityIdentifier("rules.ai.dismiss")
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppColors.panel, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 14).stroke(AppColors.border) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("rules.ai.noneUsable")
    }
}

/// One of the listener's own Margins the AI thinks is worth sending (#4050), drawn as the app's Margin. A tap opens it,
/// where Share already is. The words come from the phone, never the reply.
struct WorthSendingRow: View {
    let row: MarginRow
    let why: String?
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 2).fill(AppColors.ochre).frame(width: 4)
                VStack(alignment: .leading, spacing: 4) {
                    Text(AIRulesWords.worthSendingPlace(itemTitle: row.itemTitle, place: ListeningReviewFile.place(of: row.interjection)))
                        .font(.footnote)
                        .foregroundStyle(AppColors.secondaryText)
                    Text(words)
                        .font(.callout)
                        .foregroundStyle(AppColors.interjectText)
                        .lineLimit(2)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(AppColors.secondaryText)
                    .accessibilityHidden(true)
            }
            .padding(12)
            .background(AppColors.captureBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(why ?? "")
        .accessibilityIdentifier("rules.ai.worthSending.\(row.interjection.id)")
    }

    private var words: String {
        ListeningReviewFile.marginWords(row.interjection).map { "“\($0)”" } ?? AIRulesWords.spokenMarginNoWords
    }
}
