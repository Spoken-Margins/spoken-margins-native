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
    static let tasterUnavailable = "Couldn't get that article. Try again."
    /// How long a playing taster may go without its stop in Skim's list before it is left to play from where it is.
    static let tasterStopCeiling: Duration = .seconds(8)
    /// How long a taster may wait to start at all, unless the Terms sheet is holding it.
    static let tasterStartCeiling: Duration = .seconds(45)

    /// Adds a taster's article to the Library (or finds it there) and attaches its one stop. Returns the item id; the
    /// caller starts it with `startTaster`, once its sheet has closed. A second tap adds no second item and no second
    /// stop set (the set's digest makes it one).
    func addTaster(_ listing: CatalogTasterListing) async throws -> String {
        let taster = listing.taster
        let itemId: String
        if let existing = libraryItems.first(where: { Self.sameAddress($0.sourceURL, taster.url) }) {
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
        ))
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
        Task { [weak self] in
            await self?.landOnTasterStop(itemId: itemId, note: listing.taster.note, packId: listing.pack.id)
        }
        _ = startItem(id: itemId)
    }

    /// Waits on state, never on a clock alone: the item playing, then its stop in Skim's list. The ceilings only end
    /// a wait that will never be met.
    private func landOnTasterStop(itemId: String, note: String, packId: String) async {
        let clock = ContinuousClock()
        var startDeadline = clock.now.advanced(by: Self.tasterStartCeiling)
        var stopDeadline: ContinuousClock.Instant?
        while !Task.isCancelled {
            // Once it has played, the stop's ceiling holds in every state: a pause or another item never keeps the wait
            // alive, and a much later resume never jumps the listener (review on #6005).
            if let deadline = stopDeadline, clock.now >= deadline {
                diagnostics["lastTasterLanding"] = "no_stop:\(packId)" // plays from where it started
                return
            }
            let playing = snapshot.itemId == itemId && snapshot.status == .playing
            if playing {
                if let stop = tasterStop(itemId: itemId, note: note) {
                    goToSilentSkimStop(stop, itemId: itemId)
                    diagnostics["lastTasterLanding"] = "landed:\(packId)"
                    return
                }
                let deadline = stopDeadline ?? clock.now.advanced(by: Self.tasterStopCeiling)
                stopDeadline = deadline
                if clock.now >= deadline {
                    diagnostics["lastTasterLanding"] = "no_stop:\(packId)" // plays from where it started
                    return
                }
            } else if stopDeadline != nil, snapshot.itemId != itemId, snapshot.status.isPlaybackActive {
                diagnostics["lastTasterLanding"] = "moved_on:\(packId)" // the listener started something else
                return
            } else if pendingPlaybackAfterTerms != nil {
                startDeadline = clock.now.advanced(by: Self.tasterStartCeiling) // the Terms sheet holds the start
            } else if stopDeadline == nil, clock.now >= startDeadline {
                diagnostics["lastTasterLanding"] = "not_started:\(packId)"
                return
            }
            try? await Task.sleep(for: .milliseconds(150))
        }
    }

    /// The taster's silent stop in the playing item's Skim list: a stop-set Margin on this item, the one whose words are
    /// the taster's note when there are several (an AI's Find the good parts may have added its own).
    private func tasterStop(itemId: String, note: String) -> SkimStop? {
        guard let stops = skimStopList?.stops else { return nil }
        let rows = sharedMarginRows.filter { $0.layer.itemId == itemId && $0.layer.isStopLayer }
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
        // A show the item names, never saved: no subscription is stored, so nothing is followed.
        let show = FeedSubscription(
            id: SharedEpisodeFeedEntry.subscriptionId,
            source: SourceIdentity(id: SharedEpisodeFeedEntry.subscriptionId, kind: .podcastFeed, canonicalURL: url.absoluteString,
                                   host: url.host()?.lowercased() ?? "", title: title)
        )
        let handoff = SourceLinkHandoff(
            id: "catalog-listen-\(UUID().uuidString)",
            inputURL: entry.audioURL ?? entry.canonicalURL,
            sourceSurface: "catalog_listen_unfollowed",
            startSession: false
        )
        guard let itemId = try await importSourceLinkInBackground(handoff, feedEntry: entry, subscription: show, declaredAudio: entry.audioURL != nil) else {
            return nil
        }
        let store = try requireStore()
        let identityChanged = try await StoreReader(store).read { try $0.completeEpisodeIdentity(itemId: itemId, entry: entry, showTitle: title) }
        if identityChanged { try await reloadLibraryRowsOffMain(store: store) }
        await seedFollowOffer(itemId: itemId, feedURL: url.absoluteString, title: title, kind: .podcastFeed)
        diagnostics["lastUnfollowedListen"] = "added:\(itemId)"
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

    private static func sameAddress(_ lhs: String?, _ rhs: String) -> Bool {
        guard let lhs, let left = FeedURLKey.make(lhs), let right = FeedURLKey.make(rhs) else { return false }
        return left == right
    }
}
