import SessionKit
import SwiftUI

/// A followed show's own screen (#1865): its episodes newest first, with how new items arrive, Hear less (Quiet, skipped
/// words and No more, #5875) and Unfollow. Opening it marks the show as looked at, which is what "N new" on Following counts from.
struct ExperienceShowScreen: View {
    @EnvironmentObject private var model: Gate1AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    let subscriptionID: String
    let artwork: FollowingArtworkCache
    /// When the listener last looked, as of opening: the episodes marked New stay marked while the screen is up.
    @State private var lookedAtOnOpen: Date?
    /// Built off the main thread when the entries reload; `body` only reads it.
    @State private var episodes: [FollowingShowEpisode] = []
    /// The Up next card (#3863): `FollowingUpNext.pick`, the episode the Following row's ▶ plays. Built with `episodes`.
    @State private var upNext: ShowUpNext?
    /// The Library's size when this screen last looked, so a change reads the entries again (see the task below).
    @State private var libraryCountSeen: Int?
    /// The follow lists (#4046): the Lists row's value, and the sheet it opens.
    @ObservedObject private var listsState = FollowListsState.shared
    @State private var isShowingLists = false
    /// "Skipped by your rules" starts collapsed each time the screen opens (#4046 PR 10b).
    @State private var isShowingSkipped = false
    /// The Hear less sheet (#5875), and a rule-guard refusal it hands back once it has closed.
    @State private var isShowingHearLess = false
    @State private var hearLessRefusal: ListeningRuleScreens.Refusal?
    @ObservedObject private var rulesState = ListeningRulesState.shared

    init(subscriptionID: String, lookedAtOnOpen: Date?, artwork: FollowingArtworkCache) {
        self.subscriptionID = subscriptionID
        self.artwork = artwork
        _lookedAtOnOpen = State(initialValue: lookedAtOnOpen)
    }

    private var subscription: FeedSubscription? {
        model.feedSubscriptions.first { $0.id == subscriptionID }
    }

    var body: some View {
        Group {
            if let subscription {
                content(for: subscription)
            } else {
                // Unfollowed (here or from a row's menu): nothing left to show.
                Color.clear.onAppear { dismiss() }
            }
        }
        .background(AppColors.bone)
        .accessibilityIdentifier("show.screen")
        .onAppear { if subscription != nil { model.markShowLooked(id: subscriptionID) } }
        .onDisappear { if subscription != nil { model.markShowLooked(id: subscriptionID) } }
        // Add and Play on the Up next card change what the Library holds while this screen is up. The reload that Following's
        // own screen runs on that change may not run while it is covered, so this screen asks too; the card then flips to
        // "In your Library" (#3863). The first value is only noted: opening the screen reads nothing extra.
        .task(id: model.libraryItems.count) {
            defer { libraryCountSeen = model.libraryItems.count }
            guard let seen = libraryCountSeen, seen != model.libraryItems.count else { return }
            await model.reloadFollowingShowEntries()
        }
        .task(id: model.followingShowRevision) {
            guard let subscription else { return }
            // The library state is read here with the entries: both are set together, under the revision this task keys on.
            let entries = model.followingShowEntries, looked = lookedAtOnOpen
            let library = model.followingLibraryEpisodes, rate = model.speechPlaybackRateMultiplier
            let inputs = model.followingRuleInputs
            let built = await Task.detached(priority: .userInitiated) { () -> ([FollowingShowEpisode], ShowUpNext?) in
                // The same evaluator the Following rows read (#4046): the card never names an episode a rule set aside.
                let rules = FollowingRuleEvaluation.evaluate(
                    subscriptions: [subscription], entries: entries, inputs: inputs, libraryEpisodes: library)
                let setAside = rules.outcome(for: subscription.id).setAside
                let card = FollowingUpNext.card(
                    entries: entries.filter { $0.subscriptionId == subscription.id && !setAside.contains($0.id) },
                    libraryEpisodes: library)
                return (
                    FollowingShowRows.episodes(of: subscription, in: entries, lookedAt: looked, rules: rules),
                    card.map { ShowUpNext(card: $0, rate: rate) })
            }.value
            episodes = built.0
            upNext = built.1
        }
    }

    private func content(for subscription: FeedSubscription) -> some View {
        let title = FollowingShowRows.displayTitle(of: subscription)
        let newCount = subscription.state == .muted ? 0 : episodes.filter(\.isNew).count
        // The Up next episode is on the card, so the list leaves it out; "N new" still counts it. Episodes a rule skipped go
        // to their own collapsed group at the bottom (#4046 PR 10b).
        let listed = episodes.filter { $0.id != upNext?.card.entry.id && $0.skippedWord == nil }
        let skipped = episodes.filter { $0.skippedWord != nil }
        return List {
            headerRow(for: subscription, title: title)
            listsRow(for: subscription)
            if let upNext {
                ShowUpNextCard(upNext: upNext)
                    .experienceListBlock(horizontalSizeClass: horizontalSizeClass, verticalPadding: 8)
            }
            settingsRows(for: subscription)
            // When the card holds the show's only episode there is nothing left to list, so no empty Episodes header; nor
            // when every other episode was skipped by a rule, which the Skipped group below lists (PR 10b audit).
            if !listed.isEmpty || (upNext == nil && skipped.isEmpty) {
                Section {
                    if listed.isEmpty && skipped.isEmpty {
                        Text("No episodes yet. Pull down on Following to look for new ones.")
                            .font(.subheadline)
                            .foregroundStyle(AppColors.secondaryText)
                            .experienceListBlock(horizontalSizeClass: horizontalSizeClass, verticalPadding: 8)
                    }
                    ForEach(listed) { episode in
                        episodeRow(episode)
                            .listRowInsets(EdgeInsets(
                                top: 0,
                                leading: horizontalSizeClass == .regular ? 28 : 16,
                                bottom: 0,
                                trailing: horizontalSizeClass == .regular ? 28 : 16
                            ))
                            .listRowSeparator(.hidden)
                            .listRowBackground(AppColors.bone)
                    }
                } header: {
                    HStack {
                        Text("Episodes")
                            .font(.headline)
                            .foregroundStyle(AppColors.text)
                        Spacer()
                        if newCount > 0 {
                            Text("\(newCount) new")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(AppColors.secondaryText)
                        }
                    }
                    .textCase(nil)
                    .experienceListBlock(horizontalSizeClass: horizontalSizeClass, verticalPadding: 8)
                }
            }
            if !skipped.isEmpty {
                skippedSection(skipped)
            }
        }
        .scrollContentBackground(.hidden)
        .listStyle(.plain)
        // Episode rows' Unfollow question opens from here, outside the List (#5615).
        .listRowPresenterHost()
        .refreshable { await model.pullToRefreshFollowing() }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .task { await model.reloadFollowLists() }
        .trackedSheet(isPresented: $isShowingLists) {
            FollowListPickerSheet(subscription: subscription)
                .environmentObject(model)
        }
        .trackedSheet(isPresented: $isShowingHearLess) {
            HearLessSheet(
                model: model, subject: .show(subscription), artworkURL: artwork.artworkURL(for: subscription.id),
                artwork: artwork
            ) { refusal in hearLessRefusal = refusal }
                .environmentObject(model)
        }
        .alert(
            hearLessRefusal?.title ?? "",
            isPresented: Binding(get: { hearLessRefusal != nil }, set: { if !$0 { hearLessRefusal = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(hearLessRefusal?.message ?? "")
        }
    }

    /// "Skipped by your rules (<n>)", collapsed, with **Show** (#4046 PR 10b). Each row says which word skipped it, and its
    /// menu's **Hear it anyway** does what tapping the row does. Nothing here changes a rule.
    @ViewBuilder
    private func skippedSection(_ skipped: [FollowingShowEpisode]) -> some View {
        Section {
            if isShowingSkipped {
                ForEach(skipped) { episode in
                    episodeRow(episode)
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
        } header: {
            HStack {
                Text(ListeningRuleScreens.skippedHeader(count: skipped.count))
                    .font(.headline)
                    .foregroundStyle(AppColors.text)
                Spacer()
                Button { isShowingSkipped.toggle() } label: {
                    Text(isShowingSkipped ? "Hide" : "Show").minimumTapTarget()
                }
                    .font(.subheadline.weight(.semibold))
                    .accessibilityLabel(isShowingSkipped ? "Hide skipped episodes" : "Show skipped episodes")
                    .accessibilityIdentifier("show.skipped.toggle")
            }
            .textCase(nil)
            .experienceListBlock(horizontalSizeClass: horizontalSizeClass, verticalPadding: 8)
        }
    }

    /// "Lists", the lists this show is in ("News, Commute", or "None") and a chevron. It opens "Lists for <show>" (#4046).
    @ViewBuilder
    private func listsRow(for subscription: FeedSubscription) -> some View {
        Button { isShowingLists = true } label: {
            HStack(spacing: 8) {
                Text("Collections")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(AppColors.text)
                Spacer(minLength: 8)
                Text(FollowListWords.rowValue(listsState.lists(containing: subscription)))
                    .font(.body)
                    .foregroundStyle(AppColors.secondaryText)
                    .multilineTextAlignment(.trailing)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(AppColors.secondaryText)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Choose which collections this show is in.")
        .accessibilityIdentifier("show.lists")
        .experienceListBlock(horizontalSizeClass: horizontalSizeClass, verticalPadding: 4)
    }

    @ViewBuilder
    private func headerRow(for subscription: FeedSubscription, title: String) -> some View {
        HStack(spacing: 14) {
            ShowArtworkView(url: artwork.artworkURL(for: subscription.id), title: title, size: 72)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(AppColors.text)
                    .accessibilityAddTraits(.isHeader)
                Text("Following since \(subscription.createdAt.formatted(date: .abbreviated, time: .omitted))")
                    .font(.subheadline)
                    .foregroundStyle(AppColors.secondaryText)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .experienceListBlock(horizontalSizeClass: horizontalSizeClass, verticalPadding: 8)
    }

    /// Each control is its own list row, so a tap on one can never reach another (Unfollow in particular).
    @ViewBuilder
    private func settingsRows(for subscription: FeedSubscription) -> some View {
        Picker("New episodes", selection: Binding(
            get: { subscription.newItemPolicy ?? .letMePick },
            set: { model.setFeedNewItemPolicy(id: subscription.id, policy: $0) }
        )) {
            Text("Let me pick").tag(FeedNewItemPolicy.letMePick)
            Text("Add everything new").tag(FeedNewItemPolicy.addEveryNewItem)
        }
        .frame(minHeight: 44)
        .accessibilityIdentifier("show.newItemPolicy")
        .experienceListBlock(horizontalSizeClass: horizontalSizeClass, verticalPadding: 4)
        hearLessRow(for: subscription)
        Button(role: .destructive) {
            model.unfollowShowWithUndo(subscription)
        } label: {
            Label(FollowingRowActions.unfollowTitle(showTitle: subscription.source.title ?? subscription.source.host), systemImage: "minus.circle")
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        }
        .buttonStyle(.borderless)
        .accessibilityHint("Stops following this show. Everything already in your Library is kept. You can undo right after.")
        .accessibilityIdentifier("show.unfollow")
        .experienceListBlock(horizontalSizeClass: horizontalSizeClass, verticalPadding: 4)
    }

    /// **Hear less** › with what is on (#5875): Quiet, the words this show skips. It opens the Hear less sheet without Not
    /// this episode; Quiet and No more (was the Quiet switch and the Not for me row) live there now.
    private func hearLessRow(for subscription: FeedSubscription) -> some View {
        let member = FollowListEditing.member(for: subscription)
        let words = HearLessRules.skippedWords(for: member, rules: rulesState.rules).keys.sorted()
        let footnote = HearLessWords.showRowFootnote(isQuiet: subscription.state == .muted, skippedWords: words)
        return Button { isShowingHearLess = true } label: {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(HearLessWords.showRowTitle)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(AppColors.text)
                    Text(footnote)
                        .font(.footnote)
                        .foregroundStyle(AppColors.secondaryText)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(AppColors.secondaryText)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(HearLessWords.showRowTitle)
        .accessibilityValue(footnote)
        .accessibilityHint(HearLessWords.menuHint)
        .accessibilityIdentifier("show.hearLess")
        .experienceListBlock(horizontalSizeClass: horizontalSizeClass, verticalPadding: 4)
    }

    /// A waiting episode keeps the row actions Following's stream had: add, play now, dismiss. A played one is
    /// already in the Library; where an item resolves for it, it gets Add to Queue and Play (#4044).
    @ViewBuilder
    private func episodeRow(_ episode: FollowingShowEpisode) -> some View {
        if episode.isInLibrary {
            InLibraryEpisodeRow(episode: episode, itemId: model.followingLibraryEpisodes[episode.entry.id]?.itemID)
        } else {
            SourceInboxRow(candidate: .followedSource(episode.entry), artwork: artwork,
                           skippedWord: episode.skippedWord, isPick: episode.isPick, offersShowLess: episode.skippedWord == nil)
        }
    }
}

/// A show's episode that is already in the Library (#4044). With an item behind it the row has the leading swipe (Add to
/// Queue or Remove from Queue, no long swipe), a More button of at least 44 pt and a long-press menu with Play and the
/// queue action, so a listener who can't swipe precisely has a way in (#1932). The item comes from
/// `FollowingLibraryEpisodes.resolve` and never from `isInLibrary` alone: an entry marked imported whose item was
/// deleted keeps the plain row, as before.
private struct InLibraryEpisodeRow: View {
    @EnvironmentObject private var model: Gate1AppModel
    @ObservedObject private var playQueue = PlayQueueState.shared
    let episode: FollowingShowEpisode
    let itemId: String?

    var body: some View {
        if let itemId {
            let action = QueueRowAction.action(forItem: itemId, queuedItemIds: playQueue.itemIds)
            HStack(spacing: 0) {
                label
                    .accessibilityAction(named: "Play") { model.startFromRow(itemId: itemId) { model.startItem(id: itemId) } } // #5704
                    .accessibilityAction(named: action.title) { model.toggleQueue(itemId: itemId) }
                Menu { actions(itemId: itemId, action: action) } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.title3)
                        .foregroundStyle(AppColors.evergreen)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("More actions")
                .accessibilityHint(episode.entry.title)
                .accessibilityIdentifier("show.episode.\(episode.entry.id).more")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(AppColors.panel)
            .swipeActions(edge: .leading, allowsFullSwipe: false) {
                Button { model.toggleQueue(itemId: itemId) } label: {
                    Label(action.title, systemImage: action.systemImage)
                }
                .tint(AppColors.swipeSlate)
                .accessibilityIdentifier("show.episode.\(episode.entry.id).queue")
            }
            .contextMenu { actions(itemId: itemId, action: action) }
        } else {
            label
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(AppColors.panel)
        }
    }

    private var label: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(episode.entry.title)
                .font(.headline)
                .foregroundStyle(AppColors.text)
                .lineLimit(2)
            Text("In your Library")
                .font(.caption)
                .foregroundStyle(AppColors.secondaryText)
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func actions(itemId: String, action: QueueRowAction) -> some View {
        Button { model.startFromRow(itemId: itemId) { model.startItem(id: itemId) } } label: { Label("Play", systemImage: "play.fill") }
        Button { model.toggleQueue(itemId: itemId) } label: { Label(action.title, systemImage: action.systemImage) }
    }
}
