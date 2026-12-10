import SessionKit
import SessionKitFeeds
import SwiftUI

/// Skipped (#4342): the papers whose Margins aren't going to Zotero, one section per reason, and the notes left as they
/// are. Rows act where they can: "Open ↗" opens a paper's page to save it to Zotero, and "Add DOI" keeps a typed DOI in
/// the sent-ledger only, never in the Library. Rows and words come from `ZoteroSyncReport.skipped`.
struct ZoteroSkippedScreen: View {
    @ObservedObject var sync: ZoteroNoteSync

    @State private var addingDOIFor: ZoteroSkippedRow?
    @State private var typedDOI = ""
    @State private var doiRefused = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.openURL) private var openURL

    var body: some View {
        let skipped = sync.snapshot.skipped
        Group {
            if skipped.isEmpty {
                ContentUnavailableView("Nothing skipped", systemImage: "checkmark.circle")
            } else {
                List {
                    rowsSection("Not in My Library", rows: skipped.notInMyLibrary, footer: nil)
                    rowsSection("More than one entry", rows: skipped.severalEntries,
                                footer: "Merge the duplicates in Zotero, and its Margins follow.")
                    rowsSection("No DOI found", rows: skipped.noDOI, footer: nil)
                    rowsSection("Refused by Zotero", rows: skipped.refused,
                                footer: "Zotero wouldn\u{2019}t take notes on this entry three times. The app tries again in a day.")
                    if skipped.editedInZotero > 0 || skipped.onDeletedMargins > 0 {
                        Section("Left as they are in Zotero") {
                            if skipped.editedInZotero > 0 {
                                noteRow(
                                    title: skipped.editedInZotero == 1 ? "1 note you edited in Zotero" : "\(skipped.editedInZotero) notes you edited in Zotero",
                                    caption: "Your newer words for it weren\u{2019}t sent.")
                            }
                            if skipped.onDeletedMargins > 0 {
                                noteRow(
                                    title: skipped.onDeletedMargins == 1 ? "1 note on a deleted Margin" : "\(skipped.onDeletedMargins) notes on deleted Margins",
                                    caption: "Delete them in Zotero if you want them gone.")
                            }
                        }
                    }
                }
                .scrollContentBackground(.hidden)
            }
        }
        .background(AppColors.bone)
        .accessibilityElement(children: .contain)
        .navigationTitle("Skipped")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("zotero.skipped.screen")
        // `presenting:` hands each button the row the alert opened for: SwiftUI may clear `addingDOIFor` through the
        // binding's setter before it runs the button's action.
        .alert("Add DOI", isPresented: Binding(
            get: { addingDOIFor != nil },
            set: { shown in if !shown { addingDOIFor = nil } }
        ), presenting: addingDOIFor) { row in
            TextField("10.1234/…", text: $typedDOI)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityLabel("DOI")
            Button("Cancel", role: .cancel) { closeAlert() }
            Button("Add") { addDOI(for: row) }
        } message: { _ in
            if doiRefused { Text("That isn\u{2019}t a DOI.") }
        }
    }

    @ViewBuilder
    private func rowsSection(_ title: String, rows: [ZoteroSkippedRow], footer: String?) -> some View {
        if !rows.isEmpty {
            Section {
                ForEach(rows) { row in paperRow(row) }
            } header: {
                Text(title)
            } footer: {
                if let footer { Text(footer) }
            }
        }
    }

    private func paperRow(_ row: ZoteroSkippedRow) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(row.title).foregroundStyle(AppColors.text)
                Text(row.caption)
                    .font(.footnote)
                    .foregroundStyle(AppColors.secondaryText)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            switch row.action {
            case .open(let url)?:
                Button {
                    openURL(url)
                } label: {
                    HStack(spacing: 3) {
                        Text("Open")
                        Image(systemName: "arrow.up.right").font(.footnote.weight(.semibold))
                    }
                }
                .buttonStyle(.borderless)
                .foregroundStyle(AppColors.evergreen)
                .accessibilityLabel("Open \(row.title)")
                .accessibilityHint("Opens the paper\u{2019}s page to save it to Zotero.")
                .accessibilityIdentifier("zotero.skipped.open")
            case .addDOI?:
                Button("Add DOI") {
                    typedDOI = ""
                    doiRefused = false
                    addingDOIFor = row
                }
                .buttonStyle(.borderless)
                .foregroundStyle(AppColors.evergreen)
                .accessibilityIdentifier("zotero.skipped.addDOI")
            case nil:
                EmptyView()
            }
        }
    }

    private func noteRow(title: String, caption: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).foregroundStyle(AppColors.text)
            Text(caption).font(.footnote).foregroundStyle(AppColors.secondaryText)
        }
        .accessibilityElement(children: .combine)
    }

    private func closeAlert() {
        addingDOIFor = nil
        typedDOI = ""
        doiRefused = false
    }

    /// A value `normalizedDOI` rejects keeps the alert open with "That isn't a DOI."; a DOI is kept in the ledger and
    /// the paper is searched at once.
    private func addDOI(for row: ZoteroSkippedRow) {
        let typed = typedDOI
        guard ZoteroPaperReader.normalizedDOI(typed) != nil else {
            doiRefused = true
            // The alert closes on any button; show it again, with its message, for the same paper.
            addingDOIFor = nil
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(350))
                addingDOIFor = row
            }
            return
        }
        closeAlert()
        Task { _ = await sync.addDOI(typed, itemId: row.itemId) }
    }
}
