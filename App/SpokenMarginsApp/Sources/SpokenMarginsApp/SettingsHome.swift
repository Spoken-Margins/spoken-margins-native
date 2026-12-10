import SwiftUI
import SessionKit

/// The top of Settings (#5609): one picture of where files come in from and where Margins go out to, each side
/// labeled, with a failed import said in words on the card. It opens Notes & Files.
///
/// It watches the Quick Folders, the notes destinations and the Zotero and Readwise syncs itself, never the model, so
/// Settings' own feed stays as narrow as it was (#4028): a folder check or a pass redraws this card, not the form.
struct SettingsNotesFlowCard: View {
    @ObservedObject var quickAccess: QuickAccessFolderState
    @ObservedObject var marginOutput: MarginOutputCoordinator
    /// #4342: Zotero and Readwise go out too, after the folders, each while it is sending.
    @ObservedObject var readwise: ReadwiseHighlightSync
    @ObservedObject var zotero: ZoteroNoteSync
    /// The listener-facing reason of each failed share in the Import Inbox.
    let failureReasons: [String]

    private var flow: SettingsNotesFlow {
        let incoming = quickAccess.folders.compactMap { folder -> SettingsNotesFlow.Folder? in
            let status = quickAccess.status(of: folder.id)
            guard status.hasFolder else { return nil }
            return SettingsNotesFlow.Folder(name: status.displayName, location: status.settingsLocationLine)
        }
        var outgoing = marginOutput.rows.map { row in
            SettingsNotesFlow.Folder(
                name: row.folderName,
                location: row.destination.name == row.folderName ? nil : row.destination.name)
        }
        let zoteroSnapshot = zotero.snapshot
        if zoteroSnapshot.isOn { outgoing.append(.zotero) }
        if readwise.enabled { outgoing.append(.readwise) }
        // "Margins stay: In the app" when no folder takes them and the answer keeps them in the app (#5554).
        let kept = MarginDestinationQuestion().displayedAnswer(hasNotesFolder: marginOutput.hasNotesFolder) == .keepHere
        return SettingsNotesFlow(
            incoming: incoming, outgoing: outgoing,
            failedImports: failureReasons.count, failureReasons: failureReasons,
            zoteroPaused: zoteroSnapshot.isPaused, keptInApp: kept)
    }

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let flow = flow
        NavigationLink(value: SettingsPage.notesAndFiles) {
            // One column, in above out, joined by a line: it never squeezes a label to "Files com…", at any text size.
            VStack(alignment: .leading, spacing: 0) {
                side(label: SettingsNotesFlow.inLabel, symbol: "arrow.down",
                     title: flow.inTitle, detail: flow.inDetail, isEmpty: flow.incoming.isEmpty, entrySymbol: "folder")
                if compact {
                    Spacer().frame(height: 12)
                } else {
                    connector
                }
                side(label: flow.outSideLabel, symbol: "arrow.up",
                     title: flow.outTitle, detail: flow.outDetail, isEmpty: flow.outgoing.isEmpty, entrySymbol: flow.outSymbol)
                if let problem = flow.problemLine {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                        VStack(alignment: .leading, spacing: 2) {
                            Text(problem).font(.subheadline.weight(.semibold))
                            // Two lines at most; the whole reason is on the Import Inbox page. At the accessibility
                            // sizes it filled three screens, so there the count alone stays.
                            if let reason = flow.problemReason, !dynamicTypeSize.isAccessibilitySize {
                                Text(reason).font(.footnote).lineLimit(2)
                            }
                        }
                    }
                    // Amber with its icon and words, never colour alone.
                    .foregroundStyle(AppColors.warningText)
                    .padding(.top, 12)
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

    /// The badge's width, so the joining line sits under its middle.
    private let badge: CGFloat = 32

    /// At the accessibility sizes the badges, the joining line and the folder icons go: at 32pt they were clipped to
    /// slivers, and the width they took split "Clippings" into "Clip-pings". The labels still say which side is which.
    private var compact: Bool { dynamicTypeSize.isAccessibilitySize }

    /// `entrySymbol` is the first entry's: a folder is drawn filled, as before #4342; Zotero and Readwise use their own.
    private func side(label: String, symbol: String, title: String, detail: String?, isEmpty: Bool, entrySymbol: String) -> some View {
        HStack(alignment: .center, spacing: 12) {
            if !compact {
                badgeView(symbol: symbol, isEmpty: isEmpty)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(label)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AppColors.secondaryText)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if !compact {
                        Image(systemName: isEmpty ? "folder.badge.plus" : (entrySymbol == "folder" ? "folder.fill" : entrySymbol))
                            .foregroundStyle(AppColors.evergreen)
                            .accessibilityHidden(true)
                    }
                    Text(title)
                        .font(.headline)
                        .foregroundStyle(isEmpty ? AppColors.secondaryText : AppColors.text)
                }
                if let detail {
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(AppColors.secondaryText)
                        .lineLimit(compact ? 3 : 1)
                }
            }
        }
    }

    private func badgeView(symbol: String, isEmpty: Bool) -> some View {
        Image(systemName: symbol)
            .font(.footnote.weight(.bold))
            .foregroundStyle(isEmpty ? AppColors.evergreen : AppColors.onEvergreen)
            .frame(width: badge, height: badge)
            .background(Circle().fill(isEmpty ? AppColors.bone : AppColors.evergreen))
            .overlay(Circle().strokeBorder(AppColors.evergreen, lineWidth: isEmpty ? 1.5 : 0))
            .accessibilityHidden(true)
    }

    /// The line from the in badge down to the out badge.
    private var connector: some View {
        Rectangle()
            .fill(AppColors.evergreen.opacity(0.5))
            .frame(width: 2, height: 14)
            .padding(.leading, badge / 2 - 1)
            .padding(.vertical, 2)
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

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        NavigationLink(value: page) {
            if dynamicTypeSize.isAccessibilitySize {
                // The largest sizes: no tile (its 30pt square clipped the icon) and the value under the name, wrapping,
                // so neither "Connect-ed Apps" splits nor "iOS Syst…" or "5 GB" is cut off.
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(AppColors.text)
                    if let value {
                        Text(value).foregroundStyle(AppColors.secondaryText)
                    }
                }
            } else {
                regularRow
            }
        }
        .accessibilityIdentifier("settings.group.\(page)")
    }

    private var regularRow: some View {
        HStack(spacing: 12) {
            SettingsTile(symbol: symbol, tint: tint)
            LabeledContent {
                if let value { Text(value).lineLimit(1) }
            } label: {
                Text(title).foregroundStyle(AppColors.text)
            }
        }
    }
}

/// The Settings list's tinted icon tile: 30 pt, white glyph. Shared by the group rows and the notes-folder rows on Notes
/// & Files (#5553). Callers leave it out at the accessibility sizes, where its square clipped the icon.
struct SettingsTile: View {
    let symbol: String
    let tint: Color

    var body: some View {
        Image(systemName: symbol)
            .font(.body.weight(.medium))
            .foregroundStyle(.white)
            .frame(width: 30, height: 30)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(tint))
            .accessibilityHidden(true)
    }
}

extension View {
    /// The look every Settings page shares: the app's paper behind a grouped form, evergreen controls.
    func settingsFormStyle() -> some View {
        scrollContentBackground(.hidden)
            .background(AppColors.bone)
            .tint(AppColors.evergreen)
            .modifier(SettingsLabelsFitLargestText())
    }
}

/// At the accessibility sizes a Settings label shows its words without its icon. The icon took the width the words
/// needed, so "Choose Notes Folder" broke as "Choo / se" and "Quick Folder" as "Qui / ck" (Test Desk, AX5, #5609).
private struct SettingsLabelsFitLargestText: ViewModifier {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    func body(content: Content) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            content.labelStyle(.titleOnly)
        } else {
            content
        }
    }
}
