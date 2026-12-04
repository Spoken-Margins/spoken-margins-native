import SwiftUI
import SessionKit
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#endif

/// Settings › Import & Export › **Your AI** (#4683, Design 2b; rewritten for #5472, Design 2a): one round trip with the
/// listener's own AI (Claude, ChatGPT or another). "1 · Start a chat" shares the prompt, with the listening signals file
/// when the listener turns that on; "2 · Bring the list back" pastes the AI's reply (one tap, #5608) or picks its file, and says how the
/// last list went. Spoken Margins runs no AI here and sends nothing to one; nothing on the screen fetches.
///
/// Its words are `YourAIWords`, the prompt is `AssistantSetupPrompt`, a paste is decided by
/// `ClipboardLinkOffer.pasteResult(for:surface:)`, a chosen file by `YourAIWords.readFile`, and "Last list" is
/// `LinkListArrivalRecord`, each host-tested in SessionKit. It observes only the Quick Folder's state and the arrival's
/// phase, never the whole model, so a model publish while audio renders doesn't redraw the form under the listener's typing.
///
/// There is no "Queue New Quick Folder Files" switch here, though the Design placed one: the owner decided on 2026-11-17
/// to remove that setting (#4274), so a list the AI saves in the Quick Folder waits on Following like any new file.
struct YourAISettingsScreen: View {
    let model: Gate1AppModel
    @ObservedObject private var quickAccess: QuickAccessFolderState
    /// What the brief is for. It stays on this iPhone and goes into the prompt only when copied or shared.
    @AppStorage(AssistantSetupPrompt.notesDefaultsKey) private var notes = ""
    /// Whether Share with Your AI also carries the listening signals file. Off until the listener turns it on.
    @AppStorage("aiShareSignalsV1") private var includeSignals = false
    /// The last list that arrived, as `LinkListArrivalRecord` stores it; read live so the row updates while open.
    @AppStorage(LinkListArrivalRecord.defaultsKey) private var lastArrivalData: Data?
    @State private var isPreparingShare = false
    @State private var sharedWithoutSignals = false
    @State private var paste = PasteRow.idle
    @State private var isChoosingFile = false
    /// The New shows sheet (#5474): three questions, the brief, and the Paste that brings the collection back.
    @State private var isShowingBrief = false
    /// A pasted collection's follow preview, pushed on this screen's own stack (#5474). Not the catalog drawer: this
    /// screen is also pushed inside "Where should this go?", a sheet the root can't present the drawer over.
    @State private var collectionPreview: OPMLImportModel?

    /// What the "Paste your AI's reply" row shows.
    private enum PasteRow: Equatable {
        case idle
        case reading
        case added
        case refused(String)
    }

    init(model: Gate1AppModel) {
        self.model = model
        _quickAccess = ObservedObject(wrappedValue: model.quickAccess)
    }

    var body: some View {
        Form {
            newShowsSection
            Section {
                Text(YourAIWords.intro)
            }
            startSection
            bringBackSection
            marginsSection
        }
        .navigationTitle("Your AI")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { sharedWithoutSignals = false }
        .background {
            // The paste row and Choose a File… follow their own read, as Paste & go's bar and the Library card do (#5472).
            LinkListPhaseWatcher(arrival: model.linkListArrival, surface: .yourAI) { phase in
                guard paste == .reading else { return }
                switch phase {
                case .added:
                    paste = .added
                    // A collection from the listener's AI opens its preview at once (#5474, Design 2d), unless the New
                    // shows sheet pasted it and shows the preview itself.
                    if !isShowingBrief, let key = model.linkListArrival.read?.aiListKey { openCollection(key) }
                case .refused(let message): paste = .refused(message)
                case .idle: paste = .idle
                case .reading: break
                }
            }
        }
        .fileImporter(isPresented: $isChoosingFile, allowedContentTypes: [.json, .plainText]) { result in
            guard case .success(let url) = result else { return }
            begin(model.importAIReplyFile(url))
        }
        // A sheet with the large detent covers the mini-player and the tab bar, so its pinned buttons stay clear.
        .navigationDestination(isPresented: Binding(
            get: { collectionPreview != nil },
            set: { if !$0 { collectionPreview = nil } }
        )) {
            if let collectionPreview {
                OPMLImportScreen(importer: collectionPreview, onDone: { self.collectionPreview = nil })
                    .id(ObjectIdentifier(collectionPreview))
                    .miniPlayerKeepOut()
            }
        }
        .trackedSheet(isPresented: $isShowingBrief) {
            AIBriefFlow(model: model)
                .presentationDetents([.large])
        }
    }

    /// Opens the waiting collection `key` that this screen's Paste row brought in.
    private func openCollection(_ key: String) {
        guard let importer = model.makeAIFollowListImport(key: key) else { return }
        importer.onShowCollection = { listID in
            collectionPreview = nil
            model.showFollowingCollection(listID)
        }
        collectionPreview = importer
    }

    // MARK: New shows (#5474, Design 2026-12-03)

    /// The first thing on Your AI names the result: "New shows · Ask your AI for a collection to follow".
    private var newShowsSection: some View {
        Section {
            Button {
                isShowingBrief = true
            } label: {
                HStack(spacing: 12) {
                    Circle()
                        .fill(AppColors.softGreen)
                        .frame(width: 40, height: 40)
                        .overlay {
                            Image(systemName: AIBriefJob.rowSymbol)
                                .foregroundStyle(AppColors.evergreen)
                        }
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(AIBriefJob.rowTitle)
                            .font(.headline)
                            .foregroundStyle(AppColors.text)
                        Text(AIBriefJob.rowDetail)
                            .font(.footnote)
                            .foregroundStyle(AppColors.secondaryText)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(AppColors.secondaryText)
                        .accessibilityHidden(true)
                }
                // A borderless button in a `Form` row only takes taps on its label's own size (#1436).
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(AIBriefJob.rowAccessibilityLabel)
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("yourAI.newShows")
        }
    }

    // MARK: 1 · Start a chat

    private var startSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Text(YourAIWords.notesLabel)
                    .font(.subheadline)
                // `AppTextField` draws its placeholder in the app's contrast-checked colour (AppColorUsageGuardTests).
                AppTextField("This month I'm learning about soil. Homework: chapter 4 of Dirt.", text: $notes, axis: .vertical)
                    .lineLimit(2...8)
                    .accessibilityLabel(YourAIWords.notesLabel)
                    .accessibilityIdentifier("yourAI.notes")
                    .onChange(of: notes) { _, newValue in
                        // Typing stops at the prompt's limit; a paste is cut to it.
                        if newValue.count > AssistantSetupPrompt.maxNotesCharacters {
                            notes = String(newValue.prefix(AssistantSetupPrompt.maxNotesCharacters))
                        }
                    }
                Text("Optional. It stays on this iPhone and goes into the prompt only when you copy or share it.")
                    .font(.footnote)
                    .foregroundStyle(AppColors.secondaryText)
            }
            VStack(alignment: .leading, spacing: 6) {
                Toggle(YourAIWords.includeSignals, isOn: $includeSignals)
                    .accessibilityIdentifier("yourAI.includeSignals")
                Text(YourAIWords.includeSignalsCaption)
                    .font(.footnote)
                    .foregroundStyle(AppColors.secondaryText)
            }
            VStack(alignment: .leading, spacing: 6) {
                Button {
                    shareWithYourAI()
                } label: {
                    HStack {
                        Label(YourAIWords.share, systemImage: "square.and.arrow.up")
                            .fixedSize(horizontal: false, vertical: true)
                        if isPreparingShare {
                            Spacer(minLength: 8)
                            ProgressView()
                        }
                    }
                    // A borderless button in a `Form` row only takes taps on its label's own size (#1436).
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .disabled(isPreparingShare)
                .accessibilityIdentifier("yourAI.share")
                if sharedWithoutSignals {
                    Text(YourAIWords.noSignalsYet)
                        .font(.footnote)
                        .foregroundStyle(AppColors.secondaryText)
                        .accessibilityIdentifier("yourAI.noSignalsYet")
                }
            }
            Button {
                copyPrompt()
                model.reportConfirmation(YourAIWords.copiedConfirmation(signalsOn: includeSignals))
            } label: {
                Label(YourAIWords.copyPrompt, systemImage: "doc.on.doc")
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityIdentifier("yourAI.copyPrompt")
        } header: {
            Text(YourAIWords.startHeader)
        } footer: {
            Text(YourAIWords.startFooter)
        }
    }

    /// The prompt as of now: today's date, the listener's notes, and the Quick Folder's name once one is chosen.
    private func promptText() -> String {
        let status = folderStatus
        return AssistantSetupPrompt.make(
            date: Date(), notes: notes, quickFolderName: status.hasFolder ? status.name : nil, offersStops: GoodPartsLabs.isOn())
    }

    /// Copies the prompt and starts expecting the AI's reply, with the change count of this copy, so the prompt itself
    /// never reads as the reply on the Library card.
    private func copyPrompt() {
        #if canImport(UIKit)
        UIPasteboard.general.string = promptText()
        AIReplyExpectation.start(changeCount: UIPasteboard.general.changeCount)
        #endif
    }

    /// Share with Your AI (Design 2a): copies the prompt first, so a target that takes only the file still leaves the
    /// prompt ready to paste, then opens one share sheet with the prompt and, when the switch is on and anything is
    /// recorded, the signals file. A double tap builds one file and opens one sheet (the button is disabled meanwhile).
    private func shareWithYourAI() {
        guard !isPreparingShare else { return }
        sharedWithoutSignals = false
        let prompt = promptText()
        copyPrompt()
        guard includeSignals else { return presentShare(prompt: prompt, signalsFileURL: nil) }
        isPreparingShare = true
        Task { @MainActor in
            let url = await model.listeningSignals.exportFileURL()
            isPreparingShare = false
            sharedWithoutSignals = url == nil
            presentShare(prompt: prompt, signalsFileURL: url)
        }
    }

    private func presentShare(prompt: String, signalsFileURL: URL?) {
        #if canImport(UIKit)
        ShareFilePresenter.present(items: ShareFilePresenter.yourAIItems(prompt: prompt, signalsFileURL: signalsFileURL)) {
            // The sheet's own Copy is still the prompt, not the reply; a cancelled sheet keeps the window open.
            AIReplyExpectation.recordChangeCount(UIPasteboard.general.changeCount)
        }
        #endif
    }

    // MARK: 2 · Bring the list back

    private var folderStatus: QuickFolderStatus { quickAccess.status() }

    private var bringBackSection: some View {
        let status = folderStatus
        return Section(YourAIWords.bringBackHeader) {
            pasteRow
            Button {
                isChoosingFile = true
            } label: {
                Label(YourAIWords.chooseFile, systemImage: "doc")
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .disabled(paste == .reading)
            .accessibilityIdentifier("yourAI.chooseFile")
            VStack(alignment: .leading, spacing: 6) {
                LabeledContent("Quick Folder") {
                    if status.cantOpen {
                        Label(QuickFolderStatus.cantOpenTitle, systemImage: QuickFolderStatus.cantOpenSymbol)
                    } else {
                        Text(status.hasFolder ? status.displayName : QuickFolderStatus.noneChosen)
                    }
                }
                .accessibilityIdentifier("yourAI.quickFolder")
                QuickFolderPickerButton(
                    hasWorkingFolder: status.hasFolder && !status.cantOpen,
                    choose: { model.configureQuickAccessFolder(url: $0) },
                    failed: { model.reportImportFailure($0) }
                )
                .buttonStyle(.borderless)
                Text(YourAIWords.quickFolderCaption)
                    .font(.footnote)
                    .foregroundStyle(AppColors.secondaryText)
            }
            VStack(alignment: .leading, spacing: 4) {
                LabeledContent("Last list", value: lastListValue)
                if let line = LinkListArrivalRecord.resultLine(lastRecord) {
                    Text(line)
                        .font(.footnote)
                        .foregroundStyle(AppColors.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("yourAI.lastList")
        }
    }

    /// "Paste your AI's reply": one full-width row that reads the clipboard itself when tapped (#5608). It used the
    /// system `PasteButton`, which drew nothing on the owner's iPhone, so the row read as a label and Choose a File… was
    /// the only way in. Reading the clipboard directly may bring up iOS's own "Allow Paste" alert; the listener can set
    /// Paste from Other Apps to Allow in iOS Settings. It takes lists only: never text, never a single link.
    private var pasteRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                pasteFromClipboard()
            } label: {
                HStack {
                    // At the largest text sizes the label wraps instead of ending in "…" (#5646); so does every
                    // other row label on this screen.
                    Label(paste == .reading ? YourAIWords.readingList : YourAIWords.pasteReply, systemImage: "doc.on.clipboard")
                        .fixedSize(horizontal: false, vertical: true)
                    if paste == .reading {
                        Spacer(minLength: 8)
                        ProgressView()
                            .accessibilityHidden(true)
                    }
                }
                // A borderless button in a `Form` row only takes taps on its label's own size (#1436).
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .disabled(paste == .reading)
            .accessibilityLabel(paste == .reading ? YourAIWords.readingListSpoken : YourAIWords.pasteReply)
            .accessibilityIdentifier("yourAI.pasteReply")
            switch paste {
            case .added:
                Label(LinkListArrivalRecord.resultLine(lastRecord) ?? "Added.", systemImage: "checkmark")
                    .font(.footnote)
                    .foregroundStyle(AppColors.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("yourAI.pasteReply.result")
            case .refused(let message):
                // Attention, not danger: nothing was lost (#4050; danger colours are for destructive acts).
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(.subheadline)
                    .foregroundStyle(AppColors.ochreText)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("yourAI.pasteReply.message")
            case .idle, .reading:
                EmptyView()
            }
        }
    }

    /// Reads the clipboard on the tap (iOS may ask "Allow Paste" first) and hands the text to the same paste path the
    /// Library card uses. The read stays outside the hang label: a waiting "Allow Paste" alert is the listener's time.
    private func pasteFromClipboard() {
        guard paste != .reading else { return }
        #if canImport(UIKit)
        let pasteboard = UIPasteboard.general
        let content = pasteboard.string ?? pasteboard.url?.absoluteString
        #else
        let content: String? = nil
        #endif
        model.hangTelemetry.labels.scoped("yourAIPaste") {
            begin(model.pasteAIReply(content, surface: .yourAI))
        }
    }

    /// What the row shows right after a paste or a chosen file: reading (then the arrival's phase moves it on) or why
    /// nothing was added.
    private func begin(_ outcome: Gate1AppModel.PasteAndGoOutcome) {
        switch outcome {
        case .readingLinkList:
            paste = .reading
            AccessibilityNotification.Announcement(YourAIWords.readingListSpoken).post()
        case .notAdded(let message):
            paste = .refused(message)
            AccessibilityNotification.Announcement(message).post()
        case .resolvingLink, .addedText, .openingShareLink:
            // Not reachable: the Your AI surface takes lists only.
            paste = .idle
        }
    }

    private var lastRecord: LinkListArrivalRecord? { lastArrivalData.flatMap(LinkListArrivalRecord.decode) }

    private var lastListValue: String {
        LinkListArrivalRecord.lastListValue(lastRecord) { date in
            let formatter = DateFormatter()
            formatter.dateStyle = .medium
            formatter.timeStyle = .short
            formatter.doesRelativeDateFormatting = true
            return formatter.string(from: date)
        }
    }

    // MARK: Your Margins' words

    /// Export Listening Signals left this screen (the switch above replaces it); it stays in Settings › Privacy & Legal.
    private var marginsSection: some View {
        Section(YourAIWords.marginsHeader) {
            Text(YourAIWords.marginsWords)
        }
    }
}
