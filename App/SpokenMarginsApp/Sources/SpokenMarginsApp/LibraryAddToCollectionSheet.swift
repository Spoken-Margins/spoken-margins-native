import SwiftUI
import SessionKit

/// Select's Add to Collection (#4720): pick a collection to add the ticked rows to, or name a new one here and it is made
/// holding them, in the order the listener sees. Either way the sheet closes and a banner gives the count. A collection
/// that so far holds only shows on Following is offered too (#4343): picking it makes its Library part with the items.
struct LibraryAddToCollectionSheet: View {
    @EnvironmentObject private var model: Gate1AppModel
    @ObservedObject private var listsState = FollowListsState.shared
    @Environment(\.dismiss) private var dismiss

    let itemIDs: [String]
    /// The collection whose screen Select is on: adding to itself is not offered.
    let excludingCollectionID: String?
    let finished: () -> Void

    @State private var newName = ""
    @State private var problem: String?
    @State private var isSaving = false

    /// Every collection but the one Select is on, alphabetical; Following-only ones once Following has been read.
    private var choices: [CollectionNames.CollectionSheetRow] {
        let subscriptions = model.feedSubscriptions
        return CollectionNames.offersForCollectionSheet(
            collections: model.libraryCollections.collections, lists: listsState.lists, followingRead: listsState.hasRead,
            showCount: { FollowListScreens.shows(in: $0, subscriptions: subscriptions).count }
        ).filter { row in
            if case .library(let collection) = row { return collection.id != excludingCollectionID }
            return true
        }
    }

    private var rowsByID: [String: LibraryCollectionRow] {
        Dictionary(model.libraryCollectionRows.map { ($0.collectionID, $0) }, uniquingKeysWith: { first, _ in first })
    }

    var body: some View {
        NavigationStack {
            List {
                Section("New Collection") {
                    AppTextField("Name, such as HIST 210", text: $newName)
                        .submitLabel(.done)
                        .onSubmit(createNew)
                        .accessibilityIdentifier("library.addToCollection.newName")
                    Button("Create Collection", systemImage: "plus.circle", action: createNew)
                        .disabled(ItemCollectionEditing.normalizedName(newName) == nil || isSaving)
                        .accessibilityIdentifier("library.addToCollection.create")
                    if let problem {
                        Text(problem)
                            .font(.subheadline)
                            .foregroundStyle(AppColors.secondaryText)
                            .accessibilityIdentifier("library.addToCollection.problem")
                    }
                }
                if !choices.isEmpty {
                    Section("Collections") {
                        let rows = rowsByID
                        ForEach(choices) { choice in
                            switch choice {
                            case .library(let collection):
                                choiceButton(name: collection.name, detail: rows[collection.id]?.progress.detailLine ?? "") {
                                    add(to: collection.id)
                                }
                                .accessibilityElement(children: .combine)
                                .accessibilityIdentifier("library.addToCollection.\(collection.id)")
                            case .followingOnly(let list, let showCount):
                                choiceButton(name: list.name, detail: CollectionNamesWords.inFollowing(showCount: showCount)) {
                                    makeLibraryPart(of: list)
                                }
                                .accessibilityLabel(CollectionNamesWords.followingOnlyRowAccessibilityLabel(name: list.name, showCount: showCount))
                                .accessibilityIdentifier("library.addToCollection.following.\(list.id)")
                            }
                        }
                    }
                }
            }
            .onChange(of: newName) { problem = nil } // a refusal is about the name tried, so it goes when the name changes (#4638)
            .scrollContentBackground(.hidden)
            .background(AppColors.bone)
            .navigationTitle("Add to Collection")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
            // A cold launch lands on the Library, and Following may never have been built: read its parts here (#4343).
            .task { await model.reloadFollowLists() }
        }
        .accessibilityIdentifier("library.addToCollection.sheet")
    }

    private func choiceButton(name: String, detail: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 2) {
                Text(name).foregroundStyle(AppColors.text)
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(AppColors.secondaryText)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isSaving)
    }

    /// A Following-only collection: its Library part is made holding the ticked rows, and the sheet closes with the same
    /// banner as Create Collection.
    private func makeLibraryPart(of list: FollowList) {
        guard !isSaving else { return }
        isSaving = true
        problem = nil
        Task {
            let refusal = await model.makeLibraryPart(of: list, holding: itemIDs, banner: true)
            isSaving = false
            guard let refusal else { close(); return }
            refuse(refusal)
        }
    }

    private func add(to collectionID: String) {
        guard let collection = model.libraryCollections.collections.first(where: { $0.id == collectionID }) else { return }
        isSaving = true
        Task {
            let saved = await model.addItems(itemIDs, toCollection: collection)
            isSaving = false
            if saved { close() }
        }
    }

    private func createNew() {
        guard !isSaving else { return } // a second Return during the save is not a refusal
        guard ItemCollectionEditing.normalizedName(newName) != nil else {
            refuse(ItemCollectionEditing.Wording.nameRequired)
            return
        }
        isSaving = true
        let name = newName
        problem = nil
        Task {
            let refusal = await model.addItems(itemIDs, toNewCollectionNamed: name)
            isSaving = false
            guard let refusal else { close(); return }
            // The field stays editable during the save: a refusal of a name since edited is about a name no longer there.
            if name == newName { refuse(refusal) }
        }
    }

    /// Shows and announces a refusal (#4638). Posted here, not read off a changed value, so a repeat is heard again.
    private func refuse(_ text: String) {
        problem = text
        announceToVoiceOver(text)
    }

    private func close() {
        finished()
        dismiss()
    }
}
