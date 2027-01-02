import SessionKit
import SessionKitFeeds
import SwiftUI

/// The Lists screen, pushed from Following's toolbar (#4046 PR 3): every list with how many shows it holds, **New list**,
/// a swipe to delete, **Add a list by link** (PR 7a), **Export all follows** (PR 5) and the Rules row (PR 10b). A list only
/// groups shows, so deleting one leaves every show followed.
struct FollowListsScreen: View {
    let model: Gate1AppModel
    let subscriptions: [FeedSubscription]
    let artwork: FollowingArtworkCache
    /// Whether Rules is pushed. A binding, so a reply from the listener's AI can open Rules from Following (#4050).
    @Binding var showsRules: Bool

    @ObservedObject private var listsState = FollowListsState.shared
    @ObservedObject private var rulesState = ListeningRulesState.shared
    @ObservedObject private var linksState = ListLinksState.shared
    @EnvironmentObject private var catalogDrawer: CatalogDrawerModel
    @State private var isAddingByLink = false
    /// Browse on the Follow sheet: the catalog opens once the sheet has gone.
    @State private var opensCatalogAfterFollowSheet = false
    @State private var isExporting = false
    @State private var isNaming = false
    @State private var newName = ""
    /// Why the last name was refused; shown in an alert of its own.
    @State private var problem: String?
    @State private var deleting: FollowList?
    /// The list just made: its "Add shows to <list>" sheet opens at once.
    @State private var addingShows: FollowList?
    /// A second tap on Create while the first is saving does nothing (`burst`).
    @State private var isCreating = false

    var body: some View {
        // Its own alert, on the outer view rather than the list, so it can follow the New list alert's dismissal.
        listBody
            .alert("Can’t save that name", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(problem ?? "")
            }
    }

    private var listBody: some View {
        let rows = FollowListScreens.overviewRows(lists: listsState.lists, subscriptions: subscriptions)
        return List {
            if rows.isEmpty {
                SMExperienceEmptyState(
                    systemImage: "list.bullet",
                    title: FollowListWords.emptyListsTitle,
                    detail: FollowListWords.emptyListsDetail,
                    actionTitle: "New collection"
                ) { beginNaming() }
                .listRowBackground(Color.clear)
                .accessibilityIdentifier("followLists.empty")
            } else {
                Section {
                    ForEach(rows) { row in
                        NavigationLink {
                            FollowListScreen(model: model, subscriptions: subscriptions, artwork: artwork, listID: row.id)
                                .miniPlayerKeepOut()
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(row.name).foregroundStyle(AppColors.text)
                                Text(ListLinkWords.overviewSubtitle(
                                    showCount: row.subtitle, ownLink: ListLinkScreens.ownLink(ofList: row.id, in: linksState.links)))
                                    .font(.subheadline)
                                    .foregroundStyle(AppColors.secondaryText)
                            }
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        }
                        .accessibilityLabel(row.accessibilityLabel)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                deleting = listsState.lists.first { $0.id == row.id }
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                        .accessibilityIdentifier("followLists.row.\(row.id)")
                    }
                }
                Section {
                    Button { beginNaming() } label: {
                        Label("New collection", systemImage: "plus.circle")
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    }
                    .accessibilityIdentifier("followLists.new")
                }
            }
            Section {
                Button { isAddingByLink = true } label: {
                    Label(ListLinkWords.addListByLink, systemImage: "link")
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }
                .accessibilityIdentifier("followLists.addByLink")
                if !subscriptions.isEmpty {
                    Button {
                        guard !isExporting else { return }
                        isExporting = true
                        Task {
                            await model.exportAllFollows()
                            isExporting = false
                        }
                    } label: {
                        Label(ListLinkWords.exportAllFollows, systemImage: "doc.text")
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    }
                    .disabled(isExporting)
                    .accessibilityIdentifier("followLists.exportAll")
                }
            } footer: {
                if !subscriptions.isEmpty { Text(ListLinkWords.exportAllFooter(leftOut: OPMLExporter.withheldCount(subscriptions))) }
            }
            // Rules apply to any show, not only to shows in a list, so the row is here with no lists too.
            Section {
                Button { showsRules = true } label: {
                    HStack {
                        LabeledContent(ListeningRuleScreens.title, value: ListeningRuleScreens.rowValue(rules: rulesState.rules))
                            .foregroundStyle(AppColors.text)
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(AppColors.secondaryText)
                            .accessibilityHidden(true)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .accessibilityIdentifier("followLists.rules")
            }
        }
        .scrollContentBackground(.hidden)
        .background(AppColors.bone)
        .navigationTitle(FollowListWords.listsTitle)
        .navigationDestination(isPresented: $showsRules) {
            RulesScreen(model: model, subscriptions: subscriptions, artwork: artwork)
                .miniPlayerKeepOut()
        }
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await model.reloadFollowLists()
            await model.reloadListeningRules()
            await model.reloadListLinks()
        }
        .alert("New collection", isPresented: $isNaming) {
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Create") { create() }
        }
        // `presenting:` hands the button the list itself, so it never depends on the order in which the binding is
        // reset and the action runs.
        .confirmationDialog(
            FollowListWords.deleteQuestion(listName: deleting?.name ?? "this collection"),
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            titleVisibility: .visible,
            presenting: deleting
        ) { list in
            Button("Delete collection", role: .destructive) {
                deleting = nil
                Task { await model.deleteFollowingCollection(listID: list.id) }
            }
        } message: { list in
            Text(CollectionNamesWords.followingDeleteBody(alsoInLibrary: model.libraryPart(ofList: list.id) != nil))
        }
        .trackedSheet(item: $addingShows) { list in
            FollowListAddShowsSheet(model: model, subscriptions: subscriptions, listID: list.id)
        }
        .trackedSheet(isPresented: $isAddingByLink, onDismiss: {
            guard opensCatalogAfterFollowSheet else { return }
            opensCatalogAfterFollowSheet = false
            catalogDrawer.present()
        }) {
            FollowSheet(browse: {
                opensCatalogAfterFollowSheet = true
                isAddingByLink = false
            }, focusesField: true)
            .environmentObject(model)
            .environmentObject(catalogDrawer)
        }
        .accessibilityIdentifier("followLists.screen")
    }

    private func beginNaming() {
        newName = ""
        isNaming = true
    }

    private func create() {
        guard !isCreating else { return }
        isCreating = true
        let name = newName
        Task {
            let made = await model.createFollowListForEditing(named: name)
            if let refused = made.problem {
                problem = refused.message
            } else if let id = made.listID {
                addingShows = listsState.lists.first { $0.id == id }
            }
            isCreating = false
        }
    }
}
