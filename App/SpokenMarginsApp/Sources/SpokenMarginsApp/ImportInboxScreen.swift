import SwiftUI
import SessionKit

/// The Settings row for the Import Inbox: one line that says what is waiting, and a page behind it (#4781).
///
/// The Inbox used to be a group inside Settings that opened itself on every visit while it held a failure, so the
/// listener scrolled past it to reach Share Diagnostics. The row shows the count instead, and opening it is a tap.
struct ImportInboxRow: View {
    let summary: ImportInboxSummary
    /// The reason most failed shares give, shown under the row so it says why without a tap (#5609).
    var reason: String?

    var body: some View {
        NavigationLink(value: SettingsPage.importInbox) {
            VStack(alignment: .leading, spacing: 2) {
                LabeledContent {
                    if let text = summary.trailingText {
                        HStack(spacing: 4) {
                            if let symbol = summary.symbolName {
                                Image(systemName: symbol).accessibilityHidden(true)
                            }
                            Text(text)
                        }
                        // Amber, never red or green alone, and always with its icon and words.
                        .foregroundStyle(AppColors.warningText)
                    }
                } label: {
                    Label("Import Inbox", systemImage: "tray")
                }
                if summary.needsAttention, let reason {
                    Text(reason)
                        .font(.footnote)
                        .lineLimit(2)
                        .foregroundStyle(AppColors.secondaryText)
                }
            }
        }
        .accessibilityValue(summary.accessibilityValue + (summary.needsAttention ? reason.map { ". \($0)" } ?? "" : ""))
        .accessibilityIdentifier("settings.importInbox.link")
    }
}

/// Failed shares, each with Retry and Delete, and the links waiting for a connection (#4781).
///
/// It reads through its own feed and is shown `.equatable()`, like Settings (#4028, #4066): a playback tick doesn't
/// redraw it. It calls no refresh of its own; Settings' `onAppear` refresh, Delete and the import drain keep it current.
struct ImportInboxScreen: View, Equatable {
    let model: Gate1AppModel
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @StateObject private var feed: ScreenInputsFeed<Inputs>
    @State private var pendingDeletion: ImportInboxEntry?
    /// Entries whose retry is queued. Their Retry waits while the import runs, so a second tap can't hit a payload
    /// already being imported. Cleared whenever the list changes: a retry that fails again comes back with Retry on.
    @State private var retryingIDs: Set<String> = []

    init(model: Gate1AppModel) {
        self.model = model
        _feed = StateObject(wrappedValue: ScreenInputsFeed(model: model, read: Inputs.init))
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.model === rhs.model
    }

    struct Inputs: Equatable {
        var entries: [ImportInboxEntry]
        var waitingCount: Int

        @MainActor init(_ model: Gate1AppModel) {
            entries = model.importInbox
            waitingCount = model.sourceLinksWaitingForNetwork
        }
    }

    /// The way out for a site that can't be opened over https (#6533): the Add sheet's own button and hint.
    @ViewBuilder
    private func openInSafari(_ entry: ImportInboxEntry) -> some View {
        Button {
            if let url = model.openingInSafari(entry) { openURL(url) }
        } label: {
            // At the largest text the symbol goes above, so the words get the whole row and no word breaks.
            let stacks = dynamicTypeSize.isAccessibilitySize
            let layout = stacks ? AnyLayout(VStackLayout(spacing: 4)) : AnyLayout(HStackLayout(spacing: 6))
            layout {
                Image(systemName: "safari")
                Text("Open in Safari")
                    .multilineTextAlignment(.center)
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: stacks ? .infinity : nil, minHeight: 44)
        }
        .buttonStyle(.bordered)
        .tint(AppColors.evergreen)
        .accessibilityLabel("Open in Safari, \(entry.title)")
        .accessibilityIdentifier("importInbox.openInSafari.\(entry.id)")
        Text(OpenInSafariOffer.shareBackHint)
            .font(.caption)
            .foregroundStyle(AppColors.secondaryText)
    }

    var body: some View {
        let inputs = feed.inputs
        Form {
            if inputs.waitingCount > 0 {
                Section {
                    PendingLinksWaitingLine(count: inputs.waitingCount)
                } footer: {
                    Text("They import on their own once the connection works again.")
                }
            }
            if !inputs.entries.isEmpty {
                Section("Failed shares") {
                    ForEach(inputs.entries) { entry in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(entry.title)
                                .font(.headline)
                            // A share with no readable source has no line at all, not an empty one (#6461).
                            if !entry.source.isEmpty {
                                Text(entry.source)
                                    .font(.caption)
                                    .foregroundStyle(AppColors.secondaryText)
                                    // All of it at the largest sizes, where two lines hold only the host.
                                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                            }
                            FailureMessageLabel(entry.reason)
                                .font(.caption)
                            if entry.safariAddress != nil {
                                openInSafari(entry)
                            }
                            let buttons = dynamicTypeSize.isAccessibilitySize
                                ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout(spacing: 16))
                            buttons {
                                Button {
                                    if model.retryImportInboxEntry(entry) { retryingIDs.insert(entry.id) }
                                } label: {
                                    Text("Retry").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                                }
                                .buttonStyle(.borderless)
                                .disabled(retryingIDs.contains(entry.id))
                                .accessibilityIdentifier("importInbox.retry.\(entry.id)")
                                Button(role: .destructive) {
                                    pendingDeletion = entry
                                } label: {
                                    Text("Delete").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                                }
                                .buttonStyle(.borderless)
                                .accessibilityIdentifier("importInbox.delete.\(entry.id)")
                            }
                            .font(.subheadline)
                        }
                    }
                }
            }
            if inputs.entries.isEmpty && inputs.waitingCount == 0 {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("No failed shares.")
                            .foregroundStyle(AppColors.secondaryText)
                        Text("Links and articles you share to Spoken Margins that can't be added show up here, so you can retry or delete them.")
                            .font(.footnote)
                            .foregroundStyle(AppColors.secondaryText)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .accessibilityIdentifier("importInbox.screen")
        .scrollContentBackground(.hidden)
        .background(AppColors.bone)
        .tint(AppColors.evergreen)
        .navigationTitle("Import Inbox")
        .navigationBarTitleDisplayMode(.inline)
        .onCompatibleChange(of: inputs.entries) { _ in retryingIDs.removeAll() }
        .confirmationDialog(
            "Delete this?",
            isPresented: Binding(
                get: { pendingDeletion != nil },
                set: { if !$0 { pendingDeletion = nil } }
            ),
            presenting: pendingDeletion
        ) { entry in
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) {
                model.deleteImportInboxEntry(entry)
                pendingDeletion = nil
            }
            .accessibilityIdentifier("importInbox.delete.confirm")
        } message: { entry in
            Text("\(entry.title) will be removed. You would have to share it again to add it.")
        }
    }
}
