import SessionKit
import SwiftUI

/// "Collections for <show>" (#4046 PR 2, #4343): tick the collections a followed show belongs to, or make a new one that
/// starts with this show in it. Each tick is saved as it is made, and **Done** only closes the sheet. A collection only
/// groups shows here, so nothing follows or unfollows anything. Library collections are listed too, with "In your
/// Library": ticking one that holds no shows yet makes its Following part, with the same name, holding this show.
struct FollowListPickerSheet: View {
    @EnvironmentObject private var model: Gate1AppModel
    @ObservedObject private var listsState = FollowListsState.shared
    @Environment(\.dismiss) private var dismiss

    let subscription: FeedSubscription

    @State private var isNamingList = false
    @State private var newName = ""
    /// Why the last name or tap was refused. Shown under New collection…, so the listener can try again and fix it.
    @State private var problem: String?
    /// A second tap on Create while the first is saving does nothing (`burst`).
    @State private var isCreating = false
    /// A Library-only row being given its Following part: disabled while it saves, so a double tap makes one part.
    @State private var savingCollectionID: String?

    private var showTitle: String { FollowingShowRows.displayTitle(of: subscription) }

    private var rows: [CollectionNames.ShowSheetRow] {
        let library = model.libraryCollections
        return CollectionNames.offersForShowSheet(collections: library.collections, lists: listsState.lists, libraryRead: library.hasRead)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        problem = nil
                        isNamingList = true
                    } label: {
                        Label("New collection…", systemImage: "plus.circle")
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    }
                    .accessibilityIdentifier("followLists.new.button")
                    if let problem {
                        Text(problem)
                            .font(.subheadline)
                            .foregroundStyle(AppColors.secondaryText)
                            .accessibilityIdentifier("followLists.problem")
                    }
                }
                Section {
                    ForEach(rows) { row in
                        collectionRow(row)
                    }
                } footer: {
                    if rows.isEmpty {
                        Text(CollectionNamesWords.noCollectionsFooter)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(AppColors.bone)
            .navigationTitle(FollowListWords.sheetTitle(showTitle: showTitle))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.accessibilityIdentifier("followLists.done.button")
                }
            }
            .task { await model.reloadFollowLists() }
            .alert("New collection", isPresented: $isNamingList) {
                TextField("Name", text: $newName)
                Button("Cancel", role: .cancel) {}
                Button("Create") { create() }
            }
        }
        .accessibilityIdentifier("followLists.sheet")
    }

    @ViewBuilder
    private func collectionRow(_ row: CollectionNames.ShowSheetRow) -> some View {
        let member = FollowListEditing.member(for: subscription)
        switch row {
        case .following(let list, let alsoInLibrary):
            let isMember = list.contains(feedKey: member.feedKey)
            Button {
                Task { await model.setFollowListMembership(of: subscription, inList: list.id, isMember: !isMember) }
            } label: {
                rowLabel(name: list.name, detail: alsoInLibrary ? CollectionNamesWords.inYourLibrary : nil, isMember: isMember)
            }
            .accessibilityLabel(CollectionNamesWords.showSheetRowAccessibilityLabel(name: list.name, isMember: isMember, alsoInLibrary: alsoInLibrary))
            .accessibilityAddTraits(isMember ? .isSelected : [])
            .accessibilityIdentifier("followLists.row.\(list.id)")
        case .libraryOnly(let collection, let refusal):
            Button {
                addToLibraryOnly(collection)
            } label: {
                rowLabel(name: collection.name, detail: refusal ?? CollectionNamesWords.inYourLibrary, isMember: false)
            }
            .disabled(refusal != nil || savingCollectionID != nil)
            .accessibilityLabel(CollectionNamesWords.showSheetRowAccessibilityLabel(name: collection.name, isMember: false, alsoInLibrary: true))
            .accessibilityHint(refusal ?? "")
            .accessibilityIdentifier("followLists.libraryRow.\(collection.id)")
        }
    }

    /// The name, a second line in the secondary colour when there is one, and a checkmark when the show is in it. At least
    /// 44 points tall; the lines wrap at large text sizes.
    private func rowLabel(name: String, detail: String?, isMember: Bool) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(name).foregroundStyle(AppColors.text)
                if let detail {
                    Text(detail)
                        .font(.subheadline)
                        .foregroundStyle(AppColors.secondaryText)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer()
            if isMember {
                Image(systemName: "checkmark").foregroundStyle(AppColors.ochreText)
                    .accessibilityHidden(true)
            }
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    private func addToLibraryOnly(_ collection: ItemCollection) {
        guard savingCollectionID == nil else { return }
        savingCollectionID = collection.id
        problem = nil
        Task {
            if let refused = await model.addShow(subscription, toLibraryOnly: collection) {
                problem = refused
                announceToVoiceOver(refused)
            }
            savingCollectionID = nil
        }
    }

    private func create() {
        guard !isCreating else { return }
        isCreating = true
        let name = newName
        Task {
            let refused = await model.createFollowList(named: name, adding: subscription)
            if let refused {
                problem = refused.message
            } else {
                newName = ""
                problem = nil
            }
            isCreating = false
        }
    }
}
