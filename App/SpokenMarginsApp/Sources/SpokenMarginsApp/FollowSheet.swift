import SessionKit
import SwiftUI

/// Following's plus (#3205): one sheet that does one job, following a show. Paste follows a copied link at once and
/// the banner offers Undo; Browse opens the catalog; Papers from Zotero or PubMed follows a reading list or a search (#4341, #5201); Import from
/// Apple Podcasts opens its Shortcut's guide (#4290); Import from another app opens the file picker. Read Later and
/// Listening Edition imports live in Settings, Import & Export. A link to a list of shows opens its "Add <list>"
/// preview instead (#4046 PR 7a).
struct FollowSheet: View {
    @EnvironmentObject private var model: Gate1AppModel
    @EnvironmentObject private var catalogDrawer: CatalogDrawerModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    /// Closes this sheet and opens the catalog, which is presented from the root view.
    let browse: () -> Void
    /// The Lists screen's **Add a list by link** opens the sheet with the field focused.
    var focusesField = false
    /// A list's address already found (pasted from Following's empty state): its preview opens at once.
    var initialListURL: URL? = nil
    @State private var isFollowing = false
    /// A list's address the last paste or Follow found: its preview is pushed.
    @State private var listURL: URL?
    @FocusState private var fieldFocused: Bool
    /// Why nothing was followed. The app's banner sits behind a sheet, so the line shows here.
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        run { await model.followFromClipboard() }
                    } label: {
                        Label(ClubsFeature.built ? ClubWords.followPasteLabel : ListLinkWords.pasteLabel, systemImage: "doc.on.clipboard")
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    }
                    .disabled(isFollowing)
                    .accessibilityHint(ListLinkWords.pasteHint)
                    .accessibilityIdentifier("sources.follow.paste")
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) {
                            feedURLField
                            followButton
                        }
                        VStack(alignment: .leading, spacing: 10) {
                            feedURLField
                            followButton
                        }
                    }
                    FollowCandidateChoices(choose: { candidate in
                        run { await model.followCandidateWithUndo(candidate) }
                    })
                } footer: {
                    if let problem {
                        Text(problem)
                            .foregroundStyle(AppColors.text)
                            .accessibilityIdentifier("sources.follow.problem")
                    } else {
                        Text(ListLinkWords.fieldFooter)
                            .accessibilityIdentifier("sources.follow.footer")
                    }
                }
                Section {
                    Button(action: browse) {
                        Label("Browse podcasts and writers", systemImage: "square.grid.2x2")
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    }
                    .accessibilityIdentifier("sources.browseCatalog")
                    // #4341, #5201: a reading list from Zotero or a PubMed search, followed as papers.
                    NavigationLink {
                        FollowPapersScreen(done: { dismiss() })
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Label("Papers from Zotero or PubMed", systemImage: "doc.text.magnifyingglass")
                            Text("Follow a reading list")
                                .font(.footnote)
                                .foregroundStyle(AppColors.secondaryText)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    }
                    .accessibilityIdentifier("sources.followPapers")
                    if let makeOPMLImport = catalogDrawer.makeOPMLImport {
                        #if !SPOKEN_MARGINS_LEGACY
                        // This sheet closes once the Shortcut's link is taken: the drawer the preview opens in can't
                        // present over it when the Shortcut brings the listener back (#4290).
                        ApplePodcastsImportRow(closeHostWhenOpened: { dismiss() })
                            .accessibilityIdentifier("sources.importApplePodcasts")
                        #endif
                        NavigationLink {
                            // Done closes this sheet too, back to Following and its new shows (#5052): popping back
                            // here left a sheet whose only way out was Cancel, which reads as undoing the follow.
                            OPMLImportScreen(importer: makeOPMLImport(), opensFilePickerOnAppear: true, onDone: { dismiss() })
                        } label: {
                            Label("Import from another app", systemImage: "square.and.arrow.down")
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        }
                        .accessibilityIdentifier("sources.importOPML")
                    }
                }
                // A book club (#1799, Design "Follow sheet"): the last card. The New book club sheet opens from the root
                // view once this sheet is gone. Its own view observes the clubs, so the switch read while the sheet is
                // up draws it.
                StartClubCard(clubs: model.clubs) {
                    dismiss()
                    model.clubs.isStartSheetPresented = true
                }
            }
            .background(AppColors.bone)
            .scrollContentBackground(.hidden)
            .listStyle(.insetGrouped)
            .accessibilityIdentifier("sources.manageFeeds.screen")
            .navigationTitle(FollowPasteDecision.sheetTitle(clubs: ClubsFeature.built))
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(isPresented: Binding(get: { listURL != nil }, set: { if !$0 { listURL = nil } })) {
                if let listURL {
                    ListLinkPreviewScreen(model: model, url: listURL, includeInto: nil) { _ in dismiss() }
                        .id(listURL)
                }
            }
            .task {
                if let initialListURL, listURL == nil { listURL = initialListURL }
                guard focusesField else { return }
                try? await Task.sleep(for: .milliseconds(450))
                fieldFocused = true
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }
                        .accessibilityIdentifier("sources.follow.cancel")
                }
            }
        }
        // Start a book club and a pasted invite open their sheet from the root once this one has closed (#1799).
        .onAppear {
            model.clubs.holdsSheets = true
            model.clubs.readSwitchIfUnread() // an offline first look at Following must not hide Start all launch
        }
        .onDisappear { model.clubs.holdsSheets = false }
    }

    private var feedURLField: some View {
        AppTextField(ClubsFeature.built ? ClubWords.followFieldPlaceholder : "Paste an RSS feed link", text: $model.followedSourceURL)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .textContentType(.URL)
            .keyboardType(.URL)
            .submitLabel(.go)
            .focused($fieldFocused)
            .onSubmit { run { await model.followTypedLink() } }
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(AppColors.panel, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 14).stroke(AppColors.border) }
            .accessibilityIdentifier("sources.follow.url")
    }

    private var followButton: some View {
        Button { run { await model.followTypedLink() } } label: {
            Text("Follow").frame(minHeight: 46).contentShape(Rectangle())
        }
            .filledActionButton()
            .disabled(isFollowing || model.followedSourceURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityIdentifier("sources.follow.button")
    }

    /// One follow at a time. The sheet closes once the show is followed, so the banner and the new row show.
    private func run(_ follow: @escaping () async -> Gate1AppModel.FollowLinkOutcome) {
        guard !isFollowing else { return }
        isFollowing = true
        problem = nil
        Task {
            let outcome = await follow()
            isFollowing = false
            switch outcome {
            case .followed: dismiss()
            case .needsChoice: problem = Gate1AppModel.chooseFeedMessage
            case .stopped(let line): problem = line
            case .list(let url): listURL = url
            case .club: dismiss()
            }
        }
    }
}

/// The Follow sheet's "Start a book club" card (#1799), drawn once the server's switch reads as on.
private struct StartClubCard: View {
    @ObservedObject var clubs: ClubCoordinator
    let start: () -> Void

    var body: some View {
        if clubs.isOffered {
            Section {
                Button(action: start) {
                    HStack(spacing: 12) {
                        ClubAvatarView(faces: [], size: 32)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(ClubWords.followRowTitle)
                                .foregroundStyle(AppColors.text)
                            Text(ClubWords.followRowFootnote)
                                .font(.footnote)
                                .foregroundStyle(AppColors.secondaryText)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(AppColors.secondaryText)
                            .accessibilityHidden(true)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("sources.startClub")
            }
        }
    }
}
