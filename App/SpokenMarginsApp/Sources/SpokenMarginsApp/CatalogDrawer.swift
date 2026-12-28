import SwiftUI
import SessionKit
import SessionKitFeeds

/// What the drawer's packs need from the app (#4285): quiet follows and one refresh after a Follow all batch, the Not
/// for me snapshot and its hidden sources, and hiding, showing again and unfollowing a catalog source. Nil in tests
/// and previews that have none: Follow all then follows through the drawer's ordinary `follow`, and nothing is hidden.
struct CatalogDrawerPackActions {
    /// Follows without fetching episodes at once; `refreshAfterBatch` runs once after the batch.
    var followQuietly: @MainActor (String) async throws -> String
    var refreshAfterBatch: @MainActor () async -> Void
    /// Awaited before the first list is published, so a hidden source never shows and then snaps away.
    var notForMe: @MainActor () async -> NotForMeSnapshot
    /// The snapshot as the store last published it, read synchronously at each opening, so a hide made on a Show
    /// screen or a hide the reconcile cleared since the last opening shows at once.
    var currentNotForMe: @MainActor () -> NotForMeSnapshot
    var hiddenSources: @MainActor () async -> [NotForMeStore.HiddenSource]
    /// Hides a source; the second value is its followed source id when the drawer knows one.
    var hide: @MainActor (SourceCatalogEntry, String?) async -> Void
    var showAgain: @MainActor (String) async -> Void
    /// Unfollows the subscription with this source id, else the one whose feed matches; false when none matched or
    /// it failed.
    var unfollow: @MainActor (_ feedURL: String, _ sourceId: String?) async -> Bool
}

/// What the drawer's search needs from the app to play an episode it found (#5449). Nil in tests and previews that have
/// none: episode rows then do nothing when tapped.
struct CatalogDrawerEpisodeActions {
    static let genericFailure = "Couldn't add this episode. Try again."
    /// Adds the episode to the Library without starting it, as Following's ▶ does before it plays.
    var add: @MainActor (EpisodeSearchResult) async -> CatalogEpisodeAddOutcome
    /// Starts the item, replacing Now Playing as an explicit Play does.
    var play: @MainActor (String) -> Void
    /// "Added <title> to Library", for an add that landed after the drawer closed: the play wish went with the drawer.
    var reportAdded: @MainActor (_ title: String, _ itemId: String) -> Void
}

extension CatalogDrawerEpisodeActions {
    /// The app's: the episode's Apple link goes through the share sheet's path with `startSession: false`, the call
    /// Following's ▶ makes, so it is added and nothing starts; then `startItem` plays it as ▶ does.
    @MainActor
    static func live(_ model: Gate1AppModel) -> CatalogDrawerEpisodeActions {
        CatalogDrawerEpisodeActions(
            add: { [weak model] episode in
                guard let model else { return .failed(genericFailure) }
                do {
                    guard let itemId = try await model.importSourceLinkInBackground(SourceLinkHandoff(
                        id: "search-episode-\(episode.trackId)",
                        inputURL: episode.link,
                        sourceSurface: "podcast_search_episode",
                        startSession: false
                    ), episodeOnly: true) else { return .failed(genericFailure) }
                    return .landed(itemId: itemId, title: episode.title)
                } catch let error as SourceLinkNotPlayableError {
                    return .failed(error.message)
                } catch {
                    return .failed(genericFailure)
                }
            },
            play: { [weak model] itemId in _ = model?.startItem(id: itemId) },
            reportAdded: { [weak model] title, itemId in model?.reportAddedToLibrary(title: title, itemId: itemId) }
        )
    }
}

enum CatalogEpisodeAddOutcome: Equatable {
    case landed(itemId: String, title: String)
    case failed(String)
}

/// A Listen or taster tap (#5602, #6005), while it runs or after it found nothing to play.
enum CatalogGuidedListenState: Equatable {
    case starting
    case noEpisodes
    case failed(String)

    static let noEpisodesLine = "No episodes to play yet"
    static let offlineLine = "You're offline"
}

/// What the drawer needs to let a listener hear something before following anything (#6005). Nil in tests and
/// previews that have none: Listen on a show nobody follows then does nothing, no taster shows, and the import rows
/// always show.
struct CatalogDrawerTasteActions {
    /// Adds the newest episode of a show nobody follows, without following it or starting it; nil when it has none.
    var addNewestEpisode: @MainActor (_ feedURL: String, _ showTitle: String) async throws -> String?
    /// Adds a taster's article with its one stop, without starting it.
    var addTaster: @MainActor (CatalogTasterListing) async throws -> String
    /// Starts a taster's item and lands on its stop once it plays.
    var playTaster: @MainActor (_ itemId: String, CatalogTasterListing) -> Void
    var isOffline: @MainActor () -> Bool
    /// The Library holds something besides the Welcome: the import rows wait until it does.
    var libraryHasOwnItems: @MainActor () -> Bool
}

extension CatalogDrawerTasteActions {
    @MainActor
    static func live(_ model: Gate1AppModel) -> CatalogDrawerTasteActions {
        CatalogDrawerTasteActions(
            addNewestEpisode: { [weak model] feedURL, title in
                guard let model else { throw CancellationError() }
                return try await model.addNewestUnfollowedEpisode(feedURL: feedURL, showTitle: title)
            },
            addTaster: { [weak model] listing in
                guard let model else { throw CancellationError() }
                return try await model.addTaster(listing)
            },
            playTaster: { [weak model] itemId, listing in model?.startTaster(itemId: itemId, listing: listing) },
            isOffline: { [weak model] in model?.connectivity.isOffline ?? false },
            libraryHasOwnItems: { [weak model] in model?.libraryHasOwnItems ?? true }
        )
    }
}

/// An episode row's add, while it runs or after it failed (#5449).
enum CatalogEpisodeAddState: Equatable {
    case adding
    case failed(String)
}

/// The drawer's own toast (#4285 §2a): the app's top banner sits under the sheet and can't be seen.
struct CatalogDrawerToast: Identifiable {
    let id = UUID()
    let message: String
    let undo: (@MainActor () async -> Void)?
}

/// B1 M1: the first-run drawer of popular podcasts. It reads the bundled catalog snapshot
/// (works offline), refreshes from the remote catalog when online, and follows a show in one
/// tap through the app's normal follow path.
@MainActor
final class CatalogDrawerModel: ObservableObject {
    typealias FollowState = CatalogDrawerFollowState

    static let seenKey = "catalogDrawerSeenV1"
    /// Catalog entry id → followed source id, recorded when the drawer follows a show.
    static let followedSourcesKey = "catalogDrawerFollowedSourcesV1"
    /// Set while a friend's file holds the first-run opening back (#3291), so a launch whose friend's item never opened
    /// leaves the drawer to the next one. Cleared when the drawer is seen.
    static let deferredByFriendFileKey = "catalogDrawerDeferredByFriendFileV1"
    /// Set when a friend's file failed and the drawer it withdrew has not come back yet (#3801), so the next launch
    /// still owes the drawer, with nothing held back. Cleared when the drawer is seen.
    static let owedAfterFriendFileFailedKey = "catalogDrawerOwedAfterFriendFileFailedV1"

    @Published var isPresented = false
    /// Packs, Top or a subject (#4285). Every opening resets it: Packs when a pack is visible, otherwise Top.
    @Published var selectedChip: CatalogDrawerChip = .top { didSet { refreshEntries() } }
    /// The subject whose list shows, nil for Top. On the Packs chip the list below is Top's, though packs show.
    var selectedSubject: String? {
        get { selectedChip.listSubject }
        set { selectedChip = newValue.map(CatalogDrawerChip.subject) ?? .top }
    }
    @Published private(set) var catalog: SourceCatalog? { didSet { refreshEntries() } }
    /// What the listener said Not for me to (#4285), read before the first list is published.
    @Published private(set) var notForMeSnapshot: NotForMeSnapshot = .empty { didSet { refreshEntries() } }
    /// The Not for me screen's rows, newest first, read when the screen opens.
    @Published private(set) var hiddenSources: [NotForMeStore.HiddenSource] = []
    @Published private(set) var toast: CatalogDrawerToast?
    /// The Pack and Not for me screens pushed inside the drawer (#4285 PR 9).
    @Published var path: [CatalogDrawerRoute] = []
    /// The rows for the selected subject, refiltered only when the catalog or subject changes
    /// (#246: it was refiltered on every render, including one per Follow tap).
    @Published private(set) var entries: [SourceCatalogEntry] = []
    @Published private(set) var loadError: String?
    @Published private(set) var followStates: [String: FollowState] = [:]
    /// What the drawer's search field is typed (#471). Two or more characters search by name.
    @Published var searchText = "" { didSet { searchTextChanged(from: oldValue) } }
    /// The shows and episodes found for the latest answered search (#5449). Kept while the next search runs, so typing
    /// on doesn't flash the list empty; nil before the first answer and after a failure or a clear.
    @Published private(set) var searchAnswer: PodcastSearchResults?
    /// The shows of `searchAnswer`.
    var searchResults: [SourceCandidate]? { searchAnswer?.shows }
    /// The sections the listener expanded with "Show all N". Cleared by each new search.
    @Published var expandedSections: Set<PodcastSearchSection> = []
    /// Episode rows whose add is running or failed, by Apple track id. A failure's caption clears on a new search.
    @Published private(set) var episodeAdds: [Int: CatalogEpisodeAddState] = [:]
    /// Why the last search failed, in words. The subject list stays usable underneath it.
    @Published private(set) var searchError: String?
    @Published private(set) var isSearchPending = false
    /// The import a "Follow Podcasts in Spoken Margins" Shortcut (#4284) or Following's "Suggested by your AI" row
    /// (#4683) opened, shown over the drawer's list. However it goes (Cancel, Done, back, the sheet closing, a newer
    /// list replacing it), `importClosed` hears about it.
    @Published var shortcutImport: OPMLImportModel? {
        didSet {
            guard let oldValue, oldValue !== shortcutImport else { return }
            importClosed?(oldValue)
        }
    }
    /// Told when an import from a list closes, so the AI's suggestions can drop what it settled (#4683).
    var importClosed: (@MainActor (OPMLImportModel) -> Void)?
    /// The "Got a link from a friend?" card shows on the first-launch opening while the Library holds no friend's packet (#3782).
    @Published private(set) var showsFriendLinkCard = false
    /// Under the card's Paste button when what was pasted holds no share link; cleared by the next paste.
    @Published private(set) var friendLinkNote: String?
    /// The pick screen's podcast tile opened this drawer (#5602): "Pick a show", a Listen button per show, a close that
    /// returns to the pick, and no Done, import or friend's-link card.
    @Published private(set) var isGuided = false
    /// Listen taps by catalog entry or search show id, while they run or after they found nothing to play.
    @Published private(set) var guidedListens: [String: CatalogGuidedListenState] = [:]
    /// Taster taps by pack id (#6005), while they run or after they failed.
    @Published private(set) var tasterStarts: [String: CatalogGuidedListenState] = [:]

    private let store: SourceCatalogStore?
    private let searcher: PodcastNameSearch?
    private var searchTask: Task<Void, Never>?
    private let follow: @MainActor (String) async throws -> String
    private let subscriptions: @MainActor () -> [FeedSubscription]
    private let defaults: UserDefaults
    /// Whether the Library holds a friend's packet, read off the main thread. Nil in tests and previews: no card.
    private let libraryHoldsFriendPacket: (@Sendable () async -> Bool)?
    /// Opens a pasted share link as a tapped one is opened. Nil in tests and previews.
    private let openFriendLink: (@MainActor (URL) -> Void)?
    /// The sheet for a friend's link that failed to open, which this drawer shows while it is up (a sheet from the root
    /// can't present over it). Nil in tests and previews.
    let packetOpenFailures: PacketOpenFailurePresenter?
    private var hasLoaded = false
    /// What Done plays on a fresh install (#2851): the first pick's newest episode or latest post, else the
    /// Welcome sample. Gets the picked sources' ids in tap order, and whether the Welcome sample may stand in when
    /// no pick can start (not when a friend's file held the drawer back, #3796). Nil in tests and previews.
    private let startFirstListen: (@MainActor ([String], Bool) async -> Void)?
    /// Shows tapped in this opening, in tap order. A pick's `sourceId` arrives when its follow lands and is
    /// dropped when the follow fails.
    private var picks: [(key: String, sourceId: String?)] = []
    /// Each pick's follow, in tap order, so Done can wait for them one at a time (#4285 §2f).
    private var followTasks: [(key: String, task: Task<Void, Never>)] = []
    /// An opening began before the catalog loaded: the start chip is chosen when it arrives, so there is no flash
    /// from Top to Packs.
    private var startChipPending = false
    private let packActions: CatalogDrawerPackActions?
    private var toastTask: Task<Void, Never>?
    /// Set by the first-run opening; Done then plays. Opened from Following, Done only closes.
    private var isFirstRunOpening = false
    private var playsOnDismiss = false
    /// When the first-run opening comes: after a friend's file's item, when one arrives (#3291).
    private var welcomeOrder = FirstLaunchWelcomeOrder(drawerOwed: false)
    /// The drawer is closing to make way for a friend's file: not seen, and Done's play doesn't run.
    private var isWithdrawing = false
    /// A friend's file arrived while this opening showed; its item opened underneath, so Done plays nothing over it.
    private var friendFileOpenedUnderneath = false
    /// A friend's file arrived in this run of the app.
    private var hasFriendFileArrived = false
    /// Makes a fresh OPML import (#463) for the drawer and Following; nil hides the entry.
    let makeOPMLImport: (@MainActor () -> OPMLImportModel)?
    private let episodeActions: CatalogDrawerEpisodeActions?
    /// The episode a search tap added, started once the sheet has closed (#5449).
    private var pendingEpisodePlay: String?
    /// Moves on at each opening and each close, so an add that lands after its drawer closed knows it did.
    private var openingGeneration = 0
    /// The guided start (#5602). With one, a fresh install opens on the pick screen instead of this drawer. Nil in tests
    /// and previews: the drawer opens as before.
    private weak var guide: FirstRunGuideModel?
    /// Plays the newest episode of one followed show; false when it has none to play. Nil in tests and previews.
    private let guidedListen: (@MainActor (String) async -> Bool)?
    /// Listen without following and the tasters (#6005). Nil in tests and previews that have none.
    private let taste: CatalogDrawerTasteActions?
    /// A taster a tap added, started once the sheet has closed, as a search episode is.
    private var pendingTasterPlay: (itemId: String, listing: CatalogTasterListing)?

    init(
        store: SourceCatalogStore?,
        defaults: UserDefaults = .standard,
        subscriptions: @escaping @MainActor () -> [FeedSubscription],
        follow: @escaping @MainActor (String) async throws -> String,
        makeOPMLImport: (@MainActor () -> OPMLImportModel)? = nil,
        searcher: PodcastNameSearch? = nil,
        startFirstListen: (@MainActor ([String], Bool) async -> Void)? = nil,
        libraryHoldsFriendPacket: (@Sendable () async -> Bool)? = nil,
        openFriendLink: (@MainActor (URL) -> Void)? = nil,
        packetOpenFailures: PacketOpenFailurePresenter? = nil,
        packs: CatalogDrawerPackActions? = nil,
        episodes: CatalogDrawerEpisodeActions? = nil,
        guide: FirstRunGuideModel? = nil,
        guidedListen: (@MainActor (String) async -> Bool)? = nil,
        taste: CatalogDrawerTasteActions? = nil
    ) {
        self.guide = guide
        self.guidedListen = guidedListen
        self.taste = taste
        self.packActions = packs
        self.episodeActions = episodes
        self.libraryHoldsFriendPacket = libraryHoldsFriendPacket
        self.openFriendLink = openFriendLink
        self.packetOpenFailures = packetOpenFailures
        self.startFirstListen = startFirstListen
        self.searcher = searcher
        self.store = store
        self.defaults = defaults
        self.subscriptions = subscriptions
        self.follow = follow
        self.makeOPMLImport = makeOPMLImport
        packetOpenFailures?.onFriendItemOpened = { [weak self] in self?.friendItemOpened($0) }
        // The pick closing by Skip or by a tile reaching sound is the first-run opening closing (#5602).
        guide?.onPickClosed = { [weak self] in self?.welcomeOrder.drawerClosed() }
    }

    /// The app's drawer: the bundled snapshot plus a cache in Application Support.
    static func makeStore() -> SourceCatalogStore? {
        guard let bundled = Bundle.main.url(forResource: "catalog", withExtension: "json"),
              let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        let session = URLSession(configuration: {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.urlCache = nil
            configuration.timeoutIntervalForRequest = 20
            return configuration
        }())
        return SourceCatalogStore(
            bundledCatalogURL: bundled,
            cacheDirectory: support.appending(path: "SourceCatalog", directoryHint: .isDirectory)
        ) { url, maximumBytes in
            let (data, response) = try await session.data(from: url)
            guard data.count <= maximumBytes else { throw URLError(.dataLengthExceedsMaximum) }
            return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
        }
    }

    /// The app's podcast-name search: Apple's public iTunes Search API, shows and episodes together (#5449).
    static func makeSearcher() -> PodcastNameSearch {
        let session = URLSession(configuration: {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.urlCache = nil
            configuration.timeoutIntervalForRequest = 15
            return configuration
        }())
        let fetch: SourceHTTPFetch = { url, maximumBytes in
            let (data, response) = try await session.data(from: url)
            guard data.count <= maximumBytes else { throw URLError(.dataLengthExceedsMaximum) }
            return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
        }
        return PodcastNameSearch(resolver: ITunesSearchSourceResolver(fetch: fetch), episodes: ITunesEpisodeSearch(fetch: fetch))
    }

    var subjects: [SourceCatalogSubject] { catalog?.visibleSubjects ?? [] }
    var followedCount: Int { followStates.values.filter { $0 == .followed }.count }
    /// The footer, counting shows and newsletters in their own words (#661).
    var followedSummary: String? {
        let followed = (catalog?.entries ?? []).filter { followStates[$0.id] == .followed }
        return CatalogFollowedSummary.text(followedKinds: followed.map(\.contentKind))
    }

    /// `noteLaunch` with what the model knows once the Library has been bootstrapped. With the guided start, a fresh
    /// install owes the pick screen instead of this drawer (#5602).
    func noteLaunch(of model: Gate1AppModel) {
        guard let guide else {
            noteLaunch(libraryWasEmptyAtLaunch: model.libraryWasEmptyAtLaunch, followedSourceCount: model.feedSubscriptions.count)
            return
        }
        let owedAfterFailure = defaults.bool(forKey: Self.owedAfterFriendFileFailedKey)
        let paths = FirstRunPathStore(defaults: defaults)
        var owed = !UITestingHooks.suppressesFirstRun && FirstRunPickPolicy.owed(
            libraryWasEmptyAtLaunch: model.libraryWasEmptyAtLaunch,
            hasRunBefore: (defaults.stringArray(forKey: Gate1AppModel.onboardingStepsKey) ?? [])
                .contains(OnboardingStep.heardFirstMargin.rawValue) || SpokenMarginsTerms.acceptedVersion(in: defaults) != nil,
            libraryItemIds: model.libraryItems.map(\.id),
            seededItemIds: [Gate1AppModel.welcomeSampleItemId, Gate1AppModel.guidedOnboardingItemId],
            followedSourceCount: model.feedSubscriptions.count,
            pickSeen: guide.pickSeen,
            drawerSeen: defaults.bool(forKey: Self.seenKey),
            heldBackByFriendFile: defaults.bool(forKey: Self.deferredByFriendFileKey),
            owedAfterFailure: owedAfterFailure,
            picturesOwed: paths.picturesOwed
        )
        // #6008: a friend's item came first; the four wait for its Margins, not for this launch.
        if paths.friendItemId != nil { owed = false }
        if owed { paths.picturesOwed = true }
        welcomeOrder = FirstLaunchWelcomeOrder(drawerOwed: owed, owedAfterEarlierFailure: owedAfterFailure, opening: .pick)
        // What was shared before this first launch is the pick's to offer; otherwise its banners post now (#5626).
        guide.arrival?.decideLaunch(pickOwed: owed, existingItemIds: Set(model.libraryItems.map(\.id))) { [weak model] held in
            model?.reportPendingHandoffsAdded(itemIds: held)
        }
        if hasFriendFileArrived { recordFriendFileArrival() }
    }

    /// The first-run opening at once, as for a launch with no friend's file that has settled on the Library.
    func presentIfFirstRun(libraryWasEmptyAtLaunch: Bool, followedSourceCount: Int) {
        noteLaunch(libraryWasEmptyAtLaunch: libraryWasEmptyAtLaunch, followedSourceCount: followedSourceCount)
        settleFirstRun(at: .library)
    }

    /// The root view appeared: whether this launch owes the first-run opening. It waits for `settleFirstRun`, so a
    /// friend's file the app was opened with comes first (#3291).
    func noteLaunch(libraryWasEmptyAtLaunch: Bool, followedSourceCount: Int) {
        let heldBack = defaults.bool(forKey: Self.deferredByFriendFileKey)
        let owedAfterFailure = defaults.bool(forKey: Self.owedAfterFriendFileFailedKey)
        welcomeOrder = FirstLaunchWelcomeOrder(drawerOwed: FirstLaunchWelcomeOrder.drawerOwed(
            libraryWasEmptyAtLaunch: libraryWasEmptyAtLaunch,
            deferredFromEarlierLaunch: heldBack || owedAfterFailure,
            hasSeenDrawer: defaults.bool(forKey: Self.seenKey),
            followedSourceCount: followedSourceCount
        ), owedFromEarlierLaunch: heldBack, owedAfterEarlierFailure: owedAfterFailure)
        // The system can hand the file over before the root view appears.
        if hasFriendFileArrived { recordFriendFileArrival() }
    }

    /// The launch has had time for the system to hand over the file it opened the app with.
    func settleFirstRun(at place: FirstLaunchWelcomeOrder.Place) {
        apply(welcomeOrder.settle(at: place))
    }

    func listenerMoved(to place: FirstLaunchWelcomeOrder.Place) {
        apply(welcomeOrder.moved(to: place))
    }

    /// A friend's file (a packet or a share link) arrived. On a first launch it comes before the drawer (#3291).
    func friendFileArrived() {
        hasFriendFileArrived = true
        showsFriendLinkCard = false
        if isPresented, isFirstRunOpening { friendFileOpenedUnderneath = true }
        recordFriendFileArrival()
    }

    /// The import says a friend's item opened. If that is the first one of this first launch, it is remembered as the
    /// arrival item, so its end can offer to follow its show (#4672). An item the listener opened themselves never is.
    func friendItemOpened(_ itemId: String) {
        let hadReached = welcomeOrder.reachedFriendItem
        welcomeOrder.friendItemOpened()
        let paths = FirstRunPathStore(defaults: defaults)
        if welcomeOrder.reachedFriendItem, paths.picturesOwed, paths.friendItemId == nil { paths.friendItemId = itemId }
        // The friend's item spends the pick: that listener has something to hear (#5602).
        if welcomeOrder.opening == .pick, welcomeOrder.reachedFriendItem {
            guide?.spendPick()
            defaults.removeObject(forKey: Self.deferredByFriendFileKey)
            defaults.removeObject(forKey: Self.owedAfterFriendFileFailedKey)
        }
        // A file or link that arrives while the first-run drawer shows picks leaves the order where it was (the drawer
        // stays), so that case is the file having opened underneath it.
        let openedUnderPicks = isPresented && isFirstRunOpening && friendFileOpenedUnderneath
        guard openedUnderPicks || (!hadReached && welcomeOrder.reachedFriendItem) else { return }
        var arrival = FirstLaunchArrival(defaults: defaults)
        arrival.recordItem(itemId)
    }

    /// The sheet that said a friend's link or file could not be opened has closed. The drawer that file withdrew comes
    /// back: at once on the Library, otherwise at the next visit. Nothing is held back by that file any more, so Done
    /// with nothing picked plays the Welcome sample as on any first launch (#3801).
    func friendFileFailed(at place: FirstLaunchWelcomeOrder.Place) {
        // A failure that lands before the root view notes the launch must not be replayed as an arrival by `noteLaunch`.
        hasFriendFileArrived = false
        apply(welcomeOrder.friendFileFailed(place: place))
        // Still owed (not on the Library yet) but no longer held back by this file: a kill now must not leave the next
        // launch thinking a friend's item is in the Library (the audit on PR #4597).
        if welcomeOrder.carry == .drawerOwed {
            defaults.removeObject(forKey: Self.deferredByFriendFileKey)
            defaults.set(true, forKey: Self.owedAfterFriendFileFailedKey)
        }
        // A drawer that stayed up (the listener had picks) was never withdrawn, so nothing above brought it back: no friend's
        // item came, so Done may play again, and the card returns for another paste (#3782).
        if isPresented, isFirstRunOpening {
            friendFileOpenedUnderneath = false
            refreshFriendLinkCard()
        }
    }

    private func recordFriendFileArrival() {
        apply(welcomeOrder.friendFileArrived(drawerHasPicks: isFirstRunOpening && !picks.isEmpty))
        guard welcomeOrder.defersDrawer else { return }
        // The pick is spent only once the friend's item is in the Library. Killed before then, the next launch owes the
        // pick again while the Library still holds only the seeded items (`FirstRunPickPolicy`, #5602).
        defaults.set(true, forKey: welcomeOrder.opening == .pick ? Self.owedAfterFriendFileFailedKey : Self.deferredByFriendFileKey)
    }

    private func apply(_ action: FirstLaunchWelcomeOrder.Action) {
        switch action {
        case .none:
            break
        case .playWelcome:
            // No call site yet: #4714 builds the order with `welcomeOwed` and plays the welcome (#4711 section 3).
            break
        case .presentDrawer where welcomeOrder.opening == .pick:
            guide?.presentPick()
            defaults.removeObject(forKey: Self.deferredByFriendFileKey)
            defaults.removeObject(forKey: Self.owedAfterFriendFileFailedKey)
        case .withdrawDrawer where welcomeOrder.opening == .pick:
            guide?.withdrawPick()
            // The guided drawer belongs to the pick: it makes way for the friend's file too.
            if isPresented, isGuided { pendingEpisodePlay = nil; pendingTasterPlay = nil; isPresented = false }
        case .presentDrawer:
            // Opened from Following meanwhile, or already seen: the first-run opening has nothing left to do.
            guard !isPresented, !defaults.bool(forKey: Self.seenKey) else { return }
            present()
            isFirstRunOpening = true
            refreshFriendLinkCard()
            // A held-back drawer is owed once: spent as it opens, so a kill with it up doesn't bring it back (#3795).
            // A friend's file arriving while it is up sets the key again (`recordFriendFileArrival`).
            defaults.removeObject(forKey: Self.deferredByFriendFileKey)
            defaults.removeObject(forKey: Self.owedAfterFriendFileFailedKey)
        case .withdrawDrawer:
            isWithdrawing = true
            isPresented = false
        }
    }

    /// The drawer model lives for the whole app run, so each opening drops the follows it
    /// confirmed before: the listener may have unfollowed one in Following since (#646).
    func present() {
        followStates = FollowState.keptOnReopening(followStates)
        picks = []
        followTasks = []
        isFirstRunOpening = false
        isGuided = false
        guidedListens = [:]
        tasterStarts = [:]
        playsOnDismiss = false
        isWithdrawing = false
        friendFileOpenedUnderneath = false
        showsFriendLinkCard = false
        friendLinkNote = nil
        searchText = ""
        expandedSections = []
        episodeAdds = [:]
        pendingEpisodePlay = nil
        pendingTasterPlay = nil
        openingGeneration += 1
        path = []
        dismissToast()
        if let packActions { notForMeSnapshot = packActions.currentNotForMe() }
        if let catalog {
            selectedChip = CatalogDrawerChip.start(in: catalog, notForMe: notForMeSnapshot)
        } else {
            startChipPending = true
        }
        isPresented = true
    }

    /// Decides whether the first-launch card shows: the Library is read off the main thread, and the card appears
    /// only if this opening is still the first-launch one when the answer comes back (#3782).
    private func refreshFriendLinkCard() {
        guard let libraryHoldsFriendPacket else { return }
        Task { @MainActor [weak self] in
            let holds = await libraryHoldsFriendPacket()
            guard let self, self.isPresented, !self.hasFriendFileArrived else { return }
            self.showsFriendLinkCard = FirstLaunchFriendLinkCard.isShown(
                isFirstRunOpening: self.isFirstRunOpening, libraryHoldsFriendPacket: holds)
        }
    }

    /// What the card's system Paste button pasted. A share link is told to the first-launch order as a friend's file
    /// (an untouched drawer withdraws and the Welcome sample is held back; one with picks stays and the item opens under
    /// it), then opened as a tapped link is; a failure brings the drawer back (#3801). Anything else is left alone,
    /// with a line under the button.
    func pasteIntoFriendLinkCard(_ content: String?) {
        switch FirstLaunchFriendLinkCard.pasteResult(for: content) {
        case .open(let url):
            friendLinkNote = nil
            friendFileArrived()
            openFriendLink?(url)
        case .notAFriendLink(let line):
            friendLinkNote = line
        }
    }

    /// A Shortcut passed in podcast feed links (#4284), or the listener tapped the shows their AI suggested
    /// (`origin: .assistant`, #4683): the drawer opens, if it isn't open already, on their import preview. Nothing
    /// is followed until the listener taps Follow there. A second list while the first is still following is
    /// turned away rather than stopping that run. False when there is no import.
    @discardableResult
    func openShortcutImport(feedLinks: [String], origin: OPMLImportModel.Origin = .shortcut) -> Bool {
        guard let makeOPMLImport, shortcutImport?.isFollowing != true else { return false }
        let importer = makeOPMLImport()
        importer.load(feedLinks: feedLinks, origin: origin)
        shortcutImport = importer
        if !isPresented { present() }
        return true
    }

    /// A preview someone else made and loaded (a named collection from the listener's AI, #5474): the drawer opens, if it
    /// isn't open already, on it. The caller has checked that no preview is still following.
    func openImport(_ importer: OPMLImportModel) {
        guard shortcutImport?.isFollowing != true else { return }
        shortcutImport = importer
        if !isPresented { present() }
    }

    /// The listener opened an `.opml` file from Files, Mail or another app (#4046 PR 5): the drawer opens on its import
    /// preview, as for a Shortcut's list. Nothing is followed or saved until they tap the import button. False when there
    /// is no import, or one is still following.
    @discardableResult
    func openFileImport(_ url: URL) -> Bool {
        guard let makeOPMLImport, shortcutImport?.isFollowing != true else { return false }
        let importer = makeOPMLImport()
        importer.load(fileAt: url)
        shortcutImport = importer
        if !isPresented { present() }
        return true
    }

    /// Done. On the first-run opening the sheet closes and the listener's first pick starts playing as it
    /// goes (#2851). A swipe down closes it without playing.
    func finish() {
        // Held back by a friend's file, Done with nothing picked plays nothing: the Library has the friend's episode (#3796).
        let nothingToPlay = !welcomeOrder.playsWelcomeSampleOnClose && picks.isEmpty
        playsOnDismiss = isFirstRunOpening && startFirstListen != nil && !friendFileOpenedUnderneath && !nothingToPlay
        isPresented = false
    }

    /// Done on the preview a Shortcut opened (#4290): the whole drawer closes, back to wherever the listener was, and
    /// nothing plays. Bringing shows in from Apple Podcasts is not a first pick, so the first-run play doesn't apply.
    func finishAfterShortcutImport() {
        playsOnDismiss = false
        isPresented = false
    }

    /// An episode tapped in search has landed in the Library (#5449): the drawer closes and, once it has closed, the
    /// episode plays. Like Done after a Shortcut import, neither the Welcome sample nor a pick's episode starts.
    func finishForSearchEpisode(itemId: String) {
        playsOnDismiss = false
        pendingEpisodePlay = itemId
        isPresented = false
    }

    /// The pick screen's podcast tile (#5602): the drawer opens guided, over the pick.
    func presentGuided() {
        present()
        isGuided = true
        startChipPending = false
        selectedChip = .top
    }

    /// Listen on a show row (#5602, #6005), in the guided drawer and in Browse alike: its newest episode plays and
    /// nothing is followed. The drawer closes the way it does for a search episode, so neither the pick's episode nor
    /// the Welcome starts; the pick goes once sound starts. A show the listener already follows plays through the
    /// followed path (`guidedListen`). A show with nothing to play says so on its row, and the drawer stays.
    func listen(to entry: SourceCatalogEntry) {
        listen(key: entry.id, feedURL: entry.feedURL, title: entry.title, entry: entry)
    }

    /// Listen on a show search found, as on a catalog row.
    func listen(toSearchResult show: SourceCandidate) {
        guard let feedURL = show.feed?.url else { return }
        listen(key: show.id, feedURL: feedURL, title: show.title, entry: nil)
    }

    /// Whether a Listen or a taster is starting: every other one waits for it, so a second sound never replaces the
    /// first as it starts.
    var isStartingSomething: Bool {
        guidedListens.values.contains(.starting) || tasterStarts.values.contains(.starting)
    }

    private func listen(key: String, feedURL: String, title: String, entry: SourceCatalogEntry?) {
        guard !isStartingSomething else { return }
        let followedSourceId = followedSourceId(feedURL: feedURL, entry: entry)
        let viaFollow = followedSourceId != nil && guidedListen != nil
        guard viaFollow || taste != nil else { return }
        if taste?.isOffline() == true {
            guidedListens[key] = .failed(CatalogGuidedListenState.offlineLine)
            return
        }
        guidedListens[key] = .starting
        let opening = openingGeneration
        Task { [weak self] in
            guard let self else { return }
            do {
                if let followedSourceId, let guidedListen = self.guidedListen {
                    let plays = await guidedListen(followedSourceId)
                    guard opening == self.openingGeneration else { return }
                    if plays {
                        self.guidedListens[key] = nil
                        self.closeForSound()
                    } else {
                        self.guidedListens[key] = .noEpisodes
                    }
                    return
                }
                guard let taste = self.taste else { return }
                let itemId = try await taste.addNewestEpisode(feedURL, title)
                guard opening == self.openingGeneration, self.isPresented else {
                    // Closed meanwhile: the play wish went with the drawer, as for a search episode.
                    if let itemId { self.episodeActions?.reportAdded(title, itemId) }
                    return
                }
                guard let itemId else {
                    self.guidedListens[key] = .noEpisodes
                    return
                }
                self.guidedListens[key] = nil
                self.finishForSearchEpisode(itemId: itemId)
            } catch {
                guard opening == self.openingGeneration else { return }
                self.guidedListens[key] = .failed(ListenerErrorText.message(for: error))
            }
        }
    }

    /// The followed source a show row's Listen plays through, when the listener follows that show: the id the drawer
    /// recorded when it followed it, while that subscription lives, else the subscription whose feed matches.
    private func followedSourceId(feedURL: String, entry: SourceCatalogEntry?) -> String? {
        let subscriptions = subscriptions()
        if let entry {
            let recorded = defaults.dictionary(forKey: Self.followedSourcesKey) as? [String: String] ?? [:]
            if let id = recorded[entry.id], subscriptions.contains(where: { $0.source.id == id }) { return id }
        }
        guard let key = SourceCatalog.feedKey(feedURL) else { return nil }
        return subscriptions.first { SourceCatalog.feedKey($0.source.canonicalURL) == key }?.source.id
    }

    /// Something started from inside the drawer through the followed path: the drawer closes and nothing else plays.
    private func closeForSound() {
        playsOnDismiss = false
        isPresented = false
    }

    // MARK: Tasters (#6005)

    /// Every visible pack's article taster, in pack order: first run's article sheet lists these.
    var tasterListings: [CatalogTasterListing] {
        guard let catalog else { return [] }
        return CatalogTasters.listings(in: catalog, notForMe: notForMeSnapshot)
    }

    /// The first screen's good parts: episodes, then articles (#6008).
    var firstRunTasterListings: [CatalogTasterListing] {
        guard let catalog else { return [] }
        return CatalogTasters.firstRunListings(in: catalog, notForMe: notForMeSnapshot)
    }

    /// One pack's taster rows: its episode (#6491), then its article, each unless Not for me hid its source.
    func tasterListings(for pack: SourceCatalogPack) -> [CatalogTasterListing] {
        guard taste != nil, let catalog else { return [] }
        return CatalogTasters.packListings(for: pack, in: catalog, notForMe: notForMeSnapshot)
    }

    /// One pack's article taster, unless it has none or Not for me hid its source.
    func tasterListing(for pack: SourceCatalogPack) -> CatalogTasterListing? {
        guard taste != nil, let catalog else { return nil }
        return CatalogTasters.listing(for: pack, in: catalog, notForMe: notForMeSnapshot)
    }

    var isOffline: Bool { taste?.isOffline() ?? false }

    /// ▶ on a taster: its article is added with its one stop, the drawer closes, and once it has closed the article
    /// opens at its passage. A failure stays on the row, where a second tap tries again.
    func playTaster(_ listing: CatalogTasterListing) {
        guard let taste, !isStartingSomething else { return }
        guard !taste.isOffline() else {
            tasterStarts[listing.id] = .failed(CatalogGuidedListenState.offlineLine)
            return
        }
        tasterStarts[listing.id] = .starting
        let opening = openingGeneration
        Task { [weak self] in
            guard let self else { return }
            do {
                let itemId = try await taste.addTaster(listing)
                guard opening == self.openingGeneration, self.isPresented else {
                    self.episodeActions?.reportAdded(listing.taster.title, itemId)
                    return
                }
                self.tasterStarts[listing.id] = nil
                self.finishForTaster(itemId: itemId, listing: listing)
            } catch {
                guard opening == self.openingGeneration else { return }
                self.tasterStarts[listing.id] = .failed(ListenerErrorText.message(for: error))
            }
        }
    }

    /// A taster has landed in the Library: the drawer closes and, once it has, the taster starts (as a search episode
    /// does, so neither the pick's episode nor the Welcome starts).
    func finishForTaster(itemId: String, listing: CatalogTasterListing) {
        playsOnDismiss = false
        pendingTasterPlay = (itemId, listing)
        isPresented = false
    }

    /// The drawer's import rows show once the Library holds something besides the Welcome, or when the show list
    /// failed to load, where importing is the way out (#463). Search comes before import (#6005).
    var showsImportRows: Bool { loadError != nil || (taste?.libraryHasOwnItems() ?? true) }

    /// The ending of an import opened from the drawer's own import row (#6005): the newest episode of the first show it
    /// followed, as the result lists them (the show the button names, never another), through the followed path. True when it started; the drawer closes.
    func playNewestAfterImport(followed: [SourceCandidate]) async -> Bool {
        guard let guidedListen,
              let sourceId = ImportEnding.firstSourceIds(followed: ImportEnding.firstShow(followed: followed).map { [$0] } ?? [], subscriptions: subscriptions()).first else { return false }
        let plays = await guidedListen(sourceId)
        if plays, isPresented { closeForSound() }
        return plays
    }

    /// Whether an import from the drawer's own row can end on something to play.
    var canPlayAfterImport: Bool { guidedListen != nil }

    /// The sheet closed, however it closed.
    func didDismiss() {
        openingGeneration += 1
        shortcutImport = nil
        // The guided drawer belongs to the pick screen: closing it is no first-run opening seen (#5602).
        if isGuided {
            isGuided = false
            guidedListens = [:]
            tasterStarts = [:]
            // An episode tapped in the guided drawer's search, or a Listen, still plays (#5449); the pick goes once it starts.
            playPendingItem()
            return
        }
        // Withdrawn for a friend's file: it opens again once the friend's item has been opened (#3291).
        if isWithdrawing { isWithdrawing = false; pendingEpisodePlay = nil; pendingTasterPlay = nil; return }
        welcomeOrder.drawerClosed()
        markSeen()
        // Started after the sheet has closed, where the first listen starts, so a Terms sheet the play needs has
        // nothing to collide with.
        if playPendingItem() { return }
        Task { await playFirstListenIfRequested() }
    }

    /// Starts what a tap in the drawer added (a search episode, a Listen, a taster), now that the sheet has closed.
    @discardableResult
    private func playPendingItem() -> Bool {
        if let pending = pendingTasterPlay {
            pendingTasterPlay = nil
            pendingEpisodePlay = nil
            taste?.playTaster(pending.itemId, pending.listing)
            return true
        }
        if let itemId = pendingEpisodePlay {
            pendingEpisodePlay = nil
            episodeActions?.play(itemId)
            return true
        }
        return false
    }

    /// Run after the sheet has closed, so a Terms sheet the play needs has nothing to collide with. Waits for the
    /// picks in tap order until one has landed, not for all of them (#4285: a Follow all of eight waits for its
    /// first podcast only), then starts the first listen with that pick first. A failed pick is skipped; if every
    /// pick fails, the Welcome sample plays, as with no pick.
    func playFirstListenIfRequested() async {
        guard playsOnDismiss, let startFirstListen else { return }
        playsOnDismiss = false
        var leading: String?
        for (key, task) in followTasks {
            await task.value
            if let sourceId = picks.first(where: { $0.key == key && $0.sourceId != nil })?.sourceId {
                leading = sourceId
                break
            }
        }
        let ids = FirstListenPickOrder.sourceIds(leading: leading, settledInTapOrder: picks.compactMap { $0.sourceId })
        await startFirstListen(ids, welcomeOrder.playsWelcomeSampleOnClose)
    }

    /// Called when the sheet closes, however it closes.
    func markSeen() {
        defaults.set(true, forKey: Self.seenKey)
        defaults.removeObject(forKey: Self.deferredByFriendFileKey)
        defaults.removeObject(forKey: Self.owedAfterFriendFileFailedKey)
    }

    func load() async {
        guard !hasLoaded else { return }
        hasLoaded = true
        guard let store else {
            loadError = "The podcast list isn't available in this build."
            return
        }
        // Hides are read first, so a hidden source never shows and then snaps away (#4285, the #3753 shape).
        if let packActions { notForMeSnapshot = await packActions.notForMe() }
        do {
            catalog = try await store.current()
        } catch {
            loadError = "The podcast list couldn't be read."
            return
        }
        applyPendingStartChip()
        if case .updated = await store.refresh() {
            catalog = (try? await store.current()) ?? catalog
        }
    }

    private func applyPendingStartChip() {
        guard startChipPending, let catalog else { return }
        startChipPending = false
        selectedChip = CatalogDrawerChip.start(in: catalog, notForMe: notForMeSnapshot)
    }

    /// The stored catalog for Following's kind and subject tags (#485): no refresh, and it
    /// doesn't count as the drawer's load, so opening the drawer still refreshes it.
    func loadSnapshot() async {
        guard catalog == nil, let store, let snapshot = try? await store.current() else { return }
        // Hides first here too: Following loads the catalog before the drawer ever opens (#4285 §5 `store`).
        if let packActions, catalog == nil { notForMeSnapshot = await packActions.notForMe() }
        if catalog == nil { catalog = snapshot }
        applyPendingStartChip()
    }

    var supportsSearch: Bool { searcher != nil }
    /// Whether the field holds enough to search for.
    var isSearching: Bool { searcher != nil && PodcastNameSearch.isSearchable(searchText) }
    /// Search results (or the wait for them) replace the subject list while a search is active. A failed
    /// search leaves the subject list in place under the error.
    var showsSearchResults: Bool { isSearching && (searchResults != nil || isSearchPending) }

    private func searchTextChanged(from previous: String) {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        // A space typed or removed at the end is not a new search.
        guard query != previous.trimmingCharacters(in: .whitespacesAndNewlines), let searcher else { return }
        searchTask?.cancel()
        searchError = nil
        expandedSections = []
        episodeAdds = episodeAdds.filter { $0.value == .adding }
        guard PodcastNameSearch.isSearchable(query) else {
            searchAnswer = nil
            isSearchPending = false
            return
        }
        isSearchPending = true
        searchTask = Task { [weak self] in
            let outcome = await searcher.search(query)
            guard let self, !Task.isCancelled, self.searchText.trimmingCharacters(in: .whitespacesAndNewlines) == query else { return }
            // No outcome while this is still the latest text means nothing will answer it: stop waiting.
            guard let outcome else { self.isSearchPending = false; return }
            self.isSearchPending = false
            switch outcome {
            case .results(let found):
                self.searchAnswer = found
            case .failed(let message):
                self.searchAnswer = nil
                self.searchError = message
            }
        }
    }

    /// The search answer laid out in sections: Shows and Episodes, capped when both have results (#5449).
    var searchSections: [PodcastSearchSections.Section] {
        searchAnswer.map { PodcastSearchSections.sections($0, expanded: expandedSections) } ?? []
    }

    /// Whether an episode tapped in search is still being added. Every other episode row waits for it.
    var isAddingEpisode: Bool { episodeAdds.values.contains(.adding) }

    func showAll(_ section: PodcastSearchSection) {
        expandedSections.insert(section)
    }

    /// An episode row was tapped (#5449): it is added to the Library and, once it lands, the drawer closes and the
    /// episode plays. Closed while it runs, the play wish goes with the drawer and the item is only reported added. A
    /// failure stays in the drawer, under the row, where a second tap tries again.
    func playSearchEpisode(_ episode: EpisodeSearchResult) {
        guard let episodeActions, !isAddingEpisode else { return }
        episodeAdds[episode.trackId] = .adding
        let opening = openingGeneration
        Task { [weak self] in
            let outcome = await episodeActions.add(episode)
            guard let self else { return }
            let stillOpen = self.isPresented && self.openingGeneration == opening
            if self.openingGeneration == opening { self.episodeAdds[episode.trackId] = nil }
            switch outcome {
            case .landed(let itemId, let title):
                if stillOpen {
                    self.finishForSearchEpisode(itemId: itemId)
                } else {
                    episodeActions.reportAdded(title, itemId)
                }
            case .failed(let message):
                if stillOpen { self.episodeAdds[episode.trackId] = .failed(message) }
            }
        }
    }

    /// A search result's follow state: the drawer's own, else Following when a subscription has its feed.
    func state(for show: SourceCandidate) -> FollowState? {
        if let state = followStates[show.id] { return state }
        guard let feed = show.feed?.url else { return nil }
        return subscriptions().contains { $0.source.canonicalURL == feed } ? .followed : nil
    }

    /// Follows a search result through the same `follow` the catalog rows use. A show with no public feed
    /// can't be followed; its row says why.
    func followSearchResult(_ show: SourceCandidate) {
        guard let feedURL = show.feed?.url else { return }
        switch state(for: show) {
        case .following, .followed:
            return
        case .failed, nil:
            break
        }
        followStates[show.id] = .following
        picks.append((show.id, nil))
        followTasks.append((show.id, Task { [weak self] in
            guard let self else { return }
            do {
                let sourceId = try await self.follow(feedURL)
                self.settlePick(key: show.id, sourceId: sourceId)
                self.followStates[show.id] = .followed
            } catch {
                self.settlePick(key: show.id, sourceId: nil)
                self.followStates[show.id] = .failed(ListenerErrorText.message(for: error))
            }
        }))
    }

    private func refreshEntries() {
        // Hidden sources are left out of Top and every subject (#4285). Search still finds them.
        let snapshot = notForMeSnapshot
        entries = (catalog?.entries(forSubject: selectedChip.listSubject) ?? []).filter { !snapshot.isHidden($0) }
    }

    func state(for entry: SourceCatalogEntry) -> FollowState? {
        followStates(for: [entry])[entry.id]
    }

    /// Follow state for every row in one pass (#246); rows without a state are left out. The list
    /// asks once per render, so the recorded follows and the subscriptions are read once, not
    /// twice per row. Subscriptions aren't cached: they change in Following without telling
    /// the drawer.
    func followStates(for entries: [SourceCatalogEntry]) -> [String: FollowState] {
        var followed: Set<String> = []
        if let catalog, entries.contains(where: { followStates[$0.id] == nil }) {
            let recorded = defaults.dictionary(forKey: Self.followedSourcesKey) as? [String: String] ?? [:]
            followed = CatalogFollowState.followedEntryIds(in: catalog, recordedSourceIds: recorded, subscriptions: subscriptions())
        }
        return FollowState.merged(drawerStates: followStates, liveFollowedEntryIds: followed, entryIds: entries.map(\.id))
    }

    private func recordFollowedSource(_ sourceId: String, for entry: SourceCatalogEntry) {
        var recorded = defaults.dictionary(forKey: Self.followedSourcesKey) as? [String: String] ?? [:]
        recorded[entry.id] = sourceId
        defaults.set(recorded, forKey: Self.followedSourcesKey)
    }

    func toggleFollow(_ entry: SourceCatalogEntry) {
        switch state(for: entry) {
        case .following, .followed:
            return
        case .failed, nil:
            break
        }
        _ = startFollow(entry, quietly: false)
    }

    /// The round + on a show row (#6005): follows outright, nothing plays; on a followed show (✓) it unfollows, with
    /// Undo in the drawer's toast.
    func toggleRowFollow(_ entry: SourceCatalogEntry) {
        switch state(for: entry) {
        case .following:
            return
        case .followed:
            unfollowFromPack(entry)
        case .failed, nil:
            toggleFollow(entry)
        }
    }

    /// The same for a show search found.
    func toggleSearchFollow(_ show: SourceCandidate) {
        switch state(for: show) {
        case .following:
            return
        case .followed:
            guard let packActions, let feedURL = show.feed?.url else { return }
            Task { [weak self] in
                guard await packActions.unfollow(feedURL, nil), let self else { return }
                self.followStates[show.id] = nil
                self.picks.removeAll { $0.key == show.id }
                self.showToast(CatalogPackWords.unfollowedToast(title: show.title)) { [weak self] in
                    self?.followSearchResult(show)
                }
            }
        case .failed, nil:
            followSearchResult(show)
        }
    }

    /// Follows one catalog entry as a pick. `quietly` skips the at-once episode fetch (Follow all's later sources).
    /// Returns the follow's task, so a batch can wait for it.
    private func startFollow(_ entry: SourceCatalogEntry, quietly: Bool) -> Task<Void, Never> {
        followStates[entry.id] = .following
        picks.append((entry.id, nil))
        let follow = quietly ? (packActions?.followQuietly ?? self.follow) : self.follow
        let task = Task { [weak self] in
            guard let self else { return }
            do {
                let sourceId = try await follow(entry.feedURL)
                self.recordFollowedSource(sourceId, for: entry)
                self.settlePick(key: entry.id, sourceId: sourceId)
                self.followStates[entry.id] = .followed
            } catch {
                self.settlePick(key: entry.id, sourceId: nil)
                self.followStates[entry.id] = .failed(ListenerErrorText.message(for: error))
            }
        }
        followTasks.append((entry.id, task))
        return task
    }

    // MARK: Packs (#4285)

    /// Packs with at least one visible source, in §2f order.
    var visiblePacks: [SourceCatalogPack] {
        guard let catalog else { return [] }
        return CatalogPackRanking.visiblePacks(in: catalog, notForMe: notForMeSnapshot)
    }

    /// The chip bar: Packs first when a pack is visible, then Top, then the subjects.
    /// The guided drawer has no packs (#5602): Follow all is no way to hear one show now.
    var showsPacksChip: Bool { !isGuided && !visiblePacks.isEmpty }

    func pack(id: String) -> SourceCatalogPack? { catalog?.packs?.first { $0.id == id } }

    func visibleSources(of pack: SourceCatalogPack) -> [SourceCatalogEntry] {
        guard let catalog else { return [] }
        return CatalogPackRanking.visibleSources(of: pack, in: catalog, notForMe: notForMeSnapshot)
    }

    func footnote(for pack: SourceCatalogPack) -> String {
        guard let catalog else { return "" }
        return CatalogPackRanking.footnote(
            pace: CatalogPackRanking.packPace(of: pack, in: catalog, notForMe: notForMeSnapshot),
            visibleSources: visibleSources(of: pack))
    }

    func paceWords(for entry: SourceCatalogEntry) -> String? {
        guard let catalog else { return nil }
        return CatalogPackPace.rowWords(CatalogPackPace.measure(for: entry, in: catalog))
    }

    func buttonState(for pack: SourceCatalogPack) -> CatalogPackButtonState {
        let sources = visibleSources(of: pack)
        return CatalogPackRanking.buttonState(visibleSourceIds: sources.map(\.id), states: followStates(for: sources))
    }

    /// Follow all, Follow the other N−k, or Retry R. The first source in §2f order fetches its episodes at once;
    /// the rest follow quietly, and one refresh runs after the batch. A second tap while anything from the pack is
    /// in flight does nothing.
    func followAll(_ pack: SourceCatalogPack) {
        let sources = visibleSources(of: pack)
        let targets = CatalogPackFollowPlan.targets(visibleSources: sources, states: followStates(for: sources))
        guard !targets.isEmpty else { return }
        let tasks = targets.enumerated().map { index, entry in startFollow(entry, quietly: index > 0) }
        guard targets.count > 1, let refresh = packActions?.refreshAfterBatch else { return }
        Task {
            for task in tasks.dropFirst() { await task.value }
            await refresh()
        }
    }

    /// "Not for me (H)": how many sources are hidden.
    var hiddenCount: Int { notForMeSnapshot.hiddenFeedKeys.count }

    func reloadHiddenSources() async {
        guard let packActions else { return }
        hiddenSources = await packActions.hiddenSources().sorted { $0.hiddenAt > $1.hiddenAt }
    }

    private func refreshNotForMe() async {
        guard let packActions else { return }
        notForMeSnapshot = await packActions.notForMe()
    }

    /// Show again on the Not for me screen: the hide goes and so does its row. It doesn't follow the source.
    func showAgain(_ source: NotForMeStore.HiddenSource, feedURL: String) async {
        guard let packActions else { return }
        await packActions.showAgain(feedURL)
        await refreshNotForMe()
        await reloadHiddenSources()
    }

    /// The feed a hidden source's row brings back: its catalog entry's, else one rebuilt from the key, which the
    /// store matches by key.
    func feedURL(for source: NotForMeStore.HiddenSource) -> String {
        if let id = source.catalogEntryId, let entry = catalog?.entries.first(where: { $0.id == id }) { return entry.feedURL }
        if let entry = catalog?.entries.first(where: { SourceCatalog.feedKey($0.feedURL) == source.feedKey }) { return entry.feedURL }
        return source.feedKey // the key is itself an https feed address (`FeedURLKey`)
    }

    private func sourceId(for entry: SourceCatalogEntry) -> String? {
        let recorded = defaults.dictionary(forKey: Self.followedSourcesKey) as? [String: String] ?? [:]
        if let id = recorded[entry.id] { return id }
        let key = SourceCatalog.feedKey(entry.feedURL)
        return subscriptions().first { SourceCatalog.feedKey($0.source.canonicalURL) == key }?.source.id
    }

    /// Unfollow on a Pack row. Toast: "Unfollowed <title>." Undo follows it again.
    func unfollowFromPack(_ entry: SourceCatalogEntry) {
        guard let packActions else { return }
        let sourceId = sourceId(for: entry)
        Task { [weak self] in
            guard await packActions.unfollow(entry.feedURL, sourceId), let self else { return }
            self.followStates[entry.id] = nil
            self.picks.removeAll { $0.key == entry.id } // no longer something Done could play
            self.showToast(CatalogPackWords.unfollowedToast(title: entry.title)) { [weak self] in
                self?.toggleFollow(entry)
            }
        }
    }

    /// Not for me on a Pack row: it unfollows if followed, then hides the source, so the hide isn't dropped by the
    /// reconcile of a list that still holds it. Undo removes the hide, then follows it again if it was followed.
    func notForMeFromPack(_ entry: SourceCatalogEntry) {
        guard let packActions else { return }
        let wasFollowed = state(for: entry) == .followed
        let sourceId = wasFollowed ? sourceId(for: entry) : nil
        Task { [weak self] in
            if wasFollowed { _ = await packActions.unfollow(entry.feedURL, sourceId) }
            await packActions.hide(entry, sourceId)
            guard let self else { return }
            self.followStates[entry.id] = nil
            self.picks.removeAll { $0.key == entry.id }
            await self.refreshNotForMe()
            self.showToast(CatalogPackWords.hiddenMessage(title: entry.title)) { [weak self] in
                await packActions.showAgain(entry.feedURL)
                await self?.refreshNotForMe()
                if wasFollowed { self?.toggleFollow(entry) }
            }
        }
    }

    /// Shows a toast with Undo for 6 seconds (12 for a listener who needs more time to read, #6577), or until the
    /// next one; then the summary comes back.
    func showToast(_ message: String, undo: (@MainActor () async -> Void)?) {
        toastTask?.cancel()
        let toast = CatalogDrawerToast(message: message, undo: undo)
        self.toast = toast
        let seconds = ReadingTime.seconds(usual: CatalogPackWords.toastSeconds, needsMoreTimeToRead: AssistiveTechnology.needsLongerTimers)
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, self?.toast?.id == toast.id else { return }
            self?.toast = nil
        }
    }

    func undoToast() {
        guard let toast else { return }
        dismissToast()
        Task { await toast.undo?() }
    }

    private func dismissToast() {
        toastTask?.cancel()
        toastTask = nil
        toast = nil
    }

    /// A finished follow fills in its pick, keeping the tap order; a failed one is removed. A retry of a
    /// failed row picks again at the time of the retry.
    private func settlePick(key: String, sourceId: String?) {
        guard let index = picks.firstIndex(where: { $0.key == key && $0.sourceId == nil }) else { return }
        if let sourceId { picks[index].sourceId = sourceId } else { picks.remove(at: index) }
    }
}

/// Shows a failed friend's link from inside the drawer, when the drawer has a presenter to show (never in previews).
private struct DrawerPacketOpenFailureSheet: ViewModifier {
    let drawer: CatalogDrawerModel

    func body(content: Content) -> some View {
        if let presenter = drawer.packetOpenFailures {
            content.packetOpenFailureSheet(presenter: presenter, drawer: drawer)
        } else {
            content
        }
    }
}

struct CatalogDrawerView: View {
    @EnvironmentObject private var drawer: CatalogDrawerModel

    var body: some View {
        NavigationStack(path: $drawer.path) {
            VStack(spacing: 0) {
                if drawer.showsFriendLinkCard, !drawer.showsSearchResults, !drawer.isGuided {
                    FirstLaunchFriendLinkCardView(drawer: drawer)
                }
                searchFailure
                if drawer.showsSearchResults {
                    searchResults
                } else {
                    subjectBar
                    if !drawer.isGuided, drawer.showsImportRows { importLink }
                    list
                }
            }
            .background(AppColors.bone)
            .modifier(DrawerSearchField())
            .navigationTitle(drawer.isGuided ? "Pick a show" : "Follow a few favourites")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if drawer.isGuided {
                    // Back to the pick screen underneath: a show's Listen is the way on (#5602).
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { drawer.isPresented = false } label: {
                            Image(systemName: "xmark")
                        }
                        .accessibilityLabel("Close")
                        .accessibilityIdentifier("catalog.drawer.close")
                    }
                } else {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { drawer.finish() }
                            .accessibilityIdentifier("catalog.drawer.done")
                    }
                }
            }
            .task { await drawer.load() }
            .navigationDestination(for: CatalogDrawerRoute.self) { route in
                switch route {
                case .pack(let id):
                    CatalogPackScreen(packId: id)
                case .notForMe:
                    CatalogNotForMeScreen()
                }
            }
            .navigationDestination(isPresented: Binding(
                get: { drawer.shortcutImport != nil },
                set: { if !$0 { drawer.shortcutImport = nil } }
            )) {
                if let importer = drawer.shortcutImport {
                    // A new list from the Shortcut is a new screen, not the old one's state.
                    // A collection from the listener's AI closes the drawer on Done too: it was opened only for this (#5474).
                    OPMLImportScreen(importer: importer, onDone: importer.origin == .shortcut || importer.origin.aiListKey != nil
                                     ? { drawer.finishAfterShortcutImport() } : nil)
                        .id(ObjectIdentifier(importer))
                }
            }
        }
        .modifier(DrawerPacketOpenFailureSheet(drawer: drawer))
        .accessibilityIdentifier("catalog.drawer")
    }

    @ViewBuilder
    private var searchFailure: some View {
        if drawer.isSearching, let message = drawer.searchError {
            Label(message, systemImage: "wifi.exclamationmark")
                .font(.subheadline)
                .foregroundStyle(AppColors.secondaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .accessibilityIdentifier("catalog.search.error")
        }
    }

    /// Shows and Episodes, each under its header, in the order that matched better (#5449 Design §2).
    @ViewBuilder
    private var searchResults: some View {
        if let answer = drawer.searchAnswer {
            if answer.isEmpty {
                ContentUnavailableView.search(text: drawer.searchText)
            } else {
                List {
                    ForEach(drawer.searchSections) { section in
                        Section {
                            // One row for a show everywhere (#6005): + follows, Listen plays its newest episode.
                            ForEach(section.shows) { show in
                                CatalogGuidedRow(
                                    id: show.id, title: show.title, detail: show.author,
                                    artworkURL: show.artworkURL.flatMap(URL.init(string:)),
                                    state: drawer.guidedListens[show.id],
                                    isWaiting: drawer.isStartingSomething,
                                    canListen: show.feed != nil,
                                    followState: drawer.state(for: show),
                                    canFollow: show.feed != nil,
                                    note: show.feed == nil ? show.reason : nil,
                                    isSearchResult: true,
                                    toggleFollow: { drawer.toggleSearchFollow(show) }
                                ) { drawer.listen(toSearchResult: show) }
                            }
                            ForEach(section.episodes) { episode in
                                CatalogSearchEpisodeRow(
                                    episode: episode,
                                    state: drawer.episodeAdds[episode.trackId],
                                    isWaiting: drawer.isAddingEpisode && drawer.episodeAdds[episode.trackId] != .adding
                                ) { drawer.playSearchEpisode(episode) }
                            }
                            if let title = section.showAllTitle {
                                Button { drawer.showAll(section.kind) } label: {
                                    Text(title)
                                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                        .contentShape(Rectangle())
                                }
                                .listRowBackground(Color.clear)
                                    .accessibilityIdentifier(section.kind == .shows ? "catalog.search.moreShows" : "catalog.search.moreEpisodes")
                            }
                        } header: {
                            Text(section.header)
                        }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .accessibilityIdentifier("catalog.search.results")
            }
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// Shown once the Library holds something, or whenever the podcast list failed to load: importing matters most when
    /// it didn't (#463). `showsImportRows` decides (#6005).
    @ViewBuilder
    private var importLink: some View {
        if let makeOPMLImport = drawer.makeOPMLImport {
            #if !SPOKEN_MARGINS_LEGACY
            // Above the file import: most iPhone listeners are in Apple Podcasts, which has no export (#4290).
            ApplePodcastsImportRow()
                .padding(.horizontal, 16)
                .accessibilityIdentifier("catalog.drawer.importApplePodcasts")
            #endif
            NavigationLink {
                // The drawer's own import ends on something to play (#6005); a Shortcut's or Your AI's doesn't.
                OPMLImportScreen(importer: makeOPMLImport(), playNewest: drawer.canPlayAfterImport
                                 ? { followed in await drawer.playNewestAfterImport(followed: followed) } : nil)
            } label: {
                Label("Import from another app", systemImage: "square.and.arrow.down")
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            }
            .padding(.horizontal, 16)
            .accessibilityIdentifier("catalog.drawer.importOPML")
        }
    }

    /// Drawn once the catalog has loaded, with the list, so the chip never flashes from Top to Packs (#4285). A
    /// failed load shows no chips.
    @ViewBuilder
    private var subjectBar: some View {
        if drawer.catalog != nil, drawer.loadError == nil {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    if drawer.showsPacksChip {
                        subjectChip(.packs, title: CatalogPackWords.packsChipTitle)
                    }
                    subjectChip(.top, title: "Top")
                    ForEach(drawer.subjects) { subject in
                        subjectChip(.subject(subject.id), title: subject.title)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
        }
    }

    private func subjectChip(_ chip: CatalogDrawerChip, title: String) -> some View {
        let isSelected = drawer.selectedChip == chip
        return Button { drawer.selectedChip = chip } label: {
            CatalogSubjectChipLabel(title: title, isSelected: isSelected)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("catalog.subject.\(chip.identifierSuffix)")
    }

    @ViewBuilder
    private var list: some View {
        if let loadError = drawer.loadError {
            ContentUnavailableView("No podcast list", systemImage: "exclamationmark.triangle", description: Text(loadError))
        } else if drawer.catalog == nil {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List {
                if drawer.selectedChip == .packs, drawer.showsPacksChip {
                    Section {
                        EmptyView()
                    } header: {
                        Text(CatalogPackWords.packsHeader)
                            .font(.footnote)
                            .textCase(nil)
                    }
                    // Each pack is its own section with two rows, so a tap on one can never reach the other.
                    ForEach(drawer.visiblePacks, id: \.id) { pack in
                        CatalogPackSection(pack: pack)
                    }
                } else {
                    // One row in the guided drawer and Browse alike (#6005): + follows outright, Listen plays the newest
                    // episode and follows nothing. No footnote: the rows say what they do.
                    let states = drawer.followStates(for: drawer.entries)
                    let isWaiting = drawer.isStartingSomething
                    ForEach(drawer.entries) { entry in
                        CatalogGuidedRow(
                            id: entry.id, title: entry.title, detail: entry.author,
                            artworkURL: entry.artworkURL.flatMap(URL.init(string:)),
                            state: drawer.guidedListens[entry.id], isWaiting: isWaiting, canListen: true,
                            followState: states[entry.id], canFollow: true,
                            toggleFollow: { drawer.toggleRowFollow(entry) }
                        ) { drawer.listen(to: entry) }
                        .equatable()
                    }
                }
                if drawer.hiddenCount > 0 {
                    Section {
                        NavigationLink(value: CatalogDrawerRoute.notForMe) {
                            Label(CatalogPackWords.notForMeRowTitle(hidden: drawer.hiddenCount), systemImage: "eye.slash")
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        }
                        .listRowBackground(Color.clear)
                        .accessibilityIdentifier("catalog.drawer.notForMe")
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .safeAreaInset(edge: .bottom) { CatalogDrawerBottomInset() }
        }
    }
}

/// The Pack and Not for me screens pushed inside the drawer (#4285 PR 9). #4286's quiz adds its own route here.
enum CatalogDrawerRoute: Hashable {
    case pack(String)
    case notForMe
}

/// The drawer's bottom inset: the summary ("Following 2 shows and 1 newsletter"), and in its place for 6 seconds the
/// drawer's own toast with Undo, because the app's top banner sits under the sheet (#4285 §2a).
struct CatalogDrawerBottomInset: View {
    @EnvironmentObject private var drawer: CatalogDrawerModel

    var body: some View {
        if let toast = drawer.toast {
            HStack(spacing: 12) {
                Text(toast.message)
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity, alignment: .leading)
                if toast.undo != nil {
                    Button { drawer.undoToast() } label: {
                        Text(FollowingDismissMessages.undoTitle)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                        .accessibilityIdentifier("catalog.drawer.toast.undo")
                }
            }
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(.bar)
            .accessibilityElement(children: .contain)
        } else if let summary = drawer.followedSummary {
            Text(summary)
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(.bar)
                .accessibilityIdentifier("catalog.drawer.followedCount")
        }
    }
}

/// Artwork, details and a Follow control for one show. From the largest standard text size up, the control stacks
/// under the artwork and text instead of growing beside them and crushing the title (#1934). Stacking only at the
/// accessibility sizes left the Pack screen's titles about 150 pt wide at the largest standard size, so a long word
/// such as "Freakonomics" broke mid-word (#5652).
struct CatalogShowRowLayout<Details: View, Control: View>: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let artworkURL: URL?
    @ViewBuilder let details: Details
    @ViewBuilder let control: Control

    /// The first text size at which the control goes under the text.
    static var stackedFrom: DynamicTypeSize { .xxxLarge }

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            // At the accessibility sizes even the text beside the artwork is too narrow: "Experimental History"
            // broke as "Experimen- / tal History" at AX5 (#5652). The artwork goes on its own line above the text.
            VStack(alignment: .leading, spacing: 8) {
                artwork
                details
                control
            }
        } else if dynamicTypeSize >= Self.stackedFrom {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    artwork
                    details
                }
                control
            }
        } else {
            HStack(spacing: 12) {
                artwork
                details
                Spacer(minLength: 8)
                control
            }
        }
    }

    private var artwork: some View {
        ArtworkThumbnail(url: artworkURL)
            .frame(width: 56, height: 56)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// One show row (#5602, #6005), in the guided drawer, Browse and search's Shows: artwork, title and author, then a
/// round Follow (+, or ✓ on an evergreen fill once followed: the shape says it, not the colour) and the Listen capsule.
/// Listen plays the newest episode and follows nothing; + follows and plays nothing. A show with nothing to play says
/// so and its Listen rests disabled. It gets its states from the list's single pass instead of observing the drawer,
/// so a tap re-renders only the row whose state changed (#246). At accessibility sizes both controls go under the text.
struct CatalogGuidedRow: View, Equatable {
    let id: String
    let title: String
    let detail: String?
    let artworkURL: URL?
    let state: CatalogGuidedListenState?
    /// Another row's Listen, or a taster, is starting.
    let isWaiting: Bool
    let canListen: Bool
    let followState: CatalogDrawerFollowState?
    /// False for a show with no public feed, which can't be followed.
    let canFollow: Bool
    /// A line under the author, such as why a search result can't be followed.
    let note: String?
    /// A show search found: its controls keep search's identifiers (`catalog.search.follow.<id>`).
    let isSearchResult: Bool
    let toggleFollow: () -> Void
    let listen: () -> Void

    init(
        id: String, title: String, detail: String?, artworkURL: URL?, state: CatalogGuidedListenState?, isWaiting: Bool,
        canListen: Bool, followState: CatalogDrawerFollowState? = nil, canFollow: Bool = false, note: String? = nil,
        isSearchResult: Bool = false, toggleFollow: @escaping () -> Void = {}, listen: @escaping () -> Void
    ) {
        self.id = id
        self.title = title
        self.detail = detail
        self.artworkURL = artworkURL
        self.state = state
        self.isWaiting = isWaiting
        self.canListen = canListen
        self.followState = followState
        self.canFollow = canFollow
        self.note = note
        self.isSearchResult = isSearchResult
        self.toggleFollow = toggleFollow
        self.listen = listen
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.title == rhs.title && lhs.detail == rhs.detail && lhs.artworkURL == rhs.artworkURL
            && lhs.state == rhs.state && lhs.isWaiting == rhs.isWaiting && lhs.canListen == rhs.canListen
            && lhs.followState == rhs.followState && lhs.canFollow == rhs.canFollow && lhs.note == rhs.note
            && lhs.isSearchResult == rhs.isSearchResult
    }

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var isDisabled: Bool { !canListen || state == .noEpisodes || (isWaiting && state != .starting) }

    var body: some View {
        CatalogShowRowLayout(artworkURL: artworkURL) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline).lineLimit(dynamicTypeSize.isAccessibilitySize ? 4 : 2)
                if let detail {
                    Text(detail).font(.caption).foregroundStyle(AppColors.secondaryText).lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
                }
                if let note {
                    Text(note).font(.caption).foregroundStyle(AppColors.secondaryText).lineLimit(3)
                        .accessibilityIdentifier("catalog.search.unfollowable.\(id)")
                }
                if case .failed(let message) = followState {
                    Text(message).font(.caption).foregroundStyle(AppColors.secondaryText).lineLimit(2)
                }
                switch state {
                case .noEpisodes:
                    Label(CatalogGuidedListenState.noEpisodesLine, systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(AppColors.warningText)
                        .accessibilityIdentifier("catalog.listen.none.\(id)")
                case .failed(let message):
                    Text(message).font(.caption).foregroundStyle(AppColors.secondaryText).lineLimit(2)
                case .starting, nil:
                    EmptyView()
                }
            }
        } control: {
            HStack(spacing: 8) {
                if canFollow { followControl }
                listenControl
            }
        }
        .padding(.vertical, 4)
        .listRowBackground(Color.clear)
    }

    @ViewBuilder
    private var followControl: some View {
        switch followState {
        case .following:
            ProgressView().frame(width: TapTarget.minimum, height: TapTarget.minimum)
                .accessibilityLabel("Following \(title)")
        case .followed:
            Button(action: toggleFollow) { CatalogFollowCircle(isFollowed: true) }
                .buttonStyle(.plain)
                .accessibilityLabel("Unfollow \(title)")
                .accessibilityIdentifier(isSearchResult ? "catalog.search.followed.\(id)" : "catalog.followed.\(id)")
        case .failed:
            Button(action: toggleFollow) { CatalogFollowCircle(isFollowed: false) }
                .buttonStyle(.plain)
                .accessibilityLabel("Retry following \(title)")
                .accessibilityIdentifier(followIdentifier)
        case nil:
            Button(action: toggleFollow) { CatalogFollowCircle(isFollowed: false) }
                .buttonStyle(.plain)
                .accessibilityLabel("Follow \(title)")
                .accessibilityIdentifier(followIdentifier)
        }
    }

    private var followIdentifier: String { isSearchResult ? "catalog.search.follow.\(id)" : "catalog.follow.\(id)" }

    @ViewBuilder
    private var listenControl: some View {
        if state == .starting {
            ProgressView().frame(minWidth: TapTarget.minimum, minHeight: TapTarget.minimum)
                .accessibilityLabel("Starting \(title)")
        } else if canListen {
            Button(action: listen) {
                Label("Listen", systemImage: "play.fill")
                    .labelStyle(.titleAndIcon)
            }
            .buttonStyle(GuidedListenButtonStyle())
            .disabled(isDisabled)
            .opacity(isDisabled ? 0.45 : 1)
            .accessibilityLabel("Listen to \(title)")
            .accessibilityIdentifier("catalog.listen.\(id)")
        }
    }
}

/// The round Follow on a show row (#6005): 34 pt drawn in a 44 pt hit area. A `plus` on `softGreen`, or a `checkmark`
/// on an `evergreen` fill once followed, so the shape carries the state for a listener who can't tell the colours.
struct CatalogFollowCircle: View {
    let isFollowed: Bool

    var body: some View {
        Image(systemName: isFollowed ? "checkmark" : "plus")
            .font(.system(size: 15, weight: .bold)) // fixed, to stay inside the circle at large sizes (#6886)
            .foregroundStyle(isFollowed ? AppColors.onEvergreen : AppColors.evergreen)
            .frame(width: 34, height: 34)
            .background(Circle().fill(isFollowed ? AppColors.evergreen : AppColors.softGreen))
            .overlay { Circle().stroke(isFollowed ? Color.clear : AppColors.evergreen.opacity(0.35), lineWidth: 1) }
            .frame(width: TapTarget.minimum, height: TapTarget.minimum)
            .contentShape(Rectangle())
    }
}

/// The guided drawer's Listen: a tinted capsule, `softGreen` with an `evergreen` label, like the Library row's play.
struct GuidedListenButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .lineLimit(1)
            .fixedSize()
            .foregroundStyle(AppColors.evergreen)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(Capsule().fill(AppColors.softGreen))
            .opacity(configuration.isPressed ? 0.7 : 1)
            .frame(minWidth: TapTarget.minimum, minHeight: TapTarget.minimum)
            .contentShape(Rectangle())
    }
}

/// The drawer's search field, only when the app gave the drawer a search (#471). Clearing it returns to
/// the subject the listener was on, because the subject is never touched.
private struct DrawerSearchField: ViewModifier {
    @EnvironmentObject private var drawer: CatalogDrawerModel

    @ViewBuilder
    func body(content: Content) -> some View {
        if drawer.supportsSearch {
            content.searchable(text: $drawer.searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search shows and episodes")
        } else {
            content
        }
    }
}

/// One episode search found (#5449): the show's artwork, the title, then show, date and length, and a play glyph. The
/// whole row is one button that adds the episode and plays it. While another episode is being added it is dimmed and
/// ignores taps.
private struct CatalogSearchEpisodeRow: View {
    let episode: EpisodeSearchResult
    let state: CatalogEpisodeAddState?
    let isWaiting: Bool
    let play: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Button(action: play) {
            CatalogShowRowLayout(artworkURL: episode.artworkURL.flatMap(URL.init(string:))) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(episode.title).font(.headline).lineLimit(dynamicTypeSize.isAccessibilitySize ? 4 : 2)
                    let detail = episode.detailLine()
                    if !detail.isEmpty {
                        Text(detail).font(.caption).foregroundStyle(AppColors.secondaryText)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    }
                    if case .failed(let message) = state {
                        Text(message).font(.caption).foregroundStyle(AppColors.secondaryText).lineLimit(2)
                            .accessibilityIdentifier("catalog.search.episode.failure.\(episode.trackId)")
                    }
                }
                .multilineTextAlignment(.leading)
                .foregroundStyle(.primary)
            } control: {
                if state == .adding {
                    ProgressView().frame(width: 44, height: 44)
                } else {
                    Image(systemName: "play.circle.fill")
                        .font(.title2)
                        .foregroundStyle(AppColors.evergreen)
                        .frame(width: 44, height: 44)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isWaiting || state == .adding)
        .opacity(isWaiting ? 0.4 : 1)
        .padding(.vertical, 4)
        .listRowBackground(Color.clear)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(state == .adding ? "Adding" : "")
        .accessibilityHint("Adds it to your Library and plays it.")
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("catalog.search.episode.\(episode.trackId)")
    }

    private var accessibilityLabel: String {
        var parts = ["Play \(episode.title)" + (episode.showName.map { " from \($0)" } ?? "")]
        if let date = episode.dateText() { parts.append(date) }
        if let length = episode.lengthText { parts.append(length) }
        var label = parts.joined(separator: ", ")
        if case .failed(let message) = state { label += ". \(message)" }
        return label
    }
}

/// A subject chip in the podcast list: a 36 pt capsule inside a 44 pt hit area (#151).
struct CatalogSubjectChipLabel: View {
    let title: String
    let isSelected: Bool
    /// A symbol after the title: Following's chip for a list that updates from a link shows `link` (#4046 PR 7a). The
    /// chip's own label says it to VoiceOver.
    var trailingSymbol: String? = nil

    var body: some View {
        HStack(spacing: 4) {
            // The chip's selected trait says it; the glyph would read "checkmark" on top (#4639).
            if isSelected { Image(systemName: "checkmark").font(.caption.weight(.bold)).accessibilityHidden(true) }
            Text(title).font(.subheadline.weight(isSelected ? .semibold : .regular))
            if let trailingSymbol { Image(systemName: trailingSymbol).font(.caption).accessibilityHidden(true) }
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 36)
        .background(isSelected ? AppColors.evergreen.opacity(0.16) : AppColors.panel, in: Capsule())
        .overlay { Capsule().stroke(isSelected ? AppColors.evergreen : AppColors.border) }
        .minimumTapTarget()
    }
}

extension FirstLaunchWelcomeOrder.Place {
    /// Where the first-run drawer's order (#3291) sees the listener: the Library only with no sheet or capture over it.
    @MainActor
    init(_ model: Gate1AppModel) {
        let covered = model.spokenMarginsPackageImportReview != nil || model.isTermsOfUsePresented || model.isHelpPresented
            || model.isSharingInterjectionsPresented || model.writtenMarginDraft != nil || model.snapshot.isRecording
            || model.packetOpenFailures.presented != nil
        if covered {
            self = .elsewhere
        } else if model.screen == .home {
            self = .library
        } else if model.screen == .item {
            self = .item
        } else {
            self = .elsewhere
        }
    }
}

/// The first-run drawer waits a moment for a file the system opened the app with, so a friend's file comes first
/// (#3291); after that it waits for the friend's item and then the Library. The root view notes the launch first.
private struct FirstLaunchWelcomeOrderModifier: ViewModifier {
    @ObservedObject var model: Gate1AppModel
    @ObservedObject var drawer: CatalogDrawerModel

    private var place: FirstLaunchWelcomeOrder.Place { FirstLaunchWelcomeOrder.Place(model) }

    func body(content: Content) -> some View {
        content
            .task {
                try? await Task.sleep(for: .milliseconds(500))
                await model.launchLibraryRead.settled() // the launch's Library read runs off the main thread (#3752)
                drawer.settleFirstRun(at: place)
            }
            .onChange(of: place) { _, place in drawer.listenerMoved(to: place) }
            .onChange(of: model.spokenMarginsPackageImportReview != nil) { _, arrived in
                if arrived { drawer.friendFileArrived() } // also files from the Share extension's inbox
            }
    }
}

extension View {
    /// Also hosts the sheet for a friend's link or file that failed to open, because closing it brings the drawer back (#3801).
    func firstLaunchWelcomeOrder(model: Gate1AppModel, drawer: CatalogDrawerModel) -> some View {
        modifier(FirstLaunchWelcomeOrderModifier(model: model, drawer: drawer))
            .packetOpenFailureSheet(model: model, drawer: drawer)
    }
}
