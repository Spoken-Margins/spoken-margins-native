import SwiftUI
import SessionKit
#if canImport(UIKit)
import UIKit
#endif

/// What the Library's read of followed shows' saved episodes depends on (#5583).
private struct FollowingMembersKey: Equatable {
    var itemIDs: [String]
    var followed: [String]
    /// Nil until Following's collections are read; a new collection needs a read of its shows' episodes.
    var lists: [String]?
}

/// The collections the Library shows, and whether their saved episodes were read yet (#5583), so an open Following
/// collection that turns out to hold nothing closes once the read is in.
private struct ShownCollectionIDs: Equatable {
    var ids: [String]
    var read: Bool
}

/// How far the Library's list is scrolled against its top row's height (#5360).
private final class LibraryListTop {
    var scrolled: CGFloat = 0
    var rowHeight: CGFloat = 0

    /// Some of the top row is still on screen, so a row inserted under it pushes nothing above the listener's place.
    var isInView: Bool { scrolled < rowHeight }
}

/// Whether a finger holds any Library row swiped (#5360). UIKit says so through the cells of the List's collection view,
/// which SwiftUI doesn't expose, so an invisible view in the top row finds it.
@MainActor
final class ListSwipeState {
    fileprivate weak var probe: UIView?
    /// Kept once found: the top row, and the probe with it, leaves the hierarchy when scrolled away.
    private weak var list: UICollectionView?

    /// Set by app-hosted tests, which can't swipe a row.
    static var isSwipedForTests: (() -> Bool)?

    var isAnyRowSwiped: Bool {
        if let test = Self.isSwipedForTests { return test() }
        if ProcessInfo.processInfo.environment["SM5360_NOGATE"] != nil { return false }
        var view = probe?.superview
        while let current = view, !(current is UICollectionView) { view = current.superview }
        if let found = view as? UICollectionView { list = found }
        return list?.visibleCells.contains { $0.configurationState.isSwiped } == true
    }
}

private struct ListSwipeProbe: UIViewRepresentable {
    let state: ListSwipeState

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        state.probe = view
        return view
    }

    func updateUIView(_ view: UIView, context: Context) { state.probe = view }
}

struct ExperienceLibraryScreen: View {
    @EnvironmentObject private var model: Gate1AppModel
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @Binding var addSourceRoute: AddSourceRoute?
    /// The place in the list, kept by the root view because opening an item destroys this screen (#2395).
    @Binding var scrollMemory: FollowingScrollMemory
    /// The collection whose screen is pushed (#3769), kept by the root view so Back from an item opened in it lands on
    /// the collection again, not on the Library (#5473).
    @Binding var openCollection: String?
    @State private var scrollTracker = ListScrollTracker()
    @State private var restoredScroll = false
    @State private var isAudioPreparationQueuePresented = false
    @State private var isPlayQueuePresented = false
    @ObservedObject private var playQueue = PlayQueueState.shared
    /// The rows the queue entry last held, which size its room while it leaves (#5360).
    @State private var lastQueuedRows: [PlayQueueRow] = []
    /// Holds the queue entry back while a first add's swipe settles (#5360).
    @State private var queueReveal = QueueEntryReveal()
    /// Whether the list's top row is in view; a reference, so scrolling redraws nothing.
    @State private var listTop = LibraryListTop()
    /// Whether a row is swiped, which holds the queue entry back; a reference, so reading it redraws nothing.
    @State private var listSwipe = ListSwipeState()
    @Environment(\.defaultMinListRowHeight) private var minListRowHeight
    /// The thumbnail each row shows in place of its icon, when the item's feed or page gave one (#3864).
    @ObservedObject private var itemArtwork = ItemArtworkModel.shared
    /// Following's collections: one holding saved episodes is a collection here too, and its rows follow a rename or a
    /// removed show on the next draw (#5583).
    @ObservedObject private var followLists = FollowListsState.shared
    /// The item whose Continue is waiting on the "hear new Margins first?" question (#474).
    @State private var pendingNewMarginsOffer: NewMarginsOfferRequest?
    @State private var renamingCollection: ItemCollection?
    @State private var collectionRenameText = ""
    /// The collection waiting on Delete Collection's confirmation.
    @State private var deletingCollection: LibraryCollectionRow?
    /// What a collection row's rename could not do, shown under the controls until the view changes.
    @State private var collectionProblem: String?
    /// Select (#4720): whether the rows show tick circles, and which are ticked.
    @State private var isSelecting = false
    @State private var selection = LibrarySelection()
    /// A spoken note opened from its row, here or on a pushed collection's screen: it has its own screen, not the text
    /// item screen (#3108).
    @State private var openedNote: SpokenNoteOpening?
    /// This appearance's Getting started rows (#5873): worked out once as the Library appears and kept for the visit. A
    /// row that ticks while the Library is on screen shows ticked and is stored as shown, so it is gone from the next
    /// appearance (#5966).
    @State private var gettingStartedRows: [GettingStarted.Row] = []
    /// Between this screen's `onAppear` and `onDisappear`. A sheet over the Library (the catalog drawer) fires neither,
    /// so the Library still counts as on screen under it (#5966).
    @State private var isLibraryAppeared = false
    /// How item rows are built and what their actions open: a note's export, rename and play, Add to Collection (#5473).
    @StateObject private var rowFlows = LibraryItemRowFlows()
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.isEdgeSwipePreview) private var isEdgeSwipePreview
    /// A copied link on offer at the top of the Library (#1379).
    @StateObject private var clipboardLink = ClipboardLinkOfferModel()

    private var continueItem: LibraryItemRow? {
        LibraryPresentation.continueItem(in: model.libraryItems, activeItemId: model.activePlaybackItemId)
    }

    /// Holds the queue entry back until a first add's swipe has settled and no other row is swiped, then brings it in;
    /// when the queue empties its words go at once and its room goes the same way, and a queue holding items when the Library appears shows with no wait (#5360). Only a row of its
    /// own is animated: animating the height of the top row made the search box and chips drop and come back. Reduce
    /// Motion keeps the wait and drops the animation.
    private func queueEmptinessChanged(isQueued: Bool, onAppear: Bool) {
        var next = queueReveal
        if onAppear {
            next.appeared(isQueued: isQueued)
            queueReveal = next
            return
        }
        if ProcessInfo.processInfo.environment["SM5360_ON"] == (isQueued ? "add" : "remove"),
           let name = ProcessInfo.processInfo.environment["SM5360"] {
            Diag5360.shared.start(name)
        }
        switch next.queueChanged(isQueued: isQueued, topInView: listTop.isInView) {
        case .hideNow, .showNow:
            setQueueReveal(next)
        case let .showAfter(delay, generation), let .hideAfter(delay, generation):
            queueReveal = next
            moveQueueEntry(after: delay, generation: generation)
        }
    }

    private func moveQueueEntry(after delay: Duration, generation: Int) {
        Task { @MainActor in
            var wait = QueueEntryReveal.SwipeWait(quietFor: ProcessInfo.processInfo.environment["SM5360_DELAY"].flatMap(Int.init).map { .seconds($0) } ?? delay)
            repeat {
                try? await Task.sleep(for: QueueEntryReveal.SwipeWait.interval)
                guard queueReveal.isWaiting(generation: generation) else { return }
            } while !wait.sampled(rowSwiped: listSwipe.isAnyRowSwiped)
            var settled = queueReveal
            guard settled.settleFinished(generation: generation, topInView: listTop.isInView) else { return }
            setQueueReveal(settled)
        }
    }

    /// A second add inside the first one's wait swipes another row, which needs the same time (#5360).
    private func queueGrew() {
        var next = queueReveal
        guard case let .showAfter(delay, generation)? = next.queuedAnother() else { return }
        queueReveal = next
        moveQueueEntry(after: delay, generation: generation)
    }

    private func setQueueReveal(_ next: QueueEntryReveal) {
        let isQueued = !queuedRows.isEmpty
        if next.hasOwnRow == queueReveal.hasOwnRow,
           next.keepsRoom(isQueued: isQueued) == queueReveal.keepsRoom(isQueued: isQueued) {
            queueReveal = next
        } else {
            withMotion(.smooth(duration: 0.24)) { queueReveal = next }
        }
    }

    private var queueEntry: some View {
        let rows = queuedRows
        return PlayQueueSummaryRow(rows: rows.isEmpty ? lastQueuedRows : rows) { isPlayQueuePresented = true }
            .opacity(rows.isEmpty ? 0 : 1)
            .disabled(rows.isEmpty)
            .accessibilityHidden(rows.isEmpty)
    }

    /// The entry is in the list, or its room is while it leaves.
    private var hasQueueEntryRoom: Bool {
        let isQueued = !queuedRows.isEmpty
        return queueReveal.showsEntry(isQueued: isQueued) || queueReveal.keepsRoom(isQueued: isQueued)
    }

    /// The play queue's rows (#1990); empty while nothing is queued, which is when the Library shows no entry.
    private var queuedRows: [PlayQueueRow] {
        PlayQueueRows.rows(for: PlayQueue(itemIds: playQueue.itemIds), items: model.libraryItems)
    }

    /// One identity per row, the Continue row included, so completing the top row removes that row (#585). In the
    /// Collections view a collection is one row standing for its items (#3769).
    private var listEntries: [LibraryCollectionEntry] {
        model.libraryListing(currentItemID: continueSlot.shownID)
    }

    /// What the Continue row stands for while the Library is on screen (#6129): deleting that item never moves another
    /// row to the top in the same update, which aborted the app inside UIKit's list on Build 39.
    @State private var continueSlot = LibraryContinueSlot()

    private struct ContinueInputs: Equatable {
        let candidate: String?
        let active: String?
        let rowIDs: Set<String>
    }

    private var continueInputs: ContinueInputs {
        ContinueInputs(candidate: continueItem?.id, active: model.activePlaybackItemId, rowIDs: Set(model.libraryItems.map(\.id)))
    }

    /// The item rows Select can tick, in the list's order; collection rows are not ticked.
    private var selectableIDs: [String] { LibrarySelection.selectableIDs(listEntries) }

    private var selectedRows: [LibraryItemRow] {
        let ordered = selection.ordered(in: selectableIDs)
        let rows = Dictionary(listEntries.compactMap(\.itemRow).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return ordered.compactMap { rows[$0] }
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
            List {
                if clipboardLink.showsCard {
                    ClipboardLinkOfferCard(clipboard: clipboardLink)
                        .feedbackBannerKeepClear() // an "Added …" banner sits above the card, never on its Paste (#6208)
                        .experienceListBlock(horizontalSizeClass: horizontalSizeClass, verticalPadding: 4)
                }

                LiveSessionLiveRows() // a running or quick live session, on top (#2487 slice 1a)
                    .experienceListBlock(horizontalSizeClass: horizontalSizeClass, verticalPadding: 4)

                // A meeting about to start on the linked calendar (#6059); nothing while the Live row shows a session.
                MeetingSuggestionCard()
                    .experienceListBlock(horizontalSizeClass: horizontalSizeClass, verticalPadding: 4)

                // One row, always in the list, so the queue's entry can come and go without moving the items below it
                // (#1990). A list leaves a row's height alone while the row is off screen and takes the new one when the
                // row comes back into view, with no jump. A new row, by contrast, pushes everything below it down by its
                // height, and a list running that update overrode every offset set to hold its place. The spacing here
                // equals the gap two rows with this block's padding had, so the screen looks the same.
                VStack(alignment: .leading, spacing: 8) {
                    controls

                    if model.sourceLinksWaitingForNetwork > 0 {
                        PendingLinksWaitingLine(count: model.sourceLinksWaitingForNetwork)
                    }

                    // A queue that was here when the Library appeared, or that arrived away from the top (#5360).
                    if hasQueueEntryRoom, !queueReveal.hasOwnRow {
                        queueEntry
                    }

                    // Above the items while audio is queued, so a listener sees it without scrolling past the list
                    // (#3215), and gone once nothing is, however much finished recently (#3764). It sits in this
                    // always-present row, so it comes and goes without a new row shifting the items.
                    if let line = AudioPreparationQueueProjection.libraryStatusLine(queue: model.audioPreparationQueue) {
                        LibraryPreparationLine(line: line) { isAudioPreparationQueuePresented = true }
                    }
                }
                // Never animated: an animated height here drew the search box and chips lower and slid them back (#5360).
                .motionAnimation(nil, value: hasQueueEntryRoom)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { listTop.rowHeight = $0 }
                .background(ListSwipeProbe(state: listSwipe))
                .experienceListBlock(horizontalSizeClass: horizontalSizeClass, verticalPadding: 4)
                .onChange(of: queuedRows.isEmpty, initial: true) { wasEmpty, isEmpty in
                    queueEmptinessChanged(isQueued: !isEmpty, onAppear: wasEmpty == isEmpty)
                }
                .onChange(of: queuedRows, initial: true) { _, rows in
                    if !rows.isEmpty { lastQueuedRows = rows }
                }
                .onChange(of: queuedRows.count) { old, new in
                    if old > 0, new > old { queueGrew() }
                }

                // The entry's own row, for one that arrives while the top is in view: the list inserts it under a top
                // row that holds still (#5360). Emptied rather than removed if the queue empties away from the top.
                if queueReveal.hasOwnRow {
                    Group {
                        if hasQueueEntryRoom {
                            queueEntry
                        } else {
                            Color.clear.frame(height: 1)
                        }
                    }
                    .experienceListBlock(horizontalSizeClass: horizontalSizeClass,
                                         verticalPadding: hasQueueEntryRoom ? 4 : 0)
                }

                items

                if screenState == .reading {
                    EmptyView() // nothing about a first run is known until the launch's read is in (#6130)
                } else if model.isFirstSessionEligible {
                    // A new install (#5873, #5836): Getting started rows replace the tour strip. Placed only while this
                    // appearance has a row, so the last row's leaving leaves no blank cell; the ✕ hides it at once.
                    if !gettingStartedRows.isEmpty, !model.isGettingStartedDismissed {
                        GettingStartedSection(rows: gettingStartedRows)
                            .experienceListBlock(horizontalSizeClass: horizontalSizeClass)
                    }
                } else if model.shouldShowOnboardingCard, screenState.allowsAddingContent {
                    onboardingStrip
                        .experienceListBlock(horizontalSizeClass: horizontalSizeClass)
                }
            }
            .onChange(of: listEntries.map(\.id), initial: true) { _, ids in
                scrollTracker.order = ids
                restoreScroll(in: ids, using: proxy)
                selection.keepOnly(selectableIDs)
            }
            .onAppear {
                if restoredScroll { scrollTracker.thaw() }
                continueSlot.appeared(candidate: continueItem?.id)
            }
            .onChange(of: continueInputs) { _, inputs in
                continueSlot.update(candidate: inputs.candidate, activeItemID: inputs.active, rowIDs: inputs.rowIDs)
            }
            .onDisappear { rememberScroll() }
            .background(AppColors.bone)
            .scrollContentBackground(.hidden)
            .listStyle(.plain)
            // Lets an emptied queue row close up; every other row is taller than the usual minimum.
            .environment(\.defaultMinListRowHeight, queueReveal.hasOwnRow && !hasQueueEntryRoom ? 1 : minListRowHeight)
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y + $0.contentInsets.top } action: { _, offset in
                listTop.scrolled = offset
                if listTop.isInView, queueReveal.hasOwnRow, queuedRows.isEmpty { queueReveal.reachedTop(isQueued: false) }
            }
            .scrollDismissesKeyboard(.interactively) // the search box's keyboard goes down on a drag (#4636)
            .searchKeyboardDoneBar()
            .motionAnimation(.smooth(duration: 0.24), value: listEntries.map(\.id))
            .accessibilityIdentifier("home.screen")
            .navigationTitle(isSelecting ? selection.title : "Library")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbarContent }
            .librarySelectActions(isSelecting: isSelecting, selectedRows: selectedRows, done: endSelecting)
            .navigationDestination(item: openedCollection) { route in
                // A spoken note opened on the collection's screen comes back here, which hosts its cover; that works
                // because the collection's screen is pushed inside this one.
                LibraryCollectionScreen(collectionID: route.id, openNote: { openedNote = $0 })
                    .environmentObject(model)
                    .miniPlayerKeepOut()
            }
            .miniPlayerKeepOut()
            }
        }
        .accessibilityIdentifier("library.screen")
        .trackedSheet(isPresented: $isAudioPreparationQueuePresented) {
            ExperienceAudioPreparationQueueScreen()
                .environmentObject(model)
        }
        .playQueueSheet(isPresented: $isPlayQueuePresented, model: model)
        .onAppear {
            isLibraryAppeared = true
            model.loadPlayQueue()
            gettingStartedRows = model.gettingStartedRowsForAppearance(allowsAddingContent: screenState.allowsAddingContent)
        }
        .onDisappear { isLibraryAppeared = false }
        // #5966: a row that ticks during this appearance (a follow made in the catalog drawer over the Library, a count
        // read after the first draw) is drawn ticked now, so it is stored as shown now and is gone from the next
        // appearance. Stored only at `onAppear`, it was shown ticked for one extra visit. This visit's rows stay as they
        // are: working them out again read the saved set back and dropped a row ticked earlier in the visit (audit on
        // #6236). A tick while another tab or a pushed screen is showing waits for the next `onAppear`, which draws it
        // ticked first.
        .onChange(of: model.gettingStartedTicks) { _, _ in
            guard isLibraryAppeared else { return }
            model.recordGettingStartedTicksShown(drawnRows: gettingStartedRows)
        }
        // A fresh install's launch can draw the Library before its first read marks it eligible. Only while this visit
        // has drawn no rows, so a visit's rows are never worked out twice.
        .onChange(of: model.isFirstSessionEligible && screenState.allowsAddingContent) { _, draws in
            if draws, gettingStartedRows.isEmpty {
                gettingStartedRows = model.gettingStartedRowsForAppearance(allowsAddingContent: true)
            }
        }
        .trackedFullScreenCover(item: $openedNote) { opening in
            SpokenNoteRecordingView(opening: opening).environmentObject(model)
        }
        .libraryItemRowFlows(rowFlows, model: model)
        // A collection deleted while its screen is the route (or before the tabs are built again) closes the route.
        .onChange(of: ShownCollectionIDs(
            ids: model.libraryCollectionsShown.collections.map(\.id), read: model.libraryCollections.hasReadFollowedItemFeeds),
                  initial: true) { _, shown in
            let ids = shown.ids
            // A Following collection's row waits for the first read of its saved episodes (#5583), so it isn't closed before.
            guard model.libraryCollections.hasReadFollowedItemFeeds || !LibraryCollectionKind(collectionID: openCollection ?? "").isFollowingOnly
            else { return }
            if let open = openCollection, !ids.contains(open), !isEdgeSwipePreview { openCollection = nil }
        }
        // On the screen, not on the collection row: the row lives in a list cell the list may recycle.
        .collectionRenameAlert(
            collection: $renamingCollection, text: $collectionRenameText,
            message: CollectionNames.renameMessage(hasBothParts: renamingCollection.flatMap { model.followingPart(ofCollection: $0.id) } != nil),
            commit: commitCollectionRename)
        .confirmationDialog(
            "Delete “\(deletingCollection?.name ?? "")”?",
            isPresented: Binding(get: { deletingCollection != nil }, set: { if !$0 { deletingCollection = nil } }),
            titleVisibility: .visible
        ) {
            Button("Delete Collection", role: .destructive) {
                if let id = deletingCollection?.collectionID { Task { _ = await model.deleteCollection(collectionID: id) } }
                deletingCollection = nil
            }
            Button("Cancel", role: .cancel) { deletingCollection = nil }
        } message: {
            Text(ItemCollectionEditing.Wording.deleteBody(
                alsoInFollowing: deletingCollection.flatMap { model.followingPart(ofCollection: $0.collectionID) } != nil))
        }
        // Following's "In your Library" line opens this collection's screen here (#4343). Not in the swipe's preview copy.
        .onReceive(CollectionLinkRouter.shared.$pending) { target in openLinkedCollection(target) }
        .onAppear { openLinkedCollection(CollectionLinkRouter.shared.pending) }
        // Under an edge swipe this is the Library the swipe lands on (#6276): what the preview skipped runs at the landing.
        .onChange(of: isEdgeSwipePreview) { _, isPreview in if !isPreview { openLinkedCollection(CollectionLinkRouter.shared.pending) } }
        // A collection row's rename and delete need Following's parts on a cold launch, so their words and the pair are
        // right before Following was ever built (#4343).
        .task(id: isEdgeSwipePreview) { if !isEdgeSwipePreview { await model.reloadFollowLists() } }
        .newMarginsOffer($pendingNewMarginsOffer)
        .task(id: isEdgeSwipePreview) { if !isEdgeSwipePreview { await clipboardLink.refresh() } } // the swipe's preview reads nothing (#106)
        // Which items are saved episodes of followed shows, so Following's collections hold them here (#5583): read when
        // the Library appears and again when its items or the followed shows change.
        .task(id: isEdgeSwipePreview ? nil : FollowingMembersKey(
            itemIDs: model.libraryItems.map(\.id), followed: model.feedSubscriptions.map(\.id),
            lists: followLists.hasRead ? followLists.lists.map(\.id) : nil)) {
            if !isEdgeSwipePreview { await model.refreshFollowingCollectionMembers() }
        }
        // Pictures of items from followed feeds: recorded off the main thread, and again whenever the Library's items change (#3864).
        .task(id: isEdgeSwipePreview ? nil : model.libraryItems.map(\.id)) { if !isEdgeSwipePreview { await itemArtwork.refresh(using: model.followedSourceCoordinator) } }
        .onCompatibleChange(of: scenePhase) { phase in
            if phase == .active { Task { await clipboardLink.refresh() } }
        }
        #if canImport(UIKit)
        .onReceive(NotificationCenter.default.publisher(for: UIPasteboard.changedNotification)) { _ in
            Task { await clipboardLink.refresh() }
        }
        #endif
        // The Add sheet has its own Paste, so opening it settles this copy, except while the card's own import runs
        // (`ClipboardLinkOfferModel.markHandled` is a no-op then, #4777).
        .onCompatibleChange(of: addSourceRoute) { route in
            if route != nil { clipboardLink.markHandled() }
        }
        // The card's import has a result: added, sent to review (the Add sheet opens on its candidates or a private Doc's
        // copy steps, #2998), or failed (the card keeps the failure and its X).
        .onCompatibleChange(of: model.sourceLinkImportState) { state in
            guard clipboardLink.isAdding else { return }
            switch state {
            case "success":
                withMotion { clipboardLink.finishedAdding(added: true) }
            case "review":
                withMotion { clipboardLink.finishedAdding(added: true) }
                if addSourceRoute == nil { addSourceRoute = .linkOrPodcast }
            case "failure":
                clipboardLink.finishedAdding(added: false)
            default:
                break
            }
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        if isSelecting {
            ToolbarItem(placement: .topBarLeading) {
                Button(selection.selectAllTitle(visible: selectableIDs)) { selection.toggleAll(selectableIDs) }
                    .disabled(selectableIDs.isEmpty)
                    .accessibilityIdentifier("library.select.all")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Cancel", action: endSelecting)
                    .accessibilityIdentifier("library.select.cancel")
            }
        } else {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Select") { isSelecting = true }
                    .disabled(selectableIDs.isEmpty || !screenState.allowsAddingContent)
                    .accessibilityIdentifier("library.select.button")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    addSourceRoute = .linkOrPodcast
                } label: {
                    Label("Add", systemImage: "plus")
                }
                .disabled(!screenState.allowsAddingContent)
                .accessibilityLabel("Add to Library")
                .accessibilityIdentifier("home.addSource.button")
            }
        }
    }

    private func endSelecting() {
        isSelecting = false
        selection.deselectAll()
    }

    private var onboardingIcon: some View {
        Image(systemName: "sparkles")
            .foregroundStyle(AppColors.ochreText)
            .frame(width: 36, height: 36)
            .background(AppColors.ochre.opacity(0.12), in: Circle())
            .accessibilityHidden(true)
    }

    private var onboardingContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Start with a two-minute tour")
                .font(.headline)
            Text("Hear the core loop, then practice making a Margin.")
                .font(.subheadline)
                .foregroundStyle(AppColors.secondaryText)
            // The two buttons stack when they don't fit side by side in the narrowed column (#1937).
            // A column at accessibility sizes or when the labels don't fit on one line each, never a word split (#1939).
            AdaptiveStack { onboardingActions }
        }
    }

    @ViewBuilder private var onboardingActions: some View {
        // A label wider than the column wraps to a second line rather than being cut off (#2056).
        Button { model.startItem(id: Gate1AppModel.welcomeSampleItemId) } label: {
            Text("Hear overview").multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        }
        .buttonStyle(PrimaryButtonStyle())
        Button { model.startGuidedOnboarding() } label: {
            Text("Practice").multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        }
        .buttonStyle(.bordered)
    }

    private var onboardingDismiss: some View {
        Button(action: model.dismissOnboardingCard) {
            Image(systemName: "xmark")
                .frame(width: 44, height: 44)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Dismiss getting started")
    }

    private var onboardingStrip: some View {
        ExperienceSurface(tint: AppColors.ochre.opacity(0.7)) {
            if dynamicTypeSize.isAccessibilitySize {
                // The icon and the dismiss button share a line so the text gets the whole width (#1937).
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 12) {
                        onboardingIcon
                        Spacer(minLength: 0)
                        onboardingDismiss
                    }
                    onboardingContent
                }
            } else {
                HStack(alignment: .top, spacing: 12) {
                    onboardingIcon
                    onboardingContent
                    Spacer(minLength: 0)
                    onboardingDismiss
                }
            }
        }
        .accessibilityIdentifier("library.onboarding.starters")
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 12) {
            AppSearchField("Search title, source, author, or friend", text: $model.libraryQuery.query, identifier: "library.search.field")

            LibraryChipRowLayout(spacing: 8, forcesColumn: dynamicTypeSize.isAccessibilitySize) {
                libraryFiltersMenu
                sortMenu
            }

            if showsViewPicker {
                viewPicker
            }

            // The everyday view (Unfinished, nothing else set) has nothing between the chips and the first row (#4698). A
            // filter the listener chose says what it is, with the way back; the hidden finished items are counted at the
            // end of the list instead.
            if hasActiveFilters {
                HStack(alignment: .top) {
                    Text(model.libraryFilterDescription)
                        .font(.caption)
                        .foregroundStyle(AppColors.secondaryText)
                        .accessibilityIdentifier("library.filter.summary")
                    Spacer()
                    Button(action: model.resetLibraryFilters) {
                        Text("Reset filters").expandedHitArea(horizontal: 8, vertical: 14)
                    }
                        .font(.caption)
                        .accessibilityIdentifier("library.filters.reset")
                }
            }
        }
        .onChange(of: model.libraryQuery) { _, _ in model.libraryQueryChanged() }
    }

    // MARK: Collections | All Items (#3769)

    /// Once any collection exists: with none, the two views list the same rows.
    private var showsViewPicker: Bool { !model.libraryCollectionsShown.collections.isEmpty }

    private var viewPicker: some View {
        VStack(alignment: .leading, spacing: 4) {
            Picker("View", selection: Binding(
                get: { model.libraryCollections.viewMode },
                set: { model.libraryCollections.viewMode = $0 }
            )) {
                ForEach(LibraryViewMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .segmentedUnlessLargeText()
            .frame(minHeight: 44)
            .accessibilityIdentifier("library.viewMode")
            if let collectionProblem {
                Text(collectionProblem)
                    .font(.caption)
                    .foregroundStyle(AppColors.secondaryText)
                    .accessibilityIdentifier("library.collections.problem")
            }
        }
        .onChange(of: model.libraryCollections.viewMode) { _, _ in collectionProblem = nil }
    }

    private func beginCollectionRename(_ row: LibraryCollectionRow) {
        guard let collection = model.shownCollection(id: row.collectionID) else { return }
        collectionRenameText = collection.name
        renamingCollection = collection
    }

    private func commitCollectionRename() {
        guard let collection = renamingCollection else { return }
        renamingCollection = nil
        let name = collectionRenameText
        Task { collectionProblem = await model.renameCollection(collectionID: collection.id, to: name) }
    }

    /// The text alone is about 20 pt tall, and a text-only button's hit area is only its text, so its hit area grows to
    /// 44 pt without moving the row's layout (#2899).
    private var completedVisibilityButton: some View {
        Button {
            // The rule is in SessionKit (#5006); the screen's onChange of the query saves the new Listening choice.
            model.libraryQuery = LibraryQueryEngine.queryRevealingFinished(model.libraryQuery)
            // Keyboard down too, so the finished rows aren't left under it: the same resign the Done bar sends
            // (ExperienceDesignSystem.swift:417). The search text and filters stay.
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        } label: {
            Text(LibraryQueryEngine.revealsFinishedWithinSearch(query: model.libraryQuery) ? "Include in search" : "Show")
                .expandedHitArea(horizontal: 8, vertical: 12)
        }
    }

    /// "3 finished hidden · Show": one line after the last row, in place of the lines that sat under the chips (#4698).
    @ViewBuilder private var completedHiddenFooter: some View {
        let hidden = model.libraryHidesCompleted ? model.libraryCompletedHiddenCount : 0
        if hidden > 0 {
            HStack(spacing: 6) {
                Text("\(hidden) finished hidden")
                    .foregroundStyle(AppColors.secondaryText)
                Text("·").foregroundStyle(AppColors.secondaryText).accessibilityHidden(true)
                completedVisibilityButton
                    .foregroundStyle(AppColors.evergreen)
                Spacer(minLength: 0)
            }
            .font(.subheadline)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("library.completed.visibility")
            .libraryRowLayout(horizontalSizeClass: horizontalSizeClass)
        }
    }

    // The chip names what narrows the list, from the query alone (#4762); the summary line below the chips keeps its own
    // rule (`hasActiveFilters`), so the everyday Unfinished view stays quiet (#4698).
    private var libraryFiltersMenu: some View {
        let chip = LibraryQueryEngine.libraryFilterChip(query: model.libraryQuery)
        return Menu {
            Section("Content type") {
                Picker("Content type", selection: $model.libraryQuery.contentType) {
                    ForEach(LibraryContentTypeFilter.allCases, id: \.self) { option in
                        Text(displayName(option.rawValue)).tag(option)
                    }
                }
            }
            Section("Listening") {
                Picker("Listening", selection: $model.libraryQuery.listeningState) {
                    ForEach(LibraryListeningStateFilter.allCases, id: \.self) { option in
                        Text(displayName(option.rawValue)).tag(option)
                    }
                }
            }
            Section("Offline") {
                Picker("Offline", selection: $model.libraryQuery.offlineState) {
                    ForEach(LibraryOfflineStateFilter.allCases, id: \.self) { option in
                        Text(displayName(option.rawValue)).tag(option)
                    }
                }
            }
            Section("Shared Margins") {
                Picker("Shared Margins", selection: $model.libraryQuery.sharedMargins) {
                    ForEach(LibrarySharedMarginsFilter.allCases, id: \.self) { option in
                        Text(option.title).tag(option)
                    }
                }
            }
        } label: {
            // Words at every text size, so the fill never carries the state alone (#4762).
            ExperienceFilterChip(isActive: chip.isNarrowing, allowsWrapping: true) {
                LibraryChipLabel(
                    title: chip.title,
                    systemImage: chip.isNarrowing ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle"
                )
            }
        }
        .accessibilityLabel("Filter Library")
        .accessibilityValue(chip.accessibilityValue)
        // A Menu may not pass its label's selected trait through to VoiceOver, so it is repeated here.
        .accessibilityAddTraits(chip.isNarrowing ? .isSelected : [])
        .accessibilityInputLabels(["Filter", chip.title, "Filter Library"])
        .accessibilityIdentifier("library.filter.menu")
    }

    private var sortMenu: some View {
        Menu {
            Picker("Sort", selection: $model.libraryQuery.sort) {
                ForEach(LibrarySort.allCases, id: \.self) { option in
                    Text(displayName(option.rawValue)).tag(option)
                }
            }
        } label: {
            ExperienceFilterChip(isActive: model.libraryQuery.sort != .recentlyAdded, allowsWrapping: true) {
                LibraryChipLabel(title: displayName(model.libraryQuery.sort.rawValue), systemImage: "arrow.up.arrow.down")
            }
        }
        .accessibilityLabel("Sort Library")
        .accessibilityValue(displayName(model.libraryQuery.sort.rawValue))
        .accessibilityInputLabels(["Sort", displayName(model.libraryQuery.sort.rawValue), "Sort Library"])
        .accessibilityIdentifier("library.sort.menu")
    }

    private var hasActiveFilters: Bool {
        model.libraryQuery.contentType != .all
            || model.libraryQuery.listeningState != .unfinished
            || model.libraryQuery.offlineState != .all
            || model.libraryQuery.sharedMargins != .all
    }

    /// A build that can't open the Library shows that, never the empty state (#1969).
    private var screenState: LibraryScreenState {
        LibraryScreenState.resolve(
            accessError: model.libraryAccessError,
            itemCount: model.libraryItems.count + model.libraryCollections.collections.count,
            isCaughtUp: model.libraryIsCaughtUp,
            visibleCount: listEntries.count,
            collectionsLoading: model.libraryCollectionsLoading,
            libraryReading: model.launchLibraryRead.isLoadingLibrary
        )
    }

    @ViewBuilder
    private var items: some View {
        switch screenState {
        case .cannotOpen(let note):
            LibraryCannotOpenNote(note: note) { model.retryLibraryOpen() }
                .experienceListBlock(horizontalSizeClass: horizontalSizeClass)
        case .empty:
            SMExperienceEmptyState(
                systemImage: "books.vertical",
                title: "Your Library is ready",
                detail: "Add a link, text, document, book, or audiobook to begin.",
                actionTitle: "Add to Library"
            ) { addSourceRoute = .linkOrPodcast }
            .experienceListBlock(horizontalSizeClass: horizontalSizeClass)
        case .caughtUp:
            SMExperienceEmptyState(
                systemImage: "checkmark.circle",
                title: "You’re caught up",
                detail: "Everything you completed, and your Margins, are still here.",
                actionTitle: "Show completed"
            ) { model.showCompletedLibraryItems() }
            .experienceListBlock(horizontalSizeClass: horizontalSizeClass)
        case .noMatches:
            // Above the empty card, not after it: with the keyboard up the end of this short list sat against the
            // keyboard's top edge and the "Include in search" tap was lost there (#5006). A search that only finished
            // items match says so here, with the way to include them.
            completedHiddenFooter
            SMExperienceEmptyState(
                systemImage: "magnifyingglass",
                title: "No matches",
                detail: "Change the search or clear the active filters.",
                actionTitle: "Reset search and filters"
            ) {
                model.libraryQuery = LibraryQuery()
                model.libraryQueryChanged()
            }
            .experienceListBlock(horizontalSizeClass: horizontalSizeClass)
        case .loading:
            // Until Following's collections know their saved episodes (#5583), so those never draw loose and then move.
            ProgressView()
                .frame(maxWidth: .infinity, minHeight: 88)
                .accessibilityLabel("Loading your collections")
                .accessibilityIdentifier("library.collections.loading")
                .experienceListBlock(horizontalSizeClass: horizontalSizeClass)
        case .reading:
            // A cold launch reads the Library off the main thread (#3752); until it is in, say so (Cole, 2026-12-10).
            LibraryReadingLine()
                .experienceListBlock(horizontalSizeClass: horizontalSizeClass)
        case .list:
            ForEach(listEntries) { entry in
                listRow(entry)
                    .onAppear { scrollTracker.rowChanged(entry.id, isVisible: true) }
                    .onDisappear { scrollTracker.rowChanged(entry.id, isVisible: false) }
            }
            completedHiddenFooter
        }
    }

    @ViewBuilder
    private func listRow(_ entry: LibraryCollectionEntry) -> some View {
        switch entry {
        case .collection(let collection, let isCurrent):
            // The item rows' rule (`LibraryItemRowFlows`): ▶ pauses when the entry it would start is the one sounding.
            let next = collection.nextEntry
            let isPlayingNow = next.map { model.activePlaybackItemId == $0.itemID && model.activePlaybackIsPlaying } ?? false
            LibraryCollectionRowView(
                row: collection,
                isCurrent: isCurrent,
                artworkURL: next.flatMap { itemArtwork.url(forItem: $0.itemID, includingSiteIcon: true) },
                isPlayingNow: isPlayingNow,
                open: { openCollection = collection.collectionID },
                play: {
                    if isPlayingNow {
                        model.playPauseTapped()
                    } else if let plan = collection.playPlan {
                        model.playCollection(plan, name: collection.name) { pendingNewMarginsOffer = $0 }
                    }
                },
                addToQueue: { model.queueCollection(collection.progress) },
                rename: { beginCollectionRename(collection) },
                exportMargins: { model.exportCollectionMargins(collectionID: collection.collectionID) },
                delete: LibraryCollectionKind(collectionID: collection.collectionID).isFollowingOnly
                    ? nil : { deletingCollection = collection },
                showInFollowing: LibraryCollectionKind(collectionID: collection.collectionID).followingListID.map { listID in
                    { CollectionLinkRouter.shared.open(.following(listID), model: model) }
                }
            )
            .disabled(isSelecting)
            .libraryRowLayout(horizontalSizeClass: horizontalSizeClass)
        case .item(let row, let isCurrent):
            if isSelecting {
                LibrarySelectableRow(
                    isSelected: selection.contains(row.id),
                    label: row.title,
                    toggle: { selection.toggle(row.id) }
                ) { itemRow(row, isCurrent: isCurrent) }
                .libraryRowLayout(horizontalSizeClass: horizontalSizeClass)
            } else {
                itemRow(row, isCurrent: isCurrent)
                    .libraryRowLayout(horizontalSizeClass: horizontalSizeClass)
            }
        }
    }

    private func itemRow(_ row: LibraryItemRow, isCurrent: Bool) -> some View {
        rowFlows.row(
            row, in: .library, model: model, artworkURL: itemArtwork.url(forItem: row.id, includingSiteIcon: true), queuedItemIds: playQueue.itemIds,
            mayShowLoaded: isCurrent,
            showsFinishedCheck: model.libraryQuery.listeningState != .unfinished,
            matchedSender: LibraryQueryEngine.matchedSenderLine(row, query: model.libraryQuery),
            matchedSenderSpoken: LibraryQueryEngine.matchedSenderLine(row, query: model.libraryQuery, spoken: true),
            offer: { pendingNewMarginsOffer = $0 },
            onOpen: { openRow(row) })
    }

    /// Opens the collection a link row on Following asked for (#4343), in either view mode. A different open collection is
    /// replaced: the route is cleared first and the target set after this turn, so the push happens again.
    private func openLinkedCollection(_ target: CollectionLinkRouter.Target?) {
        guard !isEdgeSwipePreview, case .library(let id)? = target else { return }
        // Cleared after this turn: `onReceive` runs inside the publisher's send, before the new value is stored, so
        // clearing it here would be overwritten and the collection would open again on the tab's next appearance.
        Task { @MainActor in if CollectionLinkRouter.shared.pending == target { CollectionLinkRouter.shared.pending = nil } }
        // A Following-only collection (#5583) may not be drawn yet when Following's link opens it; its screen waits.
        guard model.shownCollection(id: id) != nil || LibraryCollectionKind(collectionID: id).isFollowingOnly else { return }
        if isSelecting { endSelecting() }
        openCollection = nil
        Task { @MainActor in openCollection = id }
    }

    /// The pushed collection, as `navigationDestination` wants it; Back sets it to nil.
    private var openedCollection: Binding<LibraryCollectionRoute?> {
        Binding(
            get: { openCollection.map(LibraryCollectionRoute.init(id:)) },
            set: { openCollection = $0?.id })
    }

    private func openRow(_ row: LibraryItemRow) {
        if let noteId = row.spokenNoteId {
            openedNote = SpokenNoteOpening(noteId: noteId, title: row.title, createdAt: row.addedAt)
        } else {
            model.openItemFromTap(id: row.id)
        }
    }

    /// Hands the place to the root view, which outlives this screen.
    private func rememberScroll() {
        scrollTracker.freeze()
        guard let top = scrollTracker.topEntryID else { return }
        scrollMemory = FollowingScrollMemory(topEntryId: top, order: listEntries.map(\.id))
    }

    /// Scrolls back to the remembered row once, the first time the list has rows. The tracker stays
    /// frozen until then, so the rows that appear at the top first don't overwrite the place.
    private func restoreScroll(in ids: [String], using proxy: ScrollViewProxy) {
        guard !restoredScroll, !ids.isEmpty else { return }
        restoredScroll = true
        guard let target = scrollMemory.restoreTarget(in: ids) else {
            scrollTracker.thaw()
            return
        }
        Task { @MainActor in
            // After the list's first layout, or the scroll finds nothing to move.
            try? await Task.sleep(for: .milliseconds(150))
            proxy.scrollTo(target, anchor: .top)
            try? await Task.sleep(for: .milliseconds(150))
            scrollTracker.thaw()
        }
    }

    private func displayName(_ rawValue: String) -> String {
        LibraryQueryEngine.displayName(rawValue)
    }
}

/// What the Library tab shows while a cold launch's Library read runs (#3752): a spinner and a plain line, so a full
/// Library never looks empty, or deleted, for the seconds the read takes.
struct LibraryReadingLine: View {
    var body: some View {
        VStack(spacing: 10) {
            ProgressView()
            Text("Loading your Library…")
                .font(.subheadline)
                .foregroundStyle(AppColors.secondaryText)
        }
        .frame(maxWidth: .infinity, minHeight: 120)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Loading your Library")
        .accessibilityIdentifier("library.reading")
    }
}

/// A Library row. Internal so the app-hosted height test can lay it out (#4062). The Library and a collection's screen
/// both build it through `LibraryItemRowFlows.row`, so the two can't drift apart again (#5473).
struct ExperienceLibraryCompactRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    // The icon tile scales with the text, up to twice its size, so a large glyph is not cut by a fixed frame (#1937).
    @ScaledMetric(relativeTo: .body) private var iconWidth: CGFloat = 38
    @ScaledMetric(relativeTo: .body) private var iconHeight: CGFloat = 44
    // The Margins tag, the unread dot and the finished check scale with the tile, by the same factor and to the same
    // cap, so they keep their proportion to the artwork at every text size (#4698).
    @ScaledMetric(relativeTo: .body) private var tagFontSize: CGFloat = 10
    @ScaledMetric(relativeTo: .body) private var badgeSize: CGFloat = 11
    @Environment(\.liveSessionWindow) private var liveSessionWindow
    /// An outside book's "at 1:31:40" comes from the books index (#1989).
    @ObservedObject private var bookShelf = OutsideBookShelf.shared

    let row: LibraryItemRow
    /// The item's thumbnail, from its own feed entry or its show; nil keeps the icon (#3864).
    var artworkURL: URL?
    /// The item has a session loaded in the player now, not only the one the Continue card offers: only it carries the
    /// "Now playing" value (#4062).
    var isLoadedItem = false
    /// The loaded item is sounding now, so its play button is a pause button inside the ring (#4698).
    var isPlayingNow = false
    /// The list shows finished items on purpose (Everything, Completed), so a finished row carries a check. Under
    /// Unfinished a finished row is listed only for a friend's new Margins, and its unread dot says why (#4698).
    var showsFinishedCheck = false
    /// Why a search listed this row when only who sent its Margins matches: "From Sam and 2 friends" (#4649). Nil when
    /// there is no search or the title, source or author matched. `matchedSenderSpoken` is the same with the whole name.
    var matchedSender: String?
    var matchedSenderSpoken: String?
    /// The listener's speech speed, for a text item's estimated length (#305).
    var playbackSpeed: Double = 1
    /// Which spoken notes were saved to the export folder, for the "Exported" word on a finished note (#3661).
    @ObservedObject var spokenNoteFolders: SpokenNoteFolderLedger
    let onOpen: () -> Void
    let onPlay: () -> Void
    let onComplete: () -> Void
    let onMarkUnfinished: () -> Void
    /// The second mark complete: a finished row with a friend's new Margins (#4289).
    let onMarkMarginsHeard: () -> Void
    let onPrepareOffline: () -> Void
    let onPlayNext: () -> Void
    /// Add to Queue, or Remove from Queue when the item is queued: one name on the swipe, the menu and VoiceOver (#4044).
    /// The state is read from `PlayQueueState` by the screen, never kept on the row.
    var queueAction: QueueRowAction = .add
    /// Does what `queueAction` says: puts the item last in the queue, or takes it out.
    let onAddToQueue: () -> Void
    let onAddToCollection: () -> Void
    /// A spoken note's Export (#3660); nil for every other row.
    var onExport: (() -> Void)?
    /// A spoken note's Rename… (#3663); nil for every other row.
    var onRename: (() -> Void)?
    /// A finished spoken note's "Save to Export Folder" (#3661), the way to try again after the folder was set up.
    var onSaveToFolder: (() -> Void)?
    let onDelete: () -> Void
    /// The row's place on a collection's screen: "3" leads the detail line, "3 of 8" leads VoiceOver (#5473). Nil in the
    /// Library.
    var place: LibraryRowPlace?
    /// What ▶ does beyond the row's own label, on a collection's screen: "Then plays the rest of Daily Brief in order."
    var playHint: String?
    /// Remove from Collection, on a collection's screen (#5473): the trailing swipe's first button in place of Delete, so
    /// "out of this collection" never takes the item out of the whole Library, and a menu item above Move to Recently
    /// Deleted. Nil in the Library.
    var onRemoveFromCollection: (() -> Void)?
    /// Lines that belong to this row on a collection's screen: the source's stop dots (#5872) and the AI's line on why it
    /// chose it (#6467). They sit under the row's top line, at the title's inset (under the ▶ line at accessibility sizes),
    /// above the row's divider, so each reads as its own row's and never as a caption of the next, and no control moves
    /// when they arrive. Nil draws nothing. Kept out of the open button, so VoiceOver reads them on their own.
    var footer: AnyView?

    /// The same row with `footer` under its title.
    func withFooter(_ footer: AnyView?) -> Self {
        var row = self
        row.footer = footer
        return row
    }

    /// At accessibility sizes the title gets its own full-width line, with the icon and the play button together on a line
    /// below it. Beside them the title was left about half the row and broke letter by letter (#2056). The open button
    /// stays ahead of the play button, so the VoiceOver order is the same at every size.
    @ViewBuilder private var rowLayout: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 8) {
                openButton
                HStack(spacing: 12) {
                    iconTile
                    Spacer(minLength: 0)
                    playButton
                }
                // Last, under the ▶ line: lines that arrive on their own never push a control (#6467, #6478).
                footer
            }
        } else {
            VStack(alignment: .leading, spacing: 4) {
                // The top line keeps the row's own height and centring, footer or not, so ▶ and the title stay put while
                // a footer arrives, grows or goes (#6467, #6478).
                HStack(alignment: .center, spacing: 12) {
                    iconTile
                    openButton
                    playButton
                }
                .frame(minHeight: Self.minimumHeight - 2 * Self.verticalPadding, alignment: .leading)
                if let footer {
                    footer.padding(.leading, tileWidth + 12) // at the title's inset
                }
            }
        }
    }

    private static let minimumHeight: CGFloat = 68
    private static let verticalPadding: CGFloat = 10
    /// The icon tile's width, which the title's inset follows.
    private var tileWidth: CGFloat { min(max(iconWidth, 38), 76) }

    /// The tile, with the Margins tag hanging off its bottom edge, the unread dot on its top corner and, where the list
    /// shows finished items on purpose, a check on the other top corner (#4698). Nothing here adds a line to the row.
    /// The tile stays hidden from VoiceOver; the open button reads the count and who the new ones are from.
    private var iconTile: some View {
        let width = tileWidth
        let height = min(max(iconHeight, 44), 88)
        let scale = width / 38
        // The artwork is a square centred in the tile; the symbol tile fills it. The badges sit on the picture's corners.
        let pictureInset = artworkURL == nil ? 0 : (height - width) / 2
        let tagHeight = 15 * scale
        let badge = min(max(badgeSize, 11), 22)
        return iconTileArtwork
            .overlay(alignment: .bottom) {
                if let tag = lines.marginTag {
                    marginTag(tag, height: tagHeight)
                        .offset(y: tagHeight / 2 - pictureInset)
                }
            }
            .overlay(alignment: .topTrailing) {
                if lines.hasNewMargins {
                    Circle()
                        .fill(AppColors.unread)
                        .overlay(Circle().strokeBorder(AppColors.bone, lineWidth: 2 * scale))
                        .frame(width: badge + 4 * scale, height: badge + 4 * scale)
                        .offset(x: 4 * scale, y: pictureInset - 4 * scale)
                        .accessibilityIdentifier("library.newMargins.\(row.id)")
                }
            }
            .overlay(alignment: .topLeading) {
                if showsFinishedCheck && row.isCompleted {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: badge + 3 * scale, weight: .semibold))
                        .foregroundStyle(AppColors.bone, AppColors.secondaryText)
                        .background(Circle().fill(AppColors.bone).padding(-1.5 * scale))
                        .offset(x: -4 * scale, y: pictureInset - 4 * scale)
                        .accessibilityIdentifier("library.finished.\(row.id)")
                }
            }
            .accessibilityHidden(true)
    }

    /// A small grey tag: the Margins glyph and the count. It is grey whether or not the Margins were heard; only the
    /// unread dot is coloured. Outlined in the row's background so it never runs into the picture.
    private func marginTag(_ count: String, height: CGFloat) -> some View {
        let size = min(max(tagFontSize, 10), 20)
        return HStack(spacing: size * 0.2) {
            Image(systemName: "quote.bubble.fill")
                .font(.system(size: size * 0.85, weight: .semibold))
            Text(count)
                .font(.system(size: size, weight: .semibold).monospacedDigit())
        }
        .foregroundStyle(AppColors.bone)
        .padding(.horizontal, size * 0.4)
        .frame(height: height)
        .background(AppColors.secondaryText, in: RoundedRectangle(cornerRadius: height * 0.34, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: height * 0.34, style: .continuous).strokeBorder(AppColors.bone, lineWidth: size * 0.18))
        .fixedSize()
    }

    /// The row's outside-book kind (#1989), or nil for every other item.
    private var bookKind: ElsewhereKind? { OutsideBook.kind(referenceType: row.sourceReferenceType) }

    @ViewBuilder private var iconTileArtwork: some View {
        let width = tileWidth
        let height = min(max(iconHeight, 44), 88)
        if let bookKind {
            // The generated cover, in the same column as other rows' thumbnails, so the titles align.
            BookCoverTile(title: row.title, kind: bookKind, width: min(width, height * 92 / 132))
                .frame(width: width, height: height)
        } else if let artworkURL {
            // The item's thumbnail in the icon's place: a square the tile's width, centred in the tile's height, so the
            // row's height rules are unchanged. While it loads, or when it can't, the icon shows in the same square (#3864).
            ArtworkThumbnail(url: artworkURL, fallback: AnyView(symbolTile(width: width, height: width)))
                .frame(width: width, height: width)
                .clipShape(RoundedRectangle(cornerRadius: width * 0.22, style: .continuous))
                .frame(width: width, height: height)
                .accessibilityHidden(true)
        } else {
            // No picture: the same square and corners as a picture, so every row's left column is one shape (#6025).
            symbolTile(width: width, height: width)
                .clipShape(RoundedRectangle(cornerRadius: width * 0.22, style: .continuous))
                .frame(width: width, height: height)
        }
    }

    private func symbolTile(width: CGFloat, height: CGFloat) -> some View {
        Image(systemName: mediaSymbol)
            .font(.body.weight(.semibold))
            .foregroundStyle(AppColors.evergreen)
            .frame(width: width, height: height)
            .background(AppColors.softGreen.opacity(0.55))
            // The row's own text already says the kind (`LibraryRowDetail`), so the icon is not a third stop per row.
            .accessibilityHidden(true)
    }

    private var openButton: some View {
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: 3) {
                Text(row.title)
                    .font(.headline)
                    .foregroundStyle(AppColors.text)
                    .multilineTextAlignment(.leading)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                detailLineView
                    .font(.subheadline)
                    .foregroundStyle(AppColors.secondaryText)
                    .multilineTextAlignment(.leading)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // Title, length, byline and kind, Margins, then whether it is the item playing (#4062).
        .accessibilityLabel(openAccessibilityLabel)
        .accessibilityValue(isLoadedItem ? "Now playing" : "")
        .accessibilityIdentifier("library.row.\(row.id)")
    }

    @ViewBuilder private var playButton: some View {
        if bookKind != nil { bookStartButton } else { itemPlayButton }
    }

    /// A book doesn't play here: its round button starts a session on it (the Add sheet's Live Session icon, never ▶),
    /// with its Pick up sheet up.
    private var bookStartButton: some View {
        Button {
            LiveSessionLinkRouter.shared.openPickUp(bookItemId: row.id, window: liveSessionWindow)
        } label: {
            BookStartCircle()
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Start a session on \(row.title)")
        .accessibilityIdentifier("library.book.start.\(row.id)")
    }

    private var itemPlayButton: some View {
        Button(action: onPlay) {
            LibraryRowPlayLabel(
                isReadyOffline: row.offlineState == .readyOffline, isPreparing: row.startupAudioState == .preparing,
                progress: lines.ringFraction, isPlaying: isPlayingNow)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(playActionTitle)
        .accessibilityValue(playAccessibilityValue)
        .accessibilityHint(playHint ?? "")
        .accessibilityIdentifier("queue.start.\(row.id)")
    }

    var body: some View {
        rowLayout
        .task(id: bookKind != nil) { if bookKind != nil { OutsideBookBridge.model?.loadOutsideBookShelf() } }
        .padding(.horizontal, 12)
        .padding(.vertical, Self.verticalPadding)
        .frame(maxWidth: .infinity, minHeight: Self.minimumHeight, alignment: .leading)
        .contentShape(Rectangle())
        .background(AppColors.bone)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(AppColors.border.opacity(0.8))
                .frame(height: 1)
        }
        .contextMenu {
            Button("Open", systemImage: "arrow.right", action: onOpen)
            Button(playActionTitle, systemImage: "play", action: onPlay)
            ForEach(ItemQuickAction.completionActions(for: row), id: \.self) { action in
                switch action {
                case .markComplete: Button("Mark Complete", systemImage: "checkmark.circle", action: onComplete)
                case .markMarginsHeard:
                    Button("Mark Margins Heard", systemImage: "checkmark.bubble", action: onMarkMarginsHeard)
                        .accessibilityIdentifier("library.markMarginsHeard.\(row.id)")
                default: Button("Mark Unfinished", systemImage: "arrow.uturn.backward.circle", action: onMarkUnfinished)
                }
            }
            if row.offlineState != .readyOffline {
                Button("Prepare Offline", systemImage: "arrow.down.circle", action: onPrepareOffline)
            }
            Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward", action: onPlayNext)
                .accessibilityIdentifier("library.playNext.\(row.id)")
            Button(queueAction.title, systemImage: queueAction.systemImage, action: onAddToQueue)
                .accessibilityIdentifier("library.addToQueue.\(row.id)")
            Button("Add to Collection…", systemImage: "folder.badge.plus", action: onAddToCollection)
                .accessibilityIdentifier("library.addToCollection.\(row.id)")
            if let onExport {
                Button("Export…", systemImage: "doc.text", action: onExport)
                    .accessibilityIdentifier("library.export.\(row.id)")
            }
            if let onRename {
                Button("Rename…", systemImage: "pencil", action: onRename)
                    .accessibilityIdentifier("library.rename.\(row.id)")
            }
            if let onSaveToFolder {
                Button("Save to Export Folder", systemImage: "folder.badge.plus", action: onSaveToFolder)
                    .accessibilityIdentifier("library.saveToFolder.\(row.id)")
            }
            if let onRemoveFromCollection {
                Button("Remove from Collection", systemImage: "folder.badge.minus", action: onRemoveFromCollection)
                    .accessibilityIdentifier("library.removeFromCollection.\(row.id)")
            }
            if row.canDelete {
                Button("Move to Recently Deleted", systemImage: "trash", role: .destructive, action: onDelete)
            }
        }
        // One long swipe completes again (#584): Undo and Mark Unfinished (#273) recover a stray one.
        // Mark Unfinished on a completed row still takes a tap.
        .swipeActions(edge: .leading, allowsFullSwipe: !row.isCompleted) {
            if !row.isCompleted {
                Button(action: onComplete) { Label("Complete", systemImage: "checkmark.circle.fill") }
                    .tint(AppColors.swipeEvergreen)
                    .accessibilityIdentifier("library.complete.\(row.id)")
            } else {
                if ItemQuickAction.completionActions(for: row).contains(.markMarginsHeard) {
                    Button(action: onMarkMarginsHeard) { Label("Margins Heard", systemImage: "checkmark.bubble.fill") }
                        .tint(AppColors.swipeEvergreen)
                        .accessibilityIdentifier("library.marginsHeard.\(row.id)")
                }
                if row.canMarkUnfinished {
                    Button(action: onMarkUnfinished) { Label("Unfinished", systemImage: "arrow.uturn.backward.circle.fill") }
                        .tint(AppColors.swipeOchre)
                        .accessibilityIdentifier("library.unfinished.\(row.id)")
                }
            }
            // Second, so a long swipe still takes the first button; on a row with no other button it is the only one and
            // allowsFullSwipe is false (#4044).
            Button(action: onAddToQueue) { Label(queueAction.title, systemImage: queueAction.systemImage) }
                .tint(AppColors.swipeSlate)
                .accessibilityIdentifier("library.queueSwipe.\(row.id)")
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            // On a collection's screen the full swipe takes the item out of the collection only (#5473); Move to Recently
            // Deleted stays in the menu.
            if let onRemoveFromCollection {
                Button(role: .destructive, action: onRemoveFromCollection) { Label("Remove", systemImage: "folder.badge.minus") }
                    .accessibilityIdentifier("library.removeSwipe.\(row.id)")
            } else if row.canDelete {
                Button(role: .destructive, action: onDelete) { Label("Delete", systemImage: "trash") }
            }
            if let onExport {
                Button(action: onExport) { Label("Export", systemImage: "doc.text") }
                    .tint(AppColors.swipeEvergreen)
                    .accessibilityIdentifier("library.exportSwipe.\(row.id)")
            }
            if row.offlineState != .readyOffline {
                Button(action: onPrepareOffline) { Label("Offline", systemImage: "arrow.down.circle") }
                    .tint(AppColors.swipeOchre)
            }
        }
        .accessibilityAction(named: playActionTitle, onPlay)
        .accessibilityActions {
            ForEach(ItemQuickAction.completionActions(for: row), id: \.self) { action in
                switch action {
                case .markComplete: Button("Mark Complete", action: onComplete)
                case .markMarginsHeard: Button("Mark Margins Heard", action: onMarkMarginsHeard)
                default: Button("Mark Unfinished", action: onMarkUnfinished)
                }
            }
            Button("Play Next", action: onPlayNext)
            Button(queueAction.title, action: onAddToQueue)
        }
        // The same guards as the context menu and swipe actions above (#1917).
        .accessibilityActions {
            if row.offlineState != .readyOffline {
                Button("Prepare Offline", action: onPrepareOffline)
            }
            Button("Add to Collection", action: onAddToCollection)
            if let onExport {
                Button("Export", action: onExport)
            }
            if let onRename {
                Button("Rename", action: onRename)
            }
            if let onSaveToFolder {
                Button("Save to Export Folder", action: onSaveToFolder)
            }
            if let onRemoveFromCollection {
                Button("Remove from Collection", action: onRemoveFromCollection)
            }
            if row.canDelete {
                Button("Move to Recently Deleted", action: onDelete)
            }
        }
    }

    /// The words of the row's progress and Margins lines: time left, the ring's fraction, yours and a friend's (#4062).
    /// Worked out from the row alone, which the one Library read already filled, never from the store.
    private var lines: LibraryRowLines {
        LibraryRowLines(row: row, playbackSpeed: playbackSpeed, isExported: isSavedToExportFolder)
    }

    /// The progress words come first ("about 24 min left", "Completed"), then byline, kind and status as before. The
    /// separate percent is gone: the words say how much is left and the ring shows the fraction (#4062).
    private var detail: LibraryRowDetail { detail(matched: matchedSender) }

    private func detail(matched: String?) -> LibraryRowDetail {
        // "· in Daily Brief" on the end while a search or filter lists a collection's items on their own (#3769).
        LibraryRowDetail(byline: sourceByline, kind: mediaLabel, length: lines.progress, listening: nil,
                         status: LibraryCollectionListEngine.detailLine(statusDetail ?? "", collectionNames: row.collectionNames),
                         matched: matched, place: place?.visible,
                         draft: LibraryRowDetail.draftLabel(draftNumber: row.draftNumber, asked: row.draftAsked)) // #5523
    }

    private var openAccessibilityLabel: String {
        if let bookKind {
            let line = OutsideBookWords.libraryDetail(author: row.author, kind: bookKind, stop: bookShelf.entry(itemId: row.id)?.stop)
            return [row.title, line, lines.marginsSpoken].compactMap { $0 }.joined(separator: ". ")
        }
        let rest = detail(matched: matchedSenderSpoken).rest
        // On a collection's screen the place comes first: "3 of 8. <title>. …" (#5473).
        return [place?.spoken, row.title, lines.progressSpoken, rest.isEmpty ? nil : rest, lines.marginsSpoken]
            .compactMap { $0 }.joined(separator: ". ")
    }

    private var playAccessibilityValue: String {
        let readiness = row.startupAudioState == .preparing
            ? "Preparing audio, \(startupProgressDescription). Playback can start now."
            : row.startupAudioState == .waiting ? "Waiting to prepare audio. Playback can start now."
            : (row.offlineState == .readyOffline ? "Ready offline" : "Ready to start")
        // A row not started or finished keeps its value as it was; an item in progress says how far along it is.
        guard lines.ringFraction != nil, let spoken = lines.progressSpoken else { return readiness }
        return "\(spoken). \(readiness)"
    }

    /// One line, except at the largest non-accessibility size, where a status such as "Opening audio unavailable ·
    /// Live voice available" may take two instead of being cut off (#1937). Default sizes keep the compact row.
    private var detailLineLimit: Int { dynamicTypeSize >= .xxxLarge ? 2 : 1 }

    /// The lead (a collection's place and the length) keeps its room on the line; a long byline or status truncates
    /// instead (#305, #5473).
    @ViewBuilder private var detailLineView: some View {
        let detail = detail
        if let bookKind {
            Text(OutsideBookWords.libraryDetail(author: row.author, kind: bookKind, stop: bookShelf.entry(itemId: row.id)?.stop))
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : detailLineLimit)
        } else if dynamicTypeSize.isAccessibilitySize {
            Text(detail.fullLine)
        } else if let lead = detail.lead {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                Text(lead).fixedSize().layoutPriority(1)
                Text(detail.restAfterLead).lineLimit(detailLineLimit)
            }
        } else {
            Text(detail.rest).lineLimit(detailLineLimit)
        }
    }

    private var sourceByline: String? {
        LibraryRowWording.byline(sourceTitle: row.sourceTitle, author: row.author, title: row.title)
    }

    private var playActionTitle: String {
        if isPlayingNow { return "Pause \(row.title)" }
        if (row.continuationProgressPercent ?? 0) >= ItemFinishedRule.atEndPercent { return "Replay \(row.title)" }
        return row.hasContinuationSession ? "Continue \(row.title)" : "Start \(row.title)"
    }

    private var mediaSymbol: String { row.mediaSymbol }

    /// A finished spoken note that was saved to the export folder says so, in words (#3661).
    private var isSavedToExportFolder: Bool {
        guard let noteId = row.spokenNoteId else { return false }
        return !spokenNoteFolders.savedFolders(forNoteId: noteId).isEmpty
    }

    private var mediaLabel: String {
        LibraryRowWording.kindLabel(
            mediaType: row.mediaType,
            sourceReference: row.sourceReference,
            sourceReferenceType: row.sourceReferenceType,
            usesNewReader: row.usesNewReader
        )
    }

    private var offlineDetailLabel: String? {
        switch row.startupAudioState {
        case .waiting:
            return "Waiting"
        case .preparing:
            return "Preparing audio · \(startupProgressDescription)"
        case .ready where row.offlineState != .readyOffline:
            return "Ready to start"
        case .paused:
            return "Opening audio paused"
        case .failed:
            return "Opening audio unavailable · Live voice available"
        case .notRequired, .ready:
            break
        }
        return switch row.offlineState {
        case .readyOffline: "Offline"
        case .preparing: "Preparing"
        case .needsRepreparation: "Needs update"
        case .onlineOnly, .all: nil
        }
    }

    private var statusDetail: String? {
        offlineDetailLabel
    }

    private var startupProgressDescription: String {
        let target = max(1, row.startupAudioTargetChunkCount)
        return "\(min(row.startupAudioCompletedChunkCount, target)) of \(target)"
    }
}

extension View {
    /// The Library's row insets, also used by a collection's screen (#5473).
    func libraryRowLayout(horizontalSizeClass: UserInterfaceSizeClass?) -> some View {
        listRowInsets(EdgeInsets(
            top: 0,
            leading: horizontalSizeClass == .regular ? 28 : 16,
            bottom: 0,
            trailing: horizontalSizeClass == .regular ? 28 : 16
        ))
        .listRowBackground(AppColors.bone)
        .listRowSeparator(.hidden)
    }
}

/// The Library row's play button face: a 40 pt circle inside a 44 pt hit area (#151).
struct LibraryRowPlayLabel: View {
    // The circle grows with its glyph, up to twice its size, and never below the 44 pt hit area (#1937).
    @ScaledMetric(relativeTo: .body) private var diameter: CGFloat = 40
    let isReadyOffline: Bool
    let isPreparing: Bool
    /// How far the listener is through an item in progress, 0...1; nil draws no ring (#4062). The ring sits inside the
    /// circle's own edge, so the button keeps its size and the 44 pt hit area. The row's words say the same thing.
    var progress: Double?
    /// The item is sounding now: the face is a pause glyph inside the same ring (#4698).
    var isPlaying = false

    private static let ringWidth: CGFloat = 2.5

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Image(systemName: isPlaying ? "pause.fill" : (isReadyOffline ? "play.fill" : "play"))
                .foregroundStyle(AppColors.evergreen)
                .frame(width: min(max(diameter, 40), 80), height: min(max(diameter, 40), 80))
                .background(AppColors.softGreen, in: Circle())
                .overlay { ring }
            if isPreparing {
                ProgressView()
                    .controlSize(.mini)
                    .tint(AppColors.evergreen)
                    .padding(2)
                    .background(AppColors.panel, in: Circle())
            }
        }
        .minimumTapTarget()
    }

    /// A thin full track in the separator colour and an arc for the fraction listened, from the top, clockwise.
    @ViewBuilder private var ring: some View {
        if let progress {
            ZStack {
                Circle().strokeBorder(AppColors.border, lineWidth: Self.ringWidth)
                Circle()
                    .inset(by: Self.ringWidth / 2)
                    .trim(from: 0, to: min(max(progress, 0), 1))
                    .stroke(AppColors.evergreen, style: StrokeStyle(lineWidth: Self.ringWidth, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .accessibilityHidden(true)
        }
    }
}

/// The icon and words of a Library Filter, Sort or Show chip. At accessibility sizes the icon sits above the words, so
/// the words have the chip's whole width: in a `List`, a `Label` wraps them around its icon, and the first line beside
/// the icon broke "Recently" (#6979).
struct LibraryChipLabel: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let title: String
    let systemImage: String

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 4) {
                Image(systemName: systemImage).accessibilityHidden(true)
                Text(title)
            }
        } else {
            Label(title, systemImage: systemImage)
        }
    }
}

/// The Library's Filter and Sort chips: side by side when both fit at their natural width, otherwise stacked, Filter
/// above Sort, each as wide as its words and aligned to the leading edge; always stacked at accessibility sizes (#4762).
/// It is a `Layout`, not `ViewThatFits` or `AdaptiveStack`, so each `Menu` keeps one identity: a pick that changes a
/// label's width (such as `Needs Repreparation`) then never rebuilds the chip under VoiceOver focus as its menu closes.
///
/// No chip is ever measured with `.unspecified`. The Test Desk saw both chips placed about 45 pt wide on iOS 26, the
/// chip's 44 pt tap-target floor, so a `Menu` appears to answer an unspecified proposal with that floor rather than its
/// label's width (inferred from the capture, not traced in SwiftUI). The wrap-safe label then broke its words a letter
/// per line into tall glyph-only columns at the default text size (#4762, Test Desk FAIL on 17b235a). Instead, a chip's
/// one-line width is read by offering it unlimited width (nothing in it is greedy, so it answers with its words' width,
/// as `HStack`'s probes did before), and a stacked chip is offered the column's width so its label can wrap.
/// Internal for its test.
struct LibraryChipRowLayout: Layout {
    var spacing: CGFloat
    var forcesColumn: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let ideal = oneLineSizes(subviews)
        if isRow(ideal: ideal, width: proposal.width) {
            let width = ideal.reduce(0) { $0 + $1.width } + gaps(subviews.count)
            return CGSize(width: width, height: ideal.map(\.height).max() ?? 0)
        }
        let sizes = subviews.map { $0.sizeThatFits(columnOffer(proposal.width)) }
        var width = sizes.map(\.width).max() ?? 0
        if let limit = proposal.width { width = min(width, limit) }
        return CGSize(width: width, height: sizes.reduce(0) { $0 + $1.height } + gaps(subviews.count))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let ideal = oneLineSizes(subviews)
        if isRow(ideal: ideal, width: bounds.width) {
            var x = bounds.minX
            for (subview, size) in zip(subviews, ideal) {
                subview.place(at: CGPoint(x: x, y: bounds.midY), anchor: .leading, proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            return
        }
        // A label only wraps when it is offered the column's width.
        let offer = columnOffer(bounds.width)
        var y = bounds.minY
        for subview in subviews {
            let size = subview.sizeThatFits(offer)
            subview.place(at: CGPoint(x: bounds.minX, y: y), anchor: .topLeading, proposal: offer)
            y += size.height + spacing
        }
    }

    /// Each chip's width with its words on one line: unlimited width, never `.unspecified` (see above).
    private func oneLineSizes(_ subviews: Subviews) -> [CGSize] {
        subviews.map { $0.sizeThatFits(ProposedViewSize(width: .infinity, height: nil)) }
    }

    /// The width a stacked chip is offered; never nil, which would be `.unspecified` again.
    private func columnOffer(_ width: CGFloat?) -> ProposedViewSize {
        ProposedViewSize(width: width ?? .infinity, height: nil)
    }

    private func isRow(ideal: [CGSize], width: CGFloat?) -> Bool {
        !forcesColumn && ideal.reduce(0) { $0 + $1.width } + gaps(ideal.count) <= (width ?? .infinity)
    }

    private func gaps(_ count: Int) -> CGFloat {
        spacing * CGFloat(max(count - 1, 0))
    }
}

/// TEMPORARY (#5360 diagnosis).
@MainActor
final class Diag5360 {
    static let shared = Diag5360()

    func start(_ name: String) {
        guard let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .flatMap(\.windows).first(where: \.isKeyWindow) else { return }
        func find(_ view: UIView) -> UICollectionView? {
            if let list = view as? UICollectionView { return list }
            return view.subviews.lazy.compactMap { find($0) }.first
        }
        guard let list = find(window) else { return }
        Task { @MainActor in
            var names: [ObjectIdentifier: String] = [:]
            var log: [String] = []
            var shots: [(Int, UIImage)] = []
            let start = ContinuousClock.now
            let length: Duration = .milliseconds(22_000)
            var nextShot = 0
            while ContinuousClock.now - start < length {
                let ms = Int((ContinuousClock.now - start) / .milliseconds(1))
                var parts: [String] = []
                for cell in list.subviews.compactMap({ $0 as? UICollectionViewCell }) {
                    let id = ObjectIdentifier(cell)
                    if names[id] == nil { names[id] = "c\(names.count)" }
                    let shown = cell.layer.presentation() ?? cell.layer
                    let content = cell.contentView.layer.presentation() ?? cell.contentView.layer
                    let hosted = cell.contentView.subviews.first.map { $0.layer.presentation() ?? $0.layer }
                    let path = list.indexPath(for: cell).map { "\($0.item)" } ?? "-"
                    let others = cell.subviews.filter { $0 !== cell.contentView }
                        .map { "\(type(of: $0)):\(Int($0.frame.minX)),\(Int($0.frame.width)),a\($0.alpha)\($0.isHidden ? "H" : "")" }
                    parts.append("\(names[id]!)@\(path) y=\(Int(shown.frame.minY)) h=\(Int(shown.frame.height)) o=\(shown.opacity) cx=\(Int(content.frame.minX)) co=\(content.opacity) ho=\(hosted?.opacity ?? -1) z=\(shown.zPosition)\(cell.isHidden ? " HIDDEN" : "")\(cell.contentView.isHidden ? " CVHIDDEN" : "") sw=\((cell as? UICollectionViewCell)?.configurationState.isSwiped == true) [\(others.joined(separator: ";"))]")
                }
                let line = parts.sorted().joined(separator: " | ")
                if log.last?.hasSuffix(line) != true { log.append("t=\(ms) \(line)") }
                if ms >= nextShot, shots.count < 56 {
                    let format = UIGraphicsImageRendererFormat()
                    format.scale = 1
                    let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
                        window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
                    }
                    shots.append((ms, image))
                    nextShot = ms + 400
                }
                try? await Task.sleep(for: .milliseconds(10))
            }
            let columns = 8
            let cell = CGSize(width: window.bounds.width / 2, height: window.bounds.height / 2)
            let rows = (shots.count + columns - 1) / columns
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let sheet = UIGraphicsImageRenderer(size: CGSize(width: cell.width * CGFloat(columns), height: cell.height * CGFloat(rows)), format: format).image { _ in
                for (index, shot) in shots.enumerated() {
                    let origin = CGPoint(x: CGFloat(index % columns) * cell.width, y: CGFloat(index / columns) * cell.height)
                    shot.1.draw(in: CGRect(origin: origin, size: cell))
                    ("\(shot.0) ms" as NSString).draw(at: CGPoint(x: origin.x + 4, y: origin.y + cell.height - 40),
                        withAttributes: [.foregroundColor: UIColor.red, .font: UIFont.boldSystemFont(ofSize: 14)])
                }
            }
            try? sheet.jpegData(compressionQuality: 0.35)?.write(to: URL(fileURLWithPath: "/tmp/sm5360-\(name).jpg"))
            try? log.joined(separator: "\n").write(toFile: "/tmp/sm5360-\(name).txt", atomically: true, encoding: .utf8)
        }
    }
}
