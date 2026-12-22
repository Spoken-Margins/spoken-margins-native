import SwiftUI
import SessionKit

/// Where a collection row leads in the Library's navigation (#3769).
struct LibraryCollectionRoute: Hashable, Identifiable {
    let id: String
}

/// A collection's own screen (#3769, owner's decision 2026-11-19): its items in order, each drawn with the Library's own
/// row and its place number (#5473); Play All from the first unfinished item with the rest queued; a row's ▶ plays from
/// that item with the rest queued, and its title opens it; Add to Queue; Export Margins; Rename; Delete Collection,
/// which keeps every item; and Select with Remove from Collection. It opens on the unfinished items, and a chip shows the
/// finished ones or all (#6026). A collection whose sources carry AI stops (#5872) leads with Play the Stops, shows each
/// source's stops under its row, and ends with What next?.
struct LibraryCollectionScreen: View {
    @EnvironmentObject private var model: Gate1AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.isEdgeSwipePreview) private var isEdgeSwipePreview
    /// The collection's Following part, when it holds shows too (#4343).
    @ObservedObject private var listsState = FollowListsState.shared

    let collectionID: String
    /// Opens a spoken note's own screen. The Library hosts that cover, so it passes this in (#5473).
    let openNote: (SpokenNoteOpening) -> Void

    @State private var pendingNewMarginsOffer: NewMarginsOfferRequest?
    @State private var renaming: ItemCollection?
    @State private var renameText = ""
    @State private var problem: String?
    @State private var confirmsDelete = false
    @State private var choosesAssignment = false
    @State private var isSelecting = false
    @State private var selection = LibrarySelection()
    /// Which items the list shows (#6026): the listener's last pick for this collection, Unfinished until one is made.
    @State private var showing: LibraryCollectionShowing
    /// The rows' builder and what their actions open, the same as the Library's (#5473).
    @StateObject private var rowFlows = LibraryItemRowFlows()
    @ObservedObject private var playQueue = PlayQueueState.shared
    @ObservedObject private var itemArtwork = ItemArtworkModel.shared
    /// The research trail under way, for Continue the Stops (#5872).
    @ObservedObject private var stopTrailState = StopTrailState.shared
    @State private var isShowingWhatNext = false

    init(collectionID: String, openNote: @escaping (SpokenNoteOpening) -> Void) {
        self.collectionID = collectionID
        self.openNote = openNote
        _showing = State(initialValue: LibraryCollectionShowingStore().showing(for: collectionID))
    }

    /// The collection as the Library has it now; nil once it is deleted.
    private var row: LibraryCollectionRow? {
        model.libraryCollectionRows.first { $0.collectionID == collectionID }
    }

    /// The stored collection, which edits act on; nil for a Following-only collection (#5583), which isn't stored.
    private var collection: ItemCollection? {
        model.libraryCollections.collections.first { $0.id == collectionID }
    }

    /// The Following collection this is, when it has no Library part (#5583).
    private var followingOnlyListID: String? { LibraryCollectionKind(collectionID: collectionID).followingListID }

    /// Items that belong only through one of the collection's shows (#5583): "Remove from Collection" would bring them
    /// straight back, so it is never offered for them.
    private var derivedItemIDs: Set<String> { model.libraryCollectionsShown.derivedItemIDs[collectionID] ?? [] }

    /// Select's Remove from Collection, only while every ticked item was filed by hand.
    private var collectionForSelect: ItemCollection? {
        guard let collection, !selectedRows.contains(where: { derivedItemIDs.contains($0.id) }) else { return nil }
        return collection
    }

    /// The rows the list draws now, in the collection's order (#6026).
    private var shownList: LibraryCollectionShownList? {
        row.map { LibraryCollectionShownList($0.progress, showing: showing) }
    }

    /// The listed rows' ids: Select and Select All act on what is on screen.
    private var entryIDs: [String] { shownList?.entries.map(\.itemID) ?? [] }

    /// The collection's AI stops across its sources (#5872); nil when it has none, and the screen is as before.
    private var trail: CollectionStopTrail? {
        guard let row else { return nil }
        let trail = model.stopTrail(for: row)
        return trail.sources.contains { !$0.stops.isEmpty || $0.isWaiting || $0.unplacedCount > 0 } ? trail : nil
    }

    private var followingPart: FollowList? {
        CollectionNames.list(pairedWith: collectionID, collections: model.libraryCollections.collections, lists: listsState.lists)
    }

    var body: some View {
        List {
            if let row {
                header(row)
                    .experienceListBlock(horizontalSizeClass: horizontalSizeClass, verticalPadding: 8)
                // "In Following · 3 shows" when the collection holds shows too; hidden while Select is on (#4343).
                if !isSelecting {
                    CollectionLinkRow(model: model, side: .library(collectionID: collectionID), subscriptions: model.feedSubscriptions)
                        .experienceListBlock(horizontalSizeClass: horizontalSizeClass, verticalPadding: 4)
                }
                // The essay page (#6007): on a stored collection that has an assignment or any Margin.
                if !isSelecting, let collection, showsEssayPage(row) {
                    EssayPageCard(
                        title: collection.name,
                        members: row.progress.entries.map { entry in
                            .init(itemID: entry.itemID, isAssignment: isAssignment(entry))
                        },
                        marginCounts: row.progress.entries.map(\.row.marginCount))
                        .experienceListBlock(horizontalSizeClass: horizontalSizeClass, verticalPadding: 6)
                }
                if row.progress.entries.isEmpty {
                    Text(row.progress.isImporting ? row.progress.detailLine : "Nothing here yet. In the Library, tap Select, tick what belongs here, then Add to Collection.")
                        .font(.subheadline)
                        .foregroundStyle(AppColors.secondaryText)
                        .experienceListBlock(horizontalSizeClass: horizontalSizeClass)
                }
                let trail = trail
                let shown = LibraryCollectionShownList(row.progress, showing: showing)
                if let card = shown.emptyCard {
                    SMExperienceEmptyState(
                        systemImage: card.symbol, title: card.title, detail: card.detail,
                        actionTitle: LibraryCollectionShownList.showAllWords
                    ) { pick(.all) }
                    .accessibilityIdentifier("library.collection.emptyShowing")
                    .experienceListBlock(horizontalSizeClass: horizontalSizeClass)
                }
                ForEach(Array(shown.entries.enumerated()), id: \.element.id) { index, entry in
                    if let caption = assignmentCaption(at: index, entries: shown.entries) {
                        Text(caption)
                            .font(.footnote)
                            .textCase(.uppercase)
                            .foregroundStyle(AppColors.secondaryText)
                            .accessibilityAddTraits(.isHeader)
                            .experienceListBlock(horizontalSizeClass: horizontalSizeClass, verticalPadding: 2)
                    }
                    entryRow(entry, progress: row.progress)
                        .libraryRowLayout(horizontalSizeClass: horizontalSizeClass)
                    stopDots(for: entry.itemID, in: trail)
                }
                if let hidden = shown.hiddenLine, !isSelecting {
                    hiddenFooter(hidden)
                }
                // What next? closes the loop after the last source (#5872).
                if let trail, trail.hasStops, !isSelecting {
                    whatNextRow
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(AppColors.bone)
        .navigationTitle(isSelecting ? selection.title : (row?.name ?? ""))
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(isSelecting)
        .toolbar { toolbarContent }
        .librarySelectActions(
            isSelecting: isSelecting,
            selectedRows: selectedRows,
            collection: collectionForSelect,
            done: endSelecting)
        .collectionRenameAlert(
            collection: $renaming, text: $renameText,
            message: CollectionNames.renameMessage(hasBothParts: followingPart != nil), commit: commitRename)
        .confirmationDialog("Which one is the assignment?", isPresented: $choosesAssignment, titleVisibility: .visible) {
            ForEach(row?.progress.entries ?? []) { entry in
                Button(entry.row.title) { setAssignment(storedID(of: entry)) }
            }
            if collection?.assignmentItemID != nil {
                Button("No Assignment") { setAssignment(nil) }
            }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog(
            "Delete “\(row?.name ?? "")”?", isPresented: $confirmsDelete, titleVisibility: .visible
        ) {
            Button("Delete Collection", role: .destructive) {
                Task { if await model.deleteCollection(collectionID: collectionID) { dismiss() } }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(ItemCollectionEditing.Wording.deleteBody(alsoInFollowing: followingPart != nil))
        }
        // A cold launch lands on the Library, and Following may never have been built: read its parts here (#4343).
        .task(id: isEdgeSwipePreview) { if !isEdgeSwipePreview { await model.reloadFollowLists() } }
        .newMarginsOffer($pendingNewMarginsOffer)
        .trackedSheet(isPresented: $isShowingWhatNext) {
            if let row, let trail { ResearchWhatNextSheet(model: model, row: row, trail: trail) }
        }
        .libraryItemRowFlows(rowFlows, model: model)
        .onChange(of: entryIDs) { _, ids in selection.keepOnly(ids) }
        .accessibilityIdentifier("library.collection.screen")
    }

    /// The source's stops under its row: dots and "4 stops · 1 heard before" (#5872). Its own function so the list's
    /// body type-checks in time.
    @ViewBuilder private func stopDots(for itemID: String, in trail: CollectionStopTrail?) -> some View {
        let source = trail?.sources.first { $0.itemID == itemID }
        if let source, let line = CollectionStopTrail.rowLine(source) {
            CollectionStopDotsRow(source: source, line: line)
                .experienceListBlock(horizontalSizeClass: horizontalSizeClass, verticalPadding: 2)
        }
    }

    /// What next? at the foot of a collection with stops (#5872).
    private var whatNextRow: some View {
        Button { isShowingWhatNext = true } label: {
            HStack(spacing: 12) {
                Image(systemName: "arrow.triangle.turn.up.right.circle")
                    .font(.title3)
                    .foregroundStyle(AppColors.plum)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(ResearchNextRound.rowTitle)
                        .font(.headline)
                        .foregroundStyle(AppColors.text)
                    Text(ResearchNextRound.rowDetail)
                        .font(.subheadline)
                        .foregroundStyle(AppColors.secondaryText)
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("library.collection.whatNext")
        .experienceListBlock(horizontalSizeClass: horizontalSizeClass, verticalPadding: 10)
    }

    private var selectedRows: [LibraryItemRow] {
        guard let row else { return [] }
        let ordered = selection.ordered(in: entryIDs)
        let rows = Dictionary(row.progress.entries.map { ($0.itemID, $0.row) }, uniquingKeysWith: { first, _ in first })
        return ordered.compactMap { rows[$0] }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        if isSelecting {
            ToolbarItem(placement: .topBarLeading) {
                Button(selection.selectAllTitle(visible: entryIDs)) { selection.toggleAll(entryIDs) }
                    .disabled(entryIDs.isEmpty)
                    .accessibilityIdentifier("library.collection.selectAll")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Done", action: endSelecting)
                    .accessibilityIdentifier("library.collection.selectDone")
            }
        } else {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Select") { isSelecting = true }
                    .disabled(entryIDs.isEmpty)
                    .accessibilityIdentifier("library.collection.select")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    // On a collection with stops Add to Queue moves here, so Play the Stops is the one focal button (#5872).
                    if let row, trail?.hasStops == true {
                        Button(LibraryBulkAction.addToQueue.title, systemImage: LibraryBulkAction.addToQueue.symbol) {
                            model.queueCollection(row.progress)
                        }
                        .disabled(!row.progress.canPlay)
                    }
                    Button("Export Margins…", systemImage: "doc.text") {
                        model.exportCollectionMargins(collectionID: collectionID)
                    }
                    Button("Rename…", systemImage: "pencil", action: beginRename)
                    if collection != nil, entryIDs.count > 1 {
                        Button("Choose the Assignment…", systemImage: "checkmark.circle") { choosesAssignment = true }
                    }
                    // A Following-only collection is deleted on Following (#5583).
                    if let followingOnlyListID {
                        Button("Show in Following", systemImage: AppRoot.sources.systemImage) {
                            CollectionLinkRouter.shared.open(.following(followingOnlyListID), model: model)
                        }
                    } else {
                        Button("Delete Collection…", systemImage: "trash", role: .destructive) { confirmsDelete = true }
                    }
                } label: {
                    Label("More", systemImage: "ellipsis.circle")
                }
                .accessibilityIdentifier("library.collection.more")
            }
        }
    }

    /// The count line, then Play All (Continue / Play Again) and Add to Queue, side by side when they fit.
    private func header(_ row: LibraryCollectionRow) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                if row.progress.isImporting { ProgressView().controlSize(.mini) }
                Text(detailLine(row))
                    .font(.subheadline)
                    .foregroundStyle(AppColors.secondaryText)
            }
            if let problem {
                Text(problem)
                    .font(.caption)
                    .foregroundStyle(AppColors.secondaryText)
                    .accessibilityIdentifier("library.collection.problem")
            }
            // A column at accessibility sizes, or whenever the labels don't fit on one line each (#1939): never "Con / tinue".
            AdaptiveStack(spacing: 12) { headerButtons(row) }
                .disabled(isSelecting)
            // Off during Select, so a change of filter never drops ticks.
            if !row.progress.entries.isEmpty { showingMenu(row.progress).disabled(isSelecting) }
        }
    }

    /// "9 items · 23 stops from Claude" on a collection with stops (#5872).
    private func detailLine(_ row: LibraryCollectionRow) -> String {
        guard let trail, trail.hasStops else { return row.progress.detailLine }
        return row.progress.detailLine(
            stopsLine: CollectionStopTrail.stopsLine(count: trail.count, by: model.stopTrailContributor(for: row)))
    }

    /// Unfinished, Finished or All (#6026), the Library Filter chip's look: words at every size, filled while it hides.
    private func showingMenu(_ progress: LibraryCollectionProgress) -> some View {
        Menu {
            Picker("Show", selection: Binding(get: { showing }, set: { pick($0) })) {
                ForEach(LibraryCollectionShowing.allCases, id: \.self) { option in
                    Text(option.title).tag(option)
                }
            }
        } label: {
            ExperienceFilterChip(isActive: showing != .all, allowsWrapping: true) {
                Label(showing.title, systemImage: showing.symbol)
            }
        }
        .accessibilityLabel("Show in collection")
        .accessibilityValue(showing.accessibilityValue(progress))
        .accessibilityAddTraits(showing != .all ? .isSelected : [])
        .accessibilityInputLabels(["Filter", "Show", showing.title])
        .accessibilityIdentifier("library.collection.showing")
    }

    /// "133 finished hidden · Show all" after the last row, the Library's line (#4698). The tap's hit area grows to 44 pt
    /// without moving the line (#2899).
    private func hiddenFooter(_ hidden: String) -> some View {
        HStack(spacing: 6) {
            Text(hidden)
                .foregroundStyle(AppColors.secondaryText)
            Text("·").foregroundStyle(AppColors.secondaryText).accessibilityHidden(true)
            Button { pick(.all) } label: {
                Text(LibraryCollectionShownList.showAllWords)
                    .expandedHitArea(horizontal: 8, vertical: 12)
            }
            .foregroundStyle(AppColors.evergreen)
            Spacer(minLength: 0)
        }
        .font(.subheadline)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("library.collection.hidden")
        .libraryRowLayout(horizontalSizeClass: horizontalSizeClass)
    }

    /// The listener's pick, kept for this collection.
    private func pick(_ choice: LibraryCollectionShowing) {
        showing = choice
        LibraryCollectionShowingStore().save(choice, for: collectionID)
    }

    @ViewBuilder private func headerButtons(_ row: LibraryCollectionRow) -> some View {
        if let trail, trail.hasStops {
            stopsButtons(row, trail: trail)
        } else {
            playAllButtons(row)
        }
    }

    /// Play the Stops (Continue the Stops once a trail is under way), then Play All; Add to Queue is in ⋯ (#5872).
    @ViewBuilder private func stopsButtons(_ row: LibraryCollectionRow, trail: CollectionStopTrail) -> some View {
        let _ = stopTrailState.place
        let continuing = model.isContinuingStops(row, trail: trail)
        Button {
            model.playCollectionStops(row)
        } label: {
            WholeTitleLabel(continuing ? CollectionStopTrail.continueTitle : CollectionStopTrail.playTitle, systemImage: "play.fill")
        }
        .buttonStyle(PrimaryButtonStyle())
        .disabled(trail.start() == nil && !continuing)
        .accessibilityLabel("\(continuing ? CollectionStopTrail.continueTitle : CollectionStopTrail.playTitle) of \(row.name)")
        .accessibilityIdentifier("library.collection.playStops")
        Button {
            if let plan = row.playPlan { model.playCollection(plan, name: row.name) { pendingNewMarginsOffer = $0 } }
        } label: {
            WholeTitleLabel(row.playPlan?.label.rawValue ?? LibraryCollectionPlayPlan.Label.start.rawValue,
                            systemImage: row.playPlan?.label == .playAgain ? "arrow.counterclockwise" : "play")
                .frame(minHeight: 44)
        }
        .buttonStyle(.bordered)
        .disabled(row.playPlan == nil)
        .accessibilityLabel(row.playPlan?.label.accessibilityLabel(name: row.name) ?? "Play all of \(row.name)")
        .accessibilityIdentifier("library.collection.playAll")
    }

    @ViewBuilder private func playAllButtons(_ row: LibraryCollectionRow) -> some View {
        Button {
            if let plan = row.playPlan { model.playCollection(plan, name: row.name) { pendingNewMarginsOffer = $0 } }
        } label: {
            // The whole title at every size (#6404): a system Label ended "Add to Que…" at AX5.
            WholeTitleLabel(row.playPlan?.label.rawValue ?? LibraryCollectionPlayPlan.Label.start.rawValue,
                            systemImage: row.playPlan?.label == .playAgain ? "arrow.counterclockwise" : "play.fill")
        }
        .buttonStyle(PrimaryButtonStyle())
        .disabled(row.playPlan == nil)
        .accessibilityLabel(row.playPlan?.label.accessibilityLabel(name: row.name) ?? "Play all of \(row.name)")
        .accessibilityIdentifier("library.collection.playAll")
        Button {
            model.queueCollection(row.progress)
        } label: {
            WholeTitleLabel(LibraryBulkAction.addToQueue.title, systemImage: LibraryBulkAction.addToQueue.symbol)
                .frame(minHeight: 44)
        }
        .buttonStyle(.bordered)
        .disabled(!row.progress.canPlay)
        .accessibilityIdentifier("library.collection.addToQueue")
    }

    /// The Library's row, with the item's place leading its detail line, ▶ playing from here, and Remove from
    /// Collection as the trailing swipe (#5473).
    @ViewBuilder
    private func entryRow(_ entry: LibraryCollectionProgress.Entry, progress: LibraryCollectionProgress) -> some View {
        let row = rowFlows.row(
            entry.row, in: .collection(progress, entry: entry), model: model,
            artworkURL: itemArtwork.url(forItem: entry.itemID, includingSiteIcon: true), queuedItemIds: playQueue.itemIds,
            // A collection lists finished items on purpose, and has no Continue row.
            mayShowLoaded: true, showsFinishedCheck: true,
            offer: { pendingNewMarginsOffer = $0 },
            onOpen: { open(entry.row) },
            onRemoveFromCollection: derivedItemIDs.contains(entry.itemID) ? nil : { removeFromCollection(entry.itemID) })
        if isSelecting {
            LibrarySelectableRow(
                isSelected: selection.contains(entry.itemID),
                label: entry.selectLabel(of: progress.itemCount),
                toggle: { selection.toggle(entry.itemID) }
            ) { row }
        } else {
            row
        }
    }

    private func open(_ row: LibraryItemRow) {
        if let noteId = row.spokenNoteId {
            openNote(SpokenNoteOpening(noteId: noteId, title: row.title, createdAt: row.addedAt))
        } else {
            model.openItemFromTap(id: row.id)
        }
    }

    /// Shown on a stored collection with an assignment, or with a Margin on any of its items (#6007).
    private func showsEssayPage(_ row: LibraryCollectionRow) -> Bool {
        guard let collection, followingOnlyListID == nil else { return false }
        return collection.assignmentItemID != nil || row.progress.entries.contains { $0.row.marginCount > 0 }
    }

    /// "Assignment" over the assignment's row and "Readings" over the next, when the assignment leads (#6007).
    private func assignmentCaption(at index: Int, entries: [LibraryCollectionProgress.Entry]) -> String? {
        guard !isSelecting, let first = entries.first, isAssignment(first) else { return nil }
        if index == 0 { return "Assignment" }
        return index == 1 ? (entries.count == 2 ? "Reading" : "Readings") : nil
    }

    /// An entry stands for its newest draft (#5523); the collection may store an older one, which the mark names.
    private func isAssignment(_ entry: LibraryCollectionProgress.Entry) -> Bool {
        guard let assignment = collection?.assignmentItemID else { return false }
        return entry.itemID == assignment || entry.memberIDs.contains(assignment)
    }

    /// The id the collection stores for an entry, which `setAssignment` checks against.
    private func storedID(of entry: LibraryCollectionProgress.Entry) -> String {
        entry.memberIDs.first { collection?.itemIDs.contains($0) == true } ?? entry.itemID
    }

    private func setAssignment(_ itemID: String?) {
        guard let store = model.store else { return }
        Task {
            switch await model.libraryCollections.setAssignment(itemID, inCollection: collectionID, store: store) {
            case .failed(let error): model.reportFailure(error, context: "Collection change failed")
            case .refused, .gone: model.reportFailure("That isn't in this collection any more.")
            case .saved: model.collectionsChanged()
            }
        }
    }

    private func removeFromCollection(_ itemID: String) {
        guard let collection else { return }
        Task { await model.removeItems([itemID], fromCollection: collection) }
    }

    private func endSelecting() {
        isSelecting = false
        selection.deselectAll()
    }

    private func beginRename() {
        guard let collection = model.shownCollection(id: collectionID) else { return }
        renameText = collection.name
        renaming = collection
    }

    private func commitRename() {
        guard renaming != nil else { return }
        renaming = nil
        let name = renameText
        problem = nil
        Task {
            problem = await model.renameCollection(collectionID: collectionID, to: name)
            // A refused rename is drawn in the header; VoiceOver hears it too, each time it is refused (#4638).
            if let problem { announceToVoiceOver(problem) }
        }
    }
}
