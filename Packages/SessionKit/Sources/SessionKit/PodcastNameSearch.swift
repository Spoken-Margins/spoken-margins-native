import Foundation

/// What one search found: shows and episodes, and which section comes first (#5449).
public struct PodcastSearchResults: Equatable, Sendable {
    /// Apple's shows, best first. Shows with no public feed are included, with `feed == nil` and the reason in
    /// `reason`, so the listener learns why they can't be followed.
    public var shows: [SourceCandidate]
    /// Episodes the link path can add, best first. Empty when the episode search failed or was rate-limited.
    public var episodes: [EpisodeSearchResult]
    /// Shows first when the best show's title is the query, or its title and publisher hold every word searched.
    public var showsFirst: Bool

    public init(shows: [SourceCandidate], episodes: [EpisodeSearchResult] = [], showsFirst: Bool = true) {
        self.shows = shows
        self.episodes = episodes
        self.showsFirst = showsFirst
    }

    public var isEmpty: Bool { shows.isEmpty && episodes.isEmpty }
}

/// What a podcast-name search found, for the drawer's search field (#471, #5449).
public enum PodcastNameSearchOutcome: Equatable, Sendable {
    case results(PodcastSearchResults)
    /// The search couldn't be completed. The text is for the listener.
    case failed(String)
}

/// Searches podcasts by name for the drawer's search field: waits for the listener to pause typing,
/// sends the show search and, when there is one, the episode search together, and drops an answer that a newer
/// search has made stale. An episode search that fails leaves episodes out; only both failing is a failure.
///
/// A newer `search` call supersedes every older one, whether the older one is still waiting out the
/// pause or already has a request out; superseded calls return nil, so a slow answer for "hard"
/// can never replace the answer for "hard fork".
public actor PodcastNameSearch {
    public static let minimumQueryLength = 2
    public static let defaultPause: Duration = .milliseconds(300)
    public static let networkFailureMessage = "Search isn't available right now. Check your connection and try again."

    private let resolver: ITunesSearchSourceResolver
    private let episodes: ITunesEpisodeSearch?
    private let pause: Duration
    private let sleep: @Sendable (Duration) async throws -> Void
    private var latest = 0

    public init(
        resolver: ITunesSearchSourceResolver,
        episodes: ITunesEpisodeSearch? = nil,
        pause: Duration = PodcastNameSearch.defaultPause,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.resolver = resolver
        self.episodes = episodes
        self.pause = pause
        self.sleep = sleep
    }

    /// Whether `query` is long enough to search for, after trimming.
    public static func isSearchable(_ query: String) -> Bool {
        query.trimmingCharacters(in: .whitespacesAndNewlines).count >= minimumQueryLength
    }

    /// The outcome for `query`, or nil when a newer search (or `cancel`) replaced this one first or
    /// the query is too short to search.
    public func search(_ query: String) async -> PodcastNameSearchOutcome? {
        latest += 1
        let generation = latest
        guard Self.isSearchable(query) else { return nil }
        do {
            try await sleep(pause)
        } catch {
            return nil
        }
        guard generation == latest else { return nil }
        let resolver = self.resolver, episodes = self.episodes
        async let showAnswer = Self.capture { try await resolver.resolveRanked(query: query) }
        async let episodeAnswer = Self.capture { try await episodes?.search(query) ?? [] }
        let (shows, found) = await (showAnswer, episodeAnswer)
        if Self.isCancellation(shows) || Self.isCancellation(found) { return nil }
        let outcome: PodcastNameSearchOutcome
        switch (shows, found) {
        case (.success(let shows), .success(let found)):
            outcome = .results(PodcastSearchResults(shows: shows.candidates, episodes: found, showsFirst: Self.showsFirst(topTier: shows.topTier)))
        case (.success(let shows), .failure):
            outcome = .results(PodcastSearchResults(shows: shows.candidates, episodes: [], showsFirst: true))
        case (.failure, .success(let found)) where !found.isEmpty:
            outcome = .results(PodcastSearchResults(shows: [], episodes: found, showsFirst: false))
        case (.failure, _):
            // No shows to show and no episode found: say why rather than "no results".
            outcome = .failed(Self.networkFailureMessage)
        }
        return generation == latest ? outcome : nil
    }

    /// Shows come first when the best show is tier 0 or 1, else episodes do (#5449 Design §2).
    static func showsFirst(topTier: Int?) -> Bool {
        guard let topTier else { return false }
        return topTier <= 1
    }

    private static func capture<T: Sendable>(_ work: @Sendable () async throws -> T) async -> Result<T, Error> {
        do { return .success(try await work()) } catch { return .failure(error) }
    }

    private static func isCancellation<T>(_ result: Result<T, Error>) -> Bool {
        guard case .failure(let error) = result else { return false }
        if error is CancellationError { return true }
        if let error = error as? URLError, error.code == .cancelled { return true }
        return false
    }

    /// Supersedes any search that is waiting or in flight, for example when the field is cleared.
    public func cancel() {
        latest += 1
    }
}
