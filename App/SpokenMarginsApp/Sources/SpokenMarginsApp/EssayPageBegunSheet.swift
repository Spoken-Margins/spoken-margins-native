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
            if let words = page?.words {
                Text(words)
                    .font(.body)
                    .foregroundStyle(AppColors.captureText)
                    .lineLimit(5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(AppColors.captureBackground, in: RoundedRectangle(cornerRadius: 8))
            } else {
                Image(systemName: "waveform")
                    .font(.title)
                    .foregroundStyle(AppColors.evergreen)
                    .symbolEffect(.variableColor.iterative)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityLabel("Writing out your words")
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppColors.panel, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(AppColors.border, lineWidth: 0.75))
        .accessibilityElement(children: .combine)
    }

    /// Read again while the words are still being written out.
    private func load() async {
        let paths = FirstRunPathStore()
        guard let store = model.store, let margin = model.firstRunPathHeardMargin(for: .essay) else { return }
        let members = paths.essayItemIds.map { EssayPageMaker.Member(itemID: $0, isAssignment: false) }
        let name = model.libraryCollections.collections.first { $0.id == paths.essayCollectionId }?.name ?? "Your essay"
        while !Task.isCancelled {
            let made = await EssayPageMaker.page(title: name, members: members, store: store)
            let entry = made?.page.sections.first { $0.itemId == margin.itemId }?.entries.first { $0.marginId == margin.id }
            page = Page(name: name, passage: entry?.passage ?? "", words: entry?.words)
            if entry != nil { return }
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
        }
    }

    private func openPage() {
        if let id = FirstRunPathStore().essayCollectionId {
            CollectionLinkRouter.shared.open(.library(id), model: model)
        }
        dismiss()
    }
}
