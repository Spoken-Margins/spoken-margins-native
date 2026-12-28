import SwiftUI
import SessionKit

/// "Your page has begun" (#6008): the essay path's ending, after the first Margin on a kept item. It reads the words
/// from `EssayPage` itself, so it can't promise something the Word file won't hold.
struct EssayPageBegunSheet: View {
    let model: Gate1AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var page: Page?

    private struct Page: Equatable {
        var name: String
        var passage: String
        /// Nil while the words are not written out yet.
        var words: String?
        /// No words and none coming: "Hear this Margin" stands in for them.
        var hear: String?
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Your page has begun")
                        .font(.system(.title2, design: .serif).weight(.bold))
                        .foregroundStyle(AppColors.text)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 8)
                    Button { dismiss() } label: { TapTargetIcon(systemName: "xmark") }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Close")
                        .accessibilityIdentifier("essayBegun.close")
                }
                paper
                Button("Open your page", action: openPage)
                    .buttonStyle(PrimaryButtonStyle())
                    .accessibilityIdentifier("essayBegun.open")
            }
            .padding(20)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(AppColors.bone.ignoresSafeArea())
        .presentationDetents(dynamicTypeSize.isAccessibilitySize ? [.large] : [.fraction(0.5), .large])
        .presentationDragIndicator(.visible)
        .accessibilityIdentifier("essayBegun.sheet")
        .task { await load() }
    }

    /// Read as one, unless it holds the button.
    private var paperGrouping: AccessibilityChildBehavior {
        page?.hear == nil ? AccessibilityChildBehavior.combine : AccessibilityChildBehavior.contain
    }

    private var paper: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(page?.name ?? " ")
                .font(.headline)
                .foregroundStyle(AppColors.text)
            if let passage = page?.passage, !passage.isEmpty {
                HStack(spacing: 8) {
                    Rectangle().fill(AppColors.ochre).frame(width: 2)
                    Text(passage).font(.subheadline).foregroundStyle(AppColors.secondaryText).lineLimit(3)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            wordsPart
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppColors.panel, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(AppColors.border, lineWidth: 0.75))
        .accessibilityElement(children: paperGrouping)
    }

    /// The words, "Hear this Margin" when none are coming, or the wave while they are written out.
    @ViewBuilder private var wordsPart: some View {
        if let words = page?.words {
            Text(words)
                .font(.body)
                .foregroundStyle(AppColors.interjectText)
                .lineLimit(5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(AppColors.captureBackground, in: RoundedRectangle(cornerRadius: 8))
        } else if let hear = page?.hear {
            Button(action: hearMargin) {
                Label(hear, systemImage: "play.fill")
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
                .font(.body.weight(.semibold))
                .foregroundStyle(AppColors.evergreen)
                .accessibilityIdentifier("essayBegun.hear")
        } else {
            Image(systemName: "waveform")
                .font(.title)
                .foregroundStyle(AppColors.evergreen)
                .symbolEffect(.variableColor.iterative)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityLabel("Writing out your words")
        }
    }

    /// Read again while the words are still being written out.
    private func load() async {
        let paths = FirstRunPathStore()
        guard let store = model.store, let margin = model.firstRunPathHeardMargin(for: .essay) else { return }
        let name = model.libraryCollections.collections.first { $0.id == paths.essayCollectionId }?.name ?? "Your essay"
        while !Task.isCancelled {
            let made = await EssayPageMaker.quote(itemID: margin.itemId, marginID: margin.id, store: store)
            let waiting = made?.words == nil && made?.transcriptionPending == true
            let hear = made?.words == nil && !waiting ? EssayPage.hearLabel(mediaTimeMs: margin.anchor.mediaTimeMs) : nil
            page = Page(name: name, passage: made?.passage ?? "", words: made?.words, hear: hear)
            if !waiting { return }
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
        }
    }

    private func hearMargin() {
        guard let margin = model.firstRunPathHeardMargin(for: .essay),
              let row = model.marginRows.first(where: { $0.interjection.sessionScopedId == margin.sessionScopedId })
        else { return }
        dismiss()
        MarginMomentTap.start(row, model: model, playingTheMarginNow: true)
    }

    private func openPage() {
        if let id = FirstRunPathStore().essayCollectionId {
            CollectionLinkRouter.shared.open(.library(id), model: model)
            model.openHome() // the sheet can come up over the player, which would stay on top of the page
        }
        dismiss()
    }
}
