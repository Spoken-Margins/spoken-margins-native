import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import SessionKit
import SessionKitFeeds
import SessionKitPersistence

/// Following: feeds, episodes, search, the starter catalog, paper lists, follow lists, hear-less rules and OPML.
/// Every rule and every sentence the listener reads comes from SessionKit; this file only composes them, the way the
/// iPhone's `Gate1AppModel+Follow*` extensions do.
enum FeedHandlers {
    struct Parse: Decodable { let path: String; let contentType: String? }
    struct Feed: Encodable {
        struct Entry: Encodable {
            let id: String, title: String, url: String, audioURL: String?, durationMs: Int?, publishedAt: Date?, imageURL: String?
        }
        let title: String, imageURL: String?, entries: [Entry]
    }

    static let table: [String: CoreHandler] = [
        "feeds.parseFile": method { (input: Parse) in
            let feed = try FeedParser().parse(data: Data(contentsOf: URL(fileURLWithPath: input.path)), contentType: input.contentType)
            return Feed(title: feed.title, imageURL: feed.imageURL, entries: feed.items.map {
                .init(id: $0.id, title: $0.title, url: $0.url, audioURL: $0.audioURL, durationMs: $0.durationMs,
                      publishedAt: $0.publishedAt, imageURL: $0.imageURL)
            })
        },

        "following.state": method { (_: Nothing) in try await core().state() },
        "following.show": method { (input: SourceID) in try await core().show(input.sourceId) },
        "following.looked": method { (input: Looked) in try await core().looked(input.sourceId, opening: input.opening) },
        "following.follow": method { (input: Link) in try await core().follow(link: input.url) },
        "following.followFeed": method { (input: Link) in try await core().followFeed(input.url) },
        "following.unfollow": method { (input: SourceID) in try await core().unfollow(input.sourceId) },
        "following.restore": method { (input: Unfollowed) in try await core().restore(input) },
        "following.noMore": method { (input: SourceID) in try await core().noMore(input.sourceId) },
        "following.setQuiet": method { (input: Quiet) in try await core().setQuiet(input.sourceId, input.quiet) },
        "following.setAutoAdd": method { (input: AutoAdd) in try await core().setAutoAdd(input.sourceId, input.addEverything) },
        "following.dismiss": method { (input: EntryID) in try await core().dismiss(input.entryId) },
        "following.undoDismiss": method { (input: Dismissed) in try await core().undoDismiss(input) },
        "following.refresh": method { (input: Refresh) in try await core().refresh(force: input.force, firstScreenOnly: input.firstScreenOnly) },
        "following.add": method { (input: Add) in try await core().add(entryId: input.entryId, listenerStarted: input.listenerStarted) },
        "following.addedElsewhere": method { (input: AddedElsewhere) in try await core().addedElsewhere(input.entryId, itemId: input.itemId) },
        "following.addEpisodeLink": method { (input: Link) in try await core().addEpisodeLink(input.url) },

        "following.search": method { (input: Query) in try await core().search(input.query) },
        "following.catalog": method { (input: Catalog) in try await core().catalog(input) },

        "following.lists.create": method { (input: ListName) in try await core().createList(input) },
        "following.lists.rename": method { (input: ListName) in try await core().renameList(input) },
        "following.lists.delete": method { (input: ListID) in try await core().deleteList(input.listId) },
        "following.lists.member": method { (input: Membership) in try await core().setMember(input) },

        "following.hearLess.choices": method { (input: HearLess) in try await core().hearLessChoices(input) },
        "following.hearLess.toggleWord": method { (input: HearLessToggle) in try await core().toggleWord(input) },
        "following.rules": method { (_: Nothing) in try await core().rules() },
        "following.rules.showAgain": method { (input: FeedKey) in try await core().showAgain(input.feedKey) },
        "following.rules.bringBack": method { (input: Mark) in try await core().bringBack(input) },
        "following.rules.setOn": method { (input: RuleOn) in try await core().setRule(input.ruleId, on: input.on) },
        "following.rules.delete": method { (input: RuleOn) in try await core().deleteRule(input.ruleId) },

        "following.opml.preview": method { (input: Path) in try await core().opmlPreview(input.path) },
        "following.opml.finish": method { (input: OPMLFinish) in try await core().opmlFinish(input) },
        "following.opml.export": method { (input: Path) in try await core().opmlExport(to: input.path) },

        "following.papers.follow": method { (input: Link) in try await core().followPapers(input.url) },
        "following.papers.refresh": method { (input: Refresh) in try await core().refreshPapers(pulled: input.force) },
        "following.papers.show": method { (input: SourceID) in try await core().paperList(input.sourceId) },
        "following.papers.setQuiet": method { (input: Quiet) in try await core().setPaperQuiet(input.sourceId, input.quiet) },
        "following.hasItem": method { (input: ItemID) in try await core().hasItem(input.itemId) },
        "following.transcript.fetch": method { (input: FollowingWire.Transcript) in
            Attached(attached: try await attachTranscript(itemId: input.itemId, links: input.links))
        },
        "following.papers.unfollow": method { (input: SourceID) in try await core().unfollowPapers(input.sourceId) },
        "following.papers.restore": method { (input: SourceID) in try await core().restorePapers(input.sourceId) },
        "following.papers.add": method { (input: PaperID) in try await core().addPaper(input) },
    ]

    // MARK: - Inputs

    struct SourceID: Codable { let sourceId: String }
    struct ItemID: Decodable { let itemId: String }
    struct EntryID: Codable { let entryId: String }
    struct AddedElsewhere: Decodable { let entryId: String; let itemId: String }
    struct ListID: Decodable { let listId: String }
    struct Link: Decodable { let url: String }
    struct Path: Decodable { let path: String }
    struct Query: Decodable { let query: String }
    struct Looked: Decodable { let sourceId: String; let opening: Bool }
    struct Quiet: Decodable { let sourceId: String; let quiet: Bool }
    struct AutoAdd: Decodable { let sourceId: String; let addEverything: Bool }
    struct Refresh: Decodable { let force: Bool; var firstScreenOnly: Bool = false }
    struct Add: Decodable { let entryId: String; let listenerStarted: Bool }
    struct Catalog: Decodable { let bundledPath: String; let refresh: Bool }
    struct ListName: Decodable { let listId: String?; let name: String; let sourceId: String? }
    struct Membership: Decodable { let listId: String; let sourceId: String; let isMember: Bool }
    struct HearLess: Decodable { let sourceId: String; let entryId: String? }
    struct HearLessToggle: Decodable { let sourceId: String; let word: String }
    struct FeedKey: Decodable { let feedKey: String }
    struct Mark: Codable { let feedKey: String; let entryKey: String; let entryId: String? }
    struct RuleOn: Decodable { let ruleId: String; var on: Bool = false }
    struct OPMLFinish: Decodable { let path: String; let followedURLs: [String] }
    struct PaperID: Decodable { let sourceId: String; let paperId: String }
    struct Unfollowed: Codable { let feedURL: String; let listIds: [String]; var message: String = "" }
    struct Dismissed: Codable { let entryId: String; let previous: String; var message: String = "" }

    // MARK: - One core per open Library

    private static let lock = NSLock()
    nonisolated(unsafe) private static var cached: (CoreContext, FollowingCore)?

    struct Attached: Encodable { let attached: Bool }

    /// Fetches an added episode's publisher transcript and saves it where `library.transcript` reads it. Importing calls
    /// this too. False when there is none to be had; the episode stays as it was.
    static func attachTranscript(itemId: String, links: [SourceTranscriptLink]) async throws -> Bool {
        try await core().attachTranscript(itemId: itemId, links: links, fetch: FollowingCore.fetch)
    }

    private static func core() throws -> FollowingCore {
        let context = try CoreContext.current()
        return lock.withLock {
            if let cached, cached.0 === context { return cached.1 }
            let made = FollowingCore(context: context)
            cached = (context, made)
            return made
        }
    }
}

/// The wire shapes Kotlin reads; the field names match `core/contracts/Following.kt`.
enum FollowingWire {
    struct Source: Encodable {
        let id: String, title: String, feedURL: String, artworkURL: String?, quiet: Bool, newCount: Int
        let newestTitle: String?, newestAt: Date?, pickCount: Int, playEpisodeId: String?, playItemId: String?
        let inLibrary: Bool, isPodcast: Bool, isPaperList: Bool, detail: String?, listIds: [String]
    }
    struct List: Encodable { let id: String, name: String, sourceIds: [String] }
    struct State: Encodable { let sources: [Source]; let lists: [List] }
    struct Episode: Encodable {
        let id: String, sourceId: String, title: String, url: String?, audioURL: String?, artworkURL: String?, summary: String?
        let publishedAt: Date?, durationMs: Int?, isNew: Bool, itemId: String?, isPick: Bool, skippedWord: String?, isSetAside: Bool
    }
    struct Show: Encodable {
        let source: Source, followedAt: Date, autoAdd: Bool, hearLessSummary: String, upNextId: String?, episodes: [Episode]
    }
    struct Choice: Encodable { let title: String; let url: String }
    struct Followed: Encodable { let sourceId: String?; let title: String?; let alreadyFollowed: Bool; let choices: [Choice]; var invite: String? = nil }
    struct Refreshed: Encodable { let added: Int; let needsPage: [NeedsPage]; var transcripts: [Transcript] = [] }
    /// An added episode whose publisher transcript is still to be fetched (`following.transcript.fetch`).
    struct Transcript: Codable { let itemId: String; let links: [SourceTranscriptLink] }
    struct NeedsPage: Encodable { let entryId: String; let url: String }
    struct Added: Encodable { let itemId: String?; let needsPage: String?; var transcript: Transcript? = nil }
}

/// Holds what must be one per Library: the coordinator, the engine that imports, and the small side files.
actor FollowingCore {
    private let context: CoreContext
    private let store: SQLiteSessionStore
    private let notForMe: NotForMeStore
    private let marks = NotForMeSnapshotBox()
    private let coordinator: FollowedSourceCoordinator
    private let lists: FollowListsStore
    private let search_: PodcastNameSearch
    private var engine: SessionEngine?
    private var catalogStore: SourceCatalogStore?
    private var looked: FollowingLookedMarkers
    /// While a show's screen is open, what counted as new when it was opened.
    private var openedWith: [String: Date] = [:]
    private var unfollowedPapers: [String: PaperSourceRecord] = [:]
    /// What Undo puts back, by feed address: an unfollowed show as it was, its episodes and when it was last looked at.
    private var unfollowedShows: [String: (subscription: FeedSubscription, entries: [FeedEntry], lookedAt: Date?)] = [:]

    private var lookedURL: URL { context.files.appendingPathComponent(FollowingLookedMarkers.fileName) }

    init(context: CoreContext) {
        self.context = context
        self.store = context.store
        let box = marks
        notForMe = NotForMeStore(fileURL: context.files.appendingPathComponent(NotForMeStore.fileName), box: box)
        coordinator = FollowedSourceCoordinator(
            repository: context.store,
            artworkFile: context.files.appendingPathComponent(FollowingArtworkCache.fileName),
            itemArtworkFile: context.files.appendingPathComponent(ItemArtworkStore.fileName),
            setAside: FollowingRuleInputs.setAside(store: context.store), signals: nil, suppressedEntry: box.suppressedEntry)
        lists = FollowListsStore(store: context.store)
        search_ = PodcastNameSearch(
            resolver: ITunesSearchSourceResolver(fetch: FollowingCore.fetch),
            episodes: ITunesEpisodeSearch(fetch: FollowingCore.fetch))
        let url = context.files.appendingPathComponent(FollowingLookedMarkers.fileName)
        looked = FollowingLookedMarkers.afterFirstLoad(
            inMemory: FollowingLookedMarkers(), saved: FollowingLookedMarkers.loadIfPresent(from: url),
            followed: (try? context.store.loadFeedSubscriptions().map(\.id)) ?? [])
        try? looked.save(to: url)
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 30
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }()

    static let fetch: SourceHTTPFetch = { url, maximumBytes in
        let (data, response) = try await session.data(for: URLRequest(url: url))
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard data.count <= maximumBytes else { throw URLError(.dataLengthExceedsMaximum) }
        return (http.statusCode, data)
    }

    // MARK: - Reading

    private func libraryEpisodes(_ entries: [FeedEntry]) throws -> [String: FollowingLibraryEpisode] {
        guard entries.contains(where: { $0.state == .imported }) else { return [:] }
        return FollowingLibraryEpisodes.resolve(
            entries: entries, items: try store.listItemSummaries(), sessions: try store.loadSessions())
    }

    private struct Snapshot {
        var subscriptions: [FeedSubscription]
        var entries: [FeedEntry]
        var library: [String: FollowingLibraryEpisode]
        var lists: [FollowList]
        var rules: ListeningRuleEvaluation
    }

    private func snapshot() async throws -> Snapshot {
        await notForMe.load()
        let subscriptions = try store.loadFeedSubscriptions()
        let entries = try store.loadFeedEntries(subscriptionId: nil)
        let library = try libraryEpisodes(entries)
        let inputs = FollowingRuleInputs.load(from: store)
        let rules = FollowingRuleEvaluation.evaluate(
            subscriptions: subscriptions, entries: entries, inputs: inputs, libraryEpisodes: library)
        return Snapshot(subscriptions: subscriptions, entries: entries, library: library, lists: inputs.lists, rules: rules)
    }

    private func listIds(_ subscription: FeedSubscription, in lists: [FollowList]) -> [String] {
        let member = FollowListEditing.member(for: subscription)
        return lists.filter { $0.contains(feedKey: member.feedKey, podcastGUID: member.podcastGUID) }.map(\.id)
    }

    private func wire(_ row: FollowingShowRow, _ subscription: FeedSubscription, _ art: FollowingArtworkCache,
                      _ lists: [FollowList]) -> FollowingWire.Source {
        .init(id: row.id, title: row.title, feedURL: subscription.source.canonicalURL,
              artworkURL: art.artworkURL(for: subscription.id)?.absoluteString, quiet: row.isQuiet, newCount: row.newCount,
              newestTitle: row.newestEpisodeTitle, newestAt: row.newestEpisodeDate, pickCount: row.pickCount,
              playEpisodeId: row.playEntryID, playItemId: row.playItemID, inLibrary: row.isNewestInLibrary,
              isPodcast: subscription.source.kind == .podcastFeed, isPaperList: false, detail: nil,
              listIds: listIds(subscription, in: lists))
    }

    private func wire(_ record: PaperSourceRecord) -> FollowingWire.Source {
        let row = PaperSourceRow(record: record)
        return .init(id: record.id, title: record.title, feedURL: record.link, artworkURL: nil, quiet: record.isQuiet,
                     newCount: record.isQuiet ? 0 : record.newCount, newestTitle: record.entries.first?.title,
                     newestAt: record.newestJoinedAt, pickCount: 0, playEpisodeId: nil, playItemId: nil, inLibrary: false,
                     isPodcast: false, isPaperList: true, detail: row.detail, listIds: [])
    }

    func state() async throws -> FollowingWire.State {
        let snapshot = try await snapshot()
        let art = await coordinator.followingArtwork()
        let built = FollowingShowRows.build(
            subscriptions: snapshot.subscriptions, entries: snapshot.entries, lookedAt: looked.lookedAt,
            libraryEpisodes: snapshot.library, rules: snapshot.rules)
        let byId = Dictionary(snapshot.subscriptions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var sources = (built.rows + built.quiet).compactMap { row in
            byId[row.id].map { wire(row, $0, art, snapshot.lists) }
        }
        sources += try store.loadPaperSources().map { wire($0) }
        // Newest first across shows and reading lists; Quiet ones last. The rows arrive sorted, so ties keep their order.
        sources = sources.enumerated().sorted { a, b in
            if a.element.quiet != b.element.quiet { return !a.element.quiet }
            let (x, y) = (a.element.newestAt ?? .distantPast, b.element.newestAt ?? .distantPast)
            return x != y ? x > y : a.offset < b.offset
        }.map(\.element)
        return .init(sources: sources, lists: FollowListName.chipOrder(snapshot.lists).map { list in
            .init(id: list.id, name: list.name, sourceIds: sources.filter { $0.listIds.contains(list.id) }.map(\.id))
        })
    }

    private func subscription(_ id: String) throws -> FeedSubscription {
        guard let found = try store.loadFeedSubscriptions().first(where: { $0.id == id }) else {
            throw CoreFailure("not_followed", "You don’t follow this show any more.")
        }
        return found
    }

    func show(_ id: String) async throws -> FollowingWire.Show {
        let snapshot = try await snapshot()
        let subscription = try subscription(id)
        let lookedAt = openedWith[id] ?? looked.lookedAt[id]
        let art = await coordinator.followingArtwork()
        let row = FollowingShowRows.build(
            subscriptions: [subscription], entries: snapshot.entries, lookedAt: looked.lookedAt,
            libraryEpisodes: snapshot.library, rules: snapshot.rules)
        let episodes = FollowingShowRows.episodes(of: subscription, in: snapshot.entries, lookedAt: lookedAt, rules: snapshot.rules)
        let available = episodes.filter { !$0.isSetAside }.map(\.entry)
        let member = FollowListEditing.member(for: subscription)
        let rules = try store.loadListeningRules()
        return .init(
            source: wire((row.rows + row.quiet)[0], subscription, art, snapshot.lists),
            followedAt: subscription.createdAt,
            autoAdd: subscription.newItemPolicy == .addEveryNewItem,
            hearLessSummary: HearLessWords.showRowFootnote(
                isQuiet: subscription.state == .muted,
                skippedWords: HearLessRules.skippedWords(for: member, rules: rules).keys.sorted()),
            upNextId: FollowingUpNext.pick(entries: available, libraryEpisodes: snapshot.library)?.id,
            episodes: episodes.map { episode in
                let entry = episode.entry
                return .init(
                    id: entry.id, sourceId: id, title: entry.title, url: entry.canonicalURL, audioURL: entry.audioURL,
                    artworkURL: art.artworkURL(for: id)?.absoluteString, summary: FollowingUpNext.descriptionText(of: entry),
                    publishedAt: entry.publishedAt, durationMs: entry.audioDurationMs, isNew: episode.isNew,
                    itemId: snapshot.library[entry.id]?.itemID, isPick: episode.isPick, skippedWord: episode.skippedWord,
                    isSetAside: episode.isSetAside)
            })
    }

    /// The iPhone marks a show looked at when its screen appears and again when it goes, and the open screen keeps
    /// showing what was new before.
    func looked(_ id: String, opening: Bool) throws -> Nothing {
        if opening {
            if openedWith[id] == nil { openedWith[id] = looked.lookedAt[id] ?? .distantPast }
        } else {
            openedWith[id] = nil
        }
        looked.markLooked(id)
        try looked.save(to: lookedURL)
        return Nothing()
    }

    // MARK: - Following and unfollowing

    private func result(_ subscription: FeedSubscription, already: Bool) -> FollowingWire.Followed {
        .init(sourceId: subscription.id, title: FollowingShowRows.displayTitle(of: subscription), alreadyFollowed: already, choices: [])
    }

    private func follow(_ candidate: SourceCandidateEvidence) async throws -> FollowingWire.Followed {
        if let existing = try store.loadFeedSubscriptions().first(where: { $0.source.id == candidate.source.id }) {
            return result(existing, already: true)
        }
        let subscription = try await coordinator.follow(candidate: candidate)
        // As on iPhone, a followed source is never hidden.
        let followed = NotForMeHideReconcile.followed(
            subscriptions: try store.loadFeedSubscriptions(), catalog: nil, recordedSourceIds: [:])
        _ = try await notForMe.removeHides(followedFeedKeys: followed.feedKeys, followedEntryIds: followed.entryIds)
        return result(subscription, already: false)
    }

    private func listenerFacing<T>(_ work: () async throws -> T) async throws -> T {
        do { return try await work() } catch let error as FollowedSourceError {
            throw CoreFailure("follow_failed", error.errorDescription ?? "The source did not return a supported feed.")
        } catch is URLError {
            throw CoreFailure("network", "Couldn't reach that link. Check your connection and try again.")
        }
    }

    func follow(link: String) async throws -> FollowingWire.Followed {
        // A book club invite opens Join. It is never fetched as a feed or list: nothing is sent before Join.
        switch ClubIncomingLink.parse(pasted: link) {
        case .notAClubLink: break
        case .incompleteOrDamaged: throw CoreFailure("follow_failed", ClubWords.damagedLink)
        case .invite(let invite):
            return .init(sourceId: nil, title: nil, alreadyFollowed: false, choices: [], invite: invite.url().absoluteString)
        }
        guard case .follow(let address) = FollowPasteDecision.decide(clipboard: link) else {
            throw CoreFailure("follow_failed", FollowedSourceError.invalidURL.errorDescription ?? "Enter a valid feed URL.")
        }
        return try await listenerFacing {
            let candidates = try await coordinator.discover(urlString: address)
            guard let first = candidates.first else { throw FollowedSourceError.noFeedCandidates }
            if candidates.count != 1 || first.needsConfirmation {
                return .init(sourceId: nil, title: nil, alreadyFollowed: false,
                             choices: candidates.map { .init(title: $0.displayName, url: $0.source.canonicalURL) })
            }
            return try await follow(first)
        }
    }

    func followFeed(_ url: String) async throws -> FollowingWire.Followed {
        try await listenerFacing {
            guard let candidate = try await coordinator.discover(urlString: url).first else { throw FollowedSourceError.noFeedCandidates }
            return try await follow(candidate)
        }
    }

    func unfollow(_ id: String) async throws -> FeedHandlers.Unfollowed {
        let subscription = try subscription(id)
        unfollowedShows[subscription.source.canonicalURL] =
            (subscription, try store.loadFeedEntries(subscriptionId: id), looked.lookedAt[id])
        try await coordinator.unfollow(subscriptionId: id)
        let member = FollowListEditing.member(for: subscription)
        let left = try await lists.removeFromAllLists(feedKey: member.feedKey, podcastGUID: member.podcastGUID).leftIDs
        looked.remove(id)
        try looked.save(to: lookedURL)
        var message = FollowingRowActions.unfollowedMessage(showTitle: FollowingShowRows.displayTitle(of: subscription))
        if !left.isEmpty { message += left.count == 1 ? " It also left your collection." : " It also left your collections." }
        return .init(feedURL: subscription.source.canonicalURL, listIds: left, message: message)
    }

    func restore(_ undo: FeedHandlers.Unfollowed) async throws -> FollowingWire.Followed {
        // Undo of "No more X" unhides the show even when following it again fails, offline say.
        try await notForMe.showAgain(feedURL: undo.feedURL)
        let followed = try await putBack(undo.feedURL)
        if let id = followed.sourceId, !undo.listIds.isEmpty {
            _ = try await lists.restore(member: FollowListEditing.member(for: try subscription(id)), toLists: undo.listIds)
        }
        return followed
    }

    /// The show as it was, without asking its feed. Following it afresh is only for one this process no longer holds,
    /// or one followed again since.
    private func putBack(_ url: String) async throws -> FollowingWire.Followed {
        guard let held = unfollowedShows.removeValue(forKey: url),
              try !store.loadFeedSubscriptions().contains(where: { $0.source.id == held.subscription.source.id })
        else { return try await followFeed(url) }
        try store.saveFeedSubscription(held.subscription)
        for entry in held.entries { try store.saveFeedEntry(entry) }
        if let date = held.lookedAt {
            looked.markLooked(held.subscription.id, at: date)
            try looked.save(to: lookedURL)
        }
        return result(held.subscription, already: false)
    }

    /// "No more X": unfollowed, and hidden from the catalog until Show again.
    func noMore(_ id: String) async throws -> FeedHandlers.Unfollowed {
        let subscription = try subscription(id)
        let title = FollowingShowRows.displayTitle(of: subscription)
        try await notForMe.hideSource(catalogEntryId: nil, feedURL: subscription.source.canonicalURL, title: title,
                                      artworkURL: await coordinator.followingArtwork().artworkURL(for: subscription.id)?.absoluteString)
        var undo = try await unfollow(id)
        undo.message = HearLessWords.noMoreBanner(show: title)
        return undo
    }

    func setQuiet(_ id: String, _ quiet: Bool) async throws -> Banner {
        let title = FollowingShowRows.displayTitle(of: try subscription(id))
        try await coordinator.setMuted(subscriptionId: id, muted: quiet)
        return Banner(message: quiet ? HearLessWords.quietBanner(show: title) : HearLessWords.unquietBanner(show: title))
    }

    func setAutoAdd(_ id: String, _ everything: Bool) async throws -> Nothing {
        try await coordinator.setNewItemPolicy(subscriptionId: id, policy: everything ? .addEveryNewItem : .letMePick)
        return Nothing()
    }

    private func entry(_ id: String) throws -> FeedEntry {
        guard let found = try store.loadFeedEntries(subscriptionId: nil).first(where: { $0.id == id }) else {
            throw CoreFailure("no_entry", "This episode is no longer in the feed.")
        }
        return found
    }

    // MARK: - Not this episode

    func dismiss(_ entryId: String) async throws -> FeedHandlers.Dismissed {
        let entry = try entry(entryId)
        let subscription = try subscription(entry.subscriptionId)
        let previous = try await coordinator.dismissEntry(id: entryId) ?? entry.state
        try await notForMe.markItem(entry, of: subscription)
        return .init(entryId: entryId, previous: previous.rawValue, message: HearLessWords.notThisEpisodeBanner(title: entry.title))
    }

    func undoDismiss(_ undo: FeedHandlers.Dismissed) async throws -> Nothing {
        let entry = try entry(undo.entryId)
        try await notForMe.unmarkItem(entry, of: try subscription(entry.subscriptionId))
        try await coordinator.undoDismissEntry(id: undo.entryId, restoring: FeedEntryState(rawValue: undo.previous) ?? .unseen)
        return Nothing()
    }

    // MARK: - Refresh and import

    func refresh(force: Bool, firstScreenOnly: Bool) async throws -> FollowingWire.Refreshed {
        // The Not for me marks are read before any entry is saved, so a refresh can't revive one.
        await notForMe.load()
        let auto = await coordinator.refreshStale(force: force, scope: firstScreenOnly ? .firstScreen : .allFeeds)
        var added = 0
        var needsPage: [FollowingWire.NeedsPage] = []
        var transcripts: [FollowingWire.Transcript] = []
        for entry in auto {
            // One feed that can't be imported never stops the rest; it stays listed for the listener to add.
            guard let result = try? await add(entryId: entry.id, listenerStarted: false) else { continue }
            if result.itemId != nil { added += 1 }
            if let transcript = result.transcript { transcripts.append(transcript) }
            if let url = result.needsPage { needsPage.append(.init(entryId: entry.id, url: url)) }
        }
        return .init(added: added, needsPage: needsPage, transcripts: transcripts)
    }

    private func importer() throws -> SessionEngine {
        if let engine { return engine }
        let made = SessionEngine(
            profile: RuntimeCapabilityProfile(
                id: "android-following", displayName: "Android",
                capabilities: ["sync": ["canonical_persistence", "browser_session_handoff", "receive_prepared_packages"]]),
            repository: store, linkResolver: PublicPodcastLinkResolver())
        engine = made
        return made
    }

    /// Android's importer read the post's page. The entry is marked only once that item is really in the Library.
    func addedElsewhere(_ entryId: String, itemId: String) async throws -> Nothing {
        guard (try? store.loadItem(id: itemId)) != nil else {
            throw CoreFailure("not_saved", "This couldn't be added to your Library.")
        }
        try await coordinator.setEntryState(id: entryId, state: .imported)
        return Nothing()
    }

    /// The iPhone's `importFollowedSourceEntry`: an episode goes through the link path and takes the feed's own title and
    /// show; a post uses the text the feed carried. A post the feed gave no text for needs its page read, which Android's
    /// importer does, and only when the listener asked.
    func add(entryId: String, listenerStarted: Bool) async throws -> FollowingWire.Added {
        var entry = try entry(entryId)
        let subscription = try subscription(entry.subscriptionId)
        if entry.state == .imported, let item = try libraryEpisodes([entry])[entry.id] {
            return .init(itemId: item.itemID, needsPage: nil)
        }
        entry = await coordinator.publisherAudioEntry(for: entry, trigger: listenerStarted ? .listenerAction : .background)
        return try await listenerFacing {
            let route = try await coordinator.importRoute(for: entry, subscriptionKind: subscription.source.kind)
            let itemId: String
            var transcript: FollowingWire.Transcript?
            switch route {
            case .episode(let audioURL, let declaredAudio):
                (itemId, transcript) = try await importEpisode(
                    audioURL: audioURL, declaredAudio: declaredAudio, entry: entry, subscription: subscription, listenerAdded: listenerStarted)
            case .article:
                // The iPhone's `FollowedArticleImport`: feed text stands in for the page only for a post with publisher
                // audio, or a Substack post the listener didn't add. A feed's text is often only a preview.
                let heldToFeed = !listenerStarted && entry.publisherPlatform == "substack" && (entry.audioURL ?? "").isEmpty
                guard let handoff = PublisherAudioDetector.articleHandoff(for: entry)
                        ?? (heldToFeed ? PublisherAudioDetector.feedBodyHandoff(for: entry) : nil) else {
                    return .init(itemId: nil, needsPage: listenerStarted ? entry.canonicalURL : nil)
                }
                itemId = try importer().importBrowserTextInBackground(handoff, listenerAdded: listenerStarted).id
                if let audio = PublisherAudioDetector.publisherAudio(for: entry, itemId: itemId) {
                    _ = try store.savePublisherAudioIfItemExists(audio)
                }
            }
            try await coordinator.setEntryState(id: entry.id, state: .imported)
            return .init(itemId: itemId, needsPage: nil, transcript: transcript)
        }
    }

    private func resolve(_ url: String, declaredAudio: Bool, id: String) async throws -> (LinkResolutionRequest, LinkResolutionResult) {
        let request = LinkResolutionRequest(
            id: id, inputURL: url, sourceSurface: "followed_source", createdAt: Date(), declaredAudio: declaredAudio)
        let result = try await PublicPodcastLinkResolver().resolveAsync(request)
        guard result.status == .playable else {
            let provider = result.originalLink.provider ?? result.candidates.first?.sourceLink.provider
            throw CoreFailure("not_playable", SourceLinkFailureMessage.text(
                status: result.status.rawValue, reason: result.failureReason, provider: provider))
        }
        return (request, result)
    }

    private func importEpisode(audioURL: String, declaredAudio: Bool, entry: FeedEntry, subscription: FeedSubscription,
                               listenerAdded: Bool) async throws -> (String, FollowingWire.Transcript?) {
        let (request, result) = try await resolve(audioURL, declaredAudio: declaredAudio, id: "quick-add-\(entry.id)")
        let engine = try importer()
        guard var item = try engine.importResolvedSourceLinkInBackground(
            request, result: FeedEntryEpisodeIdentity.attach(entry, showTitle: subscription.source.title, to: result),
            sourceIdentity: "\(entry.subscriptionId):\(entry.id)", listenerAdded: listenerAdded)
        else { throw CoreFailure("not_playable", "The shared podcast did not expose playable audio.") }
        let title = entry.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty { item.title = title }
        item.sourceTitle = subscription.source.title ?? item.sourceTitle
        item.sourceURL = subscription.source.canonicalURL
        item.externalReference = entry.canonicalURL
        item.author = entry.author ?? item.author
        entry.fillEpisodeIdentity(of: &item, showTitle: subscription.source.title, liftsFeedBlock: listenerAdded)
        try store.saveItem(item)
        if item.media?.url == result.selectedCandidate?.audioURL, try store.listeningMapId(itemId: item.id) == nil,
           let chapters = entry.descriptionChapters ?? entry.summary.flatMap(TimestampedDescriptionChapterParser.parse) {
            _ = try? engine.attachPublisherChapters(itemId: item.id, collection: chapters)
        }
        return (item.id, pendingTranscript(item, result))
    }

    private func pendingTranscript(_ item: Item, _ result: LinkResolutionResult) -> FollowingWire.Transcript? {
        let links = result.selectedCandidate?.transcriptLinks ?? result.candidates.flatMap(\.transcriptLinks)
        return item.transcriptId != nil || links.isEmpty ? nil : .init(itemId: item.id, links: links)
    }

    /// The iPhone's `scheduleSourceTranscriptImportIfAvailable`: the publisher's files in the order it prefers them, and
    /// the first that holds words is saved. A feed names these addresses, so only the web is read, never a file.
    func attachTranscript(itemId: String, links: [SourceTranscriptLink], fetch: SourceHTTPFetch) async throws -> Bool {
        for link in SourceTranscriptParsing.prioritizedTranscriptLinks(links) {
            guard let item = try? store.loadItem(id: itemId), item.transcriptId == nil else { return false }
            guard let url = URL(string: link.url), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
                  let (status, data) = try? await fetch(url, 20_000_000), (200..<300).contains(status),
                  let timeline = try? SourceTranscriptParsing.transcriptTimeline(
                    from: data, link: link, itemId: itemId, durationMs: item.media?.durationMs),
                  !timeline.segments.isEmpty
            else { continue }
            _ = try importer().attachTranscriptTimeline(itemId: itemId, timeline: timeline)
            return true
        }
        return false
    }

    /// An episode found by search: its Apple Podcasts page, resolved to the feed's own audio.
    func addEpisodeLink(_ url: String) async throws -> FollowingWire.Added {
        try await listenerFacing {
            let (request, result) = try await resolve(url, declaredAudio: false, id: "search-\(UUID().uuidString.lowercased())")
            guard let item = try importer().importResolvedSourceLinkInBackground(request, result: result) else {
                throw CoreFailure("not_playable", "The shared podcast did not expose playable audio.")
            }
            return .init(itemId: item.id, needsPage: nil, transcript: pendingTranscript(item, result))
        }
    }

    // MARK: - Search and the starter catalog

    struct Found: Encodable {
        struct Show: Encodable { let title: String, feedURL: String?, author: String?, artworkURL: String?, reason: String }
        struct Episode: Encodable { let title: String, show: String?, url: String, artworkURL: String?, publishedAt: Date?, durationMs: Int? }
        let shows: [Show], episodes: [Episode], showsFirst: Bool
    }

    func search(_ query: String) async throws -> Found {
        // A club invite's link holds the club's key: it is never sent to a search.
        if ClubIncomingLink.parse(pasted: query) != .notAClubLink { return Found(shows: [], episodes: [], showsFirst: true) }
        switch await search_.search(query) {
        case nil: return Found(shows: [], episodes: [], showsFirst: true)
        case .failed(let message): throw CoreFailure("search_failed", message)
        case .results(let results):
            return Found(
                shows: results.shows.map {
                    .init(title: $0.title, feedURL: $0.feed?.url, author: $0.author, artworkURL: $0.artworkURL, reason: $0.reason)
                },
                episodes: results.episodes.map {
                    .init(title: $0.title, show: $0.showName, url: $0.link, artworkURL: $0.artworkURL, publishedAt: $0.releaseDate,
                          durationMs: $0.durationMs)
                },
                showsFirst: results.showsFirst)
        }
    }

    struct CatalogReply: Encodable {
        struct Subject: Encodable { let id: String, title: String }
        struct Entry: Encodable {
            let id: String, title: String, author: String?, feedURL: String, artworkURL: String?, summary: String?
            let subjects: [String], followed: Bool
        }
        struct Pack: Encodable { let id: String, title: String, summary: String, entryIds: [String] }
        let subjects: [Subject], entries: [Entry], packs: [Pack]
    }

    func catalog(_ input: FeedHandlers.Catalog) async throws -> CatalogReply {
        let store_: SourceCatalogStore
        if let catalogStore { store_ = catalogStore } else {
            store_ = SourceCatalogStore(
                bundledCatalogURL: URL(fileURLWithPath: input.bundledPath),
                cacheDirectory: context.cache.appendingPathComponent("catalog"), fetch: FollowingCore.fetch)
            catalogStore = store_
        }
        if input.refresh { _ = await store_.refresh() }
        let catalog = try await store_.current()
        await notForMe.load()
        let hidden = Set(await notForMe.hiddenSources().map(\.feedKey))
        let followed = Set(try store.loadFeedSubscriptions().compactMap { FeedURLKey.make($0.source.canonicalURL) })
        let entries = catalog.entries.filter { entry in
            entry.isOfferedAsStarter && !(FeedURLKey.make(entry.feedURL).map(hidden.contains) ?? false)
        }
        return CatalogReply(
            subjects: catalog.subjects.map { .init(id: $0.id, title: $0.title) },
            entries: entries.map { entry in
                .init(id: entry.id, title: entry.title, author: entry.author, feedURL: entry.feedURL, artworkURL: entry.artworkURL,
                      summary: entry.summary, subjects: entry.subjects,
                      followed: FeedURLKey.make(entry.feedURL).map(followed.contains) ?? false)
            },
            packs: (catalog.packs ?? []).map { .init(id: $0.id, title: $0.title, summary: $0.summary, entryIds: $0.entryIds) })
    }

    // MARK: - Collections

    struct ListChange: Encodable { let listId: String?; let problem: String? }

    func createList(_ input: FeedHandlers.ListName) async throws -> ListChange {
        let member = try input.sourceId.map { FollowListEditing.member(for: try subscription($0)) }
        let change = try await lists.create(name: input.name, adding: member)
        return ListChange(listId: change.changedListID, problem: change.problem?.message)
    }

    func renameList(_ input: FeedHandlers.ListName) async throws -> ListChange {
        guard let id = input.listId else { return ListChange(listId: nil, problem: nil) }
        let change = try await lists.rename(id: id, to: input.name)
        return ListChange(listId: change.changedListID, problem: change.problem?.message)
    }

    func deleteList(_ id: String) async throws -> Nothing {
        _ = try await lists.delete(id: id)
        return Nothing()
    }

    func setMember(_ input: FeedHandlers.Membership) async throws -> Nothing {
        _ = try await lists.setMembership(
            of: FollowListEditing.member(for: try subscription(input.sourceId)), inList: input.listId, isMember: input.isMember)
        return Nothing()
    }

    // MARK: - Hear less

    struct Banner: Encodable { let message: String }
    struct Choices: Encodable {
        struct Word: Encodable { let word: String; let isSkipped: Bool }
        let showTitle: String, offersEpisode: Bool, words: [Word], isQuiet: Bool, noMoreMessage: String
    }

    private func choices(sourceId: String, entryId: String?) throws -> HearLessChoices {
        let subscription = try subscription(sourceId)
        let rules = try store.loadListeningRules()
        let lists = try store.loadFollowLists()
        if let entryId {
            return .forEpisode(title: try entry(entryId).title, subscription: subscription, rules: rules, suggestions: [], lists: lists)
        }
        return .forShow(subscription: subscription, entries: try store.loadFeedEntries(subscriptionId: sourceId),
                        rules: rules, suggestions: [], lists: lists)
    }

    func hearLessChoices(_ input: FeedHandlers.HearLess) throws -> Choices {
        let found = try choices(sourceId: input.sourceId, entryId: input.entryId)
        return Choices(
            showTitle: found.showTitle, offersEpisode: found.offersEpisode,
            words: found.words.map { .init(word: $0.word, isSkipped: $0.isSkipped) }, isQuiet: found.isQuiet,
            noMoreMessage: HearLessWords.noMoreConfirmMessage(collections: found.collections))
    }

    /// A word chip: skip this show's episodes about the word, or stop skipping them.
    func toggleWord(_ input: FeedHandlers.HearLessToggle) throws -> Banner {
        let subscription = try subscription(input.sourceId)
        let member = FollowListEditing.member(for: subscription)
        let show = FollowingShowRows.displayTitle(of: subscription)
        let rules = try store.loadListeningRules()
        if let id = HearLessRules.skippedWords(for: member, rules: rules)[input.word], var rule = rules.first(where: { $0.id == id }) {
            rule.isOn = false
            rule.updatedAt = Date()
            try store.saveListeningRule(rule)
            return Banner(message: HearLessWords.stoppedSkippingBanner(word: input.word))
        }
        if var rule = HearLessRules.offRule(word: input.word, member: member, rules: rules) {
            rule.isOn = true
            rule.updatedAt = Date()
            try store.saveListeningRule(rule)
        } else {
            guard ListeningRuleWords.hasRoom(forRulesAlreadyKept: rules.count) else {
                throw CoreFailure("rules_full", HearLessWords.failed)
            }
            try store.saveListeningRule(HearLessRules.rule(word: input.word, member: member))
        }
        return Banner(message: HearLessWords.skippingBanner(show: show, word: input.word))
    }

    struct Rules: Encodable {
        struct Show: Encodable { let id: String, title: String }
        struct Hidden: Encodable { let feedKey: String, title: String, hiddenAt: Date }
        struct Passed: Encodable { let feedKey: String, entryKey: String, entryId: String?, title: String }
        struct Rule: Encodable { let id: String, words: String, show: String?, isOn: Bool }
        let quiet: [Show], hidden: [Hidden], passed: [Passed], rules: [Rule]
    }

    func rules() async throws -> Rules {
        await notForMe.load()
        let subscriptions = try store.loadFeedSubscriptions()
        let passed = await notForMe.allMarkedItems().map {
            Rules.Passed(feedKey: $0.feedKey, entryKey: $0.entryKey, entryId: nil, title: $0.title)
        }
        return Rules(
            quiet: subscriptions.filter { $0.state == .muted }.map { .init(id: $0.id, title: FollowingShowRows.displayTitle(of: $0)) },
            hidden: await notForMe.hiddenSources().map { .init(feedKey: $0.feedKey, title: $0.title, hiddenAt: $0.hiddenAt) },
            passed: passed,
            rules: try store.loadListeningRules().filter { $0.action == .skip }.map { rule in
                var show: String?
                if case .show(let member) = rule.scope {
                    show = subscriptions.first { FollowListEditing.member(for: $0).feedKey == member.feedKey }
                        .map(FollowingShowRows.displayTitle(of:))
                }
                return .init(id: rule.id, words: rule.words.joined(separator: ", "), show: show, isOn: rule.isOn)
            })
    }

    func showAgain(_ feedKey: String) async throws -> Nothing {
        try await notForMe.showAgain(feedKey: feedKey)
        return Nothing()
    }

    /// Bring back: the mark goes, and the dismissed entry waits again.
    func bringBack(_ mark: FeedHandlers.Mark) async throws -> Nothing {
        try await notForMe.unmarkItem(feedKey: mark.feedKey, entryKey: mark.entryKey)
        // Only that show's entry: GUIDs like "ep-12" repeat across feeds.
        let shows = Set(try store.loadFeedSubscriptions()
            .filter { FollowListEditing.member(for: $0).feedKey == mark.feedKey }.map(\.id))
        for var entry in try store.loadFeedEntries(subscriptionId: nil)
        where entry.state == .dismissed && shows.contains(entry.subscriptionId) {
            guard NotForMeStore.entryKeys(guid: entry.episodeGUID, canonicalURL: entry.canonicalURL, audioURL: entry.audioURL)
                .contains(mark.entryKey) else { continue }
            entry.state = .unseen
            try store.saveFeedEntry(entry)
        }
        return Nothing()
    }

    func setRule(_ id: String, on: Bool) throws -> Nothing {
        guard var rule = try store.loadListeningRule(id: id) else { return Nothing() }
        rule.isOn = on
        rule.updatedAt = Date()
        try store.saveListeningRule(rule)
        return Nothing()
    }

    func deleteRule(_ id: String) throws -> Nothing {
        try store.deleteListeningRule(id: id)
        return Nothing()
    }

    // MARK: - OPML

    struct OPMLPreview: Encodable {
        struct Show: Encodable { let title: String; let url: String }
        let toFollow: [Show], alreadyFollowed: Int, unusable: Int, listNames: [String]
    }

    private func preview(_ path: String) throws -> OPMLImportPreview {
        do {
            let document = try OPMLParser.parse(Data(contentsOf: URL(fileURLWithPath: path)))
            return OPMLImportPlanner.preview(document, existing: try store.loadFeedSubscriptions(), existingLists: try store.loadFollowLists())
        } catch let error as OPMLError {
            throw CoreFailure("opml", Self.opmlMessage(error))
        }
    }

    /// The iPhone's `OPMLImportModel.message(for:)`, for a file.
    private static func opmlMessage(_ error: OPMLError) -> String {
        switch error {
        case .tooLarge: "This file is larger than 4 MB, which is more than a subscription list needs. Nothing was imported."
        case .tooManyOutlines: "This file lists more than 5,000 entries. Nothing was imported."
        case .tooDeep: "This file's folders are nested too deeply to read. Nothing was imported."
        case .notOPML: "This isn't an OPML file. In your other app, export your subscriptions as OPML, then choose that file."
        case .malformed: "This OPML file is damaged or cut off, so nothing was imported. Try exporting it again."
        }
    }

    func opmlPreview(_ path: String) throws -> OPMLPreview {
        let found = try preview(path)
        return OPMLPreview(
            toFollow: found.toFollow.compactMap { candidate in candidate.feed.map { .init(title: candidate.title, url: $0.url) } },
            alreadyFollowed: found.alreadyFollowed.count, unusable: found.unusableOutlineCount, listNames: found.lists.map(\.name))
    }

    /// After the ticked feeds are followed: the file's lists and skip rules (rules arrive switched off).
    func opmlFinish(_ input: FeedHandlers.OPMLFinish) throws -> Nothing {
        let found = try preview(input.path)
        var keys = Set(input.followedURLs.compactMap(FeedURLKey.make))
        keys.formUnion(found.alreadyFollowed.compactMap { FeedURLKey.make($0.feedURL) })
        let planned = OPMLListImporter.apply(
            found.lists, switchedOn: Set(found.lists.map(\.id)), followedFeedKeys: keys, existing: try store.loadFollowLists())
        for list in planned.lists { try store.saveFollowList(list) }
        for rule in OPMLRulesImporter.rules(found.rules, followedFeedKeys: keys, existing: try store.loadListeningRules()) {
            try store.saveListeningRule(rule)
        }
        return Nothing()
    }

    struct Exported: Encodable { let path: String; let exported: Int; let withheldPrivate: Int }

    func opmlExport(to path: String) throws -> Exported {
        let export = OPMLExporter.exportAllFollows(try store.loadFeedSubscriptions(), lists: try store.loadFollowLists())
        try export.data.write(to: URL(fileURLWithPath: path), options: .atomic)
        return Exported(path: path, exported: export.exportedCount, withheldPrivate: export.withheldPrivateCount)
    }

    // MARK: - Reading lists (Zotero and PubMed)

    private func papers() -> PaperSourceFollowing {
        PaperSourceFollowing(store: store, fetcher: PaperSourceFetcher(transport: { request in
            let (data, response) = try await FollowingCore.session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            guard data.count <= 50 * 1_024 * 1_024 else { throw URLError(.dataLengthExceedsMaximum) }
            return PaperFetchReply(
                status: http.statusCode, data: data,
                totalResults: http.value(forHTTPHeaderField: "Total-Results").flatMap { Int($0.trimmingCharacters(in: .whitespaces)) })
        }))
    }

    /// Nil `sourceId` means the link isn't a paper list, so the feed follow takes it.
    func followPapers(_ link: String) async throws -> FollowingWire.Followed {
        switch await papers().follow(pasted: link, apiKey: nil, zoteroConnected: false, now: Date()) {
        case .followed(let record): return .init(sourceId: record.id, title: record.title, alreadyFollowed: false, choices: [])
        case .alreadyFollowing(let record): return .init(sourceId: record.id, title: record.title, alreadyFollowed: true, choices: [])
        case .rejected(let message): throw CoreFailure("papers", message)
        case .notAPaperLink: return .init(sourceId: nil, title: nil, alreadyFollowed: false, choices: [])
        }
    }

    func refreshPapers(pulled: Bool) async throws -> Nothing {
        let following = papers()
        for record in PaperSourceFollowing.due(try store.loadPaperSources(), connectedUserID: nil, now: Date(), pulled: pulled) {
            _ = await following.refresh(record, apiKey: nil, now: Date())
        }
        return Nothing()
    }

    struct PaperList: Encodable {
        struct Paper: Encodable {
            let id: String, title: String, authors: String, citation: String, pageURL: String?, pdfURL: String?
            let itemId: String?, hasAbstract: Bool
        }
        let id: String, title: String, quiet: Bool, papers: [Paper]
    }

    private func record(_ id: String) throws -> PaperSourceRecord {
        guard let record = try store.loadPaperSources().first(where: { $0.id == id }) else {
            throw CoreFailure("not_followed", "You don’t follow this list any more.")
        }
        return record
    }

    func paperList(_ id: String) throws -> PaperList {
        let record = try record(id)
        let index = PaperLibraryIndex(items: try store.listItems())
        try papers().markOpened(id: id, now: Date())
        return PaperList(id: record.id, title: record.title, quiet: record.isQuiet, papers: record.entries.map { entry in
            .init(id: entry.id, title: entry.title, authors: entry.authorLine, citation: entry.citationLine,
                  pageURL: entry.pageURL?.absoluteString, pdfURL: entry.pdfURL?.absoluteString,
                  itemId: index.itemId(for: entry), hasAbstract: !(entry.abstract ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        })
    }

    func setPaperQuiet(_ id: String, _ quiet: Bool) throws -> Nothing {
        try papers().setQuiet(id: id, quiet)
        return Nothing()
    }

    func unfollowPapers(_ id: String) throws -> Banner {
        let record = try papers().unfollow(id: id)
        unfollowedPapers[id] = record
        return Banner(message: FollowingRowActions.unfollowedMessage(showTitle: record?.title))
    }

    func restorePapers(_ id: String) throws -> Nothing {
        if let record = unfollowedPapers.removeValue(forKey: id) { try papers().restore(record) }
        return Nothing()
    }

    func hasItem(_ id: String) -> Saved { Saved(saved: (try? store.loadItem(id: id)) != nil) }

    struct Saved: Encodable { let saved: Bool }

    /// The abstract as a Library item. A paper with a PDF is downloaded by Android's importer first; this is the fallback.
    func addPaper(_ input: FeedHandlers.PaperID) throws -> FollowingWire.Added {
        let record = try record(input.sourceId)
        guard let paper = record.entries.first(where: { $0.id == input.paperId }) else {
            throw CoreFailure("no_entry", "This paper is no longer in the list.")
        }
        if let existing = PaperLibraryIndex(items: try store.listItems()).itemId(for: paper) {
            return .init(itemId: existing, needsPage: nil)
        }
        guard let item = AbstractItemBuilder.item(for: paper, itemId: "item-\(UUID().uuidString.lowercased())", createdAt: Date()) else {
            return .init(itemId: nil, needsPage: paper.pageURL?.absoluteString)
        }
        try store.saveItem(item)
        return .init(itemId: item.id, needsPage: nil)
    }
}
