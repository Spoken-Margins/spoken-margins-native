import SessionKit
import SessionKitFeeds
import SwiftUI

/// Following (#1865): one row per followed show, newest episode first, with "N new", a play button for the
/// newest unplayed episode; the row opens the show's own screen, and a show with nothing to play ends in ›.
/// Quiet shows sit in a collapsed group at the bottom. The plus opens the Follow sheet (#3205): Paste, Browse and Import from another app. Pull down to refresh.
///
/// It does not watch `Gate1AppModel`: it reads what it shows through a `ScreenInputsFeed`, so a model publish that
/// leaves the list as it was does not rebuild it while the listener scrolls (#4028). The tab bar redraws on every publish
/// and shows it with `.equatable()`: it is equal to its last copy while the model is the same one, so the tab bar's
/// redraw stops here. Without that, a hosted run drew it once per publish all the same (36 runs for 20).
struct ExperienceSourcesScreen: View, Equatable {
    let model: Gate1AppModel
    @StateObject private var feed: ScreenInputsFeed<Inputs>
    @Environment(\.isEdgeSwipePreview) private var isEdgeSwipePreview
    @EnvironmentObject private var catalogDrawer: CatalogDrawerModel
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    /// A show row's queue button reads the queue as it is now (#4044).
    @ObservedObject private var playQueue = PlayQueueState.shared
    /// The shows the listener's own AI suggested (#4683): its own object, so a new suggestion redraws the row.
    @ObservedObject private var aiSuggestions: AIFollowSuggestionsModel
    /// Named collections the listener's AI made, waiting for the listener to choose their shows (#5474).
    @ObservedObject private var aiLists: AIFollowListsModel

    /// Following's follow flow lives on its own sheet so this tab stays a list of shows (#141, #3205).
    @State private var isShowingFollowSheet = false
    /// Browse opens the catalog sheet, which sits on the root view: the Follow sheet closes first.
    @State private var opensCatalogAfterFollowSheet = false
    /// The Quick Folder whose files are open (#3770 Design PR 5: one row, and one screen, per folder).
    @State private var shownQuickFolderID: QuickFolderList.Entry.ID?
    @State private var path: [String] = []
    @State private var isQuietExpanded = false
    /// The follow lists (#4046). Empty until the first read finishes, so Following then shows All with no chips.
    @ObservedObject private var listsState = FollowListsState.shared
    /// The chip that is selected: a list's id, or nil for All. It lives here, not in `Gate1AppModel`, lasts while the
    /// app runs, and returns to All at launch and when its list is deleted (Default 15 of #4046).
    @State private var selectedListID: String?
    /// List links and rule suggestions (#4046 PR 7, 12): the chips' link mark and the cards above the rows.
    @ObservedObject private var linksState = ListLinksState.shared
    @ObservedObject private var suggestionsState = RuleSuggestionsState.shared
    /// The list a chip's **Share list** is sharing, when it has rules to offer first (PR 5, 13).
    @State private var sharingList: ShareCollectionContents?
    /// A list's address pasted from the empty state: the Follow sheet opens on its preview (#4046 PR 7a).
    @State private var followSheetListURL: URL?
    /// The show whose "Lists for <show>" sheet is open.
    @State private var listsSheetShow: FeedSubscription?
    /// The Lists screen is pushed from the toolbar's Lists button, and a list's own screen from a chip's Edit list (PR 3).
    @State private var isShowingLists = false
    /// The Lists screen pushes Rules on its own (#4050): a reply from the listener's AI opens it there.
    @State private var isShowingRules = false
    @State private var editingList: FollowListEditTarget?
    /// The empty list whose "Add shows to <list>" sheet is open.
    @State private var addingShowsToList: FollowList?
    /// Each followed show's artwork (#773), read from the coordinator's side file.
    @State private var artwork = FollowingArtworkCache()

    /// A friend with Margins on more than one item, whose items are open.
    @State private var openFriend: FollowingFriends.Friend?
    /// Followed reading lists (#4341): their own object, so a refresh redraws their rows and nothing else.
    @ObservedObject private var papers = PaperSourcesState.shared
    /// The reading list whose screen is open.
    @State private var openPapers: String?
    /// Book clubs (#1799): their own object, so a check or a mute redraws the club rows.
    @ObservedObject private var clubs: ClubCoordinator

    /// The shows are pushed inside this stack, so the list is not destroyed when one opens and keeps its own place
    /// (#2395). It takes no scroll binding from the root: the tab bar redraws on every model publish, and a fresh binding
    /// each time could count as a change and redraw this screen anyway (#4028).
    init(model: Gate1AppModel) {
        self.model = model
        _feed = StateObject(wrappedValue: ScreenInputsFeed(model: model, read: Inputs.init))
        _aiSuggestions = ObservedObject(wrappedValue: model.aiFollowSuggestionsModel)
        _aiLists = ObservedObject(wrappedValue: model.aiFollowListsModel)
        _clubs = ObservedObject(wrappedValue: model.clubs)
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        #if DEBUG
        ScreenRedrawProbe.recordEqualityCheck("following")
        #endif
        return lhs.model === rhs.model
    }

    /// Everything the list shows from the model. A publish that changes none of it leaves the screen alone.
    struct Inputs: Equatable {
        var list: FollowingShowList
        var feedRows: [FollowingFeed.Row]
        var showsEmptyState: Bool
        /// The show list has loaded once; reading lists are drawn only after, like friends (#3753).
        var showsLoaded: Bool
        var hasFollowCandidates: Bool
        var isOfflineSnapshot: Bool
        /// Each Quick Folder's name, location, problem and new-file count (#3770), in Following's order, so a row redraws when
        /// its folder is renamed, moved, can't be opened or gains a file.
        var quickFolders: [QuickFolderRow]
        var entryImports: FollowedEntryImports
        var subscriptionIDs: [String]
        /// What `FollowingByList` needs to tell which rows are in a list.
        var subscriptions: [FeedSubscription]
        var isRefreshingFollowedSources: Bool
        /// What each club row draws from the model's shared rows (#1799): its new count, second line and faces. Hearing a
        /// club Margin changes no friend row (club layers are left out of them), so without this the row kept its count.
        var clubRows: [ClubRowDrawn]

        struct ClubRowDrawn: Equatable {
            var clubId: String
            var newCount: Int
            var subtitle: String
            var faces: [ClubFeed.Face]
        }

        /// One Quick Folder's row on Following.
        struct QuickFolderRow: Equatable, Identifiable {
            var id: QuickFolderList.Entry.ID
            var name: String
            var path: String?
            var problem: QuickFolderStatus.Problem?
            var fileCount: Int

            /// The words for the row. It shows no check time, so the clock doesn't matter here.
            var status: QuickFolderStatus {
                QuickFolderStatus(name: name, path: path, problem: problem, newCount: fileCount)
            }
        }

        @MainActor init(_ model: Gate1AppModel) {
            let friends = model.followingFriends
            list = model.followingShowListCache
            feedRows = model.followingFeedRows(friends: friends)
            showsEmptyState = model.followingShowsEmptyState(friends: friends)
            showsLoaded = model.followingShowListLoaded
            hasFollowCandidates = !model.followedSourceCandidates.isEmpty
            isOfflineSnapshot = model.selectedProfileId.contains("offline")
            // New files in each Quick Folder. They used to arrive in Following's stream; a folder is a place to open now.
            let counts = model.quickFolderNewFileCounts
            quickFolders = model.quickAccess.list.followingOrder.map { entry in
                QuickFolderRow(id: entry.id, name: entry.name, path: entry.path, problem: entry.problem, fileCount: counts[entry.id] ?? 0)
            }
            entryImports = model.followedEntryImports
            clubRows = ClubsFeature.built ? model.clubs.records.map { record in
                let drawn = model.clubPresentation(record)
                return ClubRowDrawn(clubId: record.clubId, newCount: drawn.newCount, subtitle: drawn.subtitle(), faces: drawn.faces)
            } : []
            subscriptionIDs = model.feedSubscriptions.map(\.id)
            subscriptions = model.feedSubscriptions
            isRefreshingFollowedSources = model.isRefreshingFollowedSources
        }
    }

    var body: some View {
        #if DEBUG
        let _ = ScreenRedrawProbe.record("following")
        #endif
        let inputs = feed.inputs
        // Book clubs sit among friends and shows; a muted one goes to Quiet (#1799). None in a build without clubs.
        let clubRows = ClubsFeature.built ? clubs.records.map(FollowingClubRow.init) : []
        // A followed reading list is following something (#4341), and so is a club, so the empty state waits for none.
        let showsEmptyState = FollowingFeed.showsEmptyState(
            FollowingFeed.showsEmptyState(showsEmpty: inputs.showsEmptyState, papersLoaded: papers.loaded, followsPapers: !papers.records.isEmpty),
            clubCount: clubRows.count)
        let selectedList = showsEmptyState ? nil : FollowingByList.resolvedSelection(selectedListID, in: listsState.lists)
        // Under a list chip only that list's shows are drawn; under All nothing changes (J13). Reading lists sit among
        // friends and shows under All, by the newest date a paper joined them, and are hidden under a chip like friends.
        let byList = FollowingByList.screen(
            selected: selectedList, lists: listsState.lists,
            feedRows: FollowingFeed.rows(
                FollowingFeed.rows(inputs.feedRows, splicingPapers: papers.visibleRows, showsLoaded: inputs.showsLoaded && papers.loaded),
                splicingClubs: clubRows, showsLoaded: inputs.showsLoaded && papers.loaded), shows: inputs.list,
            subscriptions: inputs.subscriptions
        )
        let quietPapers = selectedList == nil ? papers.quietRows : []
        let quietClubs = selectedList == nil ? FollowingFeed.quietClubs(clubRows) : []
        NavigationStack(path: $path) {
            let list = FollowingShowList(rows: inputs.list.rows, quiet: byList.quiet)
            List {
                if !listsState.lists.isEmpty, !showsEmptyState {
                    listChipRow(lists: listsState.lists)
                }
                // Under a chip whose collection also holds Library items: "In your Library · 12 saved" (#4343). Above the
                // cards and the pinned Quick Folder. Its own view, so this Equatable screen takes no new inputs.
                if let selectedList {
                    CollectionLinkRow(model: model, side: .following(listID: selectedList))
                        .experienceListBlock(horizontalSizeClass: horizontalSizeClass, verticalPadding: 4)
                }
                // The change card and the strongest suggestion, under the chips (#4046 PR 7b, 12).
                // Held as a whole too (#6512), so a row that comes with a redraw of this screen, its cards still waiting inside
                // it, is never an empty row that moves the rows under it.
                HoldsArrival(key: "following.cards", isPresent: !inputs.showsEmptyState && FollowingListCards.hasCards) {
                    FollowingListCards(model: model, subscriptions: inputs.subscriptions)
                }
                .experienceListBlock(horizontalSizeClass: horizontalSizeClass, verticalPadding: 4)
                // An item's Follow can find several feeds; the choice shows here too, not only on the follow screen.
                if inputs.hasFollowCandidates {
                    VStack(alignment: .leading, spacing: 10) { FollowCandidateChoices() }
                        .experienceListBlock(horizontalSizeClass: horizontalSizeClass)
                }
                // The offline line and the AI's suggestions come and go on their own: one arriving while Following shows
                // waits for the next visit, and the offline line keeps its room until then when it leaves (#6512).
                // The row's insets are outside the hold, so the room it keeps is the row's own height.
                HoldsArrival(key: "following.offline", isPresent: inputs.isOfflineSnapshot, keepsRoomWhenGone: true) {
                    Label("Showing the last local snapshot", systemImage: "wifi.slash")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(AppColors.secondaryText)
                }
                .experienceListBlock(horizontalSizeClass: horizontalSizeClass, verticalPadding: 4)
                // Above the Quick Folder, in the same pinned spot, under any list chip and above the empty state (#4683).
                let suggestionsRow = AIFollowSuggestionsRow.make(pending: aiSuggestions.pending(
                    excluding: Set(inputs.subscriptions.compactMap { FeedURLKey.make($0.source.canonicalURL) })))
                HoldsArrival(key: "following.aiSuggestions", isPresent: suggestionsRow != nil) {
                    if let suggestionsRow { aiSuggestionsRow(suggestionsRow) }
                }
                .experienceListBlock(horizontalSizeClass: horizontalSizeClass, verticalPadding: 4)
                // One row per collection the listener's AI made, newest first, under the suggestions (#5474, Design 2f).
                ForEach(aiLists.lists) { list in
                    aiListRow(list)
                        .experienceListBlock(horizontalSizeClass: horizontalSizeClass, verticalPadding: 4)
                }
                // A folder is listed with new files, and also when it can't be opened: a silent broken folder is what #3770 answers.
                ForEach(inputs.quickFolders.filter(\.status.isListedOnFollowing)) { folder in
                    quickFolderRow(folder.status, folderID: folder.id)
                        .experienceListBlock(horizontalSizeClass: horizontalSizeClass, verticalPadding: 4)
                }
                if showsEmptyState {
                    SMExperienceEmptyState(
                        systemImage: "dot.radiowaves.left.and.right",
                        title: "You’re not following anything yet",
                        detail: "Follow a podcast or a writer. Each show is one row here, with how many episodes are new.",
                        actionTitle: "Paste a feed link"
                    ) {
                        // A copied link is followed at once; otherwise the sheet opens ready for a link.
                        if case .follow = model.clipboardFollowDecision {
                            Task {
                                // Several feeds behind one link: the choice is on the sheet. A list opens its preview there.
                                switch await model.followFromClipboard() {
                                case .needsChoice: isShowingFollowSheet = true
                                case .list(let url):
                                    followSheetListURL = url
                                    isShowingFollowSheet = true
                                case .followed, .stopped, .club: break
                                }
                            }
                        } else {
                            isShowingFollowSheet = true
                        }
                    }
                    .experienceListBlock(horizontalSizeClass: horizontalSizeClass)
                }
                if let emptyListText = byList.emptyListText {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(emptyListText)
                            .font(.subheadline)
                            .foregroundStyle(AppColors.secondaryText)
                            .accessibilityIdentifier("sources.list.empty")
                        if let emptyList = listsState.lists.first(where: { $0.id == selectedListID }) {
                            Button("Add shows") { addingShowsToList = emptyList }
                                .accessibilityIdentifier("sources.list.addShows")
                        }
                    }
                    .experienceListBlock(horizontalSizeClass: horizontalSizeClass)
                }
                if let allQuietNote = byList.allQuietNote {
                    Text(allQuietNote)
                        .font(.subheadline)
                        .foregroundStyle(AppColors.secondaryText)
                        .accessibilityIdentifier("sources.list.allQuiet")
                        .experienceListBlock(horizontalSizeClass: horizontalSizeClass, verticalPadding: 4)
                }
                // Friends who sent Margins and followed shows in one list, newest first (#3291, #3343).
                ForEach(byList.rows) { row in
                    switch row {
                    case .friend(let friend): friendRow(friend)
                    case .show(let show): showRow(show)
                    case .papers(let row): paperSourceRow(row)
                    case .club(let row): clubRow(row.id)
                    }
                }
                if !list.quiet.isEmpty || !quietPapers.isEmpty || !quietClubs.isEmpty {
                    Section {
                        if isQuietExpanded {
                            ForEach(list.quiet) { row in showRow(row) }
                            ForEach(quietPapers) { row in paperSourceRow(row) }
                            ForEach(quietClubs) { row in clubRow(row.id) }
                        }
                    } header: {
                        quietHeader(title: "Quiet (\(list.quiet.count + quietPapers.count + quietClubs.count))")
                    }
                }
            }
            .background(AppColors.bone)
            .scrollContentBackground(.hidden)
            .listStyle(.plain)
            // The cards' "Changes to <list>" sheet and refusal alert open from here, outside the List (#5615).
            .listRowPresenterHost()
            .refreshable {
                await model.pullToRefreshFollowing()
                await papers.refresh(model: model, pulled: true)
            }
            .motionAnimation(.smooth(duration: 0.24), value: byList.rows.map(\.id))
            // A list of only Quiet shows opens its Quiet group, since that is all it has.
            .onChange(of: byList.opensQuietGroup) { _, opens in if opens { isQuietExpanded = true } }
            // Two all-Quiet lists in a row leave that value true, so a new selection opens the group too.
            .onChange(of: selectedListID) { _, _ in if byList.opensQuietGroup { isQuietExpanded = true } }
            // A deleted list can't stay selected.
            .onChange(of: listsState.lists) { _, lists in
                selectedListID = FollowingByList.resolvedSelection(selectedListID, in: lists)
            }
            // The Library's "In Following" line opens this collection's Following screen here (#4343). Not in the swipe's
            // preview copy of the tabs.
            .onReceive(CollectionLinkRouter.shared.$pending) { target in openLinkedList(target) }
            .onAppear { openLinkedList(CollectionLinkRouter.shared.pending) }
            // Under an edge swipe this is the screen the swipe lands on (#6276): what the preview skipped runs then.
            .onChange(of: isEdgeSwipePreview) { _, isPreview in if !isPreview { openLinkedList(CollectionLinkRouter.shared.pending) } }
            .task(id: isEdgeSwipePreview) {
                guard !isEdgeSwipePreview else { return }
                await model.reloadFollowLists()
                await model.reloadListLinks()
                await model.reloadRuleSuggestions()
                // A chip's "In your Library · N saved" counts the saved episodes of its shows (#5583).
                await model.refreshFollowingCollectionMembers()
            }
            .trackedSheet(item: $sharingList) { contents in
                ShareFollowListSheet(model: model, contents: contents, artwork: artwork)
            }
            .accessibilityIdentifier("sources.screen")
            .arrivalVisit(restartingOn: isEdgeSwipePreview)
            .navigationTitle("Following")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // One `ToolbarItem` per button, as Library and Margins do, never a `ToolbarItemGroup`: with the group, "Following"
                // sat at the leading edge while the other tabs centre their titles, even with only Lists and plus (#4955).
                // Refresh is the pull-down.
                // Hidden while the listener follows nothing, so the empty Following tab is unchanged.
                if !showsEmptyState {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(action: { isShowingLists = true }) {
                            Label(FollowListWords.listsTitle, systemImage: "list.bullet").labelStyle(.iconOnly)
                        }
                        .accessibilityLabel(FollowListWords.listsTitle)
                        .accessibilityIdentifier("sources.lists.button")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: { isShowingFollowSheet = true }) {
                        Label(FollowPasteDecision.sheetTitle(clubs: ClubsFeature.built), systemImage: "plus").labelStyle(.iconOnly)
                    }
                    .accessibilityLabel(FollowPasteDecision.sheetTitle(clubs: ClubsFeature.built))
                    .accessibilityHint(ClubsFeature.built
                        ? "Follow a feed, browse podcasts and writers, start a book club, or import from another app."
                        : "Follow a feed, browse podcasts and writers, or import from another app.")
                    .accessibilityIdentifier("sources.manageFeeds")
                }
            }
            .navigationDestination(for: String.self) { subscriptionID in
                ExperienceShowScreen(
                    subscriptionID: subscriptionID,
                    lookedAtOnOpen: model.followingLooked.lookedAt[subscriptionID],
                    artwork: artwork
                )
                .miniPlayerKeepOut()
            }
            .trackedSheet(isPresented: $isShowingFollowSheet, onDismiss: {
                followSheetListURL = nil
                guard opensCatalogAfterFollowSheet else { return }
                opensCatalogAfterFollowSheet = false
                catalogDrawer.present()
            }) {
                FollowSheet(browse: {
                    opensCatalogAfterFollowSheet = true
                    isShowingFollowSheet = false
                }, initialListURL: followSheetListURL)
                .environmentObject(model)
                .environmentObject(catalogDrawer)
            }
            .trackedSheet(item: $listsSheetShow) { subscription in
                FollowListPickerSheet(subscription: subscription)
                    .environmentObject(model)
            }
            .trackedSheet(item: $addingShowsToList) { list in
                FollowListAddShowsSheet(model: model, subscriptions: feed.inputs.subscriptions, listID: list.id)
            }
            .navigationDestination(isPresented: $isShowingLists) {
                FollowListsScreen(model: model, subscriptions: inputs.subscriptions, artwork: artwork, showsRules: $isShowingRules)
                    .miniPlayerKeepOut()
            }
            .navigationDestination(item: $editingList) { target in
                FollowListScreen(model: model, subscriptions: inputs.subscriptions, artwork: artwork, listID: target.id)
                    .miniPlayerKeepOut()
            }
            .navigationDestination(item: $openFriend) { friend in
                FollowingFriendItemsScreen(friend: friend)
                    .miniPlayerKeepOut()
            }
            .navigationDestination(item: $clubs.openClubId) { clubId in
                ClubScreen(model: model, clubId: clubId)
                    .miniPlayerKeepOut()
            }
            .task(id: isEdgeSwipePreview) { if !isEdgeSwipePreview { clubs.loadRecordsIfNeeded() } }
            .navigationDestination(item: $openPapers) { sourceID in
                FollowedPapersScreen(sourceID: sourceID)
                    .miniPlayerKeepOut()
            }
            .navigationDestination(item: $shownQuickFolderID) { folderID in
                QuickFolderFilesScreen(artwork: artwork, folderID: folderID)
                    .miniPlayerKeepOut()
            }
            .task(id: isEdgeSwipePreview) { if !isEdgeSwipePreview { model.refreshQuickAddFeed(force: false, trigger: .tabAppear) } } // the swipe's preview fetches nothing (#106)
            // Reading lists are read on the same open as the shows, at most every 30 minutes unless pulled (#4341).
            .task(id: isEdgeSwipePreview) { if !isEdgeSwipePreview { await papers.refresh(model: model, pulled: false) } }
            // The catalog gives followed shows their artwork (#773).
            .task(id: isEdgeSwipePreview) { if !isEdgeSwipePreview { await catalogDrawer.loadSnapshot() } }
            .background { FollowingShowRowsReload(model: model) }
            // Re-read the artwork when the shows, the catalog or a refresh changes it (#773).
            .task(id: ArtworkKey(
                subscriptionIDs: inputs.subscriptionIDs,
                hasCatalog: catalogDrawer.catalog != nil,
                isRefreshing: inputs.isRefreshingFollowedSources
            )) {
                guard let coordinator = model.followedSourceCoordinator else { return }
                artwork = await coordinator.followingArtwork(catalog: catalogDrawer.catalog)
            }
            .miniPlayerKeepOut()
        }
    }

    // MARK: Rows

    /// A book club's row (#1799): opens its club screen.
    @ViewBuilder
    private func clubRow(_ clubId: String) -> some View {
        if let record = clubs.record(clubId) {
            FollowingClubRowView(presentation: model.clubPresentation(record)) { clubs.openClubId = clubId }
                .listRowInsets(EdgeInsets(
                    top: 0,
                    leading: horizontalSizeClass == .regular ? 28 : 16,
                    bottom: 0,
                    trailing: horizontalSizeClass == .regular ? 28 : 16
                ))
                .listRowSeparator(.hidden)
                .listRowBackground(AppColors.bone)
        }
    }

    private func friendRow(_ friend: FollowingFriends.Friend) -> some View {
        FollowingFriendRowView(friend: friend) {
            if friend.items.count == 1, let item = friend.items.first {
                model.openItemFromTap(id: item.id)
            } else {
                openFriend = friend
            }
        }
        .listRowInsets(EdgeInsets(
            top: 0,
            leading: horizontalSizeClass == .regular ? 28 : 16,
            bottom: 0,
            trailing: horizontalSizeClass == .regular ? 28 : 16
        ))
        .listRowSeparator(.hidden)
        .listRowBackground(AppColors.bone)
    }

    /// What the show row's queue button does for its newest episode: Remove from Queue only when that episode is in the
    /// Library and queued; every other episode would be saved first, so it is Add to Queue (#4044).
    private func showRowQueueAction(_ row: FollowingShowRow) -> QueueRowAction? {
        if row.isNewestInLibrary {
            guard let itemId = row.playItemID else { return nil }
            return QueueRowAction.action(forItem: itemId, queuedItemIds: playQueue.itemIds)
        }
        return row.addEntryID == nil ? nil : .add
    }

    @ViewBuilder
    private func queueSwipeButton(_ row: FollowingShowRow) -> some View {
        if let action = showRowQueueAction(row) {
            Button { model.queueNewestEpisode(of: row) } label: {
                Label(action.title, systemImage: action.systemImage)
            }
            .tint(AppColors.swipeSlate)
            .accessibilityIdentifier("sources.show.\(row.id).queue")
        }
    }

    @ViewBuilder
    private func showRow(_ row: FollowingShowRow) -> some View {
        FollowingShowRowView(
            row: row,
            artworkURL: artwork.artworkURL(for: row.id),
            open: { path.append(row.id) },
            play: { model.playNewestEpisode(of: row) },
            add: { model.addPreviewedEpisode(of: row) },
            // A swipe Add shows "Adding…"; only a ▶ tap shows the ▶ spinner (#5328).
            isPlayStarting: feed.inputs.entryImports.isPlayStarting(row.playEntryID),
            isAdding: feed.inputs.entryImports.isAdding(row.newestEntryID),
            queueAction: showRowQueueAction(row),
            queue: { model.queueNewestEpisode(of: row) }
        )
        // Add the episode the row previews without opening the show (#2929), or Add to Queue, which saves it and queues it
        // (#4044). Once it is in the Library the second button is the only one: Add to Queue or Remove from Queue, and no
        // long swipe. A show with no episode offers no swipe.
        .swipeActions(edge: .leading, allowsFullSwipe: row.addEntryID != nil) {
            if row.addEntryID != nil {
                Button { model.addPreviewedEpisode(of: row) } label: {
                    Label("Add", systemImage: "plus.circle.fill")
                }
                .tint(AppColors.swipeEvergreen)
                .accessibilityIdentifier("sources.show.\(row.id).add")
                queueSwipeButton(row)
            } else if row.isNewestInLibrary, row.playItemID != nil {
                queueSwipeButton(row)
            } else if row.isNewestInLibrary {
                Button {} label: {
                    Label("In Library", systemImage: "checkmark.circle")
                }
                .disabled(true)
                .tint(AppColors.swipeSlate)
                .accessibilityIdentifier("sources.show.\(row.id).inLibrary")
            }
        }
        // Long press: the lists this show is in (#4046). The leading swipe actions above stay as they were.
        .contextMenu {
            if let subscription = followedSubscription(for: row) {
                Button { listsSheetShow = subscription } label: { Label("Collections…", systemImage: "list.bullet") }
            }
        }
        // The same action for VoiceOver and Switch Control, which can't long-press (#1917).
        .accessibilityActions {
            if let subscription = followedSubscription(for: row) {
                Button("Collections…") { listsSheetShow = subscription }
            }
        }
        .listRowInsets(EdgeInsets(
            top: 0,
            leading: horizontalSizeClass == .regular ? 28 : 16,
            bottom: 0,
            trailing: horizontalSizeClass == .regular ? 28 : 16
        ))
        .listRowSeparator(.hidden)
        .listRowBackground(AppColors.bone)
    }

    /// A followed reading list (#4341): its name over "Zotero · 4 new papers", and a chevron into its papers. No ▶:
    /// nothing plays until a paper is added.
    private func paperSourceRow(_ row: PaperSourceRow) -> some View {
        Button { openPapers = row.id } label: {
            HStack(spacing: 12) {
                Image(systemName: "doc.text.magnifyingglass")
                    .font(.title2)
                    .foregroundStyle(AppColors.evergreen)
                    .frame(width: 56, height: 56)
                    .background(AppColors.panel, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(row.title)
                        .font(.headline)
                        .foregroundStyle(AppColors.text)
                        .multilineTextAlignment(.leading)
                    Text(row.detail)
                        .font(.subheadline)
                        .foregroundStyle(AppColors.secondaryText)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppColors.secondaryText)
                    .frame(width: 44, height: 44)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(AppColors.panel)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.accessibilityLabel)
        .accessibilityHint("Opens the list's papers.")
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("sources.papers.\(row.id)")
        .listRowInsets(EdgeInsets(
            top: 0,
            leading: horizontalSizeClass == .regular ? 28 : 16,
            bottom: 0,
            trailing: horizontalSizeClass == .regular ? 28 : 16
        ))
        .listRowSeparator(.hidden)
        .listRowBackground(AppColors.bone)
    }

    private func followedSubscription(for row: FollowingShowRow) -> FeedSubscription? {
        feed.inputs.subscriptions.first { $0.id == row.id }
    }

    // MARK: List chips (#4046)

    /// **All**, then the lists in alphabetical order, in the catalog drawer's chip style. The selected chip carries a
    /// checkmark, so colour is never the only signal. A long press on a list's chip offers Edit list, which opens the
    /// list's own screen: rename, delete and the rest live there (PR 3).
    private func listChipRow(lists: [FollowList]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Button { selectedListID = nil } label: {
                    CatalogSubjectChipLabel(title: "All", isSelected: selectedListID == nil)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selectedListID == nil ? .isSelected : [])
                .accessibilityIdentifier("sources.list.chip.all")
                ForEach(FollowListName.chipOrder(lists)) { list in
                    let isSelected = selectedListID == list.id
                    let updates = ListLinkScreens.updatingListIDs(linksState.links).contains(list.id)
                    Button { selectedListID = list.id } label: {
                        CatalogSubjectChipLabel(title: list.name, isSelected: isSelected, trailingSymbol: updates ? "link" : nil)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(updates ? ListLinkWords.chipAccessibilityLabel(listName: list.name) : list.name)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                    .accessibilityIdentifier("sources.list.chip.\(list.id)")
                    .contextMenu {
                        Button(ListLinkWords.shareList, systemImage: "square.and.arrow.up") { shareList(list) }
                        Button("Edit collection", systemImage: "pencil") { editingList = FollowListEditTarget(id: list.id) }
                    }
                    .accessibilityActions {
                        Button(ListLinkWords.shareList) { shareList(list) }
                        Button("Edit collection") { editingList = FollowListEditTarget(id: list.id) }
                    }
                }
            }
        }
        .accessibilityIdentifier("sources.list.chips")
        .experienceListBlock(horizontalSizeClass: horizontalSizeClass, verticalPadding: 4)
    }

    /// Opens the collection the Library's "In Following" line asked for (#4343): its Following screen, pushed over a
    /// cleared stack, which works even when Following shows its empty state. A collection deleted meanwhile opens nothing.
    private func openLinkedList(_ target: CollectionLinkRouter.Target?) {
        if !isEdgeSwipePreview, target == .rules { return openRules() }
        guard !isEdgeSwipePreview, case .following(let listID)? = target else { return }
        // Cleared after this turn: `onReceive` runs inside the publisher's send, before the new value is stored, so
        // clearing it here would be overwritten and the collection would open again on the tab's next appearance.
        Task { @MainActor in if CollectionLinkRouter.shared.pending == target { CollectionLinkRouter.shared.pending = nil } }
        guard listsState.lists.contains(where: { $0.id == listID }) else { return }
        path = []
        isShowingLists = false
        isShowingRules = false
        openFriend = nil
        openPapers = nil
        shownQuickFolderID = nil
        editingList = FollowListEditTarget(id: listID)
    }

    /// Opens the Rules screen, where a reply from the listener's AI waits (#4050): Collections, then Rules, pushed over a
    /// cleared stack. It works when the listener follows nothing too, since the destination is there without the button.
    private func openRules() {
        Task { @MainActor in if CollectionLinkRouter.shared.pending == .rules { CollectionLinkRouter.shared.pending = nil } }
        path = []
        editingList = nil
        openFriend = nil
        openPapers = nil
        shownQuickFolderID = nil
        isShowingLists = true
        // Pushed a turn later, from the Lists screen once it is on the stack, so the two pushes don't race.
        Task { @MainActor in isShowingRules = true }
    }

    /// **Share collection** from a chip: straight to the share sheet, or the collection's sheet first when it has rules to
    /// offer or something the file will leave out.
    private func shareList(_ list: FollowList) {
        Task {
            guard let contents = await model.shareContents(of: list) else { return }
            if contents.goesStraightToShareSheet {
                await model.shareFollowList(contents, includeRules: false)
            } else {
                sharingList = contents
            }
        }
    }

    /// "Quiet (2)", a button that opens and closes the group. The count and the chevron say what it holds.
    private func quietHeader(title: String) -> some View {
        Button {
            isQuietExpanded.toggle()
        } label: {
            HStack {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(AppColors.text)
                Spacer()
                Image(systemName: isQuietExpanded ? "chevron.down" : "chevron.right")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppColors.secondaryText)
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .textCase(nil)
        .accessibilityIdentifier("sources.quietGroup")
        .accessibilityLabel(title)
        .accessibilityValue(isQuietExpanded ? "Expanded" : "Collapsed")
        .accessibilityHint("Shows and reading lists you have set to Quiet.")
        .experienceListBlock(horizontalSizeClass: horizontalSizeClass, verticalPadding: 4)
    }

    /// "Suggested by your AI" (#4683, Design 2h): the Quick Folder row's look, two lines. A tap opens the follow preview
    /// titled for the AI; a swipe's Dismiss drops them all, with Undo.
    private func aiSuggestionsRow(_ row: AIFollowSuggestionsRow) -> some View {
        Button { model.openAIFollowSuggestions(row, in: catalogDrawer) } label: {
            HStack(spacing: 10) {
                Image(systemName: "text.bubble")
                    .foregroundStyle(AppColors.evergreen)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(AIFollowSuggestionsRow.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(AppColors.text)
                    Text(row.detail)
                        .font(.caption)
                        .foregroundStyle(AppColors.secondaryText)
                        .lineLimit(2)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppColors.secondaryText)
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.accessibilityLabel)
        .accessibilityHint(AIFollowSuggestionsRow.accessibilityHint)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: "Dismiss") { model.dismissAIFollowSuggestionsWithUndo() }
        .accessibilityIdentifier("sources.aiSuggestions")
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button { model.dismissAIFollowSuggestionsWithUndo() } label: {
                Label("Dismiss", systemImage: "xmark")
            }
            .tint(AppColors.swipePlum)
        }
    }

    /// A collection the listener's AI made, waiting (#5474, Design 2f): the suggestions row's look. A tap opens its follow
    /// preview; a swipe's Dismiss drops it, with Undo.
    private func aiListRow(_ list: AIFollowLists.WaitingList) -> some View {
        Button { model.openAIFollowList(list.key, in: catalogDrawer) } label: {
            HStack(spacing: 10) {
                Image(systemName: AIFollowListRow.symbol)
                    .foregroundStyle(AppColors.evergreen)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(list.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(AppColors.text)
                    Text(AIFollowListRow.detail(list))
                        .font(.caption)
                        .foregroundStyle(AppColors.secondaryText)
                        .lineLimit(2)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppColors.secondaryText)
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(AIFollowListRow.accessibilityLabel(list))
        .accessibilityHint(AIFollowListRow.accessibilityHint)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: "Dismiss") { model.dismissAIFollowListWithUndo(list.key) }
        .accessibilityIdentifier(AIFollowListRow.identifier(list))
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button { model.dismissAIFollowListWithUndo(list.key) } label: {
                Label("Dismiss", systemImage: "xmark")
            }
            .tint(AppColors.swipePlum)
        }
    }

    /// The folder's name, with "Quick Folder · 3 new" (or "· can't open this folder", with its icon) under it (#3770).
    private func quickFolderRow(_ status: QuickFolderStatus, folderID: QuickFolderList.Entry.ID) -> some View {
        Button { shownQuickFolderID = folderID } label: {
            HStack(spacing: 10) {
                Image(systemName: "folder")
                    .foregroundStyle(AppColors.evergreen)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(status.followingTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(AppColors.text)
                    if let symbol = status.followingSymbol {
                        Label(status.followingSubtitle, systemImage: symbol)
                            .font(.caption)
                            .foregroundStyle(AppColors.text)
                    } else {
                        Text(status.followingSubtitle)
                            .font(.caption)
                            .foregroundStyle(AppColors.secondaryText)
                    }
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppColors.secondaryText)
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(status.followingAccessibilityLabel)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("sources.quickFolder")
    }

    struct ShowRowsKey: Equatable {
        var subscriptions: [String]
        var unplayedCount: Int
        var isRefreshing: Bool
        var libraryCount: Int
        var finishedCount: Int
        var listeningSteps: Int

        @MainActor init(_ model: Gate1AppModel) {
            subscriptions = model.feedSubscriptions.map { "\($0.id):\($0.state.rawValue)" }
            unplayedCount = model.followedSourceEntries.count
            isRefreshing = model.isRefreshingFollowedSources
            // Finishing an episode moves its show's row to the next unread one, so a change in what the Library
            // holds or has finished re-reads the rows.
            libraryCount = model.libraryItems.count
            finishedCount = model.libraryItems.filter(\.isCompleted).count
            // An episode counts as heard before the Library calls it finished (95%, or its last two minutes;
            // `FollowingHeardRule`), so each 1% of listening re-reads the rows too (#3691).
            listeningSteps = model.libraryItems.reduce(0) { $0 + ($1.continuationProgressPercent ?? 0) }
        }
    }

    private struct ArtworkKey: Equatable {
        var subscriptionIDs: [String]
        var hasCatalog: Bool
        var isRefreshing: Bool
    }
}

/// Re-reads the show rows' entries when the shows, the unplayed entries or a refresh change them. Played and Quiet
/// shows' entries aren't in `followedSourceEntries`, so the rows read the store. This empty view holds the key in its own
/// feed, so each 1% of listening wakes it and not the list (#4028); the rows redraw only if the re-read changes them.
private struct FollowingShowRowsReload: View {
    let model: Gate1AppModel
    @StateObject private var key: ScreenInputsFeed<ExperienceSourcesScreen.ShowRowsKey>

    init(model: Gate1AppModel) {
        self.model = model
        _key = StateObject(wrappedValue: ScreenInputsFeed(model: model, read: ExperienceSourcesScreen.ShowRowsKey.init))
    }

    var body: some View {
        Color.clear.task(id: key.inputs) { await model.reloadFollowingShowEntries() }
    }
}

/// One show on Following: artwork with its "N new" tag, name, the newest episode, date, status and ▶, or › when there is
/// nothing to play (#4723, #5341). The row itself opens the show, so there is no separate › button beside ▶: its 44 pt
/// goes to the episode title (#5341). A card with ▶ ends in ▶; a card without ▶ ends in a decorative › inside the row's
/// own button. At accessibility text sizes the row stacks: the picture and ▶ (or ›) on a top line, and the text at the
/// row's full width below, so a title never breaks inside a word. The picture stays 56 pt at every size.
struct FollowingShowRowView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let row: FollowingShowRow
    let artworkURL: URL?
    let open: () -> Void
    let play: () -> Void
    let add: () -> Void
    let isPlayStarting: Bool
    /// The previewed episode is being fetched into the Library after a swipe (#2929).
    let isAdding: Bool
    /// The row has no menu, so its queue action is a VoiceOver action only (#4044); nil when the show has no episode to queue.
    var queueAction: QueueRowAction?
    var queue: () -> Void = {}

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                if row.playEntryID != nil {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 12) {
                            pictureWithTag
                            Spacer(minLength: 0)
                            playButton
                        }
                        openButton { textColumn }
                    }
                } else {
                    // Nothing to play: the whole card is the one open button, and its › is decoration inside it.
                    openButton {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 12) {
                                pictureWithTag
                                Spacer(minLength: 0)
                                noPlayChevron
                            }
                            textColumn
                        }
                    }
                }
            } else {
                HStack(spacing: 0) {
                    openButton {
                        HStack(alignment: .center, spacing: 12) {
                            pictureWithTag
                            textColumn
                            if row.playEntryID == nil { noPlayChevron }
                        }
                    }
                    playButton
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(AppColors.panel)
    }

    private var pictureWithTag: some View {
        ShowArtworkView(url: artworkURL, title: row.title, size: 56)
            .followingNewBadge(row.newBadgeText)
    }

    private func openButton<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        Button(action: open) {
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(row.accessibilityLabel)
        .accessibilityHint("Opens the show.")
        .accessibilityAction(named: "Add newest episode to Library") { if row.addEntryID != nil { add() } }
        .accessibilityActions {
            if let queueAction { Button(queueAction.newestEpisodeTitle, action: queue) }
        }
        .accessibilityIdentifier("sources.show.\(row.id)")
    }

    private var textColumn: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(row.title)
                .font(.headline)
                .foregroundStyle(AppColors.text)
                .multilineTextAlignment(.leading)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
            if let episode = row.newestEpisodeTitle {
                Text(episode)
                    .font(.subheadline)
                    .foregroundStyle(AppColors.secondaryText)
                    .multilineTextAlignment(.leading)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
            }
            if row.dateLabel != nil || row.pickLabel != nil || status != nil {
                AdaptiveStack(alignment: .firstTextBaseline, spacing: 8) {
                    if let date = row.dateLabel {
                        Text(date)
                            .font(.caption)
                            .foregroundStyle(AppColors.secondaryText)
                    }
                    // The new count moved onto the picture (#4723); the picks a rule matched (#4046) keep a place here,
                    // a symbol and the word, never colour alone.
                    if let picks = row.pickLabel {
                        Label(picks, systemImage: "star.fill")
                            .labelStyle(.titleAndIcon)
                            .font(.caption)
                            .foregroundStyle(AppColors.secondaryText)
                            .accessibilityIdentifier("sources.show.\(row.id).picks")
                    }
                    if let status {
                        FollowingShowStatusView(status: status, showID: row.id)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var status: FollowingRowStatus? {
        FollowingRowStatus.resolve(isAdding: isAdding, isPlayStarting: isPlayStarting, isNewestInLibrary: row.isNewestInLibrary)
    }

    @ViewBuilder private var playButton: some View {
        if row.playEntryID != nil {
            Button(action: play) {
                Group {
                    if isPlayStarting {
                        ProgressView()
                    } else {
                        Image(systemName: "play.circle.fill").font(.title2)
                    }
                }
                .foregroundStyle(AppColors.evergreen)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isPlayStarting)
            .accessibilityLabel("Play \(row.newestEpisodeTitle ?? "next episode") from \(row.title)")
            .accessibilityIdentifier("sources.show.\(row.id).play")
        }
    }

    /// The › on a show with nothing to play (#5341). It is not a button: it sits inside the row's open button, the same
    /// look as a friend row's ›, so every card ends in one trailing mark.
    private var noPlayChevron: some View {
        Image(systemName: "chevron.right")
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(AppColors.secondaryText)
            .frame(width: 44, height: 44)
            .accessibilityHidden(true)
    }
}

/// The status on a show row's last line: "Adding…" or "In Library". "In Library" is one `Text` with the glyph inline, so a
/// narrow column can only break it at the space, never inside "Library" (#4723). Both states are exactly one caption line
/// tall, so neither changes the row's height (#5295).
struct FollowingShowStatusView: View {
    let status: FollowingRowStatus
    let showID: String
    /// The room left for the mini spinner beside "Adding…".
    private static let spinnerWidth: CGFloat = 16

    var body: some View {
        switch status {
        case .adding:
            // The mini spinner is an overlay on the text's leading padding, not a stack item, so the view's height and
            // first-text baseline are exactly the caption Text's, the same as In Library. As a stack item the spinner
            // grew the row by about 11 pt while the episode was added (#5295).
            Text("Adding…")
                .font(.caption)
                .foregroundStyle(AppColors.secondaryText)
                .padding(.leading, Self.spinnerWidth + 4)
                .overlay(alignment: .leading) {
                    ProgressView().controlSize(.mini).fixedSize()
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("sources.show.\(showID).adding")
        case .inLibrary:
            Text("\(Image(systemName: "checkmark.circle")) In Library")
                .font(.caption)
                .foregroundStyle(AppColors.secondaryText)
        }
    }
}

/// The "N new" tag on the bottom edge of a Following row's picture (#4723): the evergreen capsule the rows used to carry
/// in their text. Both the show and the friend row use it, so "new" looks the same on every row. It sits inside the
/// picture and is an overlay, so it takes no layout space: a row is as tall with it as without it.
struct FollowingArtworkNewBadge: View {
    let text: String
    let fontSize: CGFloat
    let maxWidth: CGFloat

    var body: some View {
        Text(text)
            .font(.system(size: fontSize, weight: .bold))
            .monospacedDigit()
            .foregroundStyle(AppColors.onEvergreen)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .padding(.horizontal, 5)
            .frame(maxWidth: maxWidth, minHeight: fontSize * 1.45)
            .fixedSize(horizontal: false, vertical: true)
            .background(AppColors.evergreen, in: Capsule())
            .overlay(Capsule().strokeBorder(AppColors.panel, lineWidth: 1.5))
            .accessibilityHidden(true)
    }
}

/// Overlays the tag on the picture's bottom edge. The text grows with Dynamic Type from 11 to 14 pt and shrinks to fit
/// the picture's width (`minimumScaleFactor`), so "99+ new" stays within the picture at every size.
private struct FollowingNewBadgeModifier: ViewModifier {
    @ScaledMetric(relativeTo: .caption) private var tagFontSize: CGFloat = 11
    let text: String?
    let width: CGFloat

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            if let text {
                FollowingArtworkNewBadge(text: text, fontSize: min(max(tagFontSize, 11), 14), maxWidth: width - 4)
                    .padding(.bottom, 2)
            }
        }
    }
}

extension View {
    /// Puts the "N new" tag on the bottom edge of a Following row's picture; it reserves no layout space.
    func followingNewBadge(_ text: String?, pictureWidth: CGFloat = 56) -> some View {
        modifier(FollowingNewBadgeModifier(text: text, width: pictureWidth))
    }
}

/// A show's artwork, or its first letter on a tinted square.
struct ShowArtworkView: View {
    let url: URL?
    let title: String
    let size: CGFloat
    var cornerRadius: CGFloat = 13

    var body: some View {
        Group {
            if let url {
                ArtworkThumbnail(url: url, fallback: AnyView(initial))
            } else {
                initial
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .accessibilityHidden(true)
    }

    private var initial: some View {
        Text(title.first.map { String($0).uppercased() } ?? "?")
            .font(size < 40 ? .caption2.weight(.semibold) : .title2.weight(.semibold))
            .foregroundStyle(AppColors.evergreen)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(AppColors.softGreen)
    }
}

/// New files in the Quick Folder, which used to arrive in Following's stream. Each keeps its row actions. Titled with the
/// folder's name, with where it is under it; when the folder can't be opened, the same section and buttons as Settings (#3770).
private struct QuickFolderFilesScreen: View {
    @EnvironmentObject private var model: Gate1AppModel
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    let artwork: FollowingArtworkCache
    let folderID: QuickFolderList.Entry.ID

    var body: some View {
        let files = model.quickFolderNewFiles(in: folderID)
        let status = model.quickAccess.status(of: folderID, newCount: files.count)
        List {
            Text(status.followingScreenFirstLine)
                .font(.subheadline)
                .foregroundStyle(AppColors.secondaryText)
                .listRowSeparator(.hidden)
                .listRowBackground(AppColors.bone)
                .accessibilityIdentifier("sources.quickFolder.location")
            if status.cantOpen {
                QuickFolderCantOpenSection(model: model, folderID: folderID, isChecking: model.quickAccess.isScanning(folderID))
                    .listRowBackground(AppColors.bone)
            }
            ForEach(files) { candidate in
                SourceInboxRow(candidate: candidate, artwork: artwork)
                    .listRowInsets(EdgeInsets(top: 0, leading: horizontalSizeClass == .regular ? 28 : 16, bottom: 0, trailing: horizontalSizeClass == .regular ? 28 : 16))
                    .listRowSeparator(.hidden)
                    .listRowBackground(AppColors.bone)
            }
        }
        .background(AppColors.bone)
        .scrollContentBackground(.hidden)
        .listStyle(.plain)
        // The rows' Unfollow question and Choose Folder Again open from here, outside the List (#5615).
        .listRowPresenterHost()
        .navigationTitle(status.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("sources.quickFolder.screen")
    }
}

/// The feeds a link or an item's Follow found, when there is more than one to choose from.
struct FollowCandidateChoices: View {
    @EnvironmentObject private var model: Gate1AppModel
    /// The Follow sheet takes the pick itself, to close and offer Undo; Following's list follows it as before.
    var choose: ((SourceCandidateEvidence) -> Void)? = nil

    var body: some View {
        ForEach(model.followedSourceCandidates) { candidate in
            Button {
                if let choose { choose(candidate) } else { model.followSourceCandidate(candidate) }
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(candidate.source.title ?? candidate.source.host)
                        .font(.headline)
                    Text(candidate.source.canonicalURL)
                        .font(.caption)
                        .foregroundStyle(AppColors.secondaryText)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            }
            .buttonStyle(.bordered)
        }
        if !model.followedSourceCandidates.isEmpty {
            Button("Cancel", action: model.cancelFollowSourceCandidates)
        }
    }
}

struct SourceInboxRow: View {
    @EnvironmentObject private var model: Gate1AppModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let candidate: QuickAddCandidate
    let artwork: FollowingArtworkCache
    /// The rule word that skipped this episode, on the Show screen's "Skipped by your rules" group (#4046 PR 10b): the row
    /// says so and its menu offers **Hear it anyway**. Nil everywhere else.
    var skippedWord: String? = nil
    /// A pick rule matched it: the star and the word "Pick" sit after the date.
    var isPick = false
    /// The Show screen's rows: an episode an older build marked Show less (#4046 PR 12) stays listed with a "Passed on"
    /// tag (#5875). Hear less itself is offered on every followed episode, here and in New.
    var offersShowLess = false
    /// The Unfollow question opens from the screen, outside its List (#5615): on the row it closed whenever the List
    /// re-hosted the row, the #5610 class.
    @Environment(\.listRowPresenter) private var presenter

    /// A Quick Folder link list adds many links, so there is no one item to queue (#4044).
    private var canQueue: Bool {
        if case .localFile(let file) = candidate { !Gate1AppModel.isQuickFolderLinkList(file) } else { true }
    }

    var body: some View {
        // The row is a Button and a More menu side by side, so the menu is not nested inside the Button. A
        // listener who can't swipe precisely or hold for the context menu reaches the same actions from the menu (#1932).
        HStack(spacing: 0) {
            rowButton
            moreMenu
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(AppColors.panel)
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button(action: addInPlace) {
                Label("Add", systemImage: "plus.circle.fill")
            }
            .tint(AppColors.swipeEvergreen)
            // Second, so a long swipe still adds: Add to Queue saves the item and queues it once it lands (#4044).
            if canQueue {
                Button(action: addToQueue) {
                    Label(QueueRowAction.add.title, systemImage: QueueRowAction.add.systemImage)
                }
                .tint(AppColors.swipeSlate)
                .accessibilityIdentifier("\(identifier).queue")
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button(action: dismiss) {
                Label(dismissTitle, systemImage: dismissSystemImage)
            }
            .tint(AppColors.swipePlum)
            // Second and not a full swipe: the first button above is the one a long swipe takes. Hear less… took
            // Unfollow's place here (#5875); Unfollow stays in the menus, VoiceOver and the show screen.
            if subscription != nil {
                Button(action: openHearLess) {
                    Label(HearLessWords.menuTitle, systemImage: HearLessWords.menuSymbol)
                }
                .tint(AppColors.swipeSlate)
                .accessibilityIdentifier("\(identifier).hearLess")
            }
        }
        .contextMenu { rowActions }
    }

    /// The Hear less sheet (#5875), presented by the screen outside its List (#5615). A rule-guard refusal comes back
    /// after the sheet has closed and shows as today's alert.
    private func openHearLess() {
        guard case .followedSource(let entry) = candidate, let subscription else { return }
        let model = model, presenter = presenter
        let artwork = artwork, url = artwork.artworkURL(for: subscription.id)
        presenter?.present(id: "hearLess.\(entry.id)") {
            HearLessSheet(model: model, subject: .entry(entry, subscription), artworkURL: url, artwork: artwork) { refusal in
                presenter?.alert(refusal.title, message: refusal.message)
            }
            .environmentObject(model)
        }
    }

    private func askUnfollow() {
        let model = model, id = subscription?.id
        presenter?.confirm(
            FollowingRowActions.unfollowQuestion(showTitle: subscriptionTitle),
            message: FollowListWords.unfollowMessage(inAList: isInAList),
            choices: [("Unfollow", .destructive, { if let id { model.unfollowSource(id: id) } })])
    }

    /// Unfollowing takes the show out of its lists (#4046), and the confirmation says so.
    private var isInAList: Bool {
        guard let subscription else { return false }
        return !FollowListsState.shared.lists(containing: subscription).isEmpty
    }

    private var rowButton: some View {
        Button(action: addAndOpen) {
            if dynamicTypeSize.isAccessibilitySize {
                // Artwork and the chevron share the top line so the text gets the whole row width (#1936).
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 12) {
                        leadingImage
                        Spacer(minLength: 8)
                        trailingIndicator
                    }
                    textColumn
                }
            } else {
                HStack(alignment: .center, spacing: 12) {
                    leadingImage
                    textColumn
                    trailingIndicator
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(isImporting)
        .accessibilityIdentifier(identifier)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityHint("Adds this entry to Library and opens it.")
        .accessibilityAction(named: "Add to Library", addAndOpen)
        .accessibilityAction(named: Text(dismissTitle), dismiss)
        .accessibilityActions {
            // A Quick Folder file has no show to play from, hear less of or unfollow. Hear less… comes right after Not this
            // episode in VoiceOver's list (#5875).
            if subscription != nil { Button(HearLessWords.menuTitle, action: openHearLess) }
            if canQueue { Button(QueueRowAction.add.title, action: addToQueue) }
            if let subscription {
                Button("Play now", action: playNow)
                Button(FollowingRowActions.unfollowTitle(showTitle: subscription.source.title ?? subscription.source.host)) { askUnfollow() }
            }
        }
    }

    /// Every action the swipes and the long press offer, so the More menu and the context menu stay the same list.
    @ViewBuilder
    private var rowActions: some View {
        // Does what tapping the row does; the rule stays as it is.
        if skippedWord != nil {
            Button(action: addAndOpen) { Label("Hear it anyway", systemImage: "headphones") }
        }
        Button(action: addInPlace) { Label("Add to Library", systemImage: "plus.circle") }
        if canQueue {
            Button(action: addToQueue) { Label(QueueRowAction.add.title, systemImage: QueueRowAction.add.systemImage) }
        }
        if isFeedEntry {
            Button(action: playNow) { Label("Play now", systemImage: "play.fill") }
        }
        // Not for me, Show less like this and Mute became one Hear less… (#5875), in its own section; a Quick Folder
        // file keeps Dismiss and gets no Hear less.
        if subscription == nil {
            Button(action: dismiss) { Label(dismissTitle, systemImage: dismissSystemImage) }
        } else {
            Section {
                Button(action: openHearLess) { Label(HearLessWords.menuTitle, systemImage: HearLessWords.menuSymbol) }
                    .accessibilityHint(HearLessWords.menuHint)
            }
            Section {
                Button(role: .destructive) { askUnfollow() } label: {
                    Label(FollowingRowActions.unfollowTitle(showTitle: subscriptionTitle), systemImage: "minus.circle")
                }
            }
        }
    }

    /// A visible control for the row's actions, at least 44 pt, for a listener who can't swipe or hold precisely.
    private var moreMenu: some View {
        Menu { rowActions } label: {
            Image(systemName: "ellipsis.circle")
                .font(.title3)
                .foregroundStyle(AppColors.evergreen)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .disabled(isImporting)
        .accessibilityLabel("More actions")
        .accessibilityHint(title)
        .accessibilityIdentifier("\(identifier).more")
    }

    /// Marked Show less by an older build, from this screen or the episode's Item screen: tagged "Passed on" (#5875).
    private var isShowLess: Bool {
        guard offersShowLess, case .followedSource(let entry) = candidate else { return false }
        return model.showLessMark(entryId: entry.id, itemId: nil) != nil
    }

    /// The followed show this entry came from; nil for a Quick Folder file.
    private var subscription: FeedSubscription? {
        guard case .followedSource(let entry) = candidate else { return nil }
        return model.feedSubscriptions.first { $0.id == entry.subscriptionId }
    }

    private var subscriptionTitle: String? {
        subscription.map { $0.source.title ?? $0.source.host }
    }

    private var isFeedEntry: Bool {
        if case .followedSource = candidate { true } else { false }
    }

    private var title: String {
        switch candidate {
        case .localFile(let file): file.name
        case .followedSource(let entry): entry.title
        }
    }

    private var provenanceLead: String {
        switch candidate {
        case .localFile(let file): model.quickAccess.status(ofFile: file).fileCaption(dateText: file.modifiedAtDescription)
        case .followedSource(let entry): showTitle(of: entry) ?? "Followed feed"
        }
    }

    /// "12 min · Oct 12" after the show name, when there is a length or a date.
    private var provenanceTrail: String? { row?.trailingMetadata }

    private var provenance: String {
        provenanceTrail.map { "\(provenanceLead) · \($0)" } ?? provenanceLead
    }

    private func showTitle(of entry: FeedEntry) -> String? {
        let source = model.feedSubscriptions.first(where: { $0.id == entry.subscriptionId })?.source
        return source?.title ?? source?.host ?? entry.author
    }

    /// Artwork, length and the VoiceOver line for a followed entry (#773); nil for a Quick Folder file.
    private var row: FollowingEntryRow? {
        guard case .followedSource(let entry) = candidate else { return nil }
        return FollowingEntryRow(
            entry: entry,
            showTitle: showTitle(of: entry),
            artworkURL: artwork.artworkURL(for: entry.subscriptionId),
            rate: model.speechPlaybackRateMultiplier
        )
    }

    private var accessibilityLabel: String {
        let base = row?.accessibilityLabel ?? "\(title). \(provenance)"
        let extras = [
            isPick ? "Pick." : nil, isShowLess ? HearLessWords.passedOnTag + "." : nil,
            skippedWord.map { ListeningRuleScreens.skippedLine(word: $0) + "." },
        ].compactMap { $0 }
        return ([base] + extras).joined(separator: " ")
    }

    /// The row's text. At accessibility sizes the title and the show name wrap fully; the row grows with them (#1936).
    private var textColumn: some View {
        // At default sizes the row is about the artwork's height (#884): two title lines and one line of show and
        // length. A long title or show name truncates; it does not make the row taller.
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.headline)
                .foregroundStyle(AppColors.text)
                .multilineTextAlignment(.leading)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
            // The show name gives way first: the length and date keep their space (#1443). At the
            // accessibility sizes there is no room for both on one line, so the length and date
            // take a line of their own under the show instead of being cut off.
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
                : AnyLayout(HStackLayout(spacing: 0))
            layout {
                Text(provenanceLead)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    .truncationMode(.tail)
                if let trail = provenanceTrail {
                    Text(dynamicTypeSize.isAccessibilitySize ? trail : " · \(trail)")
                        .lineLimit(1)
                        .layoutPriority(1)
                }
                // A symbol and the word, never colour alone (#4046 PR 10b).
                if isPick {
                    Label("Pick", systemImage: "star.fill")
                        .labelStyle(.titleAndIcon)
                        .lineLimit(1)
                        .layoutPriority(1)
                        .padding(.leading, dynamicTypeSize.isAccessibilitySize ? 0 : 6)
                        .accessibilityIdentifier("\(identifier).pick")
                }
                if isShowLess {
                    Label(HearLessWords.passedOnTag, systemImage: HearLessWords.notThisEpisodeSymbol)
                        .labelStyle(.titleAndIcon)
                        .lineLimit(1)
                        .layoutPriority(1)
                        .padding(.leading, dynamicTypeSize.isAccessibilitySize ? 0 : 6)
                        .accessibilityIdentifier("\(identifier).showLess")
                }
            }
            .font(.caption)
            .foregroundStyle(AppColors.secondaryText)
            if let skippedWord {
                Text(ListeningRuleScreens.skippedLine(word: skippedWord))
                    .font(.caption)
                    .foregroundStyle(AppColors.secondaryText)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    .accessibilityIdentifier("\(identifier).skipped")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var trailingIndicator: some View {
        if isImporting {
            ProgressView()
                .frame(width: 44, height: 44)
        } else {
            Image(systemName: "chevron.right")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppColors.secondaryText)
                .frame(width: 44, height: 44)
        }
    }

    @ViewBuilder
    private var leadingImage: some View {
        if let row {
            Group {
                if let url = row.artworkURL {
                    ArtworkThumbnail(url: url, fallback: AnyView(placeholder(row.placeholder)))
                } else {
                    placeholder(row.placeholder)
                }
            }
            .frame(width: 56, height: 56)
            .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
            .accessibilityHidden(true)
        } else {
            Image(systemName: "folder")
                .font(.title3)
                .foregroundStyle(AppColors.evergreen)
                .frame(width: 56, height: 56)
                .background(AppColors.softGreen, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        }
    }

    @ViewBuilder
    private func placeholder(_ placeholder: FollowingEntryRow.Placeholder) -> some View {
        switch placeholder {
        case .page:
            Image(systemName: "doc.text")
                .font(.title3)
                .foregroundStyle(AppColors.evergreen)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(AppColors.softGreen)
                .accessibilityHidden(true)
        case .initial(let letter):
            Text(letter)
                .font(.title2.weight(.semibold))
                .foregroundStyle(AppColors.evergreen)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(AppColors.softGreen)
        }
    }

    private var identifier: String {
        switch candidate {
        case .localFile(let file): "quickAdd.folder.\(file.id)"
        case .followedSource(let entry): "sources.entry.\(entry.id)"
        }
    }

    private var isImporting: Bool {
        switch candidate {
        case .localFile: model.isImportingSources
        case .followedSource(let entry): model.importingFollowedSourceEntryIds.contains(entry.id)
        }
    }

    private func addAndOpen() {
        switch candidate {
        case .localFile(let file): model.importQuickAccessFile(file, openWhenFinished: true)
        case .followedSource(let entry): model.importFollowedSourceEntry(entry, openWhenFinished: true)
        }
    }

    /// Adds the entry and starts it, landing on the playback screen (#478).
    private func playNow() {
        guard case .followedSource(let entry) = candidate else { return }
        model.importFollowedSourceEntry(entry, playWhenFinished: true)
    }

    private func addInPlace() {
        switch candidate {
        case .localFile(let file): model.importQuickAccessFile(file)
        case .followedSource(let entry): model.importFollowedSourceEntry(entry)
        }
    }

    /// Saves the item and queues it once the import lands (#4044).
    private func addToQueue() {
        switch candidate {
        case .localFile(let file): model.addQuickFolderFileToQueue(file)
        case .followedSource(let entry): model.addEntryToQueue(entry)
        }
    }

    /// "Not this episode" (was "Not for me", #5875) on a followed show's episode, "Dismiss" on a Quick Folder file (#4285).
    private var dismissTitle: String { FollowingDismissMessages.actionTitle(isFollowedEntry: isFeedEntry) }
    private var dismissSystemImage: String { FollowingDismissMessages.actionSystemImage(isFollowedEntry: isFeedEntry) }

    private func dismiss() {
        switch candidate {
        case .localFile(let file): model.dismissQuickAccessFileWithUndo(file)
        case .followedSource(let entry): model.dismissFollowedSourceEntry(entry)
        }
    }
}

/// Follows the entry at the top of Following's or the Library's list as rows scroll by (#479, #2395). It is a class that no
/// view observes, so a row coming and going costs a set update, not a redraw.
///
/// A change settles for a moment before it counts. The rows also disappear all at once when the
/// screen goes away (opening an entry, another tab, the feed manager), and those disappearances
/// must not slide the saved place down the list: `freeze` runs when the list disappears and drops
/// what hasn't settled. It starts frozen, until the saved place has been restored.
@MainActor
final class ListScrollTracker {
    var order: [String] = []
    private(set) var topEntryID: String?
    private var visible = Set<String>()
    private var isFrozen = true
    private var settling: Task<Void, Never>?

    func rowChanged(_ id: String, isVisible: Bool) {
        if isVisible { visible.insert(id) } else { visible.remove(id) }
        settling?.cancel()
        settling = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled, let self, !isFrozen,
                  let top = FollowingScrollMemory.topEntry(visible: visible, order: order) else { return }
            topEntryID = top
        }
    }

    func freeze() {
        isFrozen = true
        settling?.cancel()
    }

    func thaw() { isFrozen = false }
}

/// Not used while the Top order is off (#1440). Pin, "Less of this show" and the I4 signals behind Following's Top order (#484). The log is
/// read off the main thread; the preferences file is a few hundred bytes, read once when
/// Following first appears and written on each change.
@MainActor
final class FollowingRankingModel: ObservableObject {
    @Published private(set) var preferences = FollowingRankingModel.preferencesURL.map(FollowingPreferences.load(from:)) ?? FollowingPreferences()
    @Published private(set) var signals: [String: FollowingSourceSignals] = [:]

    /// The I4 log's directory: `ListeningSignalRecorder.defaultFileURL` (#483, PR #567) puts it
    /// in Application Support/SpokenMargins/ListeningSignals. Pin and Less sit next to it.
    nonisolated static var directory: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appending(path: "SpokenMargins/ListeningSignals", directoryHint: .isDirectory)
    }

    nonisolated static var preferencesURL: URL? {
        directory?.appending(path: FollowingPreferences.fileName, directoryHint: .notDirectory)
    }

    /// The I4 engagement log. Until #483's recorder writes it, there is no file, and Top is
    /// newest-first plus Pin and Less.
    nonisolated static var signalLogURL: URL? {
        directory?.appending(path: "i4-engagement.jsonl", directoryHint: .notDirectory)
    }

    /// Each time Following appears, since the log keeps growing.
    func load() async {
        signals = await Task.detached(priority: .utility) {
            Self.signalLogURL.map(FollowingSignalLog.signals(contentsOf:)) ?? [:]
        }.value
    }

    func setMark(_ mark: FollowingPreferences.Mark?, for sourceID: String) {
        preferences.setMark(mark, for: sourceID)
        guard let url = Self.preferencesURL else { return }
        try? preferences.save(to: url)
    }
}
