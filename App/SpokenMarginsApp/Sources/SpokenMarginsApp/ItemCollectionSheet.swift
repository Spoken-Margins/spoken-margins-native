import SwiftUI
import SessionKit
import SessionKitPersistence

/// "Add to Collection…" for a Library item (#490): tick the collections the item belongs to, make a new one on
/// the spot, rename or delete one. A collection only lists items, so deleting it never touches items or Margins.
/// Collections that so far hold only shows on Following are listed too (#4343): ticking one makes its Library part,
/// with the same name, holding this item.
struct ItemCollectionSheet: View {
    @EnvironmentObject private var model: Gate1AppModel
    @ObservedObject private var listsState = FollowListsState.shared
    @Environment(\.dismiss) private var dismiss

    let item: LibraryItemRow

    @State private var collections: [ItemCollection] = []
    @State private var newName = ""
    @State private var renaming: ItemCollection?
    @State private var renameText = ""
    /// Why Create refused the name (empty or taken). It sits in the New Collection section, beside the field it is about,
    /// and goes when the name changes (#4638).
    @State private var nameProblem: String?
    /// Why a tick, rename or delete on a row was refused. It sits above the rows.
    @State private var rowProblem: String?
    /// A Following-only row being given its Library part: disabled while it saves.
    @State private var savingListID: String?
    /// A collection with both parts waiting on the delete confirmation; one with only a Library part deletes at once.
    @State private var confirmingDelete: ItemCollection?

    private var rows: [CollectionNames.CollectionSheetRow] {
        let subscriptions = model.feedSubscriptions
        return CollectionNames.offersForCollectionSheet(
            collections: collections, lists: listsState.lists, followingRead: listsState.hasRead,
            showCount: { FollowListScreens.shows(in: $0, subscriptions: subscriptions).count })
    }

    /// The item's older drafts in the Library (#5523): a collection that stores one lists this, the newest, in its place.
    private var olderDraftIDs: Set<String> {
        Set(model.libraryItems.filter { $0.newestDraftId == item.id }.map(\.id))
    }

    /// Whether `collection` holds this item, or an older draft that it lists as this one (#5523), so the tick here agrees
    /// with the collection screen (`LibraryCollectionProgress`).
    private func holdsItem(_ collection: ItemCollection, olderDrafts: Set<String>) -> Bool {
        collection.itemIDs.contains(item.id) || collection.itemIDs.contains(where: olderDrafts.contains)
    }

    /// The collections this item is in through one of their shows (#5583): ticked and dimmed, since unticking it here
    /// can't take it out. Removing the show from the collection on Following does.
    private var fromItsShows: Set<String> {
        model.libraryCollectionsShown.collectionIDs(derivingItemID: item.id)
    }

    private func followingPart(of collection: ItemCollection) -> FollowList? {
        CollectionNames.list(pairedWith: collection.id, collections: collections, lists: listsState.lists)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if let rowProblem {
                        Text(rowProblem).foregroundStyle(AppColors.secondaryText)
                    }
                    if rows.isEmpty {
                        Text("No collections yet. Make one below.")
                            .foregroundStyle(AppColors.secondaryText)
                    }
                    let olderDrafts = olderDraftIDs
                    let fromShows = fromItsShows
                    ForEach(rows) { row in
                        switch row {
                        case .library(let collection):
                            if fromShows.contains(collection.id) {
                                fromShowRow(name: collection.name, id: collection.id)
                            } else {
                                libraryRow(collection, isMember: holdsItem(collection, olderDrafts: olderDrafts))
                            }
                        case .followingOnly(let list, let showCount):
                            if fromShows.contains(LibraryCollectionKind.followingID(listID: list.id)) {
                                fromShowRow(name: list.name, id: LibraryCollectionKind.followingID(listID: list.id))
                            } else {
                                followingOnlyRow(list, showCount: showCount)
                            }
                        }
                    }
                } header: {
                    Text(item.title)
                } footer: {
                    Text(ItemCollectionEditing.Wording.deleteKeepsEverything)
                }
                Section("New Collection") {
                    AppTextField("Name, such as HIST 210", text: $newName)
                        .submitLabel(.done)
                        .onSubmit(create)
                        .accessibilityIdentifier("collection.new.field")
                    Button("Create Collection and Add This", systemImage: "plus.circle", action: create)
                        .disabled(ItemCollectionEditing.normalizedName(newName) == nil)
                        .accessibilityIdentifier("collection.new.button")
                    if let nameProblem {
                        Text(nameProblem)
                            .font(.subheadline)
                            .foregroundStyle(AppColors.secondaryText)
                            .accessibilityIdentifier("collection.new.problem")
                    }
                }
            }
            .onChange(of: newName) { nameProblem = nil }
            .scrollContentBackground(.hidden)
            .background(AppColors.bone)
            .navigationTitle("Add to Collection")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() }.accessibilityIdentifier("collection.done.button") }
            .task {
                load()
                // A cold launch lands on the Library, and Following may never have been built: read its parts here (#4343).
                await model.reloadFollowLists()
            }
            .collectionRenameAlert(
                collection: $renaming, text: $renameText,
                message: renaming.flatMap { followingPart(of: $0) } == nil ? nil : CollectionNames.renameMessage(hasBothParts: true),
                commit: commitRename)
            .confirmationDialog(
                "Delete “\(confirmingDelete?.name ?? "")”?",
                isPresented: Binding(get: { confirmingDelete != nil }, set: { if !$0 { confirmingDelete = nil } }),
                titleVisibility: .visible
            ) {
                Button("Delete Collection", role: .destructive) {
                    if let collection = confirmingDelete { deleteBothParts(collection) }
                    confirmingDelete = nil
                }
                Button("Cancel", role: .cancel) { confirmingDelete = nil }
            } message: {
                Text(ItemCollectionEditing.Wording.deleteBody(alsoInFollowing: true))
            }
        }
        .accessibilityIdentifier("collection.sheet")
    }

    private func libraryRow(_ collection: ItemCollection, isMember: Bool) -> some View {
        Button { toggle(collection, isMember: isMember) } label: {
            HStack {
                Text(collection.name).foregroundStyle(AppColors.text)
                Spacer()
                if isMember {
                    Image(systemName: "checkmark").foregroundStyle(AppColors.ochreText)
                        // The selected trait below says it; the glyph would read "checkmark" on top (#4639).
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .accessibilityAddTraits(isMember ? .isSelected : [])
        .accessibilityIdentifier("collection.row.\(collection.id)")
        .contextMenu {
            Button("Rename", systemImage: "pencil") { beginRename(collection) }
            Button("Delete Collection", systemImage: "trash", role: .destructive) { delete(collection) }
        }
        // The same actions for VoiceOver and Switch Control, which can't long-press (#1917, #3730).
        .accessibilityActions {
            Button("Rename") { beginRename(collection) }
            Button("Delete Collection") { delete(collection) }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button("Delete", role: .destructive) { delete(collection) }
            Button("Rename") { beginRename(collection) }.tint(AppColors.swipeOchre)
        }
    }

    /// A collection the item is in through one of its shows (#5583): ticked, dimmed and not tappable, with the reason.
    private func fromShowRow(name: String, id: String) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(name).foregroundStyle(AppColors.text)
                Text("From one of its shows")
                    .font(.subheadline)
                    .foregroundStyle(AppColors.secondaryText)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Image(systemName: "checkmark").foregroundStyle(AppColors.secondaryText).accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .opacity(0.6)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isSelected)
        .accessibilityHint("To take it out, remove its show from the collection in Following.")
        .accessibilityIdentifier("collection.fromShowRow.\(id)")
    }

    /// A collection that holds only shows so far: its name, and "In Following · 3 shows" under it. Tapping it makes its
    /// Library part with this item, as Create Collection and Add This does, and the row is then ticked.
    private func followingOnlyRow(_ list: FollowList, showCount: Int) -> some View {
        Button { makeLibraryPart(of: list) } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(list.name).foregroundStyle(AppColors.text)
                Text(CollectionNamesWords.inFollowing(showCount: showCount))
                    .font(.subheadline)
                    .foregroundStyle(AppColors.secondaryText)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .disabled(savingListID != nil)
        .accessibilityLabel(CollectionNamesWords.followingOnlyRowAccessibilityLabel(name: list.name, showCount: showCount))
        .accessibilityIdentifier("collection.followingRow.\(list.id)")
    }

    private func load() {
        // A failed read keeps what is shown, so an active Margins scope isn't dropped by a blip.
        guard let stored = try? model.store?.loadItemCollections() else { return }
        collections = stored
        model.libraryCollections.publish(stored) // the Library's chip row follows a long-press change (#4343)
        // A Following collection's saved episodes stay in the Margins scope (#5583).
        model.marginCollectionQuery.refreshCollection(from: model.shownCollections(from: stored))
    }

    /// Saves one change through `LibraryCollectionModel`, whose writes read the stored collection on its serial writer,
    /// so a tick or rename made while an import fills the collection never writes back this sheet's older copy (#3769).
    /// Then reloads so the sheet and the Margins scope show what is stored. `needsName` and `nameTaken` are the lines
    /// for a name that is empty or already used.
    private func commit(
        needsName: String = ItemCollectionEditing.Wording.nameRequired,
        nameTaken: String = ItemCollectionEditing.Wording.nameTaken,
        forName: String? = nil,
        fileID: String = #fileID, line: Int = #line,
        _ change: @escaping (LibraryCollectionModel, SQLiteSessionStore) async -> LibraryCollectionModel.Outcome,
        onSaved: @escaping () -> Void = {}
    ) {
        guard let store = model.store else {
            model.reportFailure("The Library isn't ready yet.", fileID: fileID, line: line)
            return
        }
        let collections = model.libraryCollections
        Task {
            let outcome = await change(collections, store)
            switch outcome {
            case .saved:
                rowProblem = nil
                if forName != nil { nameProblem = nil }
                onSaved()
            case .needsName:
                refuse(needsName, forName: forName)
            case .nameTaken:
                refuse(nameTaken, forName: forName)
            case .failed(let error):
                model.reportFailure(error, context: "Collection change failed", fileID: fileID, line: line)
            }
            load()
        }
    }

    /// Shows and announces a refusal (#4638). The announcement is posted here, not read off a changed value, so the same
    /// refusal tried twice is heard twice. A refusal of a name the listener has since edited is dropped: the field
    /// stays editable during the save, and the message would be about a name no longer there.
    private func refuse(_ text: String, forName name: String?) {
        if let name {
            guard name == newName else { return }
            nameProblem = text
        } else {
            rowProblem = text
        }
        announceToVoiceOver(text)
    }

    private func toggle(_ collection: ItemCollection, isMember: Bool) {
        // What the tick means on the row as drawn: in when it showed no checkmark.
        let itemID = item.id
        guard isMember else {
            commit { collections, store in
                await collections.setMembership(of: itemID, included: true, in: collection, store: store)
            }
            return
        }
        // Out takes an older draft listed as this one out too (#5523), as Remove from Collection does; with no banner,
        // since the tick itself shows it.
        let libraryItems = model.libraryItems
        let stored = LibraryCollectionProgress.storedIDs(of: [itemID], in: collection.itemIDs) { id in
            libraryItems.first { $0.id == id }?.newestDraftId
        }
        commit { collections, store in
            switch await collections.remove(stored, fromCollectionID: collection.id, store: store) {
            case .success: return .saved
            case .failure(let error): return .failed(error)
            }
        }
    }

    private func create() {
        let name = newName
        let itemID = item.id
        // Taken means taken in either tab (#4343): ticking the existing collection is how to add to it.
        nameProblem = nil
        commit(forName: name, { [model] _, store in
            await model.createLibraryCollection(named: name, itemIDs: [itemID], store: store).outcome
        }, onSaved: { newName = "" })
    }

    private func makeLibraryPart(of list: FollowList) {
        guard savingListID == nil else { return }
        savingListID = list.id
        let itemID = item.id
        Task {
            if let refused = await model.makeLibraryPart(of: list, holding: [itemID], banner: false) {
                refuse(refused, forName: nil)
            } else {
                rowProblem = nil
            }
            load()
            savingListID = nil
        }
    }

    private func beginRename(_ collection: ItemCollection) {
        renameText = collection.name
        renaming = collection
    }

    /// Renames both parts when the collection has both (#4343). The rename reads the stored copy, so items an import
    /// added since the sheet opened stay in it (#3769).
    private func commitRename() {
        guard let collection = renaming else { return }
        renaming = nil
        let name = renameText
        let listID = followingPart(of: collection)?.id
        Task {
            if let refused = await model.renameCollectionPair(collectionID: collection.id, listID: listID, to: name) {
                refuse(refused, forName: nil)
            } else {
                rowProblem = nil
            }
            load()
        }
    }

    /// A collection with only a Library part deletes at once, as before (J8 step 3); one that also holds shows asks first.
    private func delete(_ collection: ItemCollection) {
        if followingPart(of: collection) != nil {
            confirmingDelete = collection
            return
        }
        commit { collections, store in await collections.delete(collection, store: store) }
    }

    private func deleteBothParts(_ collection: ItemCollection) {
        let listID = followingPart(of: collection)?.id
        Task {
            if let refused = await model.deleteCollectionPair(collectionID: collection.id, listID: listID) {
                refuse(refused, forName: nil)
            } else {
                rowProblem = nil
            }
            load()
        }
    }
}

extension View {
    /// The "Rename Collection" alert, shared by the Add to Collection sheet and the Library's collection chips (#4343), so
    /// the two never differ. The alert's text field is the system's own, so it keeps a plain `TextField` (the placeholder
    /// colour guard allows one in this file). `commit` reads the collection and the text, and clears the collection.
    /// `message` is `CollectionNames.renameMessage`: "Renames it in your Library and in Following." for a collection with
    /// both parts, nil otherwise (#4343).
    func collectionRenameAlert(
        collection: Binding<ItemCollection?>, text: Binding<String>, message: String? = nil, commit: @escaping () -> Void
    ) -> some View {
        alert("Rename Collection", isPresented: Binding(get: { collection.wrappedValue != nil }, set: { if !$0 { collection.wrappedValue = nil } })) {
            TextField("Name", text: text)
            Button("Cancel", role: .cancel) { collection.wrappedValue = nil }
            Button("Rename", action: commit)
        } message: {
            if let message { Text(message) }
        }
    }
}

/// Says `message` to VoiceOver (#4638). A refusal drawn on screen is silent to a listener who can't see it. Called where
/// the message is set, so a refusal repeated word for word is spoken each time.
func announceToVoiceOver(_ message: String) {
    AccessibilityNotification.Announcement(message).post()
}
