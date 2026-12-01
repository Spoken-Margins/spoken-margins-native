import SwiftUI
import SessionKit

/// The top of Settings (#5609): one picture of where files come in from and where Margins go out to, each side
/// labeled, with a failed import said in words on the card. It opens Notes & Files.
///
/// It watches the Quick Folders and the notes destinations itself, so Settings' own feed stays as narrow as it was
/// (#4028): a folder check redraws this card, not the form.
struct SettingsNotesFlowCard: View {
    @ObservedObject var quickAccess: QuickAccessFolderState
    @ObservedObject var marginOutput: MarginOutputCoordinator
    /// The listener-facing reason of each failed share in the Import Inbox.
    let failureReasons: [String]

    private var flow: SettingsNotesFlow {
        let incoming = quickAccess.folders.compactMap { folder -> SettingsNotesFlow.Folder? in
            let status = quickAccess.status(of: folder.id)
            guard status.hasFolder else { return nil }
            return SettingsNotesFlow.Folder(name: status.displayName, location: status.settingsLocationLine)
        }
        let outgoing = marginOutput.rows.map { row in
            SettingsNotesFlow.Folder(
                name: row.folderName,
                location: row.destination.name == row.folderName ? nil : row.destination.name)
        }
        return SettingsNotesFlow(
            incoming: incoming, outgoing: outgoing,
            failedImports: failureReasons.count, failureReasons: failureReasons)
    }

    var body: some View {
        let flow = flow
        NavigationLink(value: SettingsPage.notesAndFiles) {
            VStack(alignment: .leading, spacing: 14) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .center, spacing: 6) {
                        side(label: SettingsNotesFlow.inLabel, symbol: "tray.and.arrow.down",
                             title: flow.inTitle, detail: flow.inDetail, isEmpty: flow.incoming.isEmpty)
                        connector("arrow.right")
                        appMark
                        connector("arrow.right")
                        side(label: SettingsNotesFlow.outLabel, symbol: "tray.and.arrow.up",
                             title: flow.outTitle, detail: flow.outDetail, isEmpty: flow.outgoing.isEmpty)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        side(label: SettingsNotesFlow.inLabel, symbol: "tray.and.arrow.down",
                             title: flow.inTitle, detail: flow.inDetail, isEmpty: flow.incoming.isEmpty)
                        connector("arrow.down")
                        side(label: SettingsNotesFlow.outLabel, symbol: "tray.and.arrow.up",
                             title: flow.outTitle, detail: flow.outDetail, isEmpty: flow.outgoing.isEmpty)
                    }
                }
                if let problem = flow.problemLine {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                        VStack(alignment: .leading, spacing: 2) {
                            Text(problem).font(.subheadline.weight(.semibold))
                            if let reason = flow.problemReason {
                                Text(reason).font(.footnote)
                            }
                        }
                    }
                    // Amber with its icon and words, never colour alone.
                    .foregroundStyle(AppColors.warningText)
                }
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Notes and files")
            .accessibilityValue(flow.accessibilityLabel)
            .accessibilityHint("Opens where files come in from and where Margins go.")
        }
        .accessibilityIdentifier("settings.notesFlow.card")
    }

    private func side(label: String, symbol: String, title: String, detail: String?, isEmpty: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(label, systemImage: symbol)
                .font(.caption.weight(.semibold))
                .foregroundStyle(AppColors.secondaryText)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: isEmpty ? "folder.badge.plus" : "folder.fill")
                    .foregroundStyle(AppColors.evergreen)
                Text(title)
                    .font(.headline)
                    .foregroundStyle(isEmpty ? AppColors.secondaryText : AppColors.text)
            }
            if let detail {
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(AppColors.secondaryText)
                    .lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func connector(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(AppColors.secondaryText)
            .accessibilityHidden(true)
    }

    /// The app between the two folders.
    private var appMark: some View {
        Image(systemName: "waveform")
            .font(.body.weight(.semibold))
            .foregroundStyle(AppColors.onEvergreen)
            .frame(width: 36, height: 36)
            .background(Circle().fill(AppColors.evergreen))
            .accessibilityHidden(true)
    }
}

/// One group on the Settings list: a tinted icon tile, the group's name and, when it helps, its current value, opening
/// the group's own page. The tile's colour only decorates; the name says what the row is.
struct SettingsGroupRow: View {
    let page: SettingsPage
    let title: String
    let symbol: String
    let tint: Color
    var value: String?

    var body: some View {
        NavigationLink(value: page) {
            HStack(spacing: 12) {
                Image(systemName: symbol)
                    .font(.body.weight(.medium))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(tint))
                    .accessibilityHidden(true)
                LabeledContent {
                    if let value { Text(value).lineLimit(1) }
                } label: {
                    Text(title).foregroundStyle(AppColors.text)
                }
            }
        }
        .accessibilityIdentifier("settings.group.\(page)")
    }
}

extension View {
    /// The look every Settings page shares: the app's paper behind a grouped form, evergreen controls.
    func settingsFormStyle() -> some View {
        scrollContentBackground(.hidden)
            .background(AppColors.bone)
            .tint(AppColors.evergreen)
    }
}
