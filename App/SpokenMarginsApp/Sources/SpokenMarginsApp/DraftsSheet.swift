import SwiftUI
import SessionKit

/// The views for a document's drafts on the item screen (#5523): the "Draft 2 of 2 ›" line above the title, the Drafts
/// sheet it opens, the row under this draft's Margins that leads to an earlier draft's, the "Same title" question on an
/// asked item, and the list "Make it a draft of…" picks from. The words come from SessionKit's `DraftDetail`.

/// "Draft 2 of 2 ›", above the title. Shown only when the document has more than one draft.
struct DraftLine: View {
    let drafts: DraftDetail
    let open: () -> Void

    var body: some View {
        if drafts.showsDraftLine, let line = drafts.draftLine {
            Button(action: open) {
                HStack(spacing: 6) {
                    Label(line, systemImage: "doc.on.doc")
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .accessibilityHidden(true)
                }
                .font(.body)
                .foregroundStyle(AppColors.evergreen)
                .frame(minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(line)
            .accessibilityHint("Shows all drafts.")
            .accessibilityIdentifier("item.drafts.line")
        }
    }
}

/// Every draft of the document, newest first. Tapping another opens its item screen; "Make it a separate document"
/// takes a draft out of the document without deleting anything.
struct DraftsSheet: View {
    @EnvironmentObject private var model: Gate1AppModel
    @Environment(\.dismiss) private var dismiss
    let drafts: DraftDetail
    let currentItemId: String

    var body: some View {
        NavigationStack {
            List {
                ForEach(drafts.rows) { row in
                    Button {
                        guard row.id != currentItemId else { return }
                        dismiss()
                        model.openItemFromTap(id: row.id)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "doc.text")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(AppColors.evergreen)
                                .frame(width: 36, height: 36)
                                .background(AppColors.softGreen.opacity(0.55), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Draft \(row.number)")
                                    .font(.headline)
                                    .foregroundStyle(AppColors.text)
                                Text(DraftDetail.rowFootnote(row, playbackSpeed: model.speechPlaybackRateMultiplier))
                                    .font(.footnote)
                                    .foregroundStyle(AppColors.secondaryText)
                            }
                            Spacer(minLength: 8)
                            if row.id == currentItemId {
                                Image(systemName: "checkmark.circle")
                                    .foregroundStyle(AppColors.evergreen)
                                    .accessibilityHidden(true)
                            }
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(row.id == currentItemId ? .isSelected : [])
                    .accessibilityIdentifier("drafts.row.\(row.number)")
                    .swipeActions(edge: .trailing) {
                        if row.number > 1 {
                            Button("Make it a separate document", systemImage: "doc.badge.ellipsis") { separate(row) }
                                .tint(AppColors.swipeEvergreen)
                        }
                    }
                    .contextMenu {
                        if row.number > 1 {
                            Button("Make it a separate document", systemImage: "doc.badge.ellipsis") { separate(row) }
                        }
                    }
                    .accessibilityActions {
                        if row.number > 1 {
                            Button("Make it a separate document") { separate(row) }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Drafts")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("drafts.done")
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func separate(_ row: DraftDetail.Row) {
        model.keepDraftSeparate(itemId: row.id)
        dismiss()
    }
}

/// Under this draft's own Margins: one row per earlier draft that has Margins, newest first. "48 Margins on draft 1 ·
/// 7 on passages this draft revised". It opens that draft's Margins.
struct EarlierDraftMarginsRows: View {
    let drafts: DraftDetail
    let open: (DraftDetail.EarlierMargins) -> Void

    var body: some View {
        if !drafts.earlierMargins.isEmpty {
            VStack(spacing: 12) {
                ForEach(drafts.earlierMargins) { earlier in
                    Button { open(earlier) } label: {
                        ExperienceSurface {
                            HStack(alignment: .top, spacing: 12) {
                                Image(systemName: "doc.on.doc")
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(AppColors.evergreen)
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(earlier.title)
                                        .font(.headline)
                                        .foregroundStyle(AppColors.text)
                                        .multilineTextAlignment(.leading)
                                    if let revised = earlier.revisedLine {
                                        Label(revised, systemImage: "pencil")
                                            .font(.subheadline)
                                            .foregroundStyle(AppColors.text)
                                            .multilineTextAlignment(.leading)
                                    }
                                }
                                Spacer(minLength: 8)
                                Image(systemName: "chevron.right")
                                    .foregroundStyle(AppColors.secondaryText)
                                    .accessibilityHidden(true)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(earlier.spoken)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityIdentifier("item.drafts.earlierMargins.\(earlier.number)")
                }
            }
        }
    }
}

/// On an item that shares its title with another document but has mostly new words: which is it? "Add as draft 2"
/// links it; "Keep separate" says it is its own. Either answer removes the panel and the row's "New draft?".
struct DraftQuestionPanel: View {
    @EnvironmentObject private var model: Gate1AppModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let itemId: String
    let question: DraftDetail.Question
    let thisAddedAt: Date?
    let thisTextCharacterCount: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(question.eyebrow) // "Same title", or "Looks like a new draft" for the same words under another name (#6006)
                .font(.footnote.weight(.semibold))
                .textCase(.uppercase)
                .foregroundStyle(AppColors.secondaryText)
                .accessibilityAddTraits(.isHeader)
            ExperienceSurface {
                VStack(alignment: .leading, spacing: 12) {
                    documentRow(title: question.otherTitle, footnote: DraftDetail.rowFootnote(
                        DraftDetail.Row(id: question.otherId, number: 1, addedAt: question.otherAddedAt,
                                        textCharacterCount: question.otherTextCharacterCount, ownMarginCount: question.otherMarginCount)))
                    Divider()
                    documentRow(title: "This one", footnote: [
                        DraftDetail.rowFootnote(DraftDetail.Row(
                            id: itemId, number: 1, addedAt: thisAddedAt, textCharacterCount: thisTextCharacterCount, ownMarginCount: 0)),
                        question.sameWordsLine ?? "mostly new words",
                    ].filter { !$0.isEmpty }.joined(separator: " · "))
                    buttons
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("item.drafts.question")
    }

    @ViewBuilder private var buttons: some View {
        let add = Button {
            model.answerDraftQuestion(itemId: itemId, addAsDraft: true)
        } label: {
            Text("Add as draft \(question.wouldBeNumber)").frame(maxWidth: .infinity, minHeight: 44)
        }
        .filledActionButton()
        .accessibilityIdentifier("item.drafts.question.add")
        let separate = Button {
            model.answerDraftQuestion(itemId: itemId, addAsDraft: false)
        } label: {
            Text("Keep separate").frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.bordered)
        .tint(AppColors.evergreen)
        .accessibilityIdentifier("item.drafts.question.separate")
        if dynamicTypeSize.isAccessibilitySize {
            VStack(spacing: 8) { add; separate }
        } else {
            HStack(spacing: 8) { add; separate }
        }
    }

    private func documentRow(title: String, footnote: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "doc.text")
                .font(.body.weight(.semibold))
                .foregroundStyle(AppColors.evergreen)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline).foregroundStyle(AppColors.text)
                if !footnote.isEmpty {
                    Text(footnote).font(.footnote).foregroundStyle(AppColors.secondaryText)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// "Make it a draft of…": a searchable list of the listener's text documents imported from files, newest drafts only.
struct MakeDraftOfSheet: View {
    @EnvironmentObject private var model: Gate1AppModel
    @Environment(\.dismiss) private var dismiss
    let itemId: String
    @State private var query = ""
    @State private var targets: [LibraryItemRow] = []

    var body: some View {
        NavigationStack {
            List(filtered) { row in
                Button {
                    model.linkDraft(itemId: itemId, to: row.id)
                    dismiss()
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.title).font(.headline).foregroundStyle(AppColors.text)
                        if let label = LibraryRowDetail.draftLabel(draftNumber: row.draftNumber, asked: false) {
                            Text(label).font(.footnote).foregroundStyle(AppColors.secondaryText)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .overlay {
                if filtered.isEmpty {
                    ContentUnavailableView("No other documents", systemImage: "doc.on.doc",
                                           description: Text("Text files you imported show here."))
                }
            }
            .searchable(text: $query)
            .navigationTitle("Make it a draft of…")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
        .task { targets = await model.draftLinkTargets(for: itemId) }
    }

    private var filtered: [LibraryItemRow] {
        let wanted = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !wanted.isEmpty else { return targets }
        return targets.filter { $0.title.localizedStandardContains(wanted) }
    }
}
