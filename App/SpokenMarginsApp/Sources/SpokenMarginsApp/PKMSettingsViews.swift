import SwiftUI
import UniformTypeIdentifiers
import SessionKit
#if canImport(UIKit)
import UIKit
#endif

/// The Margin Output status line. A failure is drawn with the failure icon, so a listener can
/// tell it from ordinary status without relying on colour (#308).
struct MarginOutputStatus: Equatable {
    let message: String
    var isFailure = false

    init(_ message: String, isFailure: Bool = false) {
        self.message = message
        self.isFailure = isFailure
    }

    static func failure(_ message: String) -> MarginOutputStatus {
        MarginOutputStatus(message, isFailure: true)
    }
}

/// Plain footnote text, or the failure label when the message reports a failure (#308).
struct StatusMessageText: View {
    let message: String
    let isFailure: Bool

    var body: some View {
        if isFailure { FailureMessageLabel(message).font(.footnote) } else { Text(message).font(.footnote) }
    }
}

/// Margin Output in Settings (#492): the listener's notes folders, each opening to its own page. Since #5609 it is the
/// "Margins go out to" section of Notes & Files. Since #5553 each folder row is a door that says whether Obsidian links
/// are on, and "More Places for Margins" comes after the folders and Add Notes Folder.
///
/// It watches the coordinator only, never `Gate1AppModel`: a section that watched the model was drawn again on every
/// playback tick, and each pass churned Settings' Form under the "More Places for Margins" row while its sheet was
/// open (#5610: 239 rebuilds on the Test Desk while playing, none while idle). `scripts/tests/test_settings_form_observation.py`.
struct MarginOutputSettingsSection<Trailing: View>: View {
    let model: Gate1AppModel
    /// Settings' open explanations, so the Notes Folder ⓘ follows the same rule as the rest (#5339).
    @Binding var info: SettingsInfoDisclosure
    @ViewBuilder var trailing: () -> Trailing
    var body: some View {
        MarginOutputDestinationsSection(
            coordinator: model.marginOutput, readwise: model.readwiseHighlightSync, info: $info, trailing: trailing)
    }
}

struct MarginOutputDestinationsSection<Trailing: View>: View {
    @ObservedObject var coordinator: MarginOutputCoordinator
    /// Readwise sends Margins too (#172); its row shows while it is sending (#4342). Each row watches its own sync.
    let readwise: ReadwiseHighlightSync
    @Binding var info: SettingsInfoDisclosure
    /// New Project's sheet is asked of the screen's host, never attached inside the Form's row (#5615).
    @Environment(\.listRowPresenter) private var presenter
    /// Rows drawn after Add Notes Folder, in the same section ("More Places for Margins").
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        Section {
            // A lost or failing folder says so on its row; its fix (Reselect Folder, Try Again) leads its page, one tap
            // away, so there is no orphan Reselect or Retry row here (#5553).
            ForEach(coordinator.rows) { row in
                NavigationLink {
                    MarginOutputDestinationScreen(coordinator: coordinator, id: row.id)
                        .miniPlayerKeepOut()
                } label: {
                    MarginOutputDestinationRow(row: row)
                }
            }
            // Folders set up through "Grow your notes" (#6004); their page is the same screen, with the two pictures.
            ForEach(coordinator.grownRows.filter { !$0.destination.filedOnly }) { row in
                NavigationLink {
                    MarginOutputDestinationScreen(coordinator: coordinator, id: row.id)
                        .miniPlayerKeepOut()
                } label: {
                    MarginOutputDestinationRow(grown: row)
                }
            }
            // Projects (#6061): folders that take only the Margins filed in them, in the same "out" list.
            ForEach(coordinator.grownRows.filter(\.destination.filedOnly)) { row in
                NavigationLink {
                    MarginOutputDestinationScreen(coordinator: coordinator, id: row.id)
                        .miniPlayerKeepOut()
                } label: {
                    ProjectDestinationRow(row: row)
                }
            }
            // After the folders: Zotero, then Readwise, each only while it is sending (#4342).
            ZoteroDestinationRow(sync: .shared)
            ReadwiseDestinationRow(sync: readwise)
            // The explanation sits under the add button behind ⓘ (#5339). The button is borderless with a full-width
            // label, so a tap on the shown words or on ⓘ never opens the folder picker (a plain button in a Form row
            // takes the whole row's taps).
            SettingsExplained(
                topic: .notesFolder, info: $info,
                explanation: MarginNoteCoverage.notesFolderLead + " Add more than one to send different Margins to different places. It doesn’t change how Margins play. Notes are written while the app is active and retried when you return. Earlier Margins go too only if you tick them when you add the folder. Audio recordings and full source text are not part of Margin notes. A spoken note you mark complete is saved here as an audio file and a text file. Your folder provider may sync files to its cloud."
            ) {
                // Adding opens the "Grow your notes" screens (#6004), which Settings presents outside the Form.
                Button { coordinator.requestGrowNotes() } label: {
                    Label(coordinator.destinations.isEmpty && coordinator.everyMarginFolders.isEmpty ? "Choose Notes Folder" : "Add Notes Folder", systemImage: "plus")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("settings.marginOutput.add")
            }
            // New Project (#6061): a folder that takes only the Margins filed in it; the phone suggests which.
            Button {
                presenter?.present(id: "marginOutput.newProject") { [coordinator] in NewProjectSheet(coordinator: coordinator) }
            } label: {
                Label("New Project", systemImage: "plus")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("settings.marginOutput.newProject")
            trailing()
            if let notice = coordinator.notice { StatusMessageText(message: notice.message, isFailure: notice.isFailure) }
        } header: {
            Label(SettingsNotesFlow.outLabel, systemImage: "tray.and.arrow.up")
        }
    }
}

/// One notes folder on Notes & Files (#5553): a tile-and-chevron door with the folder's name and one line that names
/// its Obsidian state, so an Obsidian user finds the way to the switches. Its words come from
/// `MarginOutputDestinationRowWords`; `scripts/tests/test_notes_folder_row.py` holds the row to them.
/// A folder set up through "Grow your notes" draws the same row (#6356), its line leading with its notes folder and shape.
struct MarginOutputDestinationRow: View {
    let state: MarginOutputDestinationState
    let words: MarginOutputDestinationRowWords
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(row: MarginOutputCoordinator.Row) {
        state = MarginOutputDestinationState(needsAccess: row.needsAccess, isFailure: row.status.isFailure, isEnabled: row.destination.isEnabled)
        words = MarginOutputDestinationRowWords(
            name: row.destination.name, state: state, failureMessage: row.status.message,
            scope: row.destination.scope, linksNotes: row.destination.linksNotes)
    }

    init(grown row: MarginOutputCoordinator.GrownRow) {
        state = MarginOutputDestinationState(
            needsAccess: row.needsAccess, isFailure: row.status.isFailure, folderMissing: row.folderMissing,
            isEnabled: row.destination.isEnabled)
        words = MarginOutputDestinationRowWords(
            grownName: row.destination.name, state: state, failureMessage: row.status.message,
            notesFolder: row.destination.notesFolderName(pickedName: row.folderName),
            shape: row.destination.shapeChosen ? GrowNotesShapeButton.title(row.destination.shape) : nil,
            linksNotes: row.destination.linksNotes, folderMissing: row.folderMissing)
    }

    var body: some View {
        HStack(spacing: 12) {
            if !dynamicTypeSize.isAccessibilitySize {
                SettingsTile(symbol: "folder", tint: AppColors.evergreen)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(words.label)
                    .font(.headline)
                    .foregroundStyle(AppColors.text)
                    .fixedSize(horizontal: false, vertical: true)
                line
            }
        }
        // One element. The NavigationLink gives the button trait; adding `.isButton` here would say "button" twice.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(words.label)
        .accessibilityValue(words.value)
        .accessibilityHint(MarginOutputDestinationRowWords.hint)
        .accessibilityIdentifier("settings.marginOutput.destination")
    }

    @ViewBuilder private var line: some View {
        let rest = words.rest.joined(separator: MarginOutputDestinationRowWords.separator)
        if let stateWord = words.stateWord {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Image(systemName: state == .paused ? "pause.fill" : "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(AppColors.ochreText)
                (Text(stateWord).foregroundStyle(AppColors.ochreText)
                    + Text(rest.isEmpty ? "" : MarginOutputDestinationRowWords.separator + rest).foregroundStyle(AppColors.secondaryText))
                    .lineLimit(state == .needsAttention && !dynamicTypeSize.isAccessibilitySize ? 2 : nil)
                    .fixedSize(horizontal: false, vertical: state != .needsAttention || dynamicTypeSize.isAccessibilitySize)
            }
            .font(.footnote)
        } else {
            Text(rest)
                .font(.footnote)
                .foregroundStyle(AppColors.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Zotero under "Margins go out to" (#4342), while sending is on: "12 notes · 3 papers skipped (2 not in My Library)",
/// or why it is paused. It opens the same Zotero page as Connected Apps.
struct ZoteroDestinationRow: View {
    @ObservedObject var sync: ZoteroNoteSync

    var body: some View {
        let snapshot = sync.snapshot
        if snapshot.isOn {
            NavigationLink {
                ZoteroSettingsScreen(sync: sync).miniPlayerKeepOut()
            } label: {
                let summary = snapshot.destinationSummary
                VStack(alignment: .leading, spacing: 4) {
                    Label("Zotero", systemImage: "text.book.closed")
                    if summary.isFailure {
                        ZoteroWarningLine(text: summary.text)
                    } else {
                        Text(summary.text).font(.footnote).foregroundStyle(AppColors.secondaryText)
                    }
                }
                .accessibilityElement(children: .combine)
            }
            .accessibilityIdentifier("settings.marginOutput.zotero")
        }
    }
}

/// Readwise under "Margins go out to" (#4342): it sends Margins, so it is listed while "Send Margins to Readwise" is on,
/// with the sync's own status line, failures drawn as failures. It opens Read Later, where its switch lives.
struct ReadwiseDestinationRow: View {
    @ObservedObject var sync: ReadwiseHighlightSync

    var body: some View {
        if sync.enabled {
            NavigationLink {
                ReadLaterScreen().miniPlayerKeepOut()
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Readwise", systemImage: "book.closed")
                    if sync.statusIsFailure {
                        FailureMessageLabel(sync.status).font(.footnote)
                    } else if !sync.status.isEmpty {
                        Text(sync.status).font(.footnote).foregroundStyle(AppColors.secondaryText)
                    }
                }
                .accessibilityElement(children: .combine)
            }
            .accessibilityIdentifier("settings.marginOutput.readwise")
        }
    }
}

/// One notes folder's page (#5553): first whether anything is being written and the one action that matters now, then
/// the Obsidian switches with a picture of what they do, then the note's shape, what each note holds, the folder's
/// name and place, and Remove. Remove never deletes written files.
struct MarginOutputDestinationScreen: View {
    @ObservedObject var coordinator: MarginOutputCoordinator
    let id: String
    @State private var name = ""
    /// Presents this screen's picker and Remove question, and those of the "Grow your notes" sections inside its Form
    /// (#5615), from outside the Form. The screen's one `.fileImporter` is the presenter's.
    @StateObject private var presenter = ListRowPresenter()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    var body: some View {
        Form {
            if let row = coordinator.rows.first(where: { $0.id == id }) {
                let state = MarginOutputDestinationState(
                    needsAccess: row.needsAccess, isFailure: row.status.isFailure, isEnabled: row.destination.isEnabled)
                // #5551: the switch card under the status; at the accessibility sizes it leads while the folder is
                // delivering, and a status with a fix to make stays first. Hidden while the folder needs access.
                let cardFirst = dynamicTypeSize.isAccessibilitySize && state == .delivering
                if cardFirst, !row.needsAccess { switchCard(row) }
                Section {
                    statusRow(row, state: state)
                    actions(row, state: state)
                }
                if !cardFirst, !row.needsAccess { switchCard(row) }
                obsidianSection(row)
                eachNoteSection(row)
                Section("Name and place") {
                    LabeledContent("Name") {
                        AppTextField("Name", text: $name)
                            .multilineTextAlignment(.trailing)
                            .onSubmit { coordinator.rename(id, to: name) }
                    }
                    LabeledContent("Place") {
                        HStack(spacing: 8) {
                            Text(row.folderName)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            // Reselect Folder leads the page while access is lost; it is the same action.
                            if !row.needsAccess {
                                Button("Change") { chooseFolder() }
                                    .buttonStyle(.borderless)
                            }
                        }
                    }
                }
                Section {
                    Button("Remove Notes Folder", role: .destructive) { confirmRemove() }
                }
            } else if let grown = coordinator.grownDestination(id) {
                if grown.filedOnly { ProjectFieldsSection(coordinator: coordinator, id: id) }
                GrownNotesDestinationSections(coordinator: coordinator, id: id)
            }
        }
        .listRowPresenterHost(presenter)
        .navigationTitle(coordinator.destination(id)?.name ?? coordinator.grownDestination(id)?.name ?? "Notes Folder")
        .onAppear { name = coordinator.destination(id)?.name ?? "" }
        .onDisappear {
            coordinator.rename(id, to: name)
            // #5551: a rename's result stays in the card's place until the listener leaves this page. Cleared here, on
            // the screen, not on the Form's rows, which can disappear when the Form re-hosts them (#5610).
            coordinator.clearOlderNotesResult(id)
        }
    }

    private func chooseFolder() {
        let coordinator = coordinator, id = id
        presenter.pickFolder { result in
            switch result {
            case .success(let url): coordinator.replaceFolder(of: id, with: url)
            case .failure(let error): coordinator.reportFolderPickFailure(error)
            }
        }
    }

    private func confirmRemove() {
        let coordinator = coordinator, id = id, dismiss = dismiss
        presenter.confirm(
            "Remove \(coordinator.destination(id)?.name ?? "this notes folder")?",
            message: "Notes already written stay in the folder. Your Margins stay in the Library.",
            choices: [("Remove Notes Folder", .destructive, {
                coordinator.remove(id)
                dismiss()
            })])
    }

    // MARK: Status

    private func statusRow(_ row: MarginOutputCoordinator.Row, state: MarginOutputDestinationState) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: Self.symbol(state))
                .font(.body)
                .foregroundStyle(state.isProblem ? AppColors.ochreText : AppColors.evergreen)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(state.title).font(.headline)
                Text(row.status.message)
                    .font(.footnote)
                    .foregroundStyle(AppColors.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("settings.marginOutput.status")
    }

    private static func symbol(_ state: MarginOutputDestinationState) -> String {
        switch state {
        case .delivering: "arrow.up"
        case .paused: "pause.fill"
        case .needsAttention, .needsAccess: "exclamationmark.triangle"
        }
    }

    /// Two buttons side by side, stacked at the accessibility sizes. The filled one is what this state needs now
    /// (`MarginOutputDestinationState.actions`).
    @ViewBuilder
    private func actions(_ row: MarginOutputCoordinator.Row, state: MarginOutputDestinationState) -> some View {
        let buttons = ForEach(state.actions(isEnabled: row.destination.isEnabled), id: \.self) { action in
            statusButton(action.title, filled: action.isFilled) { perform(action) }
        }
        if dynamicTypeSize.isAccessibilitySize {
            VStack(spacing: 10) { buttons }
        } else {
            HStack(spacing: 10) { buttons }
                .frame(maxWidth: horizontalSizeClass == .regular ? 450 : .infinity, alignment: .leading)
        }
    }

    private func statusButton(_ title: String, filled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .multilineTextAlignment(.center)
                .frame(maxWidth: horizontalSizeClass == .regular && !dynamicTypeSize.isAccessibilitySize ? 220 : .infinity, minHeight: 40)
                .padding(.horizontal, 8)
                .foregroundStyle(filled ? Color.white : AppColors.text)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(filled ? AppColors.primaryAction : AppColors.softGreen))
                .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.borderless)
    }

    private func perform(_ action: MarginOutputDestinationAction) {
        switch action {
        case .sendTestNote: sendTestNote()
        case .pause: coordinator.setEnabled(id, false)
        case .startDelivery: coordinator.setEnabled(id, true)
        case .tryAgain: tryAgain()
        // A lost folder can't be started until it is reselected; the picker is the page's own.
        case .reselectFolder: chooseFolder()
        }
    }

    private func sendTestNote() {
        Task { await coordinator.sendTestNote(to: id) }
    }

    private func tryAgain() {
        Task { await coordinator.retry() }
    }

    // MARK: Obsidian

    private func obsidianSection(_ row: MarginOutputCoordinator.Row) -> some View {
        Section {
            // Linked notes (#4727): links to the source, its publisher and people, for Obsidian's graph.
            Toggle(isOn: Binding(
                get: { row.destination.linksNotes },
                set: { on in withMotion(.easeOut(duration: 0.45)) { coordinator.setLinks(of: id, linksNotes: on) } }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Link notes for Obsidian")
                    Text(MarginNoteCoverage.linkNotesLine)
                        .font(.footnote)
                        .foregroundStyle(AppColors.secondaryText)
                }
            }
            .accessibilityIdentifier("settings.marginOutput.linkNotes")
            if !dynamicTypeSize.isAccessibilitySize {
                ObsidianLinksPreview(linked: row.destination.linksNotes, people: row.destination.linksNotes && row.destination.createsPersonNotes)
            }
            if row.destination.linksNotes {
                Toggle(isOn: Binding(
                    get: { row.destination.createsPersonNotes },
                    set: { coordinator.setLinks(of: id, createsPersonNotes: $0) }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Notes for people you mention")
                        Text(MarginNoteCoverage.personNotesLine)
                            .font(.footnote)
                            .foregroundStyle(AppColors.secondaryText)
                    }
                }
                .accessibilityIdentifier("settings.marginOutput.personNotes")
                .transition(.opacity.combined(with: .offset(y: 8)))
            }
        } header: {
            Text("Obsidian")
        } footer: {
            Text(MarginNoteCoverage.editedNotesFooter)
        }
    }

    // MARK: Notes and what each holds

    /// #6004's two pictures, in the card that leads an older folder's page (#5551). Picking one switches this folder
    /// over to the new notes; it keeps writing where it did and the choice applies to later Margins only. The Shape list
    /// that set the same thing is gone.
    private func switchCard(_ row: MarginOutputCoordinator.Row) -> some View {
        OlderFolderSwitchCard(coordinator: coordinator, id: id, destination: row.destination)
    }

    private func eachNoteSection(_ row: MarginOutputCoordinator.Row) -> some View {
        Section {
            Picker("Margins", selection: Binding(
                get: { row.destination.scope },
                set: { coordinator.setContent(of: id, scope: $0) }
            )) {
                Text("All Margins").tag(MarginOutputDestination.Scope.all)
                Text("Starred only").tag(MarginOutputDestination.Scope.starred)
            }
            // A whole-source note is built from fixed options, so the passage and spoken-words choices do nothing there.
            if row.destination.shape == .eachMargin {
                Toggle("Passage around each Margin", isOn: Binding(
                    get: { row.destination.includesContext },
                    set: { coordinator.setContent(of: id, includesContext: $0) }
                ))
                Picker("Spoken words", selection: Binding(
                    get: { row.destination.text },
                    set: { coordinator.setContent(of: id, text: $0) }
                )) {
                    Text("Cleaned up").tag(MarginOutputDestination.TextChoice.cleaned)
                    Text("As recognized").tag(MarginOutputDestination.TextChoice.original)
                }
            }
        } header: {
            Text("In each note")
        } footer: {
            if row.destination.shape == .eachMargin {
                Text(MarginNoteCoverage.eachNoteFooter)
            }
        }
    }
}

struct ListeningEditionImportScreen: View {
    @EnvironmentObject private var model: Gate1AppModel
    @State private var json = ""
    @State private var edition: ListeningEdition?
    @State private var message = ""
    @State private var messageIsFailure = false
    @State private var choosingFile = false
    @State private var replaceMap = false
    @State private var notifications = ""
    @State private var notificationsFailed = false
    /// Files chosen but not imported yet, already decoded so each row shows its title or its error (#1472).
    @State private var picked: [ListeningEditionBatch.Entry] = []
    @State private var nextEntryID = 0
    @State private var results: [ListeningEditionBatch.Line] = []
    @State private var loadingForReview = false
    @State private var isImporting = false
    @FocusState private var editingJSON: Bool
    private static let pastedEntryID = -1

    /// What the last Preview or Import said: the message from Preview or a failed import, else one line per file imported.
    private var resultLines: [(text: String, isFailure: Bool)] {
        if !message.isEmpty { return [(message, messageIsFailure)] }
        return results.map { ($0.message, $0.outcome.isFailure) }
    }

    private var hasPastedJSON: Bool { !json.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    /// What the pinned button will import: every valid chosen file, plus the pasted JSON when there is any.
    private var importCount: Int { picked.filter(\.isValid).count + (hasPastedJSON ? 1 : 0) }

    var body: some View {
        Form {
            Section {
                Button("Enable Ready Notifications") {
                    Task {
                        do {
                            notifications = try await ListeningReadyNotifications.requestPermission() ? "Notifications enabled for completed audio." : "Notifications are off. You can change this in system Settings."
                            notificationsFailed = false
                        } catch {
                            notifications = "Notifications could not be enabled."
                            notificationsFailed = true
                        }
                    }
                }
                if !notifications.isEmpty { StatusMessageText(message: notifications, isFailure: notificationsFailed) }
                Button("Choose JSON Files") { choosingFile = true }
                if !picked.isEmpty {
                    ForEach(picked) { entry in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.name).font(.subheadline.weight(.semibold))
                            if entry.isValid { Text(entry.detail).font(.footnote).foregroundStyle(AppColors.secondaryText) }
                            else { FailureMessageLabel(entry.detail).font(.footnote) }
                            if let loaded = entry.edition {
                                Button("Review on its own") { review(loaded, id: entry.id) }.font(.footnote).buttonStyle(.borderless)
                            }
                        }
                        .accessibilityElement(children: .contain)
                    }
                    .onDelete { picked.remove(atOffsets: $0) }
                }
                TextEditor(text: $json).frame(minHeight: 140, maxHeight: 240)
                    .accessibilityLabel("Listening edition JSON")
                    .focused($editingJSON)
                    .onChange(of: json) { _, _ in
                        // Loading a file for review sets the editor text and its preview together.
                        if loadingForReview { loadingForReview = false; return }
                        edition = nil; replaceMap = false
                    }
                Button("Preview") {
                    editingJSON = false
                    do { edition = try ListeningEdition.decode(Data(json.utf8)); message = "" }
                    catch { message = ListenerErrorText.message(for: error); messageIsFailure = true }
                }
            } footer: {
                Text("Use Make Listening Map Prompt, your chosen model, then Assemble Listening Edition in Shortcuts. Import the result here or with Import Listening Edition. Choose several files to import them together; Preview is optional. No model request is made during import.")
            }
            if let edition {
                Section(edition.title) {
                    Text("\(edition.text.count) source characters · \(edition.scenes.count) scenes")
                    Text("Supplied by: \(edition.generator)").font(.caption)
                    Text(edition.overview)
                    ForEach(Array(edition.scenes.enumerated()), id: \.offset) { _, scene in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(scene.title).bold(); Text(scene.description); Text(scene.summary).font(.caption)
                        }
                    }
                    Toggle("Replace existing map for this exact source", isOn: $replaceMap)
                    Text("Replacing applies when this is the only edition you import.").font(.caption).foregroundStyle(AppColors.secondaryText)
                }
            }
        }
        .navigationTitle("Listening Edition")
        // Pinned, so Import never needs a scroll, at any screen size or text size.
        // The result sits right above the button, so a tap is never answered below the fold (#2063).
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 8) {
                if !resultLines.isEmpty {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(Array(resultLines.enumerated()), id: \.offset) { _, line in
                                StatusMessageText(message: line.text, isFailure: line.isFailure)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 140)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("listeningEdition.result")
                }
                Button(action: { Task { await importAll() } }) {
                    Text(ListeningEditionBatch.buttonTitle(count: importCount))
                        .font(.headline).frame(maxWidth: .infinity, minHeight: 44)
                }
                .filledActionButton()
                .disabled(importCount == 0 || isImporting)
                .accessibilityIdentifier("listeningEdition.import")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(.bar)
        }
        .onChange(of: resultLines.map { $0.text }) { _, texts in
            #if canImport(UIKit)
            if !texts.isEmpty { UIAccessibility.post(notification: .announcement, argument: texts.joined(separator: " ")) }
            #endif
        }
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.json], allowsMultipleSelection: true) { result in
            do {
                let urls = try result.get()
                let firstID = nextEntryID
                nextEntryID += urls.count
                results = []
                message = ""
                // Read and decoded off the main thread (#2510); the rows appear when they are ready.
                Task { @MainActor in
                    let entries = await Task.detached(priority: .userInitiated) {
                        urls.enumerated().map { ListeningEditionBatch.Entry.reading(url: $1, id: firstID + $0) }
                    }.value
                    picked.append(contentsOf: entries)
                }
            } catch { message = ListenerErrorText.message(for: error); messageIsFailure = true }
        }
    }

    /// Moves one chosen file into the editor with its preview, where the replace toggle lives.
    private func review(_ loaded: ListeningEdition, id: Int) {
        guard let data = try? loaded.encoded(), let text = String(data: data, encoding: .utf8) else { return }
        if json != text { loadingForReview = true }
        json = text
        edition = loaded
        replaceMap = false
        picked.removeAll { $0.id == id }
        message = ""
    }

    private func importAll() async {
        // The edition files are read and written off the main thread (#2510), so a second tap could arrive mid-import.
        guard !isImporting else { return }
        isImporting = true
        defer { isImporting = false }
        editingJSON = false
        var entries = picked
        if hasPastedJSON {
            entries.append(ListeningEditionBatch.Entry(id: Self.pastedEntryID, name: "Pasted JSON", data: Data(json.utf8)))
        }
        results = []
        message = ""
        // One edition is imported and opened, as it always was. Several are saved where the listener is.
        if entries.count == 1, let single = entries[0].edition {
            let replace = entries[0].id == Self.pastedEntryID && replaceMap
            if await model.importListeningEdition(single, replaceMap: replace) { picked = []; json = ""; edition = nil; replaceMap = false }
            else { message = model.lastError ?? "The edition could not be imported."; messageIsFailure = true }
            return
        }
        let lines = await model.importListeningEditions(entries)
        results = lines
        let done = Set(lines.filter { $0.outcome.isSuccess }.map(\.id))
        // What imported leaves the list; what did not stays, so it can be fixed, reviewed on its own, or removed.
        picked.removeAll { done.contains($0.id) }
        if done.contains(Self.pastedEntryID) { json = ""; edition = nil; replaceMap = false }
    }
}

struct ReadLaterScreen: View {
    @EnvironmentObject private var model: Gate1AppModel
    @StateObject private var connection = ReadLaterModel()
    var body: some View {
        Form {
            Section("Service") {
                Picker("Service", selection: $connection.service) {
                    ForEach(ReadLaterService.allCases, id: \.self) { Text($0.title).tag($0) }
                }.onChange(of: connection.service) { _, _ in connection.selectService() }
                ReadLaterTokenRows(connection: connection)
                if connection.connected {
                    Button("Refresh") { connection.refresh() }.disabled(connection.isLoading)
                    Button("Disconnect", role: .destructive) {
                        // Readwise is also where Margins are sent; a later connection is a new destination (#1467).
                        let wasReader = connection.service == .reader
                        if connection.disconnect(), wasReader { model.readwiseHighlightSync.destinationDisconnected() }
                    }
                }
                Text(connection.service == .reader
                     ? "Reader requires a Readwise account. This view lists Later articles with available text. PDFs, books and highlights are not imported by this adapter."
                     : "Raindrop has a free bookmark account. For personal setup, create an integration and paste its test token. Articles are fetched from their original websites; saved paid/offline copies are not used.")
                    .font(.footnote).foregroundStyle(AppColors.secondaryText)
                if let symbol = connection.statusSymbol {
                    Label(connection.status, systemImage: symbol.rawValue).font(.footnote)
                } else {
                    StatusMessageText(message: connection.status, isFailure: connection.statusIsFailure)
                }
            }
            if connection.service == .reader && connection.connected {
                ReadwiseHighlightSection(sync: model.readwiseHighlightSync)
            }
            Section("Choose Articles") {
                if let line = connection.emptyArticlesLine {
                    // Only "No articles loaded. <failure>" is a failure; the other lines are guidance.
                    if connection.connected, connection.failure != nil, !connection.isLoading {
                        FailureMessageLabel(line).font(.footnote)
                    } else {
                        Text(line).font(.footnote).foregroundStyle(AppColors.secondaryText)
                    }
                }
                ForEach(connection.documents) { document in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(document.title).font(.headline)
                        Text(URL(string: document.url)?.host ?? "Article").font(.caption)
                        Button("Add to Spoken Margins") { model.importReadLaterDocument(document) }
                            .disabled(model.isImportingReadLater)
                    }
                }
                if connection.nextCursor != nil {
                    Button("Load More") { connection.refresh(more: true) }.disabled(connection.isLoading)
                }
            }
        }.navigationTitle("Read Later")
    }
}

/// The token field and Connect, shared by Read Later and the "My notes, Readwise" step of #4672, which shows only these.
struct ReadLaterTokenRows: View {
    @ObservedObject var connection: ReadLaterModel
    var onConnect: () -> Void = {}

    var body: some View {
        AppSecureField("Access token", text: $connection.token).textInputAutocapitalization(.never).autocorrectionDisabled()
        Link("Get an access token", destination: URL(string: connection.service == .reader ? "https://readwise.io/access_token" : "https://app.raindrop.io/settings/integrations")!)
        Button("Connect") {
            onConnect()
            connection.connect()
        }
        .disabled(connection.isLoading)
    }
}

struct ReadwiseHighlightSection: View {
    @ObservedObject var sync: ReadwiseHighlightSync
    var body: some View {
        Section("Send Margins") {
            Toggle("Send Margins to Readwise", isOn: $sync.enabled)
                .onChange(of: sync.enabled) { _, _ in sync.enabledChanged() }
            if !sync.status.isEmpty { StatusMessageText(message: sync.status, isFailure: sync.statusIsFailure) }
            Text(MarginNoteCoverage.readwiseLead + ": the passage around it, your Margin as the note, filed under the article or episode. Margins are checked once a minute while the app is open. Private feed links are never sent.")
                .font(.footnote).foregroundStyle(AppColors.secondaryText)
        }
    }
}

struct ListeningEditionScenes: View {
    @EnvironmentObject private var model: Gate1AppModel
    let edition: ListeningEdition
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Imported Listening Map").font(.headline)
            Text("Supplied by \(edition.generator). Descriptions and summaries are user-supplied.").font(.caption).foregroundStyle(AppColors.secondaryText)
            ForEach(Array(edition.scenes.enumerated()), id: \.offset) { index, scene in
                VStack(alignment: .leading, spacing: 5) {
                    Text(scene.title).bold()
                    Text(scene.description)
                    DisclosureGroup("Summary") { Text(scene.summary) }
                    Button("Go to Scene") { model.jumpToChapter(edition.listeningMap().chapters[index]) }
                }
            }
        }
    }
}
