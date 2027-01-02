import SessionKit
import SessionKitFeeds
import SwiftUI

/// One list's own screen (#4046 PR 3): its shows, **Add shows**, and a menu to rename or delete it. A list only groups
/// shows, so nothing here follows or unfollows anything: **Remove** takes a show out of this list only, and deleting the
/// list leaves every show followed. **Rules for this list** opens the Rules screen for the rules scoped to it (PR 10b).
/// **Share list** sends `<list>.opml` (PR 5). The Updates section shows each address the list reads, with **Check now** and
/// a way to stop (PR 7a), and **Include a list by link** adds another list's shows that keep updating (PR 8). A show taken
/// from an address reads "via <title>".
///
/// The model is passed in, not observed, so the screen redraws for the lists and the shows it is handed, not for every
/// publish of `Gate1AppModel` (#4028).
struct FollowListScreen: View {
    let model: Gate1AppModel
    let subscriptions: [FeedSubscription]
    let artwork: FollowingArtworkCache
    let listID: String

    @ObservedObject private var listsState = FollowListsState.shared
    @ObservedObject private var rulesState = ListeningRulesState.shared
    @ObservedObject private var linksState = ListLinksState.shared
    @Environment(\.dismiss) private var dismiss
    @State private var sharing: ShareCollectionContents?
    @State private var isAskingIncludeAddress = false
    @State private var includeAddress = ""
    @State private var includeURL: URL?
    @State private var stopping: ListLink?
    @State private var isRenaming = false
    @State private var renameText = ""
    @State private var isDeleting = false
    @State private var addingShows: FollowList?
    /// Why the last rename was refused; shown in an alert of its own.
    @State private var problem: String?

    private var list: FollowList? { listsState.lists.first { $0.id == listID } }

    /// The collection's Library part, when it holds Library items too (#4343).
    private var libraryPart: ItemCollection? {
        CollectionNames.collection(pairedWith: listID, collections: model.libraryCollections.collections, lists: listsState.lists)
    }

    var body: some View {
        Group {
            if let list {
                content(list)
            } else {
                // Deleted here, or on another path while the screen was open: there is nothing left to show. Only this
                // branch dismisses, so one deletion pops one level.
                Color.clear.onAppear { dismiss() }
            }
        }
        .task {
            await model.reloadFollowLists()
            await model.reloadListeningRules()
            await model.reloadListLinks()
            await model.refreshFollowingCollectionMembers() // "In your Library · N saved" counts its shows' episodes (#5583)
        }
        // Its own alert, on the group rather than the list, so it can follow the rename alert's dismissal.
        .alert("Can’t save that name", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(problem ?? "")
        }
    }

    private func content(_ list: FollowList) -> some View {
        let shows = FollowListScreens.shows(in: list, subscriptions: subscriptions)
        return List {
            if shows.isEmpty {
                Section {
                    Text(FollowListWords.emptyListText(listName: list.name))
                        .font(.subheadline)
                        .foregroundStyle(AppColors.secondaryText)
                        .accessibilityIdentifier("followList.empty")
                    addShowsButton(list)
                }
            } else {
                Section {
                    ForEach(shows) { subscription in
                        showRow(subscription, in: list)
                    }
                    addShowsButton(list)
                } header: {
                    Text(FollowListWords.showsHeader(count: shows.count))
                }
            }
            // "In your Library · 12 saved" when the collection holds Library items too (#4343).
            if libraryPart != nil {
                Section {
                    CollectionLinkRow(model: model, side: .following(listID: list.id))
                }
            }
            updatesSection(list)
            Section {
                Button { beginInclude() } label: {
                    Label(ListLinkWords.includeListByLink, systemImage: "link.badge.plus")
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }
                .accessibilityIdentifier("followList.include")
                Button { share(list) } label: {
                    Label(ListLinkWords.shareList, systemImage: "square.and.arrow.up")
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }
                .accessibilityIdentifier("followList.share")
            } footer: {
                Text(ListLinkWords.shareListFooter)
            }
            Section {
                NavigationLink {
                    RulesScreen(model: model, subscriptions: subscriptions, onlyListID: list.id)
                        .miniPlayerKeepOut()
                } label: {
                    LabeledContent("Rules for this collection", value: ListeningRuleScreens.rowValue(rules: rulesState.rules, onlyList: list.id))
                        .frame(minHeight: 44)
                }
                .accessibilityIdentifier("followList.rules")
            }
        }
        .scrollContentBackground(.hidden)
        .background(AppColors.bone)
        .navigationTitle(list.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Rename", systemImage: "pencil") {
                        renameText = list.name
                        isRenaming = true
                    }
                    Button("Delete collection", systemImage: "trash", role: .destructive) { isDeleting = true }
                } label: {
                    Image(systemName: "ellipsis.circle").minimumTapTarget()
                }
                .accessibilityLabel("Collection actions")
                .accessibilityIdentifier("followList.menu")
            }
        }
        .alert("Rename collection", isPresented: $isRenaming) {
            TextField("Name", text: $renameText)
            Button("Cancel", role: .cancel) {}
            Button("Rename") { rename(list) }
        } message: {
            if let message = CollectionNames.renameMessage(hasBothParts: libraryPart != nil) { Text(message) }
        }
        .confirmationDialog(
            FollowListWords.deleteQuestion(listName: list.name),
            isPresented: $isDeleting,
            titleVisibility: .visible
        ) {
            Button("Delete collection", role: .destructive) { Task { await model.deleteFollowingCollection(listID: list.id) } }
        } message: {
            Text(CollectionNamesWords.followingDeleteBody(alsoInLibrary: libraryPart != nil))
        }
        .trackedSheet(item: $addingShows) { list in
            FollowListAddShowsSheet(model: model, subscriptions: subscriptions, listID: list.id)
        }
        .trackedSheet(item: $sharing) { contents in
            ShareFollowListSheet(model: model, contents: contents, artwork: artwork)
        }
        .alert(ListLinkWords.includeAddressTitle, isPresented: $isAskingIncludeAddress) {
            TextField("https://", text: $includeAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
            Button("Cancel", role: .cancel) {}
            Button("Continue") {
                includeURL = ListLinkWords.webURL(includeAddress)
                if includeURL == nil { model.reportFailure(ListLinkWords.notAListOrFeed) }
            }
        } message: {
            Text(ListLinkWords.includeAddressMessage)
        }
        .navigationDestination(isPresented: Binding(get: { includeURL != nil }, set: { if !$0 { includeURL = nil } })) {
            if let includeURL {
                ListLinkPreviewScreen(model: model, url: includeURL, includeInto: list) { _ in self.includeURL = nil }
                    .id(includeURL)
                    .miniPlayerKeepOut()
            }
        }
        .confirmationDialog(
            stopping.map { stopQuestion($0, list: list) } ?? "",
            isPresented: Binding(get: { stopping != nil }, set: { if !$0 { stopping = nil } }),
            titleVisibility: .visible,
            presenting: stopping
        ) { link in
            Button(link.role == .own ? ListLinkWords.stopUpdatesButton : ListLinkWords.stopIncluding) {
                stopping = nil
                Task { await model.stopListLink(link) }
            }
        } message: { link in
            Text(link.role == .own
                 ? ListLinkWords.stopUpdatesMessage(host: ListLinkWords.host(link.url))
                 : ListLinkWords.stopIncludingMessage(listName: list.name))
        }
        .accessibilityIdentifier("followList.screen")
    }

    /// One block per address the list reads: the address, its status line, **Check now** and a way to stop. Shown only
    /// when the list has an address or includes one.
    @ViewBuilder
    private func updatesSection(_ list: FollowList) -> some View {
        let links = ListLinkScreens.links(ofList: list.id, in: linksState.links)
        if !links.isEmpty {
            Section {
                ForEach(links) { link in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(ListLinkWords.address(link.url))
                            .foregroundStyle(AppColors.text)
                            .lineLimit(2)
                        Text(ListLinkWords.statusLine(for: link, isChecking: linksState.checking.contains(link.id)))
                            .font(.subheadline)
                            .foregroundStyle(AppColors.secondaryText)
                            .accessibilityIdentifier("followList.link.status.\(link.id)")
                        HStack(spacing: 16) {
                            Button(ListLinkWords.checkNow) { Task { await model.checkListLinkNow(link) } }
                                .disabled(linksState.checking.contains(link.id))
                                .accessibilityIdentifier("followList.link.check.\(link.id)")
                            Button(link.role == .own ? ListLinkWords.stopUpdates : ListLinkWords.stopIncluding) { stopping = link }
                                .accessibilityIdentifier("followList.link.stop.\(link.id)")
                        }
                        .buttonStyle(.borderless)
                        .font(.subheadline)
                        .frame(minHeight: 44)
                    }
                    .padding(.vertical, 4)
                }
            } header: {
                Text(ListLinkWords.updatesHeader)
            }
        }
    }

    private func stopQuestion(_ link: ListLink, list: FollowList) -> String {
        link.role == .own ? ListLinkWords.stopUpdatesQuestion(listName: list.name) : ListLinkWords.stopIncludingQuestion(title: link.title)
    }

    /// Straight to the share sheet when there is nothing to offer or to say; else the collection's sheet first.
    private func share(_ list: FollowList) {
        Task {
            guard let contents = await model.shareContents(of: list) else { return }
            if contents.goesStraightToShareSheet {
                await model.shareFollowList(contents, includeRules: false)
            } else {
                sharing = contents
            }
        }
    }

    private func beginInclude() {
        includeAddress = ""
        isAskingIncludeAddress = true
    }

    private func addShowsButton(_ list: FollowList) -> some View {
        Button { addingShows = list } label: {
            Label("Add shows", systemImage: "plus.circle")
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        }
        .accessibilityIdentifier("followList.addShows")
    }

    private func showRow(_ subscription: FeedSubscription, in list: FollowList) -> some View {
        let title = FollowingShowRows.displayTitle(of: subscription)
        return NavigationLink {
            ExperienceShowScreen(
                subscriptionID: subscription.id,
                lookedAtOnOpen: model.followingLooked.lookedAt[subscription.id],
                artwork: artwork
            )
            .miniPlayerKeepOut()
        } label: {
            HStack(spacing: 12) {
                ShowArtworkView(url: artwork.artworkURL(for: subscription.id), title: title, size: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .foregroundStyle(AppColors.text)
                    if let via = ListLinkScreens.viaTitle(for: FollowListEditing.member(for: subscription), listID: list.id, links: linksState.links) {
                        Text(ListLinkWords.viaLine(via))
                            .font(.subheadline)
                            .foregroundStyle(AppColors.secondaryText)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 44)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                Task { await model.setFollowListMembership(of: subscription, inList: list.id, isMember: false) }
            } label: {
                Label("Remove", systemImage: "minus.circle")
            }
        }
        .accessibilityIdentifier("followList.show.\(subscription.id)")
    }

    private func rename(_ list: FollowList) {
        let name = renameText
        Task {
            // Both parts when the collection also holds Library items (#4343).
            problem = await model.renameFollowingCollection(listID: list.id, to: name)
        }
    }
}

/// "Add shows to <list>" (#4046 PR 3): every followed show, Quiet ones included, in alphabetical order, with a check
/// for each one in the list. Each tick is saved as it is made, and **Done** only closes the sheet.
struct FollowListAddShowsSheet: View {
    let model: Gate1AppModel
    let subscriptions: [FeedSubscription]
    let listID: String

    @ObservedObject private var listsState = FollowListsState.shared
    @Environment(\.dismiss) private var dismiss

    private var list: FollowList? { listsState.lists.first { $0.id == listID } }

    var body: some View {
        NavigationStack {
            List {
                if let list {
                    ForEach(FollowListScreens.pickerRows(for: list, subscriptions: subscriptions)) { row in
                        Button {
                            guard let subscription = subscriptions.first(where: { $0.id == row.id }) else { return }
                            Task { await model.setFollowListMembership(of: subscription, inList: list.id, isMember: !row.isMember) }
                        } label: {
                            HStack {
                                Text(row.title).foregroundStyle(AppColors.text)
                                Spacer()
                                if row.isMember {
                                    Image(systemName: "checkmark").foregroundStyle(AppColors.ochreText)
                                        .accessibilityHidden(true)
                                }
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .accessibilityAddTraits(row.isMember ? .isSelected : [])
                        .accessibilityValue(row.isMember ? "In this collection" : "Not in this collection")
                        .accessibilityIdentifier("followList.pick.\(row.id)")
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(AppColors.bone)
            .navigationTitle(FollowListWords.addShowsTitle(listName: list?.name ?? "collection"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.accessibilityIdentifier("followList.pick.done")
                }
            }
            .onChange(of: list == nil) { _, gone in if gone { dismiss() } }
        }
        .accessibilityIdentifier("followList.pick.sheet")
    }
}

/// What Following pushes for a chip's Edit list. A type of its own, so the destination can't be confused with the stack's
/// own `String` destination for a show.
struct FollowListEditTarget: Hashable {
    let id: String
}

/// **Share list** (#4046 PR 5, 13): shown when the collection has rules to offer or something the file will leave out.
/// With rules that are on, a switch "Include this list’s rules (<n>)", off by default, comes first; then **Share
/// collection**; then, when a private feed or update link is left out, a picture of what goes and what stays (#7215).
/// It shows the snapshot taken at the tap, and the file is written from that same snapshot.
struct ShareFollowListSheet: View {
    let model: Gate1AppModel
    let contents: ShareCollectionContents
    let artwork: FollowingArtworkCache

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var includesRules = false
    @State private var isSharing = false

    private var detents: Set<PresentationDetent> {
        guard contents.leavesSomethingOut else { return [.medium] }
        return dynamicTypeSize.isAccessibilitySize ? [.large] : [.fraction(0.62), .large]
    }

    var body: some View {
        NavigationStack {
            List {
                if contents.ruleCount > 0 {
                    Section {
                        Toggle(ListLinkWords.includeRulesSwitch(contents.ruleCount), isOn: $includesRules)
                            .tint(AppColors.evergreen)
                            .accessibilityIdentifier("shareList.includeRules")
                    }
                }
                Section {
                    Button { share() } label: {
                        Label(ListLinkWords.shareList, systemImage: "square.and.arrow.up")
                            .fontWeight(contents.leavesSomethingOut ? .semibold : nil)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    }
                    .disabled(isSharing || contents.hasNothingToSend)
                    .accessibilityHint(contents.sentences.joined(separator: " "))
                    .accessibilityIdentifier("shareList.share")
                    // Under the button, so the button stays where it is without it.
                    if contents.leavesSomethingOut {
                        ShareLeftOutRow(contents: contents, artwork: artwork)
                    }
                } footer: {
                    Text(ListLinkWords.shareListFooter)
                }
            }
            .scrollContentBackground(.hidden)
            .background(AppColors.bone)
            .navigationTitle(contents.list.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.accessibilityIdentifier("shareList.cancel")
                }
            }
        }
        .presentationDetents(detents)
        .accessibilityIdentifier("shareList.sheet")
    }

    /// The share sheet goes over whatever is on top, so this sheet closes first.
    private func share() {
        guard !isSharing else { return }
        isSharing = true
        let includeRules = includesRules
        dismiss()
        Task {
            try? await Task.sleep(for: .milliseconds(400))
            await model.shareFollowList(contents, includeRules: includeRules)
        }
    }
}

/// What the file holds and what stays out of it (#7215): the sentence, then a drawing of the file with its shows' pictures
/// and, outside it, the private ones with a lock. One VoiceOver element that names everything.
private struct ShareLeftOutRow: View {
    let contents: ShareCollectionContents
    let artwork: FollowingArtworkCache

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var isLarge: Bool { dynamicTypeSize.isAccessibilitySize }
    private var tileSize: CGFloat { isLarge ? 60 : 40 }
    private var badgeSize: CGFloat { isLarge ? 30 : 20 }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(contents.sentences, id: \.self) { sentence in
                    Text(sentence)
                        .font(.subheadline)
                        .foregroundStyle(AppColors.text)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if isLarge {
                VStack(alignment: .leading, spacing: 10) {
                    file
                    leftOut
                }
            } else {
                HStack(alignment: .top, spacing: 16) {
                    file
                    leftOut
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 6)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(contents.voiceOverLabel)
        .accessibilityIdentifier("shareList.leftOut")
    }

    private var file: some View {
        VStack(alignment: .leading, spacing: 7) {
            // At most 140 pt at ordinary sizes, even though the page hugs its contents.
            CappedWidth(limit: isLarge ? .infinity : 140) {
                Text(contents.fileName)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(AppColors.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .padding(.trailing, 12)
            if contents.hasNothingToSend {
                Text(ListLinkWords.nothingToSend)
                    .font(.subheadline)
                    .foregroundStyle(AppColors.secondaryText)
                    .frame(minHeight: tileSize)
            } else {
                HStack(spacing: -10) {
                    ForEach(contents.fileTiles) { tile in
                        tileView(tile)
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(AppColors.bone, lineWidth: 2))
                    }
                }
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .padding(10)
        .frame(minWidth: 104, alignment: .leading)
        .background(AppColors.bone, in: FoldedPage())
        .overlay(alignment: .topTrailing) {
            FoldedCorner().fill(AppColors.border).frame(width: FoldedPage.fold, height: FoldedPage.fold)
        }
        .fixedSize(horizontal: !isLarge, vertical: false)
    }

    private var leftOut: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 10) {
                ForEach(contents.outsideTiles) { tile in
                    tileView(tile).overlay(alignment: .bottomTrailing) {
                        if !tile.isMore { lockBadge }
                    }
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                ForEach(contents.leftOutLines, id: \.self) { line in
                    Text(line)
                        .font(.footnote)
                        .foregroundStyle(AppColors.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.top, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var lockBadge: some View {
        Image(systemName: "lock.fill")
            .font(.system(size: badgeSize / 2))
            .foregroundStyle(AppColors.panel)
            .frame(width: badgeSize, height: badgeSize)
            .background(AppColors.text, in: Circle())
            .overlay(Circle().stroke(AppColors.panel, lineWidth: 2))
            .offset(x: 6, y: 6)
            .riseIn()
    }

    @ViewBuilder
    private func tileView(_ tile: ShareCollectionContents.Tile) -> some View {
        switch tile {
        case .show(let show):
            ShowArtworkView(url: artwork.artworkURL(for: show.id), title: show.title, size: tileSize, cornerRadius: 8)
        case .more(let count):
            square {
                Text("+\(count)").font(.footnote.weight(.semibold)).foregroundStyle(AppColors.text)
            }
        case .updateLink:
            square {
                Image(systemName: "link").foregroundStyle(AppColors.evergreen)
            }
        }
    }

    private func square(@ViewBuilder content: () -> some View) -> some View {
        content()
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .frame(width: tileSize, height: tileSize)
            .background(AppColors.softGreen, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

/// Its one view at its own width, but never wider than `limit` or than the room offered.
private struct CappedWidth: Layout {
    let limit: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let view = subviews.first else { return .zero }
        let width = min(view.sizeThatFits(.unspecified).width, limit, proposal.width ?? .infinity)
        return view.sizeThatFits(ProposedViewSize(width: width, height: proposal.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
    }
}

/// A page with its top-right corner cut off, for the fold.
private struct FoldedPage: Shape {
    static let fold: CGFloat = 14

    func path(in rect: CGRect) -> Path {
        let radius: CGFloat = 6
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + radius, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - Self.fold, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + Self.fold))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - radius))
        path.addQuadCurve(to: CGPoint(x: rect.maxX - radius, y: rect.maxY), control: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX + radius, y: rect.maxY))
        path.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.maxY - radius), control: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + radius))
        path.addQuadCurve(to: CGPoint(x: rect.minX + radius, y: rect.minY), control: CGPoint(x: rect.minX, y: rect.minY))
        path.closeSubpath()
        return path
    }
}

/// The folded-over corner itself.
private struct FoldedCorner: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}
