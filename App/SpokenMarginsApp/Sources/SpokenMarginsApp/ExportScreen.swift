import SwiftUI
import SessionKit
import SessionKitSharing
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#endif

/// Export takes a session out for yourself or your tools (#3211). Since #5605 it is action first: one list (the item, the
/// session, the format and the Include switches) over a bar pinned above the mini player with the file's size, Preview,
/// Export Session and Copy, so a phone at default text size shows every control without scrolling. The captions are
/// VoiceOver hints, and the preview opens behind a tap. The sections are held as `AnyView`, so opening the screen
/// recurses through a shallow type (#5993, `ScreenStackBudgetTests`).
struct ExportScreen: View {
    @EnvironmentObject private var model: Gate1AppModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var isSharePresented = false
    @State private var isPreviewPresented = false
    /// Why the toolbar's Share has nothing to send here (#5306), as the item screen's Share says it (#4229).
    @State private var shareExplanation: ItemShareStart.Explanation?
    @State private var checksShare = false
    /// The session this screen showed when its Share opened the sheet. Opening the sheet moves `exportSessionId` to the
    /// newest pass with a sendable Margin, so it is put back when the sheet closes, with a fresh preview (#5306).
    @State private var sessionBeforeShare: String?
    @State private var returnsToPlaybackBeforeShare = false

    private var hasSessions: Bool { !model.selectedItem.sessionRows.isEmpty }

    var body: some View {
        NavigationStack {
            AnyView(presentations(AnyView(form)))
                .miniPlayerKeepOut()
        }
    }

    /// The list, its pinned bar and the toolbar.
    private var form: some View {
        Form {
            Section {
                AnyView(ExportHeaderRow())
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))

            if hasSessions {
                AnyView(sessionAndFormat)
                Section {
                    AnyView(ExportIncludeSection(idPrefix: "export", sourceText: sourceTextRow))
                } header: {
                    Text("Include")
                } footer: {
                    if let footnote = model.exportSpokenNoteFootnote, model.selectedItem.isSpokenNote {
                        Text(footnote)
                            .accessibilityIdentifier("export.spokenNoteFootnote")
                    }
                }
                if dynamicTypeSize.isAccessibilitySize {
                    // At accessibility sizes the file line leaves the bar, so the bar holds only the two buttons.
                    Section { AnyView(previewRow) }
                }
            } else {
                // Every route in needs a session today (the item menu's Export is off without one), so this is defensive.
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Nothing to export yet")
                            .font(.headline)
                        Text("Listen to this, and each listening session can be exported here.")
                            .font(.subheadline)
                            .foregroundStyle(AppColors.secondaryText)
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .listSectionSpacing(24)
        .scrollContentBackground(.hidden)
        .background(AppColors.bone)
        // A container, not a stamp: ScreenTour, Gate1Flow and J12 wait on this id, and the bar's buttons keep their own.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("export.screen")
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if hasSessions { AnyView(bar) }
        }
        .navigationTitle("Export")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                // Opened from the player's Export, Back returns there with playback untouched (#5601); from
                // anywhere else it is Home, as before.
                if model.exportReturnsToPlayback {
                    // The arrow and the word drawn as one label: a toolbar shows a Label as its icon alone, and
                    // `.labelStyle(.titleAndIcon)` did not change that in the leading slot (Test Desk, 0fc3468e).
                    Button(action: model.returnFromExportToPlayback) {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.left")
                            Text("Back")
                        }
                    }
                    .accessibilityLabel("Back to Now Playing")
                    .accessibilityIdentifier("export.home.button")
                } else {
                    Button(action: model.openHome) {
                        Label("Home", systemImage: "arrow.left")
                    }
                    .accessibilityIdentifier("export.home.button")
                }
            }
            // One tap to the Share Margins sheet for the same item (#5306): the friend sheet the item screen's Share opens.
            ToolbarItem(placement: .topBarTrailing) {
                Button(ShareExportSwitch.shareButtonTitle, systemImage: "square.and.arrow.up", action: switchToShare)
                    .labelStyle(.titleAndIcon)
                    .disabled(model.selectedItem.id.isEmpty || checksShare)
                    .accessibilityHint(ShareExportSwitch.shareButtonHint)
                    .accessibilityIdentifier("export.friendShare.button")
            }
        }
    }

    /// The Share round trip, the "nothing to share" alert and the Preview sheet.
    private func presentations(_ content: AnyView) -> some View {
        content
            .onChange(of: model.isSharingInterjectionsPresented) { _, isPresented in
                guard !isPresented, let sessionId = sessionBeforeShare else { return }
                sessionBeforeShare = nil
                // Back to the player, as it was when Share opened (#5601). Read from the switch's start: the sheet's
                // own Export reopens this screen, and clears the flag, before this runs.
                let returnsToPlayback = returnsToPlaybackBeforeShare
                returnsToPlaybackBeforeShare = false
                model.openExport(sessionId: sessionId)
                if returnsToPlayback, model.screen == .export { model.exportReturnsToPlayback = true }
            }
            .alert(
                shareExplanation?.title ?? "",
                isPresented: Binding(get: { shareExplanation != nil }, set: { if !$0 { shareExplanation = nil } }),
                presenting: shareExplanation
            ) { _ in
                Button("OK", role: .cancel) {}
            } message: { explanation in
                Text(explanation.message)
            }
            .trackedSheet(isPresented: $isPreviewPresented) {
                ExportPreviewSheet()
            }
    }

    private var formatChoice: ExportFormatChoice { ExportFormatChoice(storedFormat: model.exportFormat) }

    private var sourceTextRow: ExportSourceTextRow {
        model.selectedItem.isSpokenNote ? .spokenNoteText : .sourceText(available: model.exportSourceTextAvailable)
    }

    /// Session and Format, with the format's one-line footnote always present so nothing below moves.
    private var sessionAndFormat: some View {
        Section {
            LabeledContent("Session") {
                Menu {
                    Picker(
                        "Listening Session",
                        selection: Binding(
                            get: { model.exportSessionId ?? "" },
                            set: {
                                model.exportSessionId = $0.isEmpty ? nil : $0
                                model.exportOptionsChanged()
                            }
                        )
                    ) {
                        ForEach(model.selectedItem.sessionRows) { row in
                            Text("\(sessionDateDescription(row.session)) · \(sessionProgressDescription(row.session)) · \(row.interjectionCount) Margin\(row.interjectionCount == 1 ? "" : "s")")
                                .tag(row.id)
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(sessionShortLabel)
                            .multilineTextAlignment(.trailing)
                        Image(systemName: "chevron.up.chevron.down")
                            .imageScale(.small)
                            .accessibilityHidden(true)
                    }
                    .foregroundStyle(AppColors.evergreen)
                }
                .accessibilityLabel("Session")
                .accessibilityValue(sessionShortLabel)
                .accessibilityIdentifier("export.session.picker")
            }
            LabeledContent(ExportFormatChoice.heading) {
                Picker(
                    ExportFormatChoice.heading,
                    selection: Binding(
                        get: { formatChoice.rawValue },
                        // The footnote below swaps with the format, under Reduce Motion without a fade.
                        set: { value in withMotion { model.exportFormat = value } }
                    )
                ) {
                    ForEach(ExportFormatChoice.allCases, id: \.self) { choice in
                        Text(choice.label).tag(choice.rawValue)
                    }
                }
                .labelsHidden()
                .segmentedUnlessLargeText()
                .fixedSize()
                .accessibilityHint(formatChoice.caption)
                .accessibilityIdentifier("export.format.picker")
                .onCompatibleChange(of: model.exportFormat) { _ in model.exportOptionsChanged() }
            }
        } footer: {
            Text(formatChoice.footnote)
                .contentTransition(.opacity)
                .accessibilityIdentifier("export.format.footnote")
        }
    }

    private var sessionShortLabel: String {
        let row = model.selectedItem.sessionRows.first { $0.id == model.exportSessionId }
            ?? model.selectedItem.sessionRows.first
        guard let row else { return "" }
        return ExportSessionLabel.short(
            date: row.session.createdAt ?? row.session.updatedAt,
            marginCount: row.interjectionCount,
            now: Date(),
            calendar: .current,
            locale: .current
        )
    }

    /// "Markdown · 6.2 KB", or "Building the file" while no export exists yet.
    private var fileDescription: String {
        model.exportPreview.isEmpty ? "Building the file" : "\(formatChoice.label) · \(model.exportPreviewSizeDescription)"
    }

    private var previewAccessibilityLabel: String {
        model.exportPreview.isEmpty ? "Preview, building" : "Preview, \(formatChoice.label), \(model.exportPreviewSizeDescription)"
    }

    /// The bar's first line at default sizes: the file's format and size, then Preview.
    private var fileLine: some View {
        HStack(spacing: 8) {
            if model.exportPreview.isEmpty {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityHidden(true)
            }
            Text(fileDescription)
                .font(.footnote.monospacedDigit())
                .foregroundStyle(AppColors.secondaryText)
                .accessibilityHidden(true)
            Spacer(minLength: 8)
            Button {
                isPreviewPresented = true
            } label: {
                HStack(spacing: 3) {
                    Text("Preview")
                    Image(systemName: "chevron.right")
                        .imageScale(.small)
                }
                .font(.subheadline)
                .foregroundStyle(AppColors.evergreen)
            }
            .buttonStyle(.borderless)
            .disabled(model.exportPreview.isEmpty)
            .accessibilityLabel(previewAccessibilityLabel)
            .accessibilityIdentifier("export.preview")
        }
        .frame(minHeight: 24)
        .padding(.horizontal, 4)
    }

    /// The form's last row at accessibility sizes: the same Preview, as a row.
    private var previewRow: some View {
        Button {
            isPreviewPresented = true
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "eye")
                    .foregroundStyle(AppColors.secondaryText)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Preview")
                        .foregroundStyle(AppColors.text)
                    Text(fileDescription)
                        .font(.footnote)
                        .foregroundStyle(AppColors.secondaryText)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .foregroundStyle(AppColors.secondaryText)
                    .accessibilityHidden(true)
            }
        }
        .disabled(model.exportPreview.isEmpty)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(previewAccessibilityLabel)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("export.preview")
    }

    /// Export Session and Copy, pinned above the mini player. Both are always drawn and dim while no export exists; a
    /// rebuild after a switch keeps the last export, so the bar never flickers.
    private var bar: some View {
        VStack(spacing: 8) {
            if !dynamicTypeSize.isAccessibilitySize {
                fileLine
            }
            if dynamicTypeSize.isAccessibilitySize {
                // Stacked, and still pinned: the full "Export Session" wraps rather than shortens, and Copy is a quiet
                // text button so the bar stays short and the form scrolls clear above it.
                VStack(spacing: 6) {
                    exportButton
                    copyButton
                        .buttonStyle(.borderless)
                        .foregroundStyle(AppColors.evergreen)
                        .frame(minHeight: 44)
                }
            } else {
                HStack(spacing: 10) {
                    exportButton
                    copyButton
                        .buttonStyle(ExportCopyButtonStyle())
                        .fixedSize()
                }
            }
        }
        .padding(.top, 8)
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
        .background(alignment: .top) {
            AppColors.bone
                .overlay(alignment: .top) {
                    LinearGradient(colors: [AppColors.bone.opacity(0), AppColors.bone], startPoint: .top, endPoint: .bottom)
                        .frame(height: 18)
                        .offset(y: -18)
                        .allowsHitTesting(false)
                }
                .ignoresSafeArea(edges: .bottom)
        }
    }

    @ViewBuilder
    private var exportButton: some View {
        #if canImport(UIKit)
        Button {
            isSharePresented = true
        } label: {
            Label("Export Session", systemImage: "doc.text")
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: 50)
        }
        .buttonStyle(PrimaryButtonStyle())
        .disabled(model.exportPreview.isEmpty)
        .accessibilityIdentifier("export.share.button")
        .trackedSheet(isPresented: $isSharePresented) {
            SessionActivityView(
                activityItems: exportActivityItems,
                onSuccessfulCompletion: model.recordSessionExported
            )
        }
        #else
        ShareLink(item: model.exportPreview) {
            Label("Export Session", systemImage: "doc.text")
                .frame(maxWidth: .infinity, minHeight: 50)
        }
        .buttonStyle(PrimaryButtonStyle())
        .disabled(model.exportPreview.isEmpty)
        .accessibilityIdentifier("export.share.button")
        #endif
    }

    private var copyButton: some View {
        Button {
            model.copyPlainTextExport()
        } label: {
            Label("Copy", systemImage: "doc.on.doc")
        }
        .disabled(model.exportPreview.isEmpty)
        .accessibilityIdentifier("export.copyPlainText.button")
    }

    /// The toolbar's Share (#5306): the Share Margins sheet when this item has Margins to send, otherwise an alert that
    /// says why, by the item screen's own rule (`ItemShareStart`). It starts where the item screen's Share starts (the
    /// review with the listener's Margins picked, or the reply sheet when a friend's answers are waiting), so the two doors
    /// can't disagree (Default taken on #5306). A second tap while the check runs does nothing.
    private func switchToShare() {
        guard !checksShare, !model.isSharingInterjectionsPresented else { return }
        checksShare = true
        let itemId = model.selectedItem.id
        Task {
            defer { checksShare = false }
            let start = await model.itemShareStart()
            guard model.selectedItem.id == itemId else { return }
            switch start {
            case .share:
                let sessionId = model.exportSessionId
                model.hangTelemetry.labels.scoped("exportShare") { model.openItemShareSheet() }
                if model.isSharingInterjectionsPresented {
                    sessionBeforeShare = sessionId
                    returnsToPlaybackBeforeShare = model.exportReturnsToPlayback
                }
            case .nothingYet(let explanation): shareExplanation = explanation
            }
        }
    }

    #if canImport(UIKit)
    private var exportActivityItems: [Any] {
        if model.exportFormat == "markdown", let fileURL = model.exportFileURL {
            return [fileURL]
        }
        return [model.exportPreview]
    }
    #endif
}

/// Copy beside Export Session: the secondary style, hugging its label, as tall as Export Session (#5605).
private struct ExportCopyButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .padding(.horizontal, 22)
            .frame(minHeight: 50)
            .foregroundStyle(AppColors.text)
            .background(AppColors.softGreen.opacity(configuration.isPressed ? 0.7 : 1))
            .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

/// The item the screen exports, as its Library row shows it: artwork, title, byline and kind, and a quiet Details (#5605).
private struct ExportHeaderRow: View {
    @EnvironmentObject private var model: Gate1AppModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ObservedObject private var itemArtwork = ItemArtworkModel.shared

    private var row: LibraryItemRow? { model.libraryItems.first { $0.id == model.selectedItem.id } }

    private var kindLine: String? {
        guard let row else { return nil }
        let kind = LibraryRowWording.kindLabel(
            mediaType: row.mediaType,
            sourceReference: row.sourceReference,
            sourceReferenceType: row.sourceReferenceType,
            usesNewReader: row.usesNewReader
        )
        guard let byline = LibraryRowWording.byline(sourceTitle: row.sourceTitle, author: row.author, title: row.title) else {
            return kind
        }
        return "\(byline) · \(kind)"
    }

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 8) {
                artwork
                titleAndKind
                detailsButton
            }
        } else {
            HStack(alignment: .center, spacing: 12) {
                artwork
                titleAndKind
                Spacer(minLength: 8)
                detailsButton
            }
        }
    }

    private var artwork: some View {
        ArtworkThumbnail(
            url: itemArtwork.url(forItem: model.selectedItem.id, includingSiteIcon: true),
            fallback: AnyView(symbolTile)
        )
        .frame(width: 46, height: 46)
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .accessibilityHidden(true)
    }

    private var symbolTile: some View {
        Image(systemName: row?.mediaSymbol ?? "doc.text")
            .font(.body.weight(.semibold))
            .foregroundStyle(AppColors.evergreen)
            .frame(width: 46, height: 46)
            .background(AppColors.softGreen.opacity(0.55))
    }

    private var titleAndKind: some View {
        VStack(alignment: .leading, spacing: 2) {
            // A plain Text: J12 finds the title as static text.
            Text(model.selectedItem.title)
                .font(.system(.title3, design: .serif, weight: .semibold))
                .foregroundStyle(AppColors.text)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                .fixedSize(horizontal: false, vertical: true)
            if let kindLine {
                Text(kindLine)
                    .font(.footnote)
                    .foregroundStyle(AppColors.secondaryText)
            }
        }
    }

    private var detailsButton: some View {
        Button("Details", action: { model.openItemFromTap(id: model.selectedItem.id) })
            .font(.footnote)
            .foregroundStyle(AppColors.evergreen)
            .buttonStyle(.borderless)
            .accessibilityIdentifier("export.item.button")
    }
}

/// The file behind a tap (#5605): half height, its format and size under the title, the text, and Copy pinned below.
private struct ExportPreviewSheet: View {
    @EnvironmentObject private var model: Gate1AppModel
    @Environment(\.dismiss) private var dismiss

    private var formatLabel: String { ExportFormatChoice(storedFormat: model.exportFormat).label }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if model.exportPreviewIsTruncated {
                        Label(
                            "Preview truncated; Copy and Export use the complete export.",
                            systemImage: "doc.text.magnifyingglass"
                        )
                        .font(.footnote)
                        .foregroundStyle(AppColors.secondaryText)
                        .accessibilityIdentifier("export.preview.truncated")
                    }
                    Text(model.exportPreview.isEmpty ? "No export yet." : model.displayedExportPreview)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityLabel(
                            model.exportPreviewIsTruncated
                                ? "Truncated export preview, \(model.exportPreviewSizeDescription). Copy and Export use the complete export."
                                : "Export preview, \(model.exportPreviewSizeDescription)."
                        )
                        .accessibilityIdentifier("export.preview.text")
                }
                .padding(16)
            }
            .background(AppColors.bone)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Button {
                    model.copyPlainTextExport()
                } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                        .frame(maxWidth: .infinity, minHeight: 50)
                }
                .buttonStyle(SecondaryButtonStyle())
                .disabled(model.exportPreview.isEmpty)
                .accessibilityIdentifier("export.preview.copy.button")
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(AppColors.bone)
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    VStack(spacing: 0) {
                        Text("Preview")
                            .font(.headline)
                        Text("\(formatLabel) · \(model.exportPreviewSizeDescription)")
                            .font(.caption)
                            .foregroundStyle(AppColors.secondaryText)
                    }
                    .accessibilityElement(children: .combine)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("export.preview.done.button")
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// The Include switches, shared by the Export and Export Sessions screens so the two can't drift apart (#4956, #5605).
/// A plain list of rows: each screen wraps it. Every word comes from `ExportOptionWords.swift` in SessionKit, where a
/// host test pins it; each row's old caption is its VoiceOver hint. Margins and Summaries and AI Replies stand for the
/// old Contents picker (`ExportInclusion`): what they show is what the engine exports, and a flip writes `full_session`.
struct ExportIncludeSection: View {
    @EnvironmentObject private var model: Gate1AppModel

    /// `"export"` or `"batchExport"`: the accessibility ids keep each screen's existing prefix.
    let idPrefix: String
    let sourceText: ExportSourceTextRow

    private var shown: ExportInclusion {
        ExportInclusion.shown(
            storedScope: model.exportScope,
            storedMargins: model.exportIncludesInterjections,
            storedReflections: model.exportIncludesTurns
        )
    }

    var body: some View {
        ForEach(ExportToggle.screenOrder, id: \.self) { toggle in
            row(toggle)
        }
        ForEach(sourceText.toggles, id: \.self) { toggle in
            row(toggle)
        }
    }

    @ViewBuilder
    private func row(_ toggle: ExportToggle) -> some View {
        switch toggle {
        case .margins:
            switchRow(toggle, isOn: inclusionBinding(margins: true))
                .accessibilityIdentifier("\(idPrefix).includeInterjections.toggle")
        case .reflections:
            switchRow(toggle, isOn: inclusionBinding(margins: false))
                .accessibilityIdentifier("\(idPrefix).includeTurns.toggle")
        case .sourceLink:
            switchRow(toggle, isOn: $model.exportIncludesReference)
                .accessibilityIdentifier("\(idPrefix).includeReference.toggle")
                .onCompatibleChange(of: model.exportIncludesReference) { _ in model.exportOptionsChanged() }
        case .listeningMap:
            switchRow(toggle, isOn: $model.exportIncludesListeningMap)
                .accessibilityIdentifier("\(idPrefix).includeListeningMap.toggle")
                .onCompatibleChange(of: model.exportIncludesListeningMap) { _ in model.exportOptionsChanged() }
        case .sourceText:
            switchRow(toggle, isOn: $model.exportIncludesSourceText)
                .accessibilityIdentifier("\(idPrefix).includeSourceText.toggle")
                .onCompatibleChange(of: model.exportIncludesSourceText) { _ in model.exportOptionsChanged() }
        case .spokenNoteText:
            // A spoken note is the listener's own words: its text has its own remembered value, on by default (#4782).
            // On the Export screen it takes Source Text's id; Export Sessions keeps its own.
            switchRow(toggle, isOn: $model.exportIncludesSpokenNoteText)
                .accessibilityIdentifier(sourceText == .spokenNoteText
                    ? "\(idPrefix).includeSourceText.toggle"
                    : "\(idPrefix).includeSpokenNoteText.toggle")
                .onCompatibleChange(of: model.exportIncludesSpokenNoteText) { _ in model.exportOptionsChanged() }
        }
    }

    /// One of the two switches that stand for the old Contents picker. A flip writes `full_session` with both values,
    /// the other as it shows, then rebuilds the preview once.
    private func inclusionBinding(margins isMarginsSwitch: Bool) -> Binding<Bool> {
        Binding(
            get: { isMarginsSwitch ? shown.margins : shown.reflections },
            set: { newValue in
                let current = shown
                let stored = ExportInclusion.write(
                    margins: isMarginsSwitch ? newValue : current.margins,
                    reflections: isMarginsSwitch ? current.reflections : newValue
                )
                model.exportScope = stored.scope
                model.exportIncludesInterjections = stored.margins
                model.exportIncludesTurns = stored.reflections
                model.exportOptionsChanged()
            }
        )
    }

    private func switchRow(_ toggle: ExportToggle, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            Label {
                Text(toggle.title)
            } icon: {
                ExportIncludeIcon(toggle: toggle)
            }
        }
        .tint(AppColors.primaryAction)
        .accessibilityHint(toggle.hint)
    }
}

/// A row's single-colour symbol: secondary text, ochre for Margins alone (#5605).
private struct ExportIncludeIcon: View {
    let toggle: ExportToggle

    var body: some View {
        Image(systemName: toggle.symbolName)
            .font(.system(size: 17, weight: .medium))
            .foregroundStyle(toggle == .margins ? AppColors.ochreText : AppColors.secondaryText)
            .accessibilityHidden(true)
    }
}

#if canImport(UIKit)
extension View {
    /// The share sheet for a file while `url` is set; closing it clears `url` (#493).
    func fileShareSheet(_ url: Binding<URL?>) -> some View {
        trackedSheet(isPresented: Binding(get: { url.wrappedValue != nil }, set: {
            guard !$0 else { return }
            // The share sheet has closed: its file is no longer needed.
            if let file = url.wrappedValue { MarginMarkdownShare.discardShare(file) }
            url.wrappedValue = nil
        })) {
            if let file = url.wrappedValue {
                SessionActivityView(activityItems: [file], onSuccessfulCompletion: {})
            }
        }
    }
}

/// What the choice at "Export this Margin" was (#3211): the Spoken Note export's question, for one Margin.
enum MarginExportChoice { case textOnly, audioAndText }

/// The files one Margin's Export hands to the share sheet, and how to remove them when it closes.
struct MarginExportShare {
    let urls: [URL]
    let discard: () -> Void
}

extension View {
    /// The share sheet for a Margin's export while `share` is set; closing it clears it and removes the files. One sheet
    /// carries both the note alone and the recording with the note, since two sheets on one view can drop each other.
    /// `onFinished` hears how the sheet ended: completed or not, which activity took the file, and any error (#5051).
    func marginExportShareSheet(_ share: Binding<MarginExportShare?>, onFinished: @escaping (_ completed: Bool, _ activityType: String?, _ failed: Bool) -> Void = { _, _, _ in }) -> some View {
        trackedSheet(isPresented: Binding(get: { share.wrappedValue != nil }, set: {
            guard !$0 else { return }
            share.wrappedValue?.discard()
            share.wrappedValue = nil
        })) {
            if let current = share.wrappedValue {
                SessionActivityView(activityItems: current.urls, onSuccessfulCompletion: {}, onFinished: onFinished)
            }
        }
    }
}

extension View {
    /// The share sheet for a spoken note's export while `files` or `text` is set (#3660). Both go through this one sheet,
    /// since two sheets on one view can drop each other. Clearing them, which the sheet does when it closes, removes the
    /// folder the export was made in (`SpokenNoteExportModel`).
    func spokenNoteExportSheet(_ export: SpokenNoteExportModel) -> some View {
        trackedSheet(isPresented: Binding(get: { export.files != nil || export.text != nil }, set: {
            guard !$0 else { return }
            export.files = nil
            export.text = nil
        })) {
            if let exported = export.files {
                SessionActivityView(activityItems: exported.shareURLs, onSuccessfulCompletion: {})
            } else if let exported = export.text {
                SessionActivityView(activityItems: SpokenNoteTextShareItem.items(for: exported), onSuccessfulCompletion: {})
            }
        }
    }
}

extension View {
    /// Everything a spoken note's Export shows (#3660): what to export, the share sheet when it is ready, a question first
    /// when it holds less than the whole note or has no words yet, and a plain alert when it fails.
    func spokenNoteExportFlow(_ export: SpokenNoteExportModel) -> some View {
        spokenNoteExportSheet(export)
            .confirmationDialog(
                "What do you want to export?",
                isPresented: Binding(get: { export.choosing != nil }, set: { if !$0 { export.choosing = nil } }),
                titleVisibility: .visible,
                presenting: export.choosing
            ) { request in
                Button("Text only") { export.choose(.textOnly, for: request) }
                    .accessibilityIdentifier("spokenNote.export.textOnly")
                Button("Audio and text") { export.choose(.audioAndText, for: request) }
                    .accessibilityIdentifier("spokenNote.export.audioAndText")
                Button("Cancel", role: .cancel) {}
            }
            .alert(
                "Part of this note can't be exported",
                isPresented: Binding(get: { export.partialQuestion != nil }, set: { if !$0 { export.resolvePartial(share: false) } })
            ) {
                Button("Export what's there") { export.resolvePartial(share: true) }
                Button("Cancel", role: .cancel) { export.resolvePartial(share: false) }
            } message: {
                Text(export.partialQuestion ?? "")
            }
            .alert(
                "No words yet",
                isPresented: Binding(get: { export.noWords != nil }, set: { if !$0 { export.noWords = nil } }),
                presenting: export.noWords
            ) { request in
                Button("Export Audio") { export.choose(.audioAndText, for: request) }
                    .accessibilityIdentifier("spokenNote.export.audioInstead")
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("This note has no words written down yet, so there is no text to export. You can export its audio instead.")
            }
            .alert("Couldn't export", isPresented: Binding(get: { export.message != nil }, set: { if !$0 { export.message = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(export.message ?? "")
            }
    }
}

/// One form of a spoken note's text for the share sheet (#3660). The sheet is given two of these, a String and a `.txt`,
/// so it offers everything that takes either; once a destination is picked, each says whether that destination gets it
/// (`SpokenNoteTextDelivery`). Notes, Messages and Copy then get real text, and Files a file named after the note.
final class SpokenNoteTextShareItem: NSObject, UIActivityItemSource {
    private let export: SpokenNoteTextExport
    private let isFile: Bool

    private init(_ export: SpokenNoteTextExport, isFile: Bool) {
        self.export = export
        self.isFile = isFile
    }

    static func items(for export: SpokenNoteTextExport) -> [SpokenNoteTextShareItem] {
        [SpokenNoteTextShareItem(export, isFile: false), SpokenNoteTextShareItem(export, isFile: true)]
    }

    func activityViewControllerPlaceholderItem(_ activityViewController: UIActivityViewController) -> Any {
        isFile ? export.fileURL : export.text
    }

    func activityViewController(_ activityViewController: UIActivityViewController, itemForActivityType activityType: UIActivity.ActivityType?) -> Any? {
        item(forActivity: activityType?.rawValue)
    }

    func activityViewController(_ activityViewController: UIActivityViewController, subjectForActivityType activityType: UIActivity.ActivityType?) -> String {
        export.title
    }

    /// The String or URL this destination gets from this item, or nil when it gets the other form.
    func item(forActivity activityType: String?) -> Any? {
        switch SpokenNoteTextDelivery.forActivity(activityType) {
        case .text: return isFile ? nil : export.text
        case .file: return isFile ? export.fileURL : nil
        case .textAndFile: return isFile ? export.fileURL : export.text
        }
    }
}

/// Shown over the Library while a note's files are being made (a long note takes a moment to join).
struct SpokenNoteExportProgress: View {
    var body: some View {
        ProgressView("Preparing export…")
            .padding(20)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .accessibilityIdentifier("spokenNote.exportProgress")
    }
}

private struct SessionActivityView: UIViewControllerRepresentable {
    @Environment(\.dismiss) private var dismiss
    let activityItems: [Any]
    let onSuccessfulCompletion: () -> Void
    var onFinished: ((_ completed: Bool, _ activityType: String?, _ failed: Bool) -> Void)?

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: activityItems, applicationActivities: nil)
        controller.completionWithItemsHandler = { activityType, completed, _, error in
            onFinished?(completed, activityType?.rawValue, error != nil)
            if completed {
                onSuccessfulCompletion()
            }
            dismiss()
        }
        return controller
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
#endif
