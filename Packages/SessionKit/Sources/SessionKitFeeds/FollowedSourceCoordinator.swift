#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import SessionKit

public enum FollowedSourceError: Error, LocalizedError {
    case invalidURL
    case insecureURL
    case responseTooLarge
    case htmlResponseTooLarge
    case invalidResponse
    case noFeedCandidates
    /// The address answered 401 or 403 (#4176): a private feed turned the link down, or a public one turned a bot away.
    case refused

    public var errorDescription: String? {
        switch self {
        case .invalidURL: "Enter a valid feed URL."
        case .insecureURL: "Followed sources must use HTTPS."
        case .responseTooLarge: "The feed exceeds the \(FeedParserLimits.defaultMaximumMegabytes) MB safety limit."
        case .htmlResponseTooLarge: "The source website exceeds the 1 MB discovery limit. Try its RSS feed URL directly."
        case .invalidResponse: "The source did not return a supported feed."
        case .noFeedCandidates: "This website doesn't offer a feed Spoken Margins can follow."
        case .refused: "The feed turned this link down. Try again later, or for a paid show, copy a fresh RSS link from the creator\u{2019}s page."
        }
    }

    /// For diagnostics (#244): the case, not just the type name.
    public var diagnosticCode: String {
        switch self {
        case .invalidURL: "invalid_url"
        case .insecureURL: "insecure_url"
        case .responseTooLarge: "response_too_large"
        case .htmlResponseTooLarge: "html_response_too_large"
        case .invalidResponse: "invalid_response"
        case .noFeedCandidates: "no_feed_candidates"
        case .refused: "refused"
        }
    }
}

/// What `FollowedSourceCoordinator.publisherAudioLookup` found for a followed entry (#2024): the entry, confirmed when
/// the post page names its publisher's voice, and a short diagnostic token saying what happened.
public struct PublisherAudioLookup: Equatable, Sendable {
    public let entry: FeedEntry
    public let outcome: String
}

/// Why a publisher's post page is being read (#2368). Only a listener's own action, or the format check that runs
/// without any listener, may fetch one; an import that nobody asked for (Following's "Add every new item") reads the
/// feed and nothing else, and the page is looked up the first time the listener opens or plays the item.
public enum PublisherPageFetchTrigger: Sendable {
    /// The listener tapped Add, Add and open, or Play on this post.
    case listenerAction
    /// The scheduled Substack format check reads a handful of public pages.
    case formatCheck
    /// A refresh imported the entry by itself.
    case background
}

public actor FollowedSourceCoordinator {
    private static let maximumFeedBytes = FeedParserLimits.defaultMaximumBytes
    public static let maximumRetainedSuggestionsPerFeed = 25
    private let repository: any SessionRepository
    private let session: URLSession
    private let parser = FeedParser()
    public private(set) var contactedHosts: Set<String> = []
    /// What each discovery step saw on the last `discover`, for diagnostics (#244). Substack steps
    /// name hosts, so `failureDiagnostic` redacts them (#3548) before the line leaves this type.
    private(set) var lastDiscoveryTrace: [String] = []
    /// Where newly seen entries are logged as I4 `item_published` rows (#483).
    private let signals: ListeningSignalRecorder?
    /// Each followed show's artwork, in a side file beside the database (#773).
    private var artwork: FollowingArtworkStore
    /// The picture of each Library item that came from a followed feed, in a second side file (#3864).
    private var itemArtworkRecord: ItemArtworkFile
    /// `followedSites()`, kept between the reconciles of one round of feed refreshes; `itemArtwork` reads it afresh.
    private var cachedSites: [String: String]?
    /// The entry ids of one show that the listener's rules and Show less marks set aside (#4046): its stored episodes, the
    /// show. "Add everything new" leaves them out. Nil, as it is until the app passes the evaluator, sets nothing aside.
    public typealias SetAside = @Sendable ([FeedEntry], FeedSubscription) -> Set<String>
    private let setAside: SetAside?
    /// Whether the listener marked an episode "Not for me" (#4285): asked with the feed's normalized key and one of
    /// the episode's own keys (GUID, page address, audio address). A marked episode is saved as `.dismissed`, so
    /// unfollowing and following again, which deletes the stored entries, can't bring it back.
    private let suppressedEntry: (@Sendable (_ feedKey: String, _ entryKey: String) -> Bool)?
    /// What each page's own feed said about it this launch, keyed by `ArticleFeedAudioRules.pageKey` (#4640).
    private var articleFeedListings: [String: ArticleFeedListing] = [:]
    /// One discovery per link and membership rule at a time, so the Follow check and the article feed route share
    /// one set of fetches (#4640). Each entry keeps its page key, so the route can wait on a discovery started by the
    /// Follow check with the other membership rule.
    private var inFlightDiscoveries: [String: (pageKey: String?, task: Task<[SourceCandidateEvidence], Error>)] = [:]

    public init(repository: any SessionRepository, session: URLSession? = nil, artworkFile: URL? = nil,
                itemArtworkFile: URL? = nil, setAside: SetAside? = nil, signals: ListeningSignalRecorder?,
                suppressedEntry: (@Sendable (_ feedKey: String, _ entryKey: String) -> Bool)? = nil) {
        self.repository = repository
        self.setAside = setAside
        self.suppressedEntry = suppressedEntry
        self.artwork = FollowingArtworkStore(file: artworkFile)
        // Not read here: this init runs on the caller's thread, which is the main thread in the app. The first
        // call into the actor reads it.
        self.itemArtworkRecord = ItemArtworkFile(file: itemArtworkFile, deferringRead: true)
        self.signals = signals
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.httpMaximumConnectionsPerHost = 2
            configuration.timeoutIntervalForRequest = 20
            configuration.timeoutIntervalForResource = 90 // a 20 MB feed below 6 Mbit/s (#6929)
            configuration.urlCache = nil
            self.session = Self.boundedSession(configuration: configuration)
        }
    }

    /// The session `init` makes when none is passed: at most five redirects, each to an https address.
    /// Internal so tests can run the same rule over a stub protocol in `configuration` (#3817).
    static func boundedSession(configuration: URLSessionConfiguration) -> URLSession {
        URLSession(configuration: configuration, delegate: BoundedRedirectDelegate(maximumRedirects: 5), delegateQueue: nil)
    }

    public func follow(urlString: String) async throws -> FeedSubscription {
        let candidates = try await discover(urlString: urlString)
        guard let candidate = candidates.first else { throw FollowedSourceError.noFeedCandidates }
        return try await follow(candidate: candidate)
    }

    /// Follows a feed link once. A feed that is already followed keeps its subscription exactly
    /// as it is (mute state and inbox entries), so the drawer and OPML import can't duplicate it.
    public func followFeed(urlString: String) async throws -> FeedSubscription {
        guard let candidate = try await discover(urlString: urlString).first else { throw FollowedSourceError.noFeedCandidates }
        if let existing = try repository.loadFeedSubscriptions().first(where: { $0.source.id == candidate.source.id }) {
            return existing
        }
        return try await follow(candidate: candidate)
    }

    public func discover(urlString: String, requiringItemMembership: Bool = false) async throws -> [SourceCandidateEvidence] {
        let link = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = link + (requiringItemMembership ? "\u{1f}member" : "\u{1f}any")
        if let running = inFlightDiscoveries[key] { return try await running.task.value }
        let task = Task { try await self.runDiscovery(link: link, requiringItemMembership: requiringItemMembership) }
        inFlightDiscoveries[key] = (ArticleFeedAudioRules.pageKey(link), task)
        defer { inFlightDiscoveries[key] = nil }
        return try await task.value
    }

    private func runDiscovery(link: String, requiringItemMembership: Bool) async throws -> [SourceCandidateEvidence] {
        lastDiscoveryTrace = []
        guard let url = URL(string: link) else { throw FollowedSourceError.invalidURL }
        contactedHosts = []
        var directFetchRefused = false
        if url.scheme?.lowercased() == "https" {
            do {
                let parsed = try await fetch(url: url, subscription: nil)
                noteListing(.notAnArticlePage, for: [link])
                return [candidate(url: url, parsed: parsed, relation: "direct", confidence: 1)]
            } catch {
                lastDiscoveryTrace.append("direct: not a feed (\(Self.diagnosticCode(for: error)))")
                if case FollowedSourceError.refused = error { directFetchRefused = true }
            }
        }
        // A link the feed refused on a paid-show host (Patreon, Supercast, Memberful and the like) has nothing for
        // Substack's lookup to find, and that lookup would send the token to the host again (#4176). Any other
        // refused link, a Substack post page that turns a bot away included, still gets the lookup.
        if directFetchRefused, let host = url.host, ShareableLinkPolicy.shareableLink("https://\(host)/") == nil {
            throw FollowedSourceError.refused
        }
        // B2: a Substack post, home page, share link or profile names its publication by origin,
        // so old and tracked links need no feed membership. Other sites return nil here.
        if let substack = await substackCandidate(for: link) {
            noteListing(.notAnArticlePage, for: [link])
            return [substack]
        }
        // A refused link (#4176) may carry a listener's private token. HTML discovery would send the same address
        // again and then probe /feed, /rss and the rest, so the refusal ends the search here.
        if directFetchRefused { throw FollowedSourceError.refused }
        do {
            return try await genericDiscover(url: url, requiringItemMembership: requiringItemMembership)
        } catch {
            lastDiscoveryTrace.append("generic: \(Self.diagnosticCode(for: error))")
            throw error
        }
    }

    /// One line for diagnostics after a failed Follow (#244): the error case and what each discovery step saw.
    /// Hosts and handles are replaced with a placeholder (#3548), so the line never names a publisher.
    /// The `host=` word stays, now with a constant value, because the stamped line's prefix is matched in tests.
    public func failureDiagnostic(for error: Error) -> String {
        let steps = lastDiscoveryTrace.isEmpty ? "none" : DiagnosticsHostRedaction.redactingHosts(in: lastDiscoveryTrace.joined(separator: " | "))
        return "\(Self.diagnosticCode(for: error)) host=\(DiagnosticsHostRedaction.hostPlaceholder) steps=\(steps)"
    }

    public static func diagnosticCode(for error: Error) -> String {
        if let followError = error as? FollowedSourceError { return followError.diagnosticCode }
        if let parserError = error as? FeedParserError { return "feed_\(parserError)" }
        let nsError = error as NSError
        return "\(nsError.domain) \(nsError.code)"
    }

    private func genericDiscover(url: URL, requiringItemMembership: Bool) async throws -> [SourceCandidateEvidence] {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased() else { throw FollowedSourceError.insecureURL }
        contactedHosts.insert(host)
        let (html, finalURL) = try await fetchHTML(url: url)
        let pageKeys = Set([url.absoluteString, finalURL.absoluteString].compactMap(ArticleFeedAudioRules.pageKey))
        var listed: ParsedFeedItem?
        var everyAlternateParsed = true
        var evidence: [(URL, String, Double)] = Self.alternateFeedURLs(in: html, baseURL: url)
            .map { ($0, "html_alternate", 0.95) }
        for path in ["/feed", "/feed.xml", "/rss", "/atom.xml"] {
            if let candidate = URL(string: path, relativeTo: url)?.absoluteURL,
               candidate.host?.caseInsensitiveCompare(host) == .orderedSame,
               !evidence.contains(where: { $0.0 == candidate }) {
                evidence.append((candidate, "same_origin_heuristic", 0.55))
            }
        }
        var candidates: [SourceCandidateEvidence] = []
        var seenFeedContents = Set<String>()
        for (candidateURL, relation, confidence) in evidence.prefix(8) {
            guard let parsed = try? await fetch(url: candidateURL, subscription: nil) else {
                if relation == "html_alternate" { everyAlternateParsed = false }
                continue
            }
            // The article feed route (#4640): the item that is this page, whatever the membership rule decides below.
            if let match = ArticleFeedAudioRules.matchingItem(in: parsed.items, pageKeys: pageKeys),
               listed?.enclosureURL == nil {
                listed = match
            }
            // Discovery is evidence of membership, not merely a feed on the
            // same host. Unmatched heuristics must never become follow consent.
            guard !requiringItemMembership || parsed.items.contains(where: {
                Self.itemURLKey($0.url) == Self.itemURLKey(url.absoluteString)
                    || Self.itemURLKey($0.audioURL) == Self.itemURLKey(url.absoluteString)
            }) else { continue }
            // Alternate feed formats can have different URLs but the same entries.
            // Compare actual membership, never publication title alone.
            let entryURLs = Set(parsed.items.compactMap { Self.itemURLKey($0.url) }).sorted()
            if !entryURLs.isEmpty {
                let contentKey = entryURLs.joined(separator: "\n")
                guard seenFeedContents.insert(contentKey).inserted else { continue }
            }
            let found = candidate(url: candidateURL, parsed: parsed, relation: relation, confidence: confidence)
            if !candidates.contains(where: { $0.source.id == found.source.id }) {
                candidates.append(found)
            }
        }
        if let listed {
            noteListing(.listed(listed), for: [url.absoluteString, finalURL.absoluteString])
        } else if everyAlternateParsed {
            noteListing(.notListed, for: [url.absoluteString, finalURL.absoluteString])
        }
        guard !candidates.isEmpty else { throw FollowedSourceError.noFeedCandidates }
        return candidates
    }

    private func noteListing(_ listing: ArticleFeedListing, for addresses: [String]) {
        for key in addresses.compactMap(ArticleFeedAudioRules.pageKey) { articleFeedListings[key] = listing }
    }

    /// The article feed route (#4640): whether this article's own feed lists it with audio that may play beside it.
    /// It reads what the Follow check's discovery saw for the page, and runs that discovery itself (the same requests,
    /// shared when one is already running) only when nothing is known yet. The rules run on every call, because each
    /// caller passes its own word count. `requiringItemMembership` should be the one the Follow check uses for the
    /// same item, so a discovery already running for it is shared rather than repeated; the listing it records is the
    /// same under either rule.
    public func articleFeedAudio(pageURL: URL, bodyWordCount: Int?, requiringItemMembership: Bool = true) async -> ArticleFeedAudioOutcome {
        guard let key = ArticleFeedAudioRules.pageKey(pageURL.absoluteString) else { return .none(reason: "invalid_url") }
        func evaluated() -> ArticleFeedAudioOutcome? {
            articleFeedListings[key].map {
                ArticleFeedAudioRules.evaluate(listing: $0, pageURL: pageURL, bodyWordCount: bodyWordCount)
            }
        }
        if let known = evaluated() { return known }
        for running in inFlightDiscoveries.values where running.pageKey == key { _ = try? await running.task.value }
        if let known = evaluated() { return known }
        do {
            _ = try await discover(urlString: pageURL.absoluteString, requiringItemMembership: requiringItemMembership)
        } catch {
            if let known = evaluated() { return known }
            return Self.articleFeedOutcome(for: error)
        }
        // Discovery found feeds, but one the page links could not be read, so "not listed" is not settled.
        return evaluated() ?? .none(reason: "feed_unreadable")
    }

    static func articleFeedOutcome(for error: Error) -> ArticleFeedAudioOutcome {
        switch error {
        case FollowedSourceError.noFeedCandidates: return .none(reason: "no_feed")
        case FollowedSourceError.refused: return .none(reason: "refused")
        case FollowedSourceError.insecureURL, FollowedSourceError.invalidURL: return .none(reason: "invalid_url")
        case let urlError as URLError: return .failed("url_error_\(urlError.code.rawValue)")
        default:
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain { return .failed("url_error_\(nsError.code)") }
            return .failed(diagnosticCode(for: error))
        }
    }

    private static func itemURLKey(_ raw: String?) -> String? {
        guard let raw, var url = URLComponents(string: raw) else { return nil }
        url.fragment = nil
        url.host = url.host?.lowercased()
        url.scheme = url.scheme?.lowercased()
        return url.string
    }

    public func follow(candidate: SourceCandidateEvidence) async throws -> FeedSubscription {
        guard let url = URL(string: candidate.source.canonicalURL) else { throw FollowedSourceError.invalidURL }
        let parsed = try await fetch(url: url, subscription: nil)
        let host = url.host?.lowercased() ?? candidate.source.host
        let canonical = URL(string: parsed.feedURL ?? url.absoluteString) ?? url
        let identity = sourceIdentity(for: canonical)
        let sourceId = identity.id
        // Following a feed again keeps its new-item choice (#466) and its follow moment (#1589):
        // a feed already followed has no new back catalogue, and its waiting entries stay New.
        let previous = try repository.loadFeedSubscriptions().first { $0.id == "subscription-\(sourceId)" }
        let previousPolicy = previous?.newItemPolicy
        let subscription = FeedSubscription(
            id: "subscription-\(sourceId)",
            source: SourceIdentity(
                id: sourceId,
                kind: parsed.items.contains(where: { $0.audioURL != nil }) ? .podcastFeed : .articleFeed,
                canonicalURL: identity.canonicalURL,
                host: canonical.host?.lowercased() ?? host,
                title: parsed.title
            ),
            createdAt: previous?.createdAt ?? Date(),
            newItemPolicy: previousPolicy
        )
        try repository.saveFeedSubscription(subscription)
        // What a feed has the first time it is followed is its back catalogue: only entries it
        // publishes after this moment are New (#1589). The entries are kept, stamped with it.
        try save(entries: parsed.items, subscription: subscription, followMoment: previous == nil ? subscription.createdAt : nil)
        artwork.recordFeedArtwork(parsed.imageURL, for: subscription.id)
        cachedSites = nil // a new show brings its site
        recordItemArtwork(parsed, subscriptionID: subscription.id)
        return subscription
    }

    private func candidate(url: URL, parsed: ParsedFeed, relation: String, confidence: Double) -> SourceCandidateEvidence {
        let canonical = URL(string: parsed.feedURL ?? url.absoluteString) ?? url
        let identity = sourceIdentity(for: canonical)
        let sourceId = identity.id
        return SourceCandidateEvidence(
            id: "candidate-\(sourceId)",
            source: SourceIdentity(
                id: sourceId,
                kind: parsed.items.contains(where: { $0.audioURL != nil }) ? .podcastFeed : .articleFeed,
                canonicalURL: identity.canonicalURL,
                host: canonical.host?.lowercased() ?? url.host?.lowercased() ?? "unknown",
                title: parsed.title
            ),
            evidenceURL: url.absoluteString,
            relation: relation,
            confidence: confidence
        )
    }

    /// The source a feed address names. A show followed before #6442 may be stored under the http form of an address
    /// that is now upgraded to https; it keeps its id and stored address, so following it again finds it rather than
    /// making a second show with no New entries. Its refreshes still fetch over https (`fetch`).
    private func sourceIdentity(for canonical: URL) -> (id: String, canonicalURL: String) {
        let id = "source-\(Self.digest(canonical.absoluteString.lowercased()))"
        guard let twin = FeedHTTPSUpgrade.httpTwin(canonical.absoluteString),
              let subscriptions = try? repository.loadFeedSubscriptions(),
              !subscriptions.contains(where: { $0.source.id == id }) else { return (id, canonical.absoluteString) }
        let twinID = "source-\(Self.digest(twin.lowercased()))"
        guard let legacy = subscriptions.first(where: { $0.source.id == twinID }) else { return (id, canonical.absoluteString) }
        return (twinID, legacy.source.canonicalURL)
    }

    /// How many feeds `refreshStale` fetches at once (#4388). The default session also allows two connections per host.
    public static let maximumConcurrentRefreshes = 4

    /// Returns the entries that feeds set to "Add every new item" want added to the Library (#466).
    /// They stay unseen here; the caller imports them, which marks them imported.
    /// Stale feeds are fetched `maximumConcurrentRefreshes` at a time; the saves still happen one after another on this
    /// actor, and the entries come back in the feeds' order (#4388). `scope` can leave feeds out of this pass, and they
    /// stay stale.
    @discardableResult
    public func refreshStale(now: Date = Date(), minimumAge: TimeInterval = 6 * 60 * 60, force: Bool = false,
                             scope: FeedRefreshScope = .allFeeds,
                             maximumConcurrent: Int = FollowedSourceCoordinator.maximumConcurrentRefreshes) async -> [FeedEntry] {
        let subscriptions = (try? repository.loadFeedSubscriptions()) ?? []
        // The entries are read only for a scope that ranks shows by them; the full pass never needs them.
        let inScope = scope == .allFeeds ? nil
            : scope.subscriptionIDs(subscriptions: subscriptions, entries: (try? repository.loadFeedEntries(subscriptionId: nil)) ?? [])
        let due = subscriptions.filter { subscription in
            if let inScope, !inScope.contains(subscription.id) { return false }
            return force || subscription.lastRefreshAt.map({ now.timeIntervalSince($0) >= minimumAge }) ?? true
        }
        // A background refresh that iOS cuts short starts no more feeds, instead of failing every feed left (#170).
        let added = await BoundedConcurrency.map(due, limit: maximumConcurrent) { [self] subscription in
            await refresh(subscription, now: now)
        }
        return added.flatMap { $0 ?? [] }
    }

    public func entries() throws -> [FeedEntry] {
        let muted = Set(try repository.loadFeedSubscriptions().filter { $0.state == .muted }.map(\.id))
        return try repository.loadFeedEntries(subscriptionId: nil)
            .filter { !muted.contains($0.subscriptionId) && $0.state != .dismissed && $0.state != .imported }
            .sorted {
                if $0.publishedAt != $1.publishedAt { return ($0.publishedAt ?? .distantPast) > ($1.publishedAt ?? .distantPast) }
                return $0.id < $1.id
            }
    }

    public func setEntryState(id: String, state: FeedEntryState) throws {
        guard var entry = try repository.loadFeedEntries(subscriptionId: nil).first(where: { $0.id == id }) else { return }
        entry.state = state
        try repository.saveFeedEntry(entry)
    }

    /// Dismisses `id` and returns the state it had, for Undo (#477). Nil when there is no such entry
    /// or it was already dismissed, so there is nothing to undo.
    public func dismissEntry(id: String) throws -> FeedEntryState? {
        guard let entry = try repository.loadFeedEntries(subscriptionId: nil).first(where: { $0.id == id }),
              entry.state != .dismissed else { return nil }
        try setEntryState(id: id, state: .dismissed)
        return entry.state
    }

    /// Puts an entry dismissed by `dismissEntry` back in the state it had (#477). It does nothing if
    /// the entry has moved on since, for instance imported from another screen.
    public func undoDismissEntry(id: String, restoring previous: FeedEntryState) throws {
        guard let entry = try repository.loadFeedEntries(subscriptionId: nil).first(where: { $0.id == id }),
              entry.state == .dismissed else { return }
        try setEntryState(id: id, state: previous)
    }

    /// Dismisses every entry in `ids` that is not dismissed already, for "Clear" on the New list
    /// (#1589). Returns the state each had, for one Undo. Imported entries stay imported.
    public func dismissEntries(ids: [String]) throws -> [String: FeedEntryState] {
        let wanted = Set(ids)
        var previous: [String: FeedEntryState] = [:]
        for var entry in try repository.loadFeedEntries(subscriptionId: nil)
        where wanted.contains(entry.id) && entry.state != .dismissed && entry.state != .imported {
            previous[entry.id] = entry.state
            entry.state = .dismissed
            try repository.saveFeedEntry(entry)
        }
        return previous
    }

    /// Puts entries cleared by `dismissEntries` back in the state each had. One that has moved on
    /// since, for instance imported from another screen, is left alone.
    public func undoDismissEntries(restoring previous: [String: FeedEntryState]) throws {
        for var entry in try repository.loadFeedEntries(subscriptionId: nil)
        where entry.state == .dismissed {
            guard let state = previous[entry.id] else { continue }
            entry.state = state
            try repository.saveFeedEntry(entry)
        }
    }

    /// An ambiguous enclosure remains a podcast if corroboration fails. Public page metadata
    /// identifies narration without extracting or replacing subscriber feed text.
    public func publisherAudioEntry(for entry: FeedEntry, trigger: PublisherPageFetchTrigger) async -> FeedEntry {
        await publisherAudioLookup(for: entry, trigger: trigger).entry
    }

    /// `publisherAudioEntry`, with a short token saying what the lookup found or why it kept no publisher voice,
    /// for the `followedPublisherAudio` diagnostic (#2024). Tokens carry no address or page text.
    public func publisherAudioLookup(for entry: FeedEntry, trigger: PublisherPageFetchTrigger) async -> PublisherAudioLookup {
        if entry.publisherNarrationConfirmed == true {
            return PublisherAudioLookup(entry: entry, outcome: "already_confirmed")
        }
        // No page is read for an import the listener didn't start (#2368); opening the item looks it up then.
        if trigger == .background, entry.publisherPlatform == "substack" {
            return PublisherAudioLookup(entry: entry, outcome: "deferred_until_opened")
        }
        guard entry.publisherPlatform == "substack" else {
            return PublisherAudioLookup(entry: entry, outcome: "not_substack:\(entry.publisherPlatform == nil ? "none" : "other")")
        }
        let words = entry.bodyWordCount ?? 0
        guard words >= PublisherAudioDetector.minimumBodyWords else {
            return PublisherAudioLookup(entry: entry, outcome: "short_body:\(entry.bodyWordCount.map(String.init) ?? "unknown")")
        }
        guard let url = Self.validHTTPSURL(entry.canonicalURL) else {
            return PublisherAudioLookup(entry: entry, outcome: "invalid_url")
        }
        let html: String
        do {
            let page = try await loadHTML(url: url)
            guard (200..<300).contains(page.status) else {
                return PublisherAudioLookup(entry: entry, outcome: "fetch_failed:http_\(page.status)")
            }
            guard let text = page.html else { return PublisherAudioLookup(entry: entry, outcome: "fetch_failed:too_large") }
            html = text
        } catch {
            let token = (error as? URLError).map { "url_error_\($0.code.rawValue)" } ?? String(describing: type(of: error))
            return PublisherAudioLookup(entry: entry, outcome: "fetch_failed:\(token)")
        }
        guard let confirmed = PublisherNarrationEvidence.confirmedEntry(entry, html: html) else {
            let found = PublisherNarrationEvidence.voiceover(inPostPage: html) ?? PublisherNarrationEvidence.generatedVoice(inPostPage: html)
            let reason = found == nil ? PublisherNarrationEvidence.absence(inPostPage: html) : "url_mismatch"
            return PublisherAudioLookup(entry: entry, outcome: "none:\(reason)")
        }
        // A refresh, dismissal or unfollow may finish while the page request awaits. Cache only
        // against the unchanged entry, so corroboration cannot restore a removed/stale row.
        try? PublisherNarrationEvidence.cache(confirmed, replacing: entry, in: repository)
        return PublisherAudioLookup(entry: confirmed, outcome: confirmed.publisherNarrationGenerated == true ? "found:generated_voice" : "found:voiceover")
    }

    /// How Following adds `entry` (#641). For an entry that could be an episode, this looks up its
    /// audio, refetching the feed for an older entry saved without its enclosure.
    public func importRoute(for entry: FeedEntry, subscriptionKind: SourceIdentityKind) async throws -> FollowedEntryImportRoute {
        guard FollowedEntryImportRoute.needsAudioLookup(for: entry, subscriptionKind: subscriptionKind) else { return .article }
        let known = try await audio(for: entry)
        return FollowedEntryImportRoute.route(for: entry, subscriptionKind: subscriptionKind, audio: known)
    }

    public func playableAudioURL(for entry: FeedEntry) async throws -> String? {
        guard case .found(let audioURL) = try await audio(for: entry) else { return nil }
        return Self.validHTTPSURL(audioURL)?.absoluteString
    }

    /// The entry's audio: its stored https enclosure, or the one the feed lists for it now (saved
    /// on the entry). The feed listing the entry with no audio at all marks a text-only post.
    public func audio(for entry: FeedEntry) async throws -> FollowedEntryAudio {
        if let audioURL = Self.validHTTPSURL(entry.audioURL) {
            return .found(audioURL.absoluteString)
        }
        let stored = FollowedEntryAudio.stored(in: entry)
        guard let subscription = try repository.loadFeedSubscriptions().first(where: { $0.id == entry.subscriptionId }),
              subscription.source.kind == .podcastFeed,
              let feedURL = URL(string: subscription.source.canonicalURL) else {
            return stored
        }
        let parsed = try await fetch(url: feedURL, subscription: nil)
        guard let match = parsed.items.first(where: { item in
            item.url == entry.canonicalURL
                || (item.title == entry.title && item.publishedAt == entry.publishedAt)
        }) else {
            return stored
        }
        guard let audioURL = Self.validHTTPSURL(match.audioURL) else {
            return entry.audioURL == nil && match.audioURL == nil ? .noneInFeed : stored
        }
        var updated = entry
        updated.audioURL = audioURL.absoluteString
        try repository.saveFeedEntry(updated)
        return .found(audioURL.absoluteString)
    }

    public func setNewItemPolicy(subscriptionId: String, policy: FeedNewItemPolicy) throws {
        guard var subscription = try repository.loadFeedSubscriptions().first(where: { $0.id == subscriptionId }) else { return }
        subscription.newItemPolicy = policy
        try repository.saveFeedSubscription(subscription)
    }

    public func setMuted(subscriptionId: String, muted: Bool) throws {
        guard var subscription = try repository.loadFeedSubscriptions().first(where: { $0.id == subscriptionId }) else { return }
        subscription.state = muted ? .muted : .active
        try repository.saveFeedSubscription(subscription)
    }

    public func unfollow(subscriptionId: String) throws {
        for entry in try repository.loadFeedEntries(subscriptionId: subscriptionId) where entry.state != .imported {
            try repository.deleteFeedEntry(id: entry.id)
        }
        try repository.deleteFeedSubscription(id: subscriptionId)
        cachedSites = nil
        // Library items from this show take their pictures before the show's entries and image go.
        reconcileItemArtwork()
        itemArtworkRecord.update { $0.removeEntries(subscriptionID: subscriptionId) }
        artwork.remove(subscriptionID: subscriptionId)
    }

    /// The Library's item pictures (#3864). Gives Library items that came from a followed feed their entry's own
    /// image and the show's image, which also covers items added before this build, and drops records of items
    /// no longer in the Library. Reads the item list and writes one small file; nothing is fetched and no item
    /// changes. Run after launch, off the main thread; an actor call is.
    ///
    /// `pageImages` are article pages' own pictures (`og:image`), by page address, read when the listener added them;
    /// each becomes the own image of the item at that address (#5651).
    ///
    /// `importedItems` are podcast imports' pictures by new item id, from the resolved link (#6025): recorded for the item
    /// itself, so an episode added from Apple Podcasts or a feed link shows its picture without its show being followed.
    public func itemArtwork(catalog: SourceCatalog? = nil, pageImages: [String: String] = [:],
                            importedItems: [String: ItemArtworkStore.ImportedArt] = [:]) -> ItemArtworkStore {
        _ = followingArtwork(catalog: catalog)
        itemArtworkRecord.loadIfNeeded()
        if !pageImages.isEmpty {
            itemArtworkRecord.update { store in
                for (page, image) in pageImages { store.recordPageImage(pageURL: page, imageURL: image) }
            }
        }
        if !importedItems.isEmpty {
            itemArtworkRecord.update { store in
                for (id, art) in importedItems {
                    store.recordItem(id: id, itemImageURL: art.itemImageURL, sourceImageURL: art.showImageURL)
                }
            }
        }
        recordStoredEntries()
        cachedSites = nil
        reconcileItemArtwork()
        return itemArtworkRecord.store
    }

    /// Which show each stored entry belongs to, from the entries already saved (their GUID and address), so an item
    /// from before this build finds its show before any feed has refreshed, offline, or after its episode left the
    /// feed's current items. Images are not known here (the entry rows keep none), so this adds the mapping only.
    private func recordStoredEntries() {
        guard let subscriptions = try? repository.loadFeedSubscriptions() else { return }
        for subscription in subscriptions {
            guard let stored = try? repository.loadFeedEntries(subscriptionId: subscription.id) else { continue }
            let entries = stored.map { ItemArtworkStore.EntryImage(guid: $0.episodeGUID, url: $0.canonicalURL, imageURL: nil) }
            itemArtworkRecord.update { $0.recordEntries(entries, subscriptionID: subscription.id, showTitle: subscription.source.title) }
        }
    }

    private func recordItemArtwork(_ parsed: ParsedFeed, subscriptionID: String) {
        let entries = parsed.items.map { ItemArtworkStore.EntryImage(guid: $0.guid, url: $0.url, imageURL: $0.imageURL) }
        itemArtworkRecord.update { $0.recordEntries(entries, subscriptionID: subscriptionID, showTitle: parsed.title) }
        reconcileItemArtwork()
    }

    private func reconcileItemArtwork() {
        let keys: [ItemArtworkStore.ItemKey]?
        if let lister = repository as? any ItemArtworkKeyListing {
            keys = try? lister.listItemArtworkKeys()
        } else {
            keys = (try? repository.listItems(includeDeleted: true))?.map(ItemArtworkStore.ItemKey.init)
        }
        guard let items = keys else { return }
        let following = artwork.cache
        let sites = cachedSites ?? followedSites()
        cachedSites = sites
        itemArtworkRecord.update { $0.reconcile(items: items, following: following, sites: sites) }
    }

    /// The site each followed show is on, for an article from that site that isn't one of the feed's entries (#5651):
    /// its feed's host, and a host that holds at least half its entries' pages (`ItemArtworkStore.ownSites`), so a
    /// link blog or a show linking to YouTube claims nothing. Shared and platform hosts go in `ItemArtworkStore.sites`.
    private func followedSites() -> [String: String] {
        guard let subscriptions = try? repository.loadFeedSubscriptions() else { return [:] }
        var hosts: [String: Set<String>] = [:]
        for subscription in subscriptions {
            let pages = ((try? repository.loadFeedEntries(subscriptionId: subscription.id)) ?? []).map(\.canonicalURL)
            hosts[subscription.id] = ItemArtworkStore.ownSites(feedURL: subscription.source.canonicalURL, entryPages: pages)
        }
        return ItemArtworkStore.sites(hosts)
    }

    /// Following rows' artwork (#773): drops shows no longer followed and records the catalog's
    /// artwork for followed shows it lists.
    public func followingArtwork(catalog: SourceCatalog? = nil) -> FollowingArtworkCache {
        if let subscriptions = try? repository.loadFeedSubscriptions() {
            artwork.reconcile(with: subscriptions, catalog: catalog)
        }
        return artwork.cache
    }

    private func refresh(_ original: FeedSubscription, now: Date) async -> [FeedEntry] {
        var subscription = original
        var toAdd: [FeedEntry] = []
        do {
            let parsed = try await fetch(url: URL(string: subscription.source.canonicalURL)!, subscription: subscription)
            // Mute and the new-item choice may have changed during the fetch; the latest ones win.
            // An unfollow during the fetch wins too: nothing is saved or added.
            guard let current = try repository.loadFeedSubscriptions().first(where: { $0.id == subscription.id }) else { return [] }
            subscription.state = current.state
            subscription.newItemPolicy = current.newItemPolicy
            let saved = try save(entries: parsed.items, subscription: subscription)
            artwork.recordFeedArtwork(parsed.imageURL, for: subscription.id)
            recordItemArtwork(parsed, subscriptionID: subscription.id)
            // A muted feed adds nothing on its own.
            toAdd = FeedNewItemPolicy.entriesToAdd(
                new: saved.entries, existing: saved.previous,
                policy: subscription.state == .muted ? nil : subscription.newItemPolicy
            )
            // Old episodes that only moved into the kept window because the feed's dates became readable are not new
            // (#6441), nor are the old episodes of a feed listed oldest first that the parser kept over its first 200
            // (#6464): the first refresh after that fix shows up to 25 episodes the listener never saw. Only those
            // episodes, and every episode of that one date-change refresh, are held to the cutoff; every other unknown
            // episode is added whatever its date.
            if !toAdd.isEmpty {
                var parsedDates: [String: Date] = [:]
                for item in parsed.items {
                    if let date = item.publishedAt { parsedDates[Self.entryID(subscriptionID: subscription.id, itemID: item.id)] = date }
                }
                let datesChanged = FeedAutoAddWindow.datesBecameReadable(previous: saved.previous, parsedPublishedAt: parsedDates)
                let keptOverFileOrder = Set(parsed.itemIDsKeptOverFileOrder.map {
                    Self.entryID(subscriptionID: subscription.id, itemID: $0)
                })
                toAdd = FeedAutoAddWindow.entriesToAdd(
                    toAdd, subscription: subscription, datesBecameReadable: datesChanged, keptOverFileOrder: keptOverFileOrder
                )
            }
            // An episode a rule skips, or the listener marked Show less, stays in Following but is not added on its own.
            // The stored episodes are what `save` just wrote plus the ones it kept from before (imported and dismissed
            // tombstones), so there is no second read that could fail and drop an episode for good.
            if !toAdd.isEmpty, let setAside {
                let retained = Set(saved.entries.map(\.id))
                let kept = saved.previous.filter { !retained.contains($0.id) && $0.state != .unseen && $0.state != .seen }
                let skipped = setAside(saved.entries + kept, subscription)
                toAdd.removeAll { skipped.contains($0.id) }
            }
            subscription.lastRefreshAt = now
            try repository.saveFeedSubscription(subscription)
            try repository.saveFeedRefreshState(FeedRefreshState(
                id: "refresh-\(subscription.id)",
                subscriptionId: subscription.id,
                status: .succeeded,
                checkedAt: now,
                redactedHost: subscription.source.host
            ))
        } catch let error as HTTPNotModified {
            subscription.lastRefreshAt = now
            try? repository.saveFeedSubscription(subscription)
            try? repository.saveFeedRefreshState(FeedRefreshState(
                id: "refresh-\(subscription.id)", subscriptionId: subscription.id,
                status: .notModified, checkedAt: now, redactedHost: subscription.source.host,
                errorCode: error.localizedDescription
            ))
        } catch {
            // A refresh iOS cut short is not a failed feed; it stays stale and is tried again (#170).
            if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled { return toAdd }
            try? repository.saveFeedRefreshState(FeedRefreshState(
                id: "refresh-\(subscription.id)", subscriptionId: subscription.id,
                status: .failed, checkedAt: now, redactedHost: subscription.source.host,
                errorCode: String(describing: type(of: error))
            ))
        }
        return toAdd
    }

    /// What a failing HTTP status means to the listener: 401 and 403 are the address being turned down (#4176).
    private static func error(forStatus status: Int) -> FollowedSourceError {
        status == 401 || status == 403 ? .refused : .invalidResponse
    }

    private func fetch(url requested: URL, subscription: FeedSubscription?) async throws -> ParsedFeed {
        // A show stored under an http address before #6442 is fetched over https, like every other follow request.
        let url = FeedHTTPSUpgrade.url(requested)
        if let host = url.host?.lowercased() { contactedHosts.insert(host) }
        var request = URLRequest(url: url)
        request.setValue("application/rss+xml, application/atom+xml, application/feed+json, application/json, application/xml, text/xml", forHTTPHeaderField: "Accept")
        if let etag = subscription?.etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        if let modified = subscription?.lastModified { request.setValue(modified, forHTTPHeaderField: "If-Modified-Since") }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw FollowedSourceError.invalidResponse }
        if http.statusCode == 304 { throw HTTPNotModified() }
        guard (200..<300).contains(http.statusCode) else { throw Self.error(forStatus: http.statusCode) }
        guard data.count <= Self.maximumFeedBytes else { throw FollowedSourceError.responseTooLarge }
        var parsed = try parser.parse(data: data, contentType: http.value(forHTTPHeaderField: "Content-Type"))
        // RSS often omits a self link. Redirect aliases must use the final
        // response URL, otherwise /feed and /rss become separate sources.
        let responseURL = http.url ?? url
        // A plain http self link (FeedBurner's copy of a Blogger feed names `http://www.blogger.com/feeds/...`)
        // becomes https, or the follow would fetch it again over http and store it so (#6442).
        parsed.feedURL = FeedHTTPSUpgrade.string(parsed.feedURL.flatMap {
            URL(string: $0, relativeTo: responseURL)?.absoluteURL.absoluteString
        } ?? responseURL.absoluteString)
        return parsed
    }

    private func substackCandidate(for link: String) async -> SourceCandidateEvidence? {
        let resolver = SubstackPublicationResolver { url, kind in
            try await self.substackFetch(url: url, kind: kind)
        }
        let resolution = await resolver.resolveExplained(link)
        lastDiscoveryTrace.append(contentsOf: resolution.trace.map { "substack: \($0)" })
        guard let publication = resolution.publication,
              let feedURL = URL(string: publication.feedURL) else { return nil }
        return candidate(
            url: feedURL,
            parsed: publication.feed,
            relation: publication.isCertain ? publication.kind.rawValue : SourceCandidateEvidence.substackProfileRelation,
            confidence: publication.confidence
        )
    }

    /// Substack probes read /feed and substack.com pages only. Pages are capped higher than the
    /// generic 1 MB discovery limit because only their final URL and headers matter.
    private func substackFetch(url: URL, kind: SubstackFetchKind) async throws -> SubstackFetchResponse {
        if let host = url.host?.lowercased() { contactedHosts.insert(host) }
        var request = URLRequest(url: url)
        request.setValue(
            kind == .feed
                ? "application/rss+xml, application/atom+xml, application/feed+json, application/json, application/xml, text/xml"
                : "text/html, application/xhtml+xml",
            forHTTPHeaderField: "Accept"
        )
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw FollowedSourceError.invalidResponse }
        guard data.count <= (kind == .feed ? Self.maximumFeedBytes : 4 * 1_024 * 1_024) else {
            throw FollowedSourceError.responseTooLarge
        }
        var headers: [String: String] = [:]
        for (name, value) in http.allHeaderFields {
            headers[String(describing: name).lowercased()] = String(describing: value)
        }
        return SubstackFetchResponse(url: http.url ?? url, status: http.statusCode, headers: headers, body: data)
    }

    /// The page's text and the address it ended at after redirects.
    private func fetchHTML(url: URL) async throws -> (html: String, finalURL: URL) {
        let page = try await loadHTML(url: url)
        guard (200..<300).contains(page.status) else { throw Self.error(forStatus: page.status) }
        guard let html = page.html else { throw FollowedSourceError.htmlResponseTooLarge }
        return (html, page.finalURL)
    }

    /// The page's HTTP status and its text, or nil text past the 1 MB limit.
    private func loadHTML(url: URL) async throws -> (status: Int, html: String?, finalURL: URL) {
        var request = URLRequest(url: url)
        request.setValue("text/html, application/xhtml+xml", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw FollowedSourceError.invalidResponse }
        return (http.statusCode, data.count <= 1 * 1_024 * 1_024 ? String(decoding: data, as: UTF8.self) : nil, http.url ?? url)
    }

    private static func alternateFeedURLs(in html: String, baseURL: URL) -> [URL] {
        let pattern = #"<link\b[^>]*\brel\s*=\s*['\"][^'\"]*alternate[^'\"]*['\"][^>]*>"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        let range = NSRange(html.startIndex..<html.endIndex, in: html)
        var results: [URL] = []
        // The type is checked before the cap (#4640): a multilingual page lists dozens of `hreflang` page alternates,
        // and taking the first 8 links before checking their type hid its feed link.
        for match in regex.matches(in: html, range: range) {
            if results.count >= 8 { break }
            guard let swiftRange = Range(match.range, in: html) else { continue }
            let tag = String(html[swiftRange])
            guard tag.range(of: #"type\s*=\s*['\"](?:application/(?:rss\+xml|atom\+xml|feed\+json|json)|text/xml)['\"]"#, options: [.regularExpression, .caseInsensitive]) != nil,
                  let hrefRange = tag.range(of: #"href\s*=\s*['\"][^'\"]+['\"]"#, options: [.regularExpression, .caseInsensitive]) else { continue }
            let attribute = String(tag[hrefRange])
            guard let firstQuote = attribute.firstIndex(where: { $0 == "\"" || $0 == "'" }),
                  let lastQuote = attribute.lastIndex(where: { $0 == "\"" || $0 == "'" }),
                  firstQuote < lastQuote else { continue }
            let value = String(attribute[attribute.index(after: firstQuote)..<lastQuote])
            // A page that links its feed over http is offered the https address (#6442).
            guard let linked = URL(string: value, relativeTo: baseURL)?.absoluteURL else { continue }
            let url = FeedHTTPSUpgrade.url(linked)
            guard url.scheme?.lowercased() == "https" else { continue }
            if !results.contains(url) { results.append(url) }
        }
        return results
    }

    /// Returns the retained entries as saved, and the entries the feed had before this save.
    @discardableResult
    private func save(entries: [ParsedFeedItem], subscription: FeedSubscription, followMoment: Date? = nil) throws -> (entries: [FeedEntry], previous: [FeedEntry]) {
        let existingEntries = try repository.loadFeedEntries(subscriptionId: subscription.id)
        let existing = Dictionary(uniqueKeysWithValues: existingEntries.map { ($0.id, $0) })
        let retainedItems = entries.enumerated()
            .sorted { lhs, rhs in
                switch (lhs.element.publishedAt, rhs.element.publishedAt) {
                case let (left?, right?) where left != right:
                    return left > right
                case (_?, nil):
                    return true
                case (nil, _?):
                    return false
                default:
                    return lhs.offset < rhs.offset
                }
            }
            .prefix(Self.maximumRetainedSuggestionsPerFeed)
            .map { $0.element }
        let retainedIDs = Set(retainedItems.map { Self.entryID(subscriptionID: subscription.id, itemID: $0.id) })

        let seenAt = Date()
        let feedKey = FeedURLKey.make(subscription.source.canonicalURL)
        let feedIsPrivate = ShareableLinkPolicy.shareableLink(subscription.source.canonicalURL) == nil
        var saved: [FeedEntry] = []
        for item in retainedItems {
            let id = Self.entryID(subscriptionID: subscription.id, itemID: item.id)
            var entry = FeedEntry(
                id: id,
                subscriptionId: subscription.id,
                canonicalURL: item.url,
                audioURL: Self.validHTTPSURL(item.audioURL)?.absoluteString,
                title: item.title,
                author: item.author,
                summary: item.summary,
                publishedAt: item.publishedAt,
                state: existing[id]?.state ?? .unseen,
                bodyWordCount: PublisherAudioDetector.bodyWordCount(of: item),
                fullBody: item.content,
                publisherPlatform: item.publisherPlatform,
                audioDurationMs: item.durationMs,
                episodeGUID: item.guid,
                firstSeenAt: FollowBaseline.firstSeenAt(existing: existing[id], followMoment: followMoment, now: seenAt)
            )
            // Where the episode came from, carried to the item it is added as (#5340).
            // false is an answer too: this read found no block, which lifts one the item carries (#6109).
            entry.publisherBlocked = item.publisherBlocked
            if feedIsPrivate { entry.fromPrivateFeed = true }
            if !item.transcriptLinks.isEmpty { entry.transcriptLinks = item.transcriptLinks } // #6159
            if let chapters = item.descriptionChapters { entry.descriptionChapters = chapters } // #6304
            // Before anything reads the state (Add every new item takes `.unseen` entries only). An episode the
            // listener already added stays imported.
            if entry.state != .imported, entry.state != .dismissed, isMarkedNotForMe(entry, feedKey: feedKey) {
                entry.state = .dismissed
            }
            try repository.saveFeedEntry(entry)
            saved.append(entry)
            // Every retained entry, stored or not: the recorder publishes each one once, so entries
            // saved before this build (or before a re-follow) still get their publication row.
            signals?.record(.itemPublished, source: ListeningSignalContext.source(for: subscription), item: ListeningSignalContext.item(for: entry, seenAt: seenAt, durationMs: item.durationMs), at: seenAt)
        }

        for entry in existingEntries where !retainedIDs.contains(entry.id) {
            // Imported and dismissed entries are suppression tombstones, not Quick Add
            // suggestions. Keep them so an older episode cannot reappear later.
            guard entry.state == .unseen || entry.state == .seen else { continue }
            try repository.deleteFeedEntry(id: entry.id)
        }
        return (saved, existingEntries)
    }

    private func isMarkedNotForMe(_ entry: FeedEntry, feedKey: String?) -> Bool {
        guard let suppressedEntry, let feedKey else { return false }
        return NotForMeStore.entryKeys(guid: entry.episodeGUID, canonicalURL: entry.canonicalURL, audioURL: entry.audioURL)
            .contains { suppressedEntry(feedKey, $0) }
    }

    private static func entryID(subscriptionID: String, itemID: String) -> String {
        "entry-\(digest(subscriptionID + "\u{1f}" + itemID))"
    }

    private static func validHTTPSURL(_ value: String?) -> URL? {
        guard let value, let url = URL(string: value), url.scheme?.lowercased() == "https" else {
            return nil
        }
        return url
    }

    private static func digest(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }
}

private struct HTTPNotModified: Error, LocalizedError {
    var errorDescription: String? { "not_modified" }
}

/// Follows at most `maximumRedirects` redirects per task, each to an https address (#3817). A redirect to an http
/// address is followed to its https form instead (#6442: Blogger sends its feeds to `http://feeds.feedburner.com`),
/// so nothing is ever loaded over http. Internal so tests can
/// call `urlSession(_:task:willPerformHTTPRedirection:...)` directly: a stub `URLProtocol` can't test it, because
/// what a session does after the protocol reports a redirect differs between OS versions (#4681).
final class BoundedRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let maximumRedirects: Int
    private let lock = NSLock()
    private var counts: [Int: Int] = [:]

    init(maximumRedirects: Int) { self.maximumRedirects = maximumRedirects }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        var upgraded = request
        if let target = request.url { upgraded.url = FeedHTTPSUpgrade.url(target) }
        let allowed = lock.withLock { () -> Bool in
            let count = counts[task.taskIdentifier, default: 0] + 1
            counts[task.taskIdentifier] = count
            return count <= maximumRedirects && upgraded.url?.scheme?.lowercased() == "https"
        }
        completionHandler(allowed ? upgraded : nil)
    }
}
