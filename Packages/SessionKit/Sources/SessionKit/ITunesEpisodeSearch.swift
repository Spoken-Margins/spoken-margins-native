import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// One episode Apple's public search found for the drawer's search field (#5449).
public struct EpisodeSearchResult: Equatable, Sendable, Identifiable {
    public var trackId: Int
    public var title: String
    public var showName: String?
    public var releaseDate: Date?
    public var durationMs: Int?
    /// The episode's Apple Podcasts page (`trackViewUrl`). Adding the episode goes through the link path with it, which
    /// looks the show up and plays the feed's own enclosure, so the item matches the feed's episode.
    public var link: String
    public var artworkURL: String?
    public var episodeGUID: String?
    public var feedURL: String?
    public var episodeURL: String?
    /// 0: the title and show name hold every word searched; 1: the title holds at least half of them; 2: the rest.
    public var tier: Int

    public var id: Int { trackId }

    public init(
        trackId: Int, title: String, showName: String? = nil, releaseDate: Date? = nil, durationMs: Int? = nil,
        link: String, artworkURL: String? = nil, episodeGUID: String? = nil, feedURL: String? = nil,
        episodeURL: String? = nil, tier: Int = 2
    ) {
        self.trackId = trackId
        self.title = title
        self.showName = showName
        self.releaseDate = releaseDate
        self.durationMs = durationMs
        self.link = link
        self.artworkURL = artworkURL
        self.episodeGUID = episodeGUID
        self.feedURL = feedURL
        self.episodeURL = episodeURL
        self.tier = tier
    }

    /// `<show name> · <date> · <length>`, leaving out a missing part along with its dot. The date is the day Apple
    /// gives, in `timeZone` (UTC by default, so a late-evening release doesn't move a day), written for `locale`.
    public func detailLine(locale: Locale = .current, timeZone: TimeZone = TimeZone(identifier: "UTC")!) -> String {
        [showName?.trimmingCharacters(in: .whitespacesAndNewlines), dateText(locale: locale, timeZone: timeZone), lengthText]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    public func dateText(locale: Locale = .current, timeZone: TimeZone = TimeZone(identifier: "UTC")!) -> String? {
        guard let releaseDate else { return nil }
        var style = Date.FormatStyle(date: .abbreviated, time: .omitted)
        style.locale = locale
        style.timeZone = timeZone
        return releaseDate.formatted(style)
    }

    /// The length rounded to the nearest minute: `48 min`, `1 hr`, `1 hr 5 min`. Any positive length is at least
    /// `1 min`; none, or 0, is nil.
    public var lengthText: String? {
        guard let durationMs, durationMs > 0 else { return nil }
        let minutes = max(1, Int((Double(durationMs) / 60_000).rounded()))
        if minutes < 60 { return "\(minutes) min" }
        let hours = minutes / 60, rest = minutes % 60
        return rest == 0 ? "\(hours) hr" : "\(hours) hr \(rest) min"
    }
}

/// Apple's public iTunes Search API for podcast episodes (#5449), beside the show search
/// (`ITunesSearchSourceResolver`). It keeps only episodes the link path can add, drops duplicates, and ranks the rest.
public struct ITunesEpisodeSearch: Sendable {
    public static let maximumResponseBytes = 1_024 * 1_024

    private let fetch: SourceHTTPFetch
    private let country: String
    private let limit: Int

    public init(country: String = "us", limit: Int = 15, fetch: @escaping SourceHTTPFetch) {
        self.country = country
        self.limit = limit
        self.fetch = fetch
    }

    public func searchURL(for query: String) -> URL {
        var components = URLComponents(string: "https://itunes.apple.com/search")!
        components.queryItems = [
            URLQueryItem(name: "media", value: "podcast"),
            URLQueryItem(name: "entity", value: "podcastEpisode"),
            URLQueryItem(name: "term", value: query.trimmingCharacters(in: .whitespacesAndNewlines)),
            URLQueryItem(name: "limit", value: String(limit)),
            URLQueryItem(name: "country", value: country),
        ]
        return components.url!
    }

    /// Any status outside 2xx (a 403 rate limit included) or a body that isn't Apple's JSON throws, so the caller can
    /// leave episodes out and still show shows.
    public func search(_ query: String) async throws -> [EpisodeSearchResult] {
        guard !ITunesSearchSourceResolver.words(query).isEmpty else { return [] }
        let (status, body) = try await fetch(searchURL(for: query), Self.maximumResponseBytes)
        guard (200..<300).contains(status) else { throw ITunesSearchError.httpStatus(status) }
        return try Self.results(query: query, responseBody: body)
    }

    /// Decodes, keeps or drops, de-duplicates and ranks a recorded or live response. Separate from networking so tests
    /// replay fixtures.
    public static func results(query: String, responseBody: Data) throws -> [EpisodeSearchResult] {
        guard let response = try? JSONDecoder().decode(ITunesEpisodeSearchResponse.self, from: responseBody) else {
            throw ITunesSearchError.invalidResponse
        }
        var seenTrackIds = Set<Int>()
        var seenEpisodes = Set<String>()
        var kept: [EpisodeSearchResult] = []
        for raw in response.results {
            guard let result = episode(from: raw) else { continue }
            guard seenTrackIds.insert(result.trackId).inserted else { continue }
            if let guid = result.episodeGUID, let feed = result.feedURL {
                guard seenEpisodes.insert("\(guid)\u{1F}\(feed)").inserted else { continue }
            }
            kept.append(result)
        }
        let queryWords = ITunesSearchSourceResolver.words(query)
        return kept.enumerated()
            .map { position, result -> (Int, EpisodeSearchResult) in
                var ranked = result
                ranked.tier = tier(title: result.title, showName: result.showName, queryWords: queryWords)
                return (position, ranked)
            }
            .sorted { ($0.1.tier, $0.0) < ($1.1.tier, $1.0) }
            .map(\.1)
    }

    static func tier(title: String, showName: String?, queryWords: [String]) -> Int {
        guard !queryWords.isEmpty else { return 2 }
        let titleWords = Set(ITunesSearchSourceResolver.words(title))
        if titleWords.union(ITunesSearchSourceResolver.words(showName ?? "")).isSuperset(of: queryWords) { return 0 }
        let needed = (queryWords.count + 1) / 2
        return queryWords.filter(titleWords.contains).count >= needed ? 1 : 2
    }

    /// A result the link path can add: a title, an Apple episode page naming the show (`/id<digits>`) and the episode
    /// (`i=`), and a feed or an http(s) audio address to play from.
    static func episode(from raw: ITunesEpisodeSearchResult) -> EpisodeSearchResult? {
        guard let trackId = raw.trackId,
              let title = nonEmpty(raw.trackName),
              let link = nonEmpty(raw.trackViewUrl), isAppleEpisodePage(link) else { return nil }
        let feed = nonEmpty(raw.feedUrl).flatMap { isHTTP($0) ? $0 : nil }
        let audio = nonEmpty(raw.episodeUrl).flatMap { isHTTP($0) ? $0 : nil }
        guard feed != nil || audio != nil else { return nil }
        return EpisodeSearchResult(
            trackId: trackId,
            title: title,
            showName: nonEmpty(raw.collectionName),
            releaseDate: nonEmpty(raw.releaseDate).flatMap(parseDate),
            durationMs: raw.trackTimeMillis.flatMap { $0.isFinite && $0 > 0 && $0 < 1e12 ? Int($0) : nil },
            link: link,
            artworkURL: (nonEmpty(raw.artworkUrl600) ?? nonEmpty(raw.artworkUrl160)).flatMap { SourceCatalogValidator.isHTTPS($0) ? $0 : nil },
            episodeGUID: nonEmpty(raw.episodeGuid),
            feedURL: feed,
            episodeURL: audio
        )
    }

    static func isAppleEpisodePage(_ link: String) -> Bool {
        guard let components = URLComponents(string: link),
              let scheme = components.scheme?.lowercased(), scheme == "https" || scheme == "http",
              components.host?.lowercased() == "podcasts.apple.com",
              components.path.range(of: #"/id[0-9]+(/|$)"#, options: .regularExpression) != nil,
              let episode = components.queryItems?.first(where: { $0.name == "i" })?.value,
              !episode.isEmpty, episode.allSatisfy(\.isASCIIDigit) else { return false }
        return true
    }

    private static func isHTTP(_ address: String) -> Bool {
        guard let components = URLComponents(string: address),
              let scheme = components.scheme?.lowercased(), scheme == "https" || scheme == "http" else { return false }
        return !(components.host ?? "").isEmpty
    }

    static func parseDate(_ text: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: text) { return date }
        return ISO8601DateFormatter().date(from: text)
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }
}

private extension Character {
    var isASCIIDigit: Bool { ("0"..."9").contains(self) }
}

struct ITunesEpisodeSearchResponse: Decodable {
    var results: [ITunesEpisodeSearchResult]
}

struct ITunesEpisodeSearchResult: Decodable {
    var trackId: Int?
    var trackName: String?
    var collectionName: String?
    var releaseDate: String?
    var trackTimeMillis: Double?
    var trackViewUrl: String?
    var artworkUrl600: String?
    var artworkUrl160: String?
    var episodeGuid: String?
    var feedUrl: String?
    var episodeUrl: String?
}
