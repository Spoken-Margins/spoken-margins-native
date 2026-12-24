import SessionKit
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// The item whose sent links the "Links you sent" sheet lists (#6274).
struct SentLinksTarget: Identifiable, Equatable {
    let itemID: String
    let itemTitle: String
    var id: String { itemID }
}

/// "Links you sent" (#6274): one row per live link the listener sent for one item, newest first, each with Withdraw
/// when this phone holds its manage secret. It opens from the "Link sent …" line under the item's heading on the
/// Margins tab. Words and states are SessionKit's (`SentLinksSheetRow`); asking the server is `SentLinkStatus.withdraw`.
///
/// The rows are the records as they were when the sheet opened, so a withdrawn row stays in place, reading
/// "Withdrawn · no longer opens", and no row reorders, leaves or appears while the sheet is open. The withdrawal runs on
/// its own task, so closing the sheet mid-request never cancels it.
struct SentLinksSheet: View {
    let target: SentLinksTarget

    @ObservedObject private var sentLinks = SentLinkStatus.shared
    @AppStorage(ShareLinkOpenedPolicy.defaultsKey) private var showsOpenedReceipts = true
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.dismiss) private var dismiss
    /// The item's records when the sheet opened; nil until the file is read.
    @State private var shown: [SentShareLink]?
    @State private var confirming: SentLinksSheetRow?
    /// The rows that had a Withdraw button when the sheet opened. Their button's room and their detail lines' room stay
    /// while the sheet is open, so no row changes height and no button moves when an answer arrives (#6478).
    @State private var hadWithdraw: Set<String> = []

    private var rows: [SentLinksSheetRow] {
        SentLinksSheetRow.rows(records: shown ?? [], itemID: target.itemID, withdrawable: sentLinks.withdrawableIDs,
                               steps: sentLinks.withdrawSteps, receiptsOn: showsOpenedReceipts, now: Date())
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(rows) { row in
                        rowView(row)
                    }
                } header: {
                    header
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(AppColors.bone)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("sentLinks.done")
                }
            }
            // An alert, not a confirmation dialog: on iOS 26 a confirmation dialog in this sheet shows as a popover with
            // no Cancel button (Test Desk, e240ceb), and a step that deletes for good keeps a Cancel in sight.
            .alert(
                "Withdraw this link?",
                isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
                presenting: confirming
            ) { row in
                Button("Withdraw link", role: .destructive) { withdraw(row) }
                    .accessibilityIdentifier("sentLinks.confirmWithdraw")
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                // Says the content goes for good before the sender confirms (Cole's ruling 2026-12-22: deleted at once).
                Text(SentLinksSheetRow.confirmMessage)
            }
        }
        .task {
            await sentLinks.load()
            if shown == nil {
                let mine = sentLinks.records.filter { $0.itemID == target.itemID }
                hadWithdraw = Set(mine.map(\.id)).intersection(sentLinks.withdrawableIDs)
                shown = mine
            }
        }
        .onDisappear { sentLinks.clearFinishedWithdrawSteps() }
        .presentationDetents(dynamicTypeSize.isAccessibilitySize ? [.large] : [.medium, .large])
        .presentationDragIndicator(.visible)
        .accessibilityIdentifier("sentLinks.sheet")
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Links you sent")
                .font(.system(.title3, design: .serif).weight(.bold))
                .foregroundStyle(AppColors.text)
                .accessibilityAddTraits(.isHeader)
            Text(target.itemTitle)
                .font(.footnote)
                .foregroundStyle(AppColors.secondaryText)
        }
        .textCase(nil)
        .padding(.bottom, 6)
    }

    /// Side by side at ordinary sizes. At accessibility sizes the button goes under the words, starting at the row's
    /// leading edge, so neither the date nor "Withdraw" is squeezed until it breaks mid-word (Test Desk, AX5).
    private func rowView(_ row: SentLinksSheetRow) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 12))
        return layout {
            VStack(alignment: .leading, spacing: 2) {
                Text(row.headline)
                    .font(.headline)
                    .foregroundStyle(AppColors.text)
                    .fixedSize(horizontal: false, vertical: true)
                detailLine(row, reservesRoom: hadWithdraw.contains(row.id))
            }
            .accessibilityElement(children: .combine)
            if !dynamicTypeSize.isAccessibilitySize {
                Spacer(minLength: 8)
            }
            if row.offersWithdraw {
                withdrawButton(row)
            } else if hadWithdraw.contains(row.id) {
                // The button went (withdrawn, or Can't): its room stays, empty, so nothing below moves.
                withdrawButton(row).hidden().disabled(true).accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sentLinks.row.\(row.id)")
    }

    @ViewBuilder
    private func detailLine(_ row: SentLinksSheetRow, reservesRoom: Bool) -> some View {
        HStack(spacing: 4) {
            switch row.tone {
            case .plain:
                if row.showsOpenedIcon {
                    Image(systemName: "envelope.open").foregroundStyle(AppColors.accent).accessibilityHidden(true)
                }
                Text(row.detail).foregroundStyle(AppColors.secondaryText)
            case .withdrawn:
                Image(systemName: "checkmark.circle.fill").foregroundStyle(AppColors.evergreen).accessibilityHidden(true)
                Text(row.detail).fontWeight(.semibold).foregroundStyle(AppColors.text)
            case .warning:
                Image(systemName: "exclamationmark.triangle").foregroundStyle(AppColors.warningText).accessibilityHidden(true)
                Text(row.detail).foregroundStyle(AppColors.warningText)
            }
        }
        .font(.footnote)
        // One line at ordinary sizes, as the Design says. At accessibility sizes a row that can still change keeps
        // room for its longest answer ("Too many tries. Try again in an hour.") from the start, so it never grows.
        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1, reservesSpace: dynamicTypeSize.isAccessibilitySize && reservesRoom)
    }

    /// A plain red label, no fill. While the request runs, a spinner takes the label's place in the same frame.
    private func withdrawButton(_ row: SentLinksSheetRow) -> some View {
        Button {
            confirming = row
        } label: {
            ZStack {
                // Never broken mid-word: at accessibility sizes the row gives the button its own line.
                Text("Withdraw").lineLimit(1).fixedSize().opacity(row.isWorking ? 0 : 1)
                if row.isWorking { ProgressView() }
            }
            .foregroundStyle(AppColors.dangerText)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(row.isWorking)
        .accessibilityLabel(row.isWorking ? "Withdrawing" : row.withdrawAccessibilityLabel)
        .accessibilityIdentifier("sentLinks.withdraw.\(row.id)")
    }

    private func withdraw(_ row: SentLinksSheetRow) {
        let id = row.id
        confirming = nil
        // Its own task: closing the sheet must not cancel a request the listener confirmed.
        Task { @MainActor in
            guard await SentLinkStatus.shared.withdraw(id) != nil else { return }
            announce(id)
        }
    }

    /// Says the row's new line, so a VoiceOver listener hears the result where it appeared.
    private func announce(_ id: String) {
        #if canImport(UIKit)
        let row = rows.first { $0.id == id }
        if let detail = row?.detail { UIAccessibility.post(notification: .announcement, argument: detail) }
        #endif
    }
}
