import SwiftUI
import SessionKit
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#endif

struct ExperienceAddSourceFlow: View {
    @EnvironmentObject private var model: Gate1AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var selectedRoute: AddSourceRoute
    @State private var showsRoutePicker = true
    @State private var fileRequest: FileRequest?
    @State private var showsFileImporter = false
    @State private var textImportError: String?
    /// What the last Files pick could not import, shown under the Files button (#2373).
    @State private var fileImportError: String?
    /// Live session (#1989, #2481, prototype).
    @State private var showsLiveSession = false
    @State private var showsSpokenNote = false
    @FocusState private var focusedField: Field?

    private enum Field { case link, title, text }
    /// `anotherQuickFolder`: Add Another Folder (#3770 Design PR 5).
    private enum FileRequest { case files, quickFolder, anotherQuickFolder }

    /// Closes the sheet and opens the podcast catalog's search by name; nil hides the button (#1784).
    private let onSearchPodcasts: (() -> Void)?

    init(initialRoute: AddSourceRoute, onSearchPodcasts: (() -> Void)? = nil) {
        _selectedRoute = State(initialValue: initialRoute)
        self.onSearchPodcasts = onSearchPodcasts
    }

    var body: some View {
        NavigationStack {
            Group {
                if let googleDoc = model.googleDocSteps {
                    // A private Google Doc: the copy steps take the sheet's place until Back or Close (#2998).
                    GoogleDocCopyStepsView(bottomAccessory: GoogleDocOpenButton(documentURL: googleDoc) { dismiss() })
                } else if showsPinnedTextAction {
                    ScrollView {
                        pastedTextSource
                            .padding(20)
                            .frame(maxWidth: 720)
                            .frame(maxWidth: .infinity)
                    }
                } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let review = model.sourceLinkCandidateReview {
                        candidateReview(review)
                    } else if showsRoutePicker {
                        routePicker
                    } else {
                        routeContent
                    }
                }
                .padding(20)
                .frame(maxWidth: 720)
                .frame(maxWidth: .infinity)
            }
                }
            }
            .contentMargins(
                .bottom,
                showsPinnedTextAction ? 16 : Build23ExperiencePolishLayout.addSourceBottomClearance,
                for: .scrollContent
            )
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if showsPinnedTextAction {
                    pastedTextActions
                } else if showsPasteAndGo {
                    PasteAndGoBar { dismiss() }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .background(AppColors.bone)
            // The copy steps' large title is their only heading (#2998).
            .navigationTitle(model.googleDocSteps != nil ? "" : (showsPinnedTextAction ? "Add Text" : "Add to Library"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if model.googleDocSteps != nil {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            model.googleDocSteps = nil
                            model.resetSourceLinkImportState()
                            showsRoutePicker = true
                        } label: {
                            Image(systemName: "chevron.left")
                        }
                        .accessibilityLabel("Back to Add to Library")
                        .accessibilityIdentifier("googleDoc.steps.back")
                    }
                } else if showsRouteBack {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            focusedField = nil
                            showsRoutePicker = true
                        } label: {
                            Image(systemName: "chevron.left")
                        }
                        .accessibilityLabel("Choose a different source type")
                        .accessibilityIdentifier("addSource.route.back")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Close") { dismiss() }
                }
                // Not while the Live Session or Spoken Note cover is up: this Done clears only this sheet's own
                // fields, and it showed over the cover's keyboard doing nothing (#3547).
                if !showsPinnedTextAction && !showsLiveSession && !showsSpokenNote {
                    ToolbarItemGroup(placement: .keyboard) {
                        Spacer()
                        Button("Done") { focusedField = nil }
                    }
                }
            }
            .fileImporter(
                isPresented: $showsFileImporter,
                allowedContentTypes: allowedContentTypes,
                allowsMultipleSelection: fileRequest == .files,
                onCompletion: handleFileImport
            )
            .onChange(of: model.sourceLinkImportState) { _, state in
                if state == "success" { dismiss() }
            }
            .onAppear {
                model.resetSourceLinkImportState()
                model.isAddSourceSheetShowing = true
            }
            .onDisappear {
                model.googleDocSteps = nil
                model.isAddSourceSheetShowing = false
            }
        }
        // Every way in fits at the large detent without scrolling (#3217); a half-height sheet would hide some of them.
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .accessibilityIdentifier("addSource.sheet")
        // On the sheet's outermost view, not on the tile picker: the picker sits in a branch that gives way to the link
        // review or a chosen route, and a cover on a view that leaves dismisses with it, so a screen still in use
        // closed or was built again (#4091).
        .trackedFullScreenCover(isPresented: $showsLiveSession, onDismiss: { dismiss() }) {
            LiveSessionView(model: model).equatable()
        }
        .trackedFullScreenCover(isPresented: $showsSpokenNote, onDismiss: { dismiss() }) {
            SpokenNoteRecordingView().environmentObject(model)
        }
    }

    private var pastedTextActions: some View {
        // Keep both controls in one inset: a separate floating keyboard toolbar
        // can overlap the primary action at accessibility sizes on iOS 27.
        VStack(spacing: 8) {
            Button {
                model.importTextItem(startListening: false)
                textImportError = model.lastError
                if textImportError == nil { dismiss() }
            } label: {
                Label(dynamicTypeSize.isAccessibilitySize ? "Add" : "Add to Library", systemImage: "plus")
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(model.importText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityLabel("Add to Library")
            .accessibilityIdentifier("create.start.button")
            if focusedField != nil {
                HStack {
                    Spacer()
                    Button { focusedField = nil } label: { Text("Done").minimumTapTarget() }
                }
                .tint(AppColors.evergreen)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .frame(maxWidth: 720)
        .frame(maxWidth: .infinity)
        .background(AppColors.bone)
    }

    private var showsPinnedTextAction: Bool {
        !showsRoutePicker && selectedRoute == .pastedText && model.sourceLinkCandidateReview == nil
    }

    /// Every route page (Link, Paste Text, Quick Folder) uses this one toolbar back, so iOS draws its glass circle (#4954).
    private var showsRouteBack: Bool {
        !showsRoutePicker && model.sourceLinkCandidateReview == nil
    }

    /// Paste & go sits in the bottom inset of the route picker, in thumb reach at the medium detent (#145).
    private var showsPasteAndGo: Bool {
        showsRoutePicker && model.sourceLinkCandidateReview == nil && model.googleDocSteps == nil
    }

    private var routePicker: some View {
        VStack(alignment: .leading, spacing: 14) {
            // The sheet's own title already says "Add to Library"; the heading asks the question the tiles answer (#4612).
            Text("What would you like to add?")
                .font(.title2.weight(.bold))
                .screenTitle()
                .foregroundStyle(AppColors.text)
            let firstSession = model.isFirstSessionOn
            let tiles = AddSourcePresentation.tiles(canSearchPodcasts: onSearchPodcasts != nil, firstSession: firstSession)
            // One column at accessibility sizes: two columns broke headline titles mid-word (#1934).
            LazyVGrid(columns: dynamicTypeSize.isAccessibilitySize ? [GridItem(.flexible())] : [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                // The first session (#5873) draws Import from Files full width under the two podcast tiles.
                ForEach(tiles.filter { $0 != .spokenNote && !(firstSession && $0 == .importFromFiles) }) { tile in
                    routeTile(tile, firstSession: firstSession)
                }
            }
            if firstSession, tiles.contains(.importFromFiles) {
                routeTile(.importFromFiles, firstSession: true)
            }
            if FirstSession.shows(.spokenNote, isOn: firstSession, ownMarginCount: 0) {
                // Spoken Note sits in a slim row of its own under the grid, so the six tiles above keep their rows and
                // every way in still fits on screen (#3217, #3108).
                Button { choose(.spokenNote) } label: {
                    HStack(spacing: 12) {
                        Image(systemName: AddSourceTile.spokenNote.systemImage)
                            .font(.title3)
                            .foregroundStyle(AppColors.evergreen)
                            .frame(width: 40, height: 40)
                            .background(AppColors.softGreen, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(AddSourceTile.spokenNote.title)
                                .font(.headline)
                                .foregroundStyle(AppColors.text)
                            Text(AddSourceTile.spokenNote.detail)
                                .font(.caption)
                                .foregroundStyle(AppColors.secondaryText)
                        }
                        .multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(AppColors.panel, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay { RoundedRectangle(cornerRadius: 18).stroke(AppColors.border) }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("addSource.route.\(AddSourceTile.spokenNote.rawValue)")
            }
            if let fileImportError {
                FailureMessageLabel(fileImportError)
                    .accessibilityIdentifier("document.import.error")
            }
        }
    }

    private func routeTile(_ tile: AddSourceTile, firstSession: Bool) -> some View {
        Button { choose(tile) } label: {
            VStack(alignment: .leading, spacing: 8) {
                Image(systemName: tile.systemImage)
                    .font(.title3)
                    .foregroundStyle(AppColors.evergreen)
                    .frame(width: 40, height: 40)
                    .background(AppColors.softGreen, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .accessibilityHidden(true)
                Text(tile.title)
                    .font(.headline)
                    .foregroundStyle(AppColors.text)
                    .multilineTextAlignment(.leading)
                Text(tile.detail(firstSession: firstSession))
                    .font(.caption)
                    .foregroundStyle(AppColors.secondaryText)
                    .multilineTextAlignment(.leading)
            }
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: 124, alignment: .topLeading)
            .background(AppColors.panel, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 18).stroke(AppColors.border) }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("addSource.route.\(tile.rawValue)")
    }

    /// A tile either swaps the sheet to its page, opens the Files picker, closes the sheet to search the catalog,
    /// or starts a Live Session.
    private func choose(_ tile: AddSourceTile) {
        switch tile {
        case .importFromFiles:
            presentFileImporter(.files)
        case .findPodcast:
            focusedField = nil
            onSearchPodcasts?()
        case .liveSession:
            showsLiveSession = true
        case .spokenNote:
            showsSpokenNote = true
        case .linkOrPodcast, .pastedText, .quickFolder:
            guard let route = tile.route else { return }
            selectedRoute = route
            showsRoutePicker = false
        }
    }

    @ViewBuilder
    private var routeContent: some View {
        switch selectedRoute {
        case .linkOrPodcast: linkSource
        case .pastedText: pastedTextSource
        case .importFromFiles: filesSource
        case .quickFolder: quickFolderSource
        }
    }

    private var linkSource: some View {
        ExperienceSurface(tint: AppColors.evergreen) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Link or Podcast").font(.headline)
                AppTextField("Podcast, RSS, audio, or web URL", text: $model.sourceLinkURL)
                    .textFieldStyle(.roundedBorder)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .textContentType(.URL)
                    .keyboardType(.URL)
                    .focused($focusedField, equals: .link)
                    .accessibilityIdentifier("sourceLink.url.field")
                HStack {
                    Button {
                        model.pasteSourceLinkFromClipboard()
                    } label: {
                        Label("Paste", systemImage: "doc.on.clipboard")
                    }
                    .buttonStyle(.bordered)
                    Spacer()
                    Button {
                        focusedField = nil
                        _ = model.beginSourceLinkImportFromForm(startSession: false)
                    } label: {
                        if model.isResolvingSourceLink {
                            ProgressView()
                        } else {
                            Label("Add to Library", systemImage: "plus")
                        }
                    }
                    .filledActionButton()
                    .disabled(model.sourceLinkURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.isResolvingSourceLink)
                    // The label is swapped for a bare spinner while the link resolves; the name sits on the Button so it
                    // never goes blank for VoiceOver (#5036).
                    .accessibilityLabel(model.isResolvingSourceLink ? "Adding to Library" : "Add to Library")
                    .accessibilityIdentifier("sourceLink.import.button")
                }
                SourceLinkImportStatusView()
                Text("Adding a source never replaces what is already in Now Playing.")
                    .font(.caption)
                    .foregroundStyle(AppColors.secondaryText)
            }
        }
    }

    private var pastedTextSource: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                AppTextField("Title (optional)", text: $model.importTitle)
                    .textFieldStyle(.roundedBorder)
                    .focused($focusedField, equals: .title)
                    .accessibilityIdentifier("create.title.field")
            }
            Button {
                model.pasteImportTextFromClipboard()
                textImportError = model.lastError
                guard textImportError == nil else { return }
                model.importTextItem(startListening: false)
                textImportError = model.lastError
                if textImportError == nil { dismiss() }
            } label: {
                Label("Paste & Add", systemImage: "doc.on.clipboard")
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: 44)
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("create.pasteAndAdd.button")
            Text("Text")
                .font(.headline)
            Text("Paste or type your text below. You can edit it before adding.")
                .font(.caption)
                .foregroundStyle(AppColors.secondaryText)
            TextEditor(text: $model.importText)
                .font(.body)
                .scrollContentBackground(.hidden)
                .frame(height: dynamicTypeSize.isAccessibilitySize ? 220 : 180)
                .focused($focusedField, equals: .text)
                .padding(8)
                .background(AppColors.panel, in: RoundedRectangle(cornerRadius: 12))
                .overlay { RoundedRectangle(cornerRadius: 12).stroke(AppColors.border) }
                .accessibilityLabel("Source text")
                .accessibilityIdentifier("create.text.editor")
            if let textImportError {
                FailureMessageLabel(textImportError)
                    .font(.subheadline)
            }
        }
        .tint(AppColors.evergreen)
    }

    private var filesSource: some View {
        ExperienceSurface {
            VStack(alignment: .leading, spacing: 12) {
                Button {
                    presentFileImporter(.files)
                } label: {
                    Label("Choose Files", systemImage: "folder.badge.plus").frame(minHeight: 44).contentShape(Rectangle())
                }
                .filledActionButton()
                .accessibilityIdentifier("files.import.button")
                Text("Documents and books stay local and retain authored structure when the format provides it. Audiobooks are copied into app-owned storage and protected from automatic eviction. A Listening Edition collection (.json) or a Margins packet (.spokenmargins) can be chosen here too.")
                    .font(.caption)
                    .foregroundStyle(AppColors.secondaryText)
                if let fileImportError {
                    FailureMessageLabel(fileImportError)
                        .accessibilityIdentifier("document.import.error")
                }
            }
        }
    }

    private var quickFolderSource: some View {
        ExperienceSurface {
            VStack(alignment: .leading, spacing: 12) {
                Text("Quick Folder").font(.headline)
                Text(model.quickAccessFolderName)
                    .foregroundStyle(AppColors.secondaryText)
                // Where it is, once a scan has learned it, so two folders with the same name can be told apart (#3770).
                if let location = model.quickAccess.status().settingsLocationLine {
                    Text(location)
                        .font(.footnote)
                        .foregroundStyle(AppColors.secondaryText)
                        .accessibilityIdentifier("quickFolder.location")
                }
                Button("Choose Folder", systemImage: "folder.badge.plus") {
                    presentFileImporter(.quickFolder)
                }
                .filledActionButton()
                .accessibilityIdentifier("quickFolder.choose.button")
                Text(QuickFolderStatus.addSheetFootnote)
                    .font(.footnote)
                    .foregroundStyle(AppColors.secondaryText)
                // Entry 1 is the folder above, as with one folder; each other folder follows as its own section (#3770 Design PR 5).
                let folders = model.quickAccess.folders
                if let first = folders.first {
                    quickFolderFiles(model.quickAccess.newestFiles(in: first.id))
                }
                ForEach(folders.dropFirst()) { folder in
                    Divider()
                    let status = model.quickAccess.status(of: folder.id)
                    Text(status.displayName).font(.headline)
                    if let location = status.settingsLocationLine {
                        Text(location)
                            .font(.footnote)
                            .foregroundStyle(AppColors.secondaryText)
                    }
                    quickFolderFiles(model.quickAccess.newestFiles(in: folder.id))
                }
                if !folders.isEmpty {
                    if model.quickAccess.canAddFolder {
                        Button(QuickFolderStatus.addAnotherTitle, systemImage: "folder.badge.plus") {
                            presentFileImporter(.anotherQuickFolder)
                        }
                        .accessibilityIdentifier("quickFolder.addAnother.button")
                    } else {
                        Text(QuickFolderStatus.limitFootnote)
                            .font(.footnote)
                            .foregroundStyle(AppColors.secondaryText)
                    }
                }
            }
        }
    }

    /// One folder's newest files, each a tap to add.
    @ViewBuilder private func quickFolderFiles(_ files: [QuickAccessFile]) -> some View {
        if !files.isEmpty {
            Divider()
            ForEach(files) { file in
                Button {
                    model.importQuickAccessFile(file)
                    dismiss()
                } label: {
                    HStack {
                        Image(systemName: "doc.text")
                            .accessibilityHidden(true)
                        VStack(alignment: .leading) {
                            Text(file.name).font(.headline)
                            Text(file.modifiedAtDescription)
                                .font(.caption)
                                .foregroundStyle(AppColors.secondaryText)
                        }
                        Spacer()
                        Image(systemName: "plus")
                            .accessibilityHidden(true)
                    }
                    .frame(minHeight: 44)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func candidateReview(_ review: SourceLinkCandidateReviewState) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Choose the matching episode")
                .font(.title2.weight(.bold))
                .screenTitle()
                .foregroundStyle(AppColors.text)
                .accessibilityIdentifier("sourceLink.candidateReview.sheet")
            Text("More than one public episode matches this link.")
                .font(.subheadline)
                .foregroundStyle(AppColors.secondaryText)
            ForEach(Array(review.result.candidates.enumerated()), id: \.offset) { index, candidate in
                Button {
                    model.selectSourceLinkCandidate(candidate)
                } label: {
                    ExperienceSurface {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(candidate.title).font(.headline)
                            if let show = candidate.showTitle { Text(show).foregroundStyle(AppColors.secondaryText) }
                            Text("\(Int((candidate.confidence * 100).rounded()))% match")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(AppColors.secondaryText)
                        }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("sourceLink.candidate.\(index)")
            }
            Button(role: .cancel, action: model.cancelSourceLinkCandidateReview) { Text("Cancel").minimumTapTarget() }
        }
    }

    /// One picker for everything the Files tile takes; `AddFromFilesPlan` routes each pick by its file type.
    private var allowedContentTypes: [UTType] {
        switch fileRequest {
        case .files, .none:
            Self.filesContentTypes
        case .quickFolder, .anotherQuickFolder:
            [.folder]
        }
    }

    private static let filesContentTypes: [UTType] = [
        // Documents and books, and Listening Edition collections (`.json`) and folders of them.
        UTType(filenameExtension: "md") ?? .plainText, .plainText, .pdf, UTType(filenameExtension: "epub") ?? .data, .json, .folder,
        // Meeting transcripts (#2997): WebVTT, SubRip (declared in Info.plist; the system has no type for it) and Word.
        // `.txt` is plain text above. The fallbacks keep each pickable if a type ever failed to register.
        UTType("org.w3.webvtt") ?? UTType(filenameExtension: "vtt") ?? .plainText,
        UTType("com.spokenmargins.subrip") ?? UTType(filenameExtension: "srt") ?? .plainText,
        // Audiobooks.
        .mp3, .mpeg4Audio, .mpeg4Movie, UTType(filenameExtension: "m4b") ?? .audio,
        // A Margins packet. The app exports this type; the fallback keeps the picker usable if it ever failed to register.
        UTType("com.spokenmargins.package") ?? UTType(filenameExtension: AddFromFilesPlan.packetExtension) ?? .data,
    ] + wordContentTypes

    /// A Word document that isn't a transcript is a document item (#4594). An old `.doc` is pickable so the import can say
    /// how to make it a `.docx`, rather than sit greyed out with no reason.
    static let wordContentTypes: [UTType] = [
        UTType("org.openxmlformats.wordprocessingml.document") ?? UTType(filenameExtension: "docx") ?? .data,
        UTType("com.microsoft.word.doc") ?? UTType(filenameExtension: "doc") ?? .data,
    ]

    /// What the pick screen's document tile takes (#5602): a PDF or a Word document.
    static let documentContentTypes: [UTType] = [.pdf] + wordContentTypes

    private func presentFileImporter(_ request: FileRequest) {
        focusedField = nil
        fileImportError = nil
        fileRequest = request
        showsFileImporter = true
    }

    /// Sends each picked file the way its type goes (#3217): a packet to the review, an audio file to the audiobook
    /// import, a collection, folder or document to the document import, which is what the old tiles did. A mixed pick
    /// runs every part. The sheet closes unless the document import could not take something, and then it says what.
    private func routeFilePick(_ picked: [URL]) {
        let plan = AddFromFilesPlan(picking: picked) { url in
            url.hasDirectoryPath || ((try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true)
        }
        guard !plan.isEmpty else { return }
        // An EPUB goes in alone. Say so before anything else starts, so a re-pick does not meet the audio or packet
        // that already began importing.
        if plan.documents.count > 1, plan.documents.contains(where: { $0.pathExtension.lowercased() == "epub" }) {
            model.reportImportFailure(ExperienceFileImportError.epubMustBeImportedAlone)
            return
        }
        fileImportError = nil
        for packet in plan.packets { model.stageSpokenMarginsPackageImportInBackground(from: packet) }
        for audio in plan.audio { model.importAudiobookFile(url: audio, openWhenFinished: false) }
        if plan.documentsAndCollections.isEmpty {
            dismiss()
        } else {
            importDocumentsAndCollections(plan.documentsAndCollections)
        }
    }

    /// A picked folder becomes a collection (#3769, owner's decision 2026-11-19), and so does a link list with a title
    /// picked on its own. Any other Listening Edition (`.json`) goes to the edition import, like a PDF added from here:
    /// it lands in the Library and nothing opens (#2373). Everything else goes the way it always did. The sheet closes
    /// unless something could not be imported, and then it says what, under the Files button. Collections fill in
    /// after the sheet has closed, one at a time, each with its own banner when it is done.
    private func importDocumentsAndCollections(_ picked: [URL]) {
        let folders = picked.filter { $0.hasDirectoryPath || ((try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true) }
        let files = picked.filter { url in !folders.contains(url) }
        let editionURLs = files.filter { $0.pathExtension.lowercased() == "json" }
        let urls = files.filter { $0.pathExtension.lowercased() != "json" }
        fileImportError = nil
        guard !editionURLs.isEmpty || !folders.isEmpty else { importDocuments(urls, closes: !picked.isEmpty); return }
        // The edition files are read off the main thread (#2510), so the rest waits for them.
        Task { @MainActor in
            // A `.json` file that says it is a structured link list (#3767) adds its links, or becomes a collection
            // when it has a title; any other `.json` file goes to the edition import as before. Only the file's own
            // `schemaVersion` decides, never its name.
            let split = await model.splitLinkLists(from: editionURLs).splittingCollections()
            let picks = split.rest
            let editionImportRuns = picks.needsEditionImport(foldersPicked: false)
            var linkResult: (allImported: Bool, message: String?) = (true, nil)
            if !picks.isEmpty { linkResult = await model.importLinkLists(picks, noteFolderTruncation: !editionImportRuns) }
            var editionsImported = true
            if editionImportRuns {
                editionsImported = await model.importListeningEditionFiles(picks.others)
            }
            let allImported = linkResult.allImported && editionsImported
            if !allImported { fileImportError = editionsImported ? linkResult.message : (model.lastError ?? linkResult.message) }
            model.hangTelemetry.labels.scoped("addSheet.documentImport") { importDocuments(urls, closes: allImported) }
            // Outside the sheet's life: the model runs the imports, and the sheet may already be gone.
            let lists = split.collections
            let app = model
            Task { @MainActor in
                for folder in folders { await app.importFolderAsCollection(folder) }
                for found in lists {
                    guard let url = found.url, let title = found.collectionTitle else { continue }
                    await app.importLinkListAsCollection(url, list: found.list, title: title)
                }
            }
        }
    }

    private func importDocuments(_ urls: [URL], closes: Bool) {
        var closes = closes
        let epubURLs = urls.filter { $0.pathExtension.lowercased() == "epub" }
        if epubURLs.isEmpty, !urls.isEmpty {
            // A transcript file is read by its own rule first; the rest of the pick is imported as before (#2997).
            model.importFilesWithTranscriptRule(urls: urls, route: .init(securityScopedURLs: urls))
        } else if urls.count == 1, let epubURL = epubURLs.first {
            model.importEPUBFile(url: epubURL, openWhenFinished: false)
        } else if !urls.isEmpty {
            model.reportImportFailure(ExperienceFileImportError.epubMustBeImportedAlone)
            closes = false
        }
        if closes { dismiss() }
    }

    private func handleFileImport(_ result: Result<[URL], Error>) {
        let request = fileRequest
        fileRequest = nil
        switch result {
        case .success(let urls):
            switch request {
            case .files:
                routeFilePick(urls)
            case .quickFolder:
                if let url = urls.first { model.configureQuickAccessFolder(url: url) }
            case .anotherQuickFolder:
                if let url = urls.first { model.addQuickAccessFolder(url: url) }
            case .none:
                model.reportImportFailure(ExperienceFileImportError.missingRequest)
            }
        case .failure(let error):
            model.reportImportFailure(error)
        }
    }
}

private enum ExperienceFileImportError: LocalizedError {
    case missingRequest
    case epubMustBeImportedAlone

    var errorDescription: String? {
        switch self {
        case .missingRequest:
            "File import completed without an active request."
        case .epubMustBeImportedAlone:
            "Choose one EPUB at a time, or select PDFs and text documents together."
        }
    }
}
