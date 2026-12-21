import Foundation
import SessionKit
import SessionKitFeeds
import SessionKitPersistence

/// Feed discovery's bookkeeping, held as one value so `Gate1AppModel.swift` doesn't grow (hot-file ratchet).
struct FollowDiscoveryState {
    var suggestionChecks: Set<String> = []
    var discoveries: [String: Task<[SourceCandidateEvidence], Error>] = [:]
    /// A failed discovery isn't redone on every refresh (#2653).
    var cooldown = RetryCooldown(base: 60, ceiling: 30 * 60)
}

extension Gate1AppModel {
    var sourceSuggestionChecks: Set<String> { get { followDiscovery.suggestionChecks } set { followDiscovery.suggestionChecks = newValue } }
    var followDiscoveries: [String: Task<[SourceCandidateEvidence], Error>] { get { followDiscovery.discoveries } set { followDiscovery.discoveries = newValue } }
    var followDiscoveryCooldown: RetryCooldown { get { followDiscovery.cooldown } set { followDiscovery.cooldown = newValue } }
}

/// Following actions, discovery and refresh (#1008), moved unchanged out of Gate1AppModel.swift.
/// Stored state, observers and the discovery test seam remain in the model.
extension Gate1AppModel {
    /// Reads the subscriptions off the main thread and publishes them to `feedSubscriptions`, unless a newer read has
    /// started: that one publishes, and this older answer must not land over it (#2507). Returns the list read, for the
    /// caller's own checks, and reads again when a newer read took the publish, so the caller never works from a stale list.
    @discardableResult
    func publishFeedSubscriptions(store: SQLiteSessionStore) async throws -> [FeedSubscription] {
        let reader = StoreReader(store)
        if let latest = try await reader.latestFeedSubscriptions() {
            feedSubscriptions = latest
            await reconcileNotForMeHides(with: latest) // a followed source is never hidden (#4285)
            return latest
        }
        return try await reader.feedSubscriptions()
    }

    /// After a follow, unfollow or feed setting changes, publishes the list at once (#2508). The refresh that
    /// follows skips while another runs, so without this `feedSubscriptions` lagged the change (#463), and
    /// callers read the store on main instead of trusting it.
    func publishFeedSubscriptionsAfterChange() async {
        guard let store else { return }
        _ = try? await publishFeedSubscriptions(store: store)
    }

    func toggleMuteSource(id: String) {
        guard let coordinator = followedSourceCoordinator,
              let subscription = feedSubscriptions.first(where: { $0.id == id }) else { return }
        Task { [weak self] in
            try? await coordinator.setMuted(subscriptionId: id, muted: subscription.state != .muted)
            await self?.publishFeedSubscriptionsAfterChange()
            self?.refreshFollowedSources(force: false, trigger: .localChange)
        }
    }

    /// "Let me pick" or "Add every new item" for one feed (#466). It applies from the next refresh,
    /// to items the feed publishes after that; items already waiting in Following stay there.
    func setFeedNewItemPolicy(id: String, policy: FeedNewItemPolicy) {
        guard let coordinator = followedSourceCoordinator else { return }
        Task { [weak self] in
            try? await coordinator.setNewItemPolicy(subscriptionId: id, policy: policy)
            await self?.publishFeedSubscriptionsAfterChange()
            self?.refreshFollowedSources(force: false, trigger: .localChange)
        }
    }

    func followSource() {
        let value = followedSourceURL
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        Task { [weak self] in
            guard let self else { return }
            do {
                let store = try self.requireStore()
                let coordinator = self.requireFollowedSourceCoordinator(store: store)
                let candidates = try await coordinator.discover(urlString: value)
                self.diagnostics["followedSourceNetworkHosts"] = DiagnosticsHostRedaction.hostCount(await coordinator.contactedHosts)
                guard candidates.count == 1, let candidate = candidates.first, !candidate.needsConfirmation else {
                    self.followedSourceCandidates = candidates
                    self.reportConfirmation("Choose which feed to follow.")
                    return
                }
                await self.loadNotForMe() // a refollow must see the marks (#4285)
                _ = try await coordinator.follow(candidate: candidate)
                await self.publishFeedSubscriptionsAfterChange()
                self.followedSourceCandidates = []
                self.followedSourceURL = ""
                await self.performFollowedSourceRefresh(force: true, trigger: .afterFollow)
                self.diagnostics["followSourceFailure"] = nil
                self.reportConfirmation("Source followed. New entries stay in the inbox until you import them.")
            } catch {
                await self.recordFollowFailure(error)
                self.reportFailure(error)
            }
        }
    }

    /// #244: a failed Follow said only "FollowedSourceError". Record the case and steps (hosts redacted, #3548).
    private func recordFollowFailure(_ error: Error) async {
        var line = FollowedSourceCoordinator.diagnosticCode(for: error)
        if let coordinator = followedSourceCoordinator { line = await coordinator.failureDiagnostic(for: error) }
        diagnostics["followSourceFailure"] = FollowedSourceMatching.stampedDiagnostic(line)
    }

    /// B1 drawer and OPML import (#463): follows a public https feed link. Throws so the caller
    /// can show the failure on the row. Returns the followed source's id, which the drawer keeps:
    /// the feed can settle on another URL. An import refreshes once at the end, not per feed.
    func followCatalogFeed(_ feedURL: String, refreshAfter: Bool = true) async throws -> String {
        let store = try requireStore()
        let coordinator = requireFollowedSourceCoordinator(store: store)
        let sourceId = try await coordinator.followFeed(urlString: feedURL).source.id
        await publishFeedSubscriptionsAfterChange()
        diagnostics["followSourceFailure"] = nil
        if refreshAfter { await performFollowedSourceRefresh(force: false, trigger: .afterFollow) }
        return sourceId
    }

    func followSourceCandidate(_ candidate: SourceCandidateEvidence) {
        Task { [weak self] in
            guard let self else { return }
            do {
                let store = try self.requireStore()
                let coordinator = self.requireFollowedSourceCoordinator(store: store)
                await self.loadNotForMe() // a refollow must see the marks (#4285)
                _ = try await coordinator.follow(candidate: candidate)
                await self.publishFeedSubscriptionsAfterChange()
                self.followedSourceCandidates = []
                self.followedSourceURL = ""
                await self.performFollowedSourceRefresh(force: true, trigger: .afterFollow)
                self.diagnostics["followSourceFailure"] = nil
                self.reportConfirmation("Source followed. New entries stay in the inbox until you import them.")
            } catch {
                self.reportFailure(error)
            }
        }
    }

    func cancelFollowSourceCandidates() {
        followedSourceCandidates = []
    }

    /// Follow shows only once discovery found a feed for the selected item (#280).
    var canManuallyFollowSelectedSource: Bool {
        guard sourceFollowSuggestionCandidates.isEmpty, selectedFollowOffer != nil else { return false }
        let row = libraryItems.first(where: { $0.id == selectedItem.id })
        return !FollowedSourceMatching.isSourceAlreadyFollowed(
            sourceURL: row?.sourceURL,
            sourceTitle: row?.sourceTitle,
            sourceReference: row?.sourceReference,
            subscriptions: feedSubscriptions
        )
    }

    /// Names what will be followed, and is settled when the button first appears (#243, #280).
    var manualFollowButtonTitle: String {
        guard let offer = selectedFollowOffer else { return "" }
        return isFollowingSelectedSource ? offer.followingTitle : offer.title
    }

    var manualFollowButtonSymbol: String {
        selectedFollowOffer?.symbol ?? ManualFollowPolicy.buttonSymbol(mediaType: "podcast")
    }

    /// Built from the same de-duplicated, unfollowed feeds the suggestion card lists, so the
    /// button and the card name the feed the same way.
    var selectedFollowOffer: FollowOffer? {
        guard let found = followOffers[selectedItem.id] else { return nil }
        return ManualFollowPolicy.offer(
            itemId: found.itemId, mediaType: found.mediaType,
            candidates: FollowedSourceMatching.uniqueUnfollowedCandidates(found.candidates, subscriptions: feedSubscriptions)
        )
    }

    /// Starts feed discovery when an item opens. Follow appears when a feed is found, and never
    /// for a file, a PDF, a Listening Edition or a site with no feed (#280).
    func discoverFollowOfferIfEligible(itemId: String, store: SQLiteSessionStore) {
        guard followOffers[itemId] == nil else { return }
        Task { [weak self] in
            guard let self else { return }
            // The summary answers what the checks ask (link, media type, source title) without the article's text (#2506).
            guard self.followOffers[itemId] == nil,
                  let item = try? await StoreReader(store).read({ try $0.loadItemSummary(id: itemId) }),
                  let url = ManualFollowPolicy.discoveryURL(for: item),
                  !FollowedSourceMatching.isItemAlreadyFollowed(item, subscriptions: self.feedSubscriptions) else { return }
            let coordinator = self.requireFollowedSourceCoordinator(store: store)
            var candidates: [SourceCandidateEvidence]?, failure = "none:empty"
            do { candidates = try await self.sharedFollowDiscovery(item: item, preferredURL: url, coordinator: coordinator) } catch { failure = "none:" + FollowedSourceCoordinator.diagnosticCode(for: error) }
            let subscriptions = (try? await StoreReader(store).feedSubscriptions()) ?? self.feedSubscriptions
            self.diagnostics["followOffer"] = FollowedSourceMatching.discoveryDiagnostic(
                item: item, candidates: candidates, failure: failure, subscriptions: subscriptions
            )
        }
    }

    /// Thrown instead of repeating a discovery that failed moments ago.
    struct FollowDiscoveryCoolingDown: Error {}

    /// One discovery per item and link, shared by the Follow button, the suggestion card and the
    /// tap, so all three show the same feeds and the same name. "No feed" is kept for the session;
    /// other failures (offline, timeouts) are retried after a growing cooldown, not on every open.
    private func sharedFollowDiscovery(
        item: LibraryItemSummary,
        preferredURL: URL,
        coordinator: FollowedSourceCoordinator,
        listenerTapped: Bool = false
    ) async throws -> [SourceCandidateEvidence] {
        let key = item.id + "\u{1f}" + preferredURL.absoluteString
        if let task = followDiscoveries[key] { return try await task.value }
        // A recent failure counts as served for an automatic trigger; the next one waits out the cooldown (#2653).
        // A Follow tap always tries again, so the listener never sees a refusal for a failure they didn't cause.
        guard listenerTapped || followDiscoveryCooldown.canAttempt(key) else { throw FollowDiscoveryCoolingDown() }
        let task = Task { try await self.discoverFollowCandidates(item: item, preferredURL: preferredURL, coordinator: coordinator) }
        followDiscoveries[key] = task
        do {
            let candidates = try await task.value
            // Whichever path ran discovery, the Follow button can use what it found.
            followDiscoveryCooldown.recordSuccess(key)
            if followOffers[item.id] == nil {
                followOffers[item.id] = ManualFollowPolicy.offer(itemId: item.id, mediaType: item.mediaType, candidates: candidates)
            }
            return candidates
        } catch FollowedSourceError.noFeedCandidates {
            throw FollowedSourceError.noFeedCandidates
        } catch {
            followDiscoveries[key] = nil
            followDiscoveryCooldown.recordFailure(key)
            throw error
        }
    }

    func followSelectedSource() {
        guard !isFollowingSelectedSource, let store else { return }
        let itemId = selectedItem.id
        isFollowingSelectedSource = true
        Task { [weak self] in
            guard let self else { return }
            defer { self.isFollowingSelectedSource = false }
            do {
                guard let item = try await StoreReader(store).read({ try $0.loadItemSummary(id: itemId) }),
                      let preferredURL = ManualFollowPolicy.discoveryURL(for: item) else { throw FollowedSourceError.invalidURL }
                let coordinator = self.requireFollowedSourceCoordinator(store: store)
                let candidates = try await self.sharedFollowDiscovery(
                    item: item,
                    preferredURL: preferredURL,
                    coordinator: coordinator,
                    listenerTapped: true
                )
                guard let candidate = candidates.first else { throw FollowedSourceError.noFeedCandidates }
                guard candidates.count == 1, !candidate.needsConfirmation else {
                    self.followedSourceCandidates = candidates
                    self.reportConfirmation("Choose the source feed to follow.")
                    return
                }
                await self.loadNotForMe() // a refollow must see the marks (#4285)
                let subscription = if let existing = try await StoreReader(store).feedSubscription(sourceId: candidate.source.id) {
                    existing
                } else {
                    try await coordinator.follow(candidate: candidate)
                }
                if try await self.recordFollowedSource(subscription.source, onItem: itemId, store: store) {
                    self.refreshLibraryRowsInBackground(mustPublish: true)
                }
                try await self.publishFeedSubscriptions(store: store)
                await self.performFollowedSourceRefresh(force: true, trigger: .afterFollow)
                self.diagnostics["followSourceFailure"] = nil
                self.reportConfirmation("Following \(candidate.source.title ?? candidate.source.host).")
            } catch {
                await self.recordFollowFailure(error)
                self.reportFailure(error)
            }
        }
    }

    func offerFollowSuggestionIfEligible(itemId: String, store: SQLiteSessionStore) {
        guard !sourceSuggestionChecks.contains(itemId), sourceFollowSuggestionCandidates.isEmpty else { return }
        // Opening Item loads its sessions synchronously; Home's display cache
        // may still be awaiting refresh or may have been superseded by navigation.
        let persistedProgress = selectedItem.id == itemId
            ? Self.preferredContinuationSession(in: selectedItem.sessions)?.completionPercent
            : libraryItems.first(where: { $0.id == itemId })?.continuationProgressPercent
        let progress = SourceFollowSuggestionPolicy.engagementProgress(
            itemId: itemId, persistedProgress: persistedProgress, snapshot: snapshot
        )
        guard SourceFollowSuggestionPolicy.isEngaged(
            progress: progress, itemHasMargin: selectedItem.id == itemId && !selectedItem.interjections.isEmpty
        ) else { return }
        sourceSuggestionChecks.insert(itemId)
        Task { [weak self] in
            guard let self else { return }
            defer { self.sourceSuggestionChecks.remove(itemId) }
            // Files, PDFs and Listening Editions get no suggestion card either (#280). The summary has the link, the
            // media type and the source title, so the article's text is never read for this (#2506).
            guard let item = try? await StoreReader(store).read({ try $0.loadItemSummary(id: itemId) }),
                  let url = ManualFollowPolicy.discoveryURL(for: item) else { return }
            do {
                let coordinator = self.requireFollowedSourceCoordinator(store: store)
                let known = try await StoreReader(store).feedSubscriptions()
                guard !FollowedSourceMatching.isItemAlreadyFollowed(item, subscriptions: known) else { return }
                let candidates = try await self.sharedFollowDiscovery(
                    item: item,
                    preferredURL: url,
                    coordinator: coordinator
                )
                guard self.selectedItem.id == itemId,
                      self.screen != .playback || self.snapshot.itemId == itemId,
                      let current = try? await StoreReader(store).read({ try $0.loadItemSummary(id: itemId) }),
                      SourceFollowSuggestionPolicy.hasSameOrigin(item, current) else {
                    self.diagnostics["sourceFollowSuggestion"] = FollowedSourceMatching.stampedDiagnostic("discarded_stale_origin")
                    return
                }
                // Following may finish while network discovery is suspended.
                let subscriptions = try await self.publishFeedSubscriptions(store: store)
                let unfollowed = FollowedSourceMatching.uniqueUnfollowedCandidates(candidates, subscriptions: subscriptions)
                guard !FollowedSourceMatching.isItemAlreadyFollowed(current, subscriptions: subscriptions),
                      !unfollowed.isEmpty || candidates.isEmpty else {
                    self.diagnostics["sourceFollowSuggestion"] = FollowedSourceMatching.stampedDiagnostic("already_followed")
                    return
                }
                let now = Date()
                let eligible = try FollowedSourceMatching.suggestible(unfollowed, now: now) { try store.loadSourceSuggestionDecision(sourceId: $0) }
                guard !eligible.isEmpty else { return }
                // Saved before the offer shows, in one background step (#2509).
                let prompted = SourceFollowSuggestionPolicy.promptedDecisions(for: eligible, now: now)
                try await StoreReader(store).read { store in
                    for decision in prompted { try store.saveSourceSuggestionDecision(decision) }
                }
                self.sourceFollowSuggestionItemId = itemId
                self.storedSourceFollowSuggestionCandidates = eligible
                self.diagnostics["sourceFollowSuggestion"] = FollowedSourceMatching.stampedDiagnostic("offered:\(eligible.count)")
            } catch { // #539: a background check, not a Follow tap, so no followSourceFailure line.
                let subscriptions = (try? await StoreReader(store).feedSubscriptions()) ?? self.feedSubscriptions
                self.diagnostics["sourceFollowSuggestion"] = FollowedSourceMatching.discoveryDiagnostic(
                    item: item, candidates: nil, failure: "unavailable:" + FollowedSourceCoordinator.diagnosticCode(for: error),
                    subscriptions: subscriptions
                )
            }
        }
    }

    private func discoverFollowCandidates(
        item: LibraryItemSummary,
        preferredURL: URL,
        coordinator: FollowedSourceCoordinator
    ) async throws -> [SourceCandidateEvidence] {
        if let followCandidateDiscoveryHandler { return try await followCandidateDiscoveryHandler(item, preferredURL) }
        do {
            return try await coordinator.discover(urlString: preferredURL.absoluteString, requiringItemMembership: item.sourceURL == nil)
        } catch {
            guard let originalReference = item.externalReference,
                  let originalURL = URL(string: originalReference),
                  originalURL.scheme?.lowercased() == "https" else { throw error }
            let resolver = PublicPodcastLinkResolver()
            let canonicalFeed = try await Task.detached {
                try resolver.canonicalFeedURL(for: originalURL)
            }.value
            guard let canonicalFeed else { throw error }
            return try await coordinator.discover(urlString: canonicalFeed.absoluteString)
        }
    }

    /// Names the followed feed on the item it was followed from, and says whether the item changed (false too when
    /// it is gone). The read and the save run together off the main actor, from the stored row, not from an earlier
    /// copy (#2506).
    private func recordFollowedSource(_ source: SourceIdentity, onItem itemId: String, store: SQLiteSessionStore) async throws -> Bool {
        try await StoreReader(store).read { store in
            guard let item = try? store.loadItem(id: itemId) else { return false }
            var updated = AutomaticSourceAccess.keepingPrivateFeedMark(item)
            updated.sourceURL = source.canonicalURL
            updated.sourceTitle = updated.sourceTitle ?? source.title
            guard updated != item else { return false }
            try store.saveItem(updated)
            return true
        }
    }

    func acceptSourceFollowSuggestion(_ candidate: SourceCandidateEvidence) {
        guard sourceFollowSuggestionCandidates.contains(where: { $0.id == candidate.id }) else { return }
        let itemId = sourceFollowSuggestionItemId
        Task { [weak self] in
            guard let self else { return }
            do {
                let store = try self.requireStore()
                let coordinator = self.requireFollowedSourceCoordinator(store: store)
                await self.loadNotForMe() // a refollow must see the marks (#4285)
                let subscription = try await coordinator.follow(candidate: candidate)
                if let itemId, try await self.recordFollowedSource(subscription.source, onItem: itemId, store: store) {
                    self.refreshLibraryRowsInBackground(mustPublish: true)
                }
                try await self.publishFeedSubscriptions(store: store)
                try store.saveSourceSuggestionDecision(SourceSuggestionDecision(sourceId: candidate.source.id, decision: .accepted, lastPromptAt: Date()))
                self.storedSourceFollowSuggestionCandidates = []
                await self.performFollowedSourceRefresh(force: true, trigger: .afterFollow)
                self.diagnostics["followSourceFailure"] = nil
                self.reportConfirmation("Following \(candidate.source.title ?? candidate.source.host).")
            } catch {
                await self.recordFollowFailure(error)
                self.reportFailure(error, context: "Follow suggestion failed")
            }
        }
    }

    func deferSourceFollowSuggestion() {
        persistSourceFollowSuggestionDecision(.notNow)
    }

    func rejectSourceFollowSuggestion() {
        persistSourceFollowSuggestionDecision(.neverSuggest)
    }

    private func persistSourceFollowSuggestionDecision(_ answer: SourceFollowSuggestionPolicy.Answer) {
        guard let store else { return }
        let decisions = SourceFollowSuggestionPolicy.decisions(
            for: answer, candidates: sourceFollowSuggestionCandidates, now: Date()
        ) { try? store.loadSourceSuggestionDecision(sourceId: $0) }
        for decision in decisions {
            try? store.saveSourceSuggestionDecision(decision)
        }
        storedSourceFollowSuggestionCandidates = []
    }

    /// Re-reads the inbox without a refresh, which skips while another one runs (#477).
    func reloadFollowedSourceEntries() async {
        // Subscriptions first: New hides a back catalogue by them (#1589). The entries are read last, so a refresh that lands
        // while the subscriptions publish is never overwritten by an older read (#4387).
        guard let coordinator = followedSourceCoordinator else { return }
        await publishFeedSubscriptionsAfterChange()
        if let entries = try? await coordinator.entries() { followedSourceEntries = entries }
    }

    func refreshFollowedSources(force: Bool = true, trigger: FollowedRefreshTrigger) {
        Task { [weak self] in await self?.performFollowedSourceRefresh(force: force, trigger: trigger) }
    }

    /// `scope` narrows only this request's own round. A request made during the pass goes round again over every feed, so
    /// a listener's action never gets less than a full refresh (#4388). Returns what the pass actually covered, the widest
    /// scope of any round that ran, or nil when none did: the gate refused the request because a pass was already
    /// running (that pass covers it), or the store could not be opened.
    @discardableResult
    func performFollowedSourceRefresh(force: Bool, scope: FeedRefreshScope = .allFeeds, trigger: FollowedRefreshTrigger) async -> FeedRefreshScope? {
        let covered = await refreshFollowedSourcePasses(force: force, scope: scope)
        // List addresses are read only for a listener's action (#4046 PR 6). `ListLinkRunner` answers
        // `trigger.checksListLinks` before it touches the store, so every other trigger costs nothing here. The check runs on
        // its own task: a slow or dead list host must not keep a pull's spinner turning. **Check now** awaits the runner itself.
        startListLinkCheck(trigger: trigger)
        // The rule learner reads the new episodes, off the main thread (#4046 PR 12).
        if covered != nil { Task { [weak self] in await self?.reloadRuleSuggestions() } }
        return covered
    }

    private func refreshFollowedSourcePasses(force: Bool, scope: FeedRefreshScope) async -> FeedRefreshScope? {
        // A request made during a running pass is not dropped: the pass goes round once more, as strong as the
        // strongest request (#2136).
        guard followedSourceRefreshGate.request(forced: force) else { return nil }
        isRefreshingFollowedSources = true
        defer {
            isRefreshingFollowedSources = false
            followedSourcePassEnd.passEnded() // a pull the gate refused waits for this (#4955)
        }
        var nextForce: Bool? = force
        var roundScope = scope
        var covered: FeedRefreshScope?
        while let roundForce = nextForce {
            if await runFollowedSourceRefreshRound(force: roundForce, scope: roundScope) {
                covered = covered == .allFeeds || roundScope == .allFeeds ? .allFeeds : .firstScreen
            }
            roundScope = .allFeeds
            nextForce = followedSourceRefreshGate.finishPass()
        }
        return covered
    }

    /// False when the store could not be opened, so no feed was asked for.
    private func runFollowedSourceRefreshRound(force: Bool, scope: FeedRefreshScope) async -> Bool {
        do {
            let store = try requireStore()
            let coordinator = requireFollowedSourceCoordinator(store: store)
            // The Not for me marks are read before any entry is saved, so a launch refresh can't revive one (#4285).
            await loadNotForMe()
            for entry in await coordinator.refreshStale(force: force, scope: scope) { importFollowedSourceEntry(entry, startedByListener: false) } // "Add every new item" (#466)
            let subscriptions = try await publishFeedSubscriptions(store: store)
            followedSourceEntries = try await coordinator.entries()
            diagnostics["followedSourceCount"] = "\(subscriptions.count)"
            diagnostics["followedSourceEntryCount"] = "\(followedSourceEntries.count)"
            return true
        } catch {
            diagnostics["followedSourceRefresh"] = "failed:\(String(describing: type(of: error)))"
            return false
        }
    }

    /// Every Following entry with a fetch running, whoever started it.
    var importingFollowedSourceEntryIds: Set<String> { followedEntryImports.importing }

    func importFollowedSourceEntry(_ entry: FeedEntry, openWhenFinished: Bool = false, playWhenFinished: Bool = false, startedByListener: Bool = true) {
        guard followedEntryImports.begin(entry.id, play: playWhenFinished) else {
            // One fetch per entry, so the item lands once. A ▶ tap on an episode a swipe is already adding rides on that
            // fetch and plays the item when it lands (#5328), unless the listener opens or starts something else first.
            if playWhenFinished, followedEntryImports.canJoinForPlay(entry.id) {
                followedEntryImports.joinForPlay(entry.id, token: followedPlayIntent.begin())
            }
            return
        }
        // Opening or playing waits on a fetch; anything the listener opens or starts meanwhile wins (#2124).
        let intent = openWhenFinished || playWhenFinished ? followedPlayIntent.begin() : nil
        Task { [weak self] in
            guard let self else { return }
            // The item this import saved, once it has; a wish to queue it hears it, or that nothing was saved (#4044).
            var landedItemId: String?
            defer {
                self.followedEntryImports.end(entry.id)
                self.settleQueueWish(key: entry.id, itemId: landedItemId)
            }
            do {
                guard let url = URL(string: entry.canonicalURL), url.scheme?.lowercased() == "https" else {
                    throw ReadablePageExtractionError.invalidURL
                }
                let store = try self.requireStore()
                guard let subscription = try await StoreReader(store).feedSubscription(id: entry.subscriptionId) else {
                    throw FollowedSourceError.noFeedCandidates
                }
                if FollowedArticleImport.holdsBackgroundImport(entry, startedByListener: startedByListener) { return }
                let lookup = await self.followedSourceCoordinator?.publisherAudioLookup(for: entry, trigger: startedByListener ? .listenerAction : .background)
                let entry = lookup?.entry ?? entry
                let imported: Bool
                // Posts with the publisher's own audio (#545) and text-only posts (#641) import as articles.
                let route = try await self.followedSourceCoordinator?.importRoute(for: entry, subscriptionKind: subscription.source.kind)
                    ?? FollowedEntryImportRoute.route(for: entry, subscriptionKind: subscription.source.kind, audio: .stored(in: entry))
                if case .episode(let importURL, let declaredAudio) = route {
                    let importedItemId = try await self.importSourceLinkInBackground(SourceLinkHandoff(
                        id: "quick-add-\(entry.id)",
                        inputURL: importURL,
                        sourceSurface: "followed_source",
                        startSession: false
                    ), feedEntry: entry, subscription: subscription, declaredAudio: declaredAudio, listenerAdded: startedByListener) // #4178
                    let stillWanted = intent.map { self.followedPlayIntent.finish($0) } ?? false
                    imported = importedItemId != nil
                    landedItemId = importedItemId
                    self.recordFollowedPublisherAudio(lookup?.outcome, itemId: importedItemId, saved: false)
                    if let importedItemId, stillWanted { if openWhenFinished { self.openItem(id: importedItemId) }; if playWhenFinished { self.startItem(id: importedItemId) } } // Play now (#478)
                } else {
                    let handoff = self.listeningSignals.followedArticle(try await FollowedArticleImport.handoff(for: entry, url: url, startedByListener: startedByListener, using: self.readablePageExtractor, record: { self.diagnostics.merge($0) { _, new in new } }), for: entry)
                    let stillWanted = intent.map { self.followedPlayIntent.finish($0) } ?? false
                    let openWhenFinished = openWhenFinished && stillWanted, playWhenFinished = playWhenFinished && stillWanted
                    // With something already playing, importBrowserText only adds; Add and open still opens it (#567).
                    if openWhenFinished, !playWhenFinished, !entry.hasPublisherAudio, !self.hasActiveSession {
                        let itemId = self.importBrowserTextItem(handoff).map { self.listeningSignals.followedArticleImported($0, for: entry) }
                        self.recordFollowedPublisherAudio(lookup?.outcome, itemId: itemId, saved: false)
                        imported = itemId != nil
                        landedItemId = itemId
                    } else {
                        let itemId = self.listeningSignals.followedArticleImported(
                            try await self.importBrowserTextInBackgroundReloadingOffMain(handoff, listenerAdded: startedByListener), for: entry) // #4178
                        // The earlier record's text map is kept and the save runs off the main actor (#2509), as for a shared link.
                        var audio: PublisherAudio?
                        if let found = try PublisherAudioDetector.publisherAudio(for: entry, itemId: itemId) {
                            let result = try await StoreReader(store).read { try $0.savePublisherAudioIfItemExists(found) }
                            audio = result.saved
                            if let refusal = result.refusalDiagnostic { self.diagnostics["followedPublisherAudio"] = "\(itemId): \(refusal)" } // #4640
                        }
                        if let audio { PublisherAudioTextMapper.start(audio, store: store, transcriber: self.sourceTranscriptionClient) { [weak self] in self?.diagnostics["publisherAudioTextMap"] = "\(itemId): \($0)" } }
                        self.recordFollowedPublisherAudio(lookup?.outcome, itemId: audio?.itemId ?? itemId, saved: audio != nil)
                        if openWhenFinished { self.openItem(id: itemId) }; if playWhenFinished { self.startItem(id: itemId) } // Play now (#478)
                        imported = true
                        landedItemId = audio?.itemId ?? itemId
                    }
                }
                // A ▶ tap that joined this fetch plays the item as soon as it has landed (#5328).
                if let landedItemId, let joinedPlay = self.followedEntryImports.takeJoinedPlay(entry.id),
                   self.followedPlayIntent.finish(joinedPlay) { self.startItem(id: landedItemId) }
                guard imported else { return }
                try await self.followedSourceCoordinator?.setEntryState(id: entry.id, state: .imported)
                await self.performFollowedSourceRefresh(force: false, trigger: .localChange)
                self.reportConfirmation("Imported \(entry.title) into the library.")
            } catch {
                landedItemId = nil
                self.reportFailure(error, context: "Source entry import failed")
            }
        }
    }

    /// `then` runs after the unfollow has landed and the list is published, and only when it landed (#4285: a hide is
    /// written there, after the show has left the list the hide reconcile reads).
    func unfollowSource(id: String, then: (@MainActor () async -> Void)? = nil) {
        guard let coordinator = followedSourceCoordinator else { return }
        // The show leaves its follow lists with it (#4046). The member is read before the subscription goes.
        let member = feedSubscriptions.first { $0.id == id }.map { FollowListEditing.member(for: $0) }
        Task { [weak self] in
            let unfollowed: Void? = try? await coordinator.unfollow(subscriptionId: id)
            if unfollowed != nil, let member { await self?.removeFromFollowLists(member) }
            await self?.publishFeedSubscriptionsAfterChange()
            if unfollowed != nil { await then?() }
            await self?.performFollowedSourceRefresh(force: false, trigger: .localChange)
        }
    }
}
