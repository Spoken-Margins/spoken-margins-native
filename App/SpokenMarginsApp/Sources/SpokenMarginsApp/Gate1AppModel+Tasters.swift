import Foundation
import SessionKit
import SessionKitFeeds
import SessionKitPersistence

/// Hearing something before following anything (#6005), kept out of `Gate1AppModel.swift`:
/// - a pack's taster: its article is added, one silent AI stop is attached through the same path as an AI's link-list
///   reply (`attachArrivalStops`), and the article opens at that stop once it plays;
/// - ▶ Listen on a show nobody follows: its newest episode is added through the unfollowed-episode import a friend's
///   episode recovery uses (`SharedEpisodeFeedEntry`), and nothing is followed.
/// Both seed the item page's Follow offer with the feed the app already knows, so "Keep up with this source?" can
/// name it without a discovery.
extension Gate1AppModel {
    static let tasterStopsBy = "Spoken Margins"
    static let tasterUnavailable = CatalogTasterFailure.article
    /// How long a playing taster may go without its stop in Skim's list before it is left to play from where it is.
    static let tasterStopCeiling: Duration = .seconds(8)
    /// How long a taster may wait to start at all, unless the Terms sheet is holding it.
    static let tasterStartCeiling: Duration = .seconds(45)

    /// Adds a taster's article to the Library (or finds it there) and attaches its one stop. Returns the item id; the
    /// caller starts it with `startTaster`, once its sheet has closed. A second tap adds no second item and no second
    /// stop set (the set's digest makes it one).
    /// Every failure reads as the row's one line for its kind (`CatalogTasterFailure`) and is recorded in diagnostics.
    func addTaster(_ listing: CatalogTasterListing) async throws -> String {
        do {
            if let episode = listing.taster.episode { return try await addPodcastTaster(listing, episode: episode) }
            return try await addArticleTaster(listing)
        } catch {
            guard let shown = CatalogTasterFailure.replacement(for: error, isEpisode: listing.isEpisode) else { throw error }
            diagnostics["lastTasterAdded"] = "\(listing.id):failed:\(type(of: error))"
            throw shown
        }
    }

    private func addArticleTaster(_ listing: CatalogTasterListing) async throws -> String {
        let taster = listing.taster
        let itemId: String
        // Text only: an episode's page can have the article's address.
        if let existing = libraryItems.first(where: { $0.mediaType == "text" && $0.addresses.isPage(taster.url) }) {
            itemId = existing.id
        } else {
            guard let added = try await importSourceLinkInBackground(SourceLinkHandoff(
                id: "catalog-taster-\(listing.pack.id)-\(UUID().uuidString)",
                inputURL: taster.url,
                sourceSurface: "catalog_taster",
                startSession: false
            )) else {
                throw SourceLinkNotPlayableError(Self.tasterUnavailable)
            }
            itemId = added
        }
        _ = await attachArrivalStops(StopLayerReply(
            by: Self.tasterStopsBy, madeBy: .ai,
            entries: [.init(url: taster.url, title: taster.title, stops: [.init(quote: taster.quote.precomposedStringWithCanonicalMapping, note: taster.note)])]
        ), onItem: itemId)
        if let source = listing.source {
            await seedFollowOffer(itemId: itemId, feedURL: source.feedURL, title: taster.source, kind: source.kind.identityKind ?? .articleFeed)
        }
        diagnostics["lastTasterAdded"] = "\(listing.pack.id):\(itemId)"
        return itemId
    }

    /// Starts a taster's item and, once it is playing and its stop is in Skim's list, lands on the stop the way a Skim
    /// press does, so the note shows on Now. The Terms come first on text, as for the Welcome (`startItem`); the
    /// landing waits for them. If the stop can't be placed (the passage changed on the page), the article plays from
    /// where it started and diagnostics `lastTasterLanding` says why.
    func startTaster(itemId: String, listing: CatalogTasterListing) {
        // No handle is kept (the model file doesn't grow): an earlier taster's wait ends by itself once another item
        // plays ("moved_on") or its ceiling passes.
        let note = listing.taster.note, packId = listing.id
        Task { [weak self] in
            // Waits on state, never on a clock alone; each look is labelled for the hang probe (#2255).
            var wait = TasterLandingWait(clock: ContinuousClock(), startCeiling: Self.tasterStartCeiling)
            while !Task.isCancelled {
                guard let self else { return }
                let done = self.hangTelemetry.labels.scoped("taster.landing") {
                    self.tasterLandingStep(&wait, itemId: itemId, note: note, packId: packId)
                }
                if done { return }
                try? await Task.sleep(for: .milliseconds(150))
            }
        }
        _ = startItem(id: itemId)
    }

    /// What the landing wait remembers between looks.
    struct TasterLandingWait {
        let clock: ContinuousClock
        var startDeadline: ContinuousClock.Instant
        var stopDeadline: ContinuousClock.Instant?
        init(clock: ContinuousClock, startCeiling: Duration) {
            self.clock = clock
            startDeadline = clock.now.advanced(by: startCeiling)
        }
    }

    /// One look of the landing wait: the item playing, then its stop in Skim's list. True when the wait is over. The
    /// ceilings only end a wait that will never be met.
    private func tasterLandingStep(_ wait: inout TasterLandingWait, itemId: String, note: String, packId: String) -> Bool {
        let now = wait.clock.now
        // Once it has played, the stop's ceiling holds in every state: a pause or another item never keeps the wait
        // alive, and a much later resume never jumps the listener (review on #6005).
        if let deadline = wait.stopDeadline, now >= deadline {
            diagnostics["lastTasterLanding"] = "no_stop:\(packId)" // plays from where it started
            return true
        }
        let playing = snapshot.itemId == itemId && snapshot.status == .playing
        if playing {
            if let stop = tasterStop(itemId: itemId, note: note) {
                goToSilentSkimStop(stop, itemId: itemId)
                diagnostics["lastTasterLanding"] = "landed:\(packId)"
                return true
            }
            if wait.stopDeadline == nil { wait.stopDeadline = now.advanced(by: Self.tasterStopCeiling) }
        } else if wait.stopDeadline != nil, snapshot.itemId != itemId, snapshot.status.isPlaybackActive {
            diagnostics["lastTasterLanding"] = "moved_on:\(packId)" // the listener started something else
            return true
        } else if pendingPlaybackAfterTerms != nil {
            wait.startDeadline = now.advanced(by: Self.tasterStartCeiling) // the Terms sheet holds the start
        } else if wait.stopDeadline == nil, now >= wait.startDeadline {
            diagnostics["lastTasterLanding"] = "not_started:\(packId)"
            return true
        }
        return false
    }

    /// The taster's silent stop in the playing item's Skim list: a stop-set Margin on this item, the one whose words are
    /// the taster's note when there are several (an AI's Find the good parts may have added its own).
    private func tasterStop(itemId: String, note: String) -> SkimStop? {
        guard let stops = skimStopList?.stops else { return nil }
        // An end mark (#6468) is never a taster: it is where the good part ends.
        let rows = sharedMarginRows.filter { $0.layer.itemId == itemId && $0.layer.isStopLayer && !$0.interjection.isEndStop }
        let wanted = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let preferred = rows.first { row in
            let margin = row.interjection
            // A stop record keeps the stop's note as its approved words (`StopLayerPlan.stopRecord`).
            return margin.approvedTranscript.trimmingCharacters(in: .whitespacesAndNewlines) == wanted
        }
        let ids = preferred.map { [$0.interjection.id] } ?? rows.map(\.interjection.id)
        return stops.first { $0.kind == .margin && !$0.isOwnWritten && ids.contains($0.id) }
    }

    /// ▶ Listen on a show the listener doesn't follow: adds the feed's newest episode and returns its item id, or nil
    /// when the feed has no episode to play. Nothing is followed and nothing starts; the drawer plays it once it has
    /// closed. The same episode Listened twice is one item (the episode identity search's play uses, #5449).
    func addNewestUnfollowedEpisode(feedURL: String, showTitle: String) async throws -> String? {
        guard let url = URL(string: feedURL.trimmingCharacters(in: .whitespacesAndNewlines)) else { throw URLError(.badURL) }
        let feed = try await SharedEpisodeFeedFetcher.fetch(url)
        guard let newest = UnfollowedListenChoice.newest(in: feed), let entry = SharedEpisodeFeedEntry.entry(for: newest) else {
            diagnostics["lastUnfollowedListen"] = "none"
            return nil
        }
        let title = showTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? feed.title : showTitle
        guard let itemId = try await addUnfollowedEpisode(
            entry, feedURL: url, showTitle: title, surface: "catalog_listen_unfollowed",
            artwork: .init(itemImageURL: newest.imageURL, showImageURL: feed.imageURL)) else {
            return nil
        }
        diagnostics["lastUnfollowedListen"] = "added:\(itemId)"
        return itemId
    }

    /// Adds one feed episode to the Library without following its show (#6005, #6491) and seeds the item page's Follow
    /// offer with the feed. Returns the item id, nil when the import found nothing to play. The same episode added twice
    /// is one item (the episode identity search's play uses, #5449). `artwork` is the episode's and the show's pictures from
    /// the feed the caller fetched, so the Library row draws them instead of the headphones (#6784).
    func addUnfollowedEpisode(_ entry: FeedEntry, feedURL url: URL, showTitle title: String, surface: String,
                              artwork: ItemArtworkStore.ImportedArt?) async throws -> String? {
        // A show the item names, never saved: no subscription is stored, so nothing is followed.
        let show = FeedSubscription(
            id: SharedEpisodeFeedEntry.subscriptionId,
            source: SourceIdentity(id: SharedEpisodeFeedEntry.subscriptionId, kind: .podcastFeed, canonicalURL: url.absoluteString,
                                   host: url.host()?.lowercased() ?? "", title: title)
        )
        let handoff = SourceLinkHandoff(
            id: "catalog-listen-\(UUID().uuidString)",
            inputURL: entry.audioURL ?? entry.canonicalURL,
            sourceSurface: surface,
            startSession: false
        )
        guard let itemId = try await importSourceLinkInBackground(
            handoff, feedEntry: entry, subscription: show, declaredAudio: entry.audioURL != nil,
            artwork: artwork) else { // the show isn't followed (#6025)
            return nil
        }
        let store = try requireStore()
        let identityChanged = try await StoreReader(store).read { try $0.completeEpisodeIdentity(itemId: itemId, entry: entry, showTitle: title) }
        if identityChanged { try await reloadLibraryRowsOffMain(store: store) }
        await seedFollowOffer(itemId: itemId, feedURL: url.absoluteString, title: title, kind: .podcastFeed)
        return itemId
    }

    /// Sets the item page's Follow offer, and the discovery the "Keep up with this source?" card would run, to the feed
    /// the app already knows. A follow made since leaves nothing to offer (`selectedFollowOffer` drops followed feeds).
    func seedFollowOffer(itemId: String, feedURL: String, title: String, kind: SourceIdentityKind) async {
        guard let evidence = CatalogFollowSeed.evidence(feedURL: feedURL, title: title, kind: kind),
              let store = try? requireStore(),
              let item = try? await StoreReader(store).read({ try $0.loadItemSummary(id: itemId) }) else { return }
        if followOffers[itemId] == nil {
            followOffers[itemId] = ManualFollowPolicy.offer(itemId: itemId, mediaType: item.mediaType, candidates: [evidence])
        }
        // The card asks the same shared discovery, keyed by the item and its link: answer it with this feed.
        if let url = ManualFollowPolicy.discoveryURL(for: item) {
            let key = itemId + "\u{1f}" + url.absoluteString
            if followDiscoveries[key] == nil { followDiscoveries[key] = Task { () throws -> [SourceCandidateEvidence] in [evidence] } }
        }
    }

    /// The import's ending (#6005): the newest episode of a show it just followed, through the same path as a followed
    /// row's ▶ (`startGuidedListen`), with no first-run words. It replaces whatever plays, as any ▶ does.
    func playNewestAfterImport(sourceId: String) async -> Bool {
        await startGuidedListen(sourceId: sourceId)
    }

    /// Whether the Library holds anything the listener brought in: any item but the seeded Welcome and guide items.
    var libraryHasOwnItems: Bool {
        libraryItems.contains { $0.id != Self.welcomeSampleItemId && $0.id != Self.guidedOnboardingItemId }
    }
}

extension LibraryItemRow {
    var addresses: FriendEndTasters.ItemAddresses { .init(reference: sourceReference, sourceURL: sourceURL) }
}

/// A taster link from a friend's web arrival (#6514, `TasterLink`): `spokenmargins.com/t/#pack=<id>`. The app plays the
/// pack's taster exactly as the catalog drawer's ▶ does (`addTaster`, then `startTaster`), so a taster heard from a
/// friend's link and one picked in the drawer are the same item with the same stop and Follow offer.
extension Gate1AppModel {
    /// The catalog the drawer reads (the bundled snapshot or a newer cached copy), held for taster links. A second
    /// `SourceCatalogStore` on the same cache file: its refresh writes atomically, like the drawer's.
    private static let tasterLinkCatalog = CatalogDrawerModel.makeStore()
    /// Pack ids whose link is being opened, so a double tap adds one item.
    private static var openingTasterLinks: Set<String> = []

    /// Routed from `handleIncomingURL` for a taster link that names a pack (the Design: anything else is not a taster
    /// link). Waits behind the Terms on a first launch as `startTaster` does.
    func openTasterLink(_ link: TasterLink) {
        guard Self.openingTasterLinks.insert(link.packId).inserted else { return }
        Task { @MainActor [weak self] in
            defer { Self.openingTasterLinks.remove(link.packId) }
            guard let self else { return }
            let resolution = await self.resolveTasterLink(link)
            guard case .listing(let listing) = resolution else {
                // Each look on the main actor is labelled for the hang probe (#2255).
                self.hangTelemetry.labels.scoped("tasterLink.refused") {
                    let hidden = resolution == .hidden
                    self.diagnostics["lastTasterLink"] = (hidden ? "hidden:" : "unknown:") + link.packId
                    self.reportFailure(hidden ? TasterLink.hiddenWords : TasterLink.unknownWords)
                }
                return
            }
            do {
                let itemId = try await self.addTaster(listing)
                self.hangTelemetry.labels.scoped("tasterLink.start") {
                    self.diagnostics["lastTasterLink"] = "opened:\(link.packId)"
                    self.startTaster(itemId: itemId, listing: listing)
                }
            } catch {
                self.hangTelemetry.labels.scoped("tasterLink.failed") {
                    self.diagnostics["lastTasterLink"] = "failed:\(link.packId)"
                    self.reportFailure(ListenerErrorText.message(for: error))
                }
            }
        }
    }

    /// The pack's taster in the drawer's catalog; when the pack isn't there, one refresh first (a newer catalog may
    /// carry it). Not for me is read first, so a hidden taster never plays.
    private func resolveTasterLink(_ link: TasterLink) async -> TasterLink.Resolution {
        guard let store = Self.tasterLinkCatalog else { return .unknown }
        await loadNotForMe()
        let hidden = notForMeSnapshot
        // The drawer's own catalog first when it has loaded one: this store keeps the copy it first read, and the
        // drawer's may be newer.
        var catalogs: [SourceCatalog] = []
        if let drawer = notForMe.catalog?() { catalogs.append(drawer) }
        if let held = try? await store.current() { catalogs.append(held) }
        for catalog in catalogs {
            let found = TasterLink.resolve(packId: link.packId, in: catalog, notForMe: hidden)
            if found != .unknown { return found }
        }
        guard case .updated = await store.refresh(), let refreshed = try? await store.current() else { return .unknown }
        return TasterLink.resolve(packId: link.packId, in: refreshed, notForMe: hidden)
    }
}
