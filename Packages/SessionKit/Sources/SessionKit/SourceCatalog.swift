import Foundation

// Seam I2: sources a listener hasn't followed yet (the first-run drawer, later
// suggestions). Schema: Contracts/schemas/source-catalog.schema.json.
// Kinds are open string values so a newer remote catalog never breaks decoding;
// readers skip what they can't follow.

/// How a source is followed. Matches `SourceIdentityKind` where one exists.
public struct SourceKind: RawRepresentable, Codable, Hashable, Sendable {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(from decoder: Decoder) throws { rawValue = try decoder.singleValueContainer().decode(String.self) }
    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    public static let podcastFeed = SourceKind(rawValue: "podcast_feed")
    public static let articleFeed = SourceKind(rawValue: "article_feed")
    public static let website = SourceKind(rawValue: "website")
    /// A site without RSS, followed through the B4 bridge (seam I3).
    public static let bridgedSite = SourceKind(rawValue: "bridged_site")

    /// The kind the existing follow path stores, or nil when this build can't follow it.
    public var identityKind: SourceIdentityKind? { SourceIdentityKind(rawValue: rawValue) }
}

/// What a source is, for filtering (D3).
public struct SourceContentKind: RawRepresentable, Codable, Hashable, Sendable {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(from decoder: Decoder) throws { rawValue = try decoder.singleValueContainer().decode(String.self) }
    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    public static let podcast = SourceContentKind(rawValue: "podcast")
    public static let article = SourceContentKind(rawValue: "article")
    public static let newsletter = SourceContentKind(rawValue: "newsletter")
    public static let paper = SourceContentKind(rawValue: "paper")
    public static let news = SourceContentKind(rawValue: "news")
    public static let video = SourceContentKind(rawValue: "video")
}

public struct SourceCatalogProvenance: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    /// apple_top_chart, itunes_lookup, podcast_index, hand_curated, or a newer value.
    public var kind: String
    public var url: String?
    public var country: String?
    public var appleGenreId: Int?
    public var chartUpdatedAt: String?
    public var fetchedAt: String
    public var note: String?
}

public struct SourceCatalogSubject: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var appleGenreId: Int?

    public init(id: String, title: String, appleGenreId: Int? = nil) {
        self.id = id
        self.title = title
        self.appleGenreId = appleGenreId
    }
}

public struct SourceCatalogStarterRow: Codable, Equatable, Sendable {
    public var subjectId: String
    public var title: String
    public var entryIds: [String]
    /// "owner" once the owner has edited the row; "chart-seed" before that.
    public var curatedBy: String?
}

/// A persona pack (#4285): a few shows and writers picked for one kind of listener, followed together from the
/// first-run drawer. `entryIds` may name entries in any order; the validator keeps only entries the drawer offers.
public struct SourceCatalogPack: Codable, Equatable, Hashable, Sendable, Identifiable {
    public static let maxTitleLength = 40
    public static let maxSummaryLength = 90
    public static let minEntries = 4
    public static let maxEntries = 12

    public var id: String
    public var title: String
    /// One line on who the pack is for.
    public var summary: String
    public var entryIds: [String]
    /// One real free article from a pack source that opens at its best passage (#6005). Nil in a catalog from before
    /// tasters; older builds ignore the key. A taster that doesn't decode is dropped on its own, never the pack.
    public var taster: SourceCatalogTaster?
    /// One episode of a pack show that publishes its transcript, opening at its best moment (#6491). Its `episode` names
    /// the feed and the item; the quote is placed in the episode's own transcript on the phone. Older builds ignore the
    /// key, and one without `episode` is dropped on its own.
    public var podcastTaster: SourceCatalogTaster?

    public init(
        id: String, title: String, summary: String, entryIds: [String], taster: SourceCatalogTaster? = nil,
        podcastTaster: SourceCatalogTaster? = nil
    ) {
        self.id = id
        self.title = title
        self.summary = summary
        self.entryIds = entryIds
        self.taster = taster
        self.podcastTaster = podcastTaster
    }

    private enum CodingKeys: String, CodingKey { case id, title, summary, entryIds, taster, podcastTaster }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        summary = try container.decode(String.self, forKey: .summary)
        entryIds = try container.decode([String].self, forKey: .entryIds)
        // A malformed taster (a missing field, a wrong type) loses only the taster: the pack and the catalog stay.
        taster = (try? container.decodeIfPresent(SourceCatalogTaster.self, forKey: .taster)) ?? nil
        podcastTaster = ((try? container.decodeIfPresent(SourceCatalogTaster.self, forKey: .podcastTaster)) ?? nil)
            .flatMap { $0.episode == nil ? nil : $0 }
    }
}

/// A pack's taster (#6005): a link-list entry with one stop, made by the app. The article at `url` opens at the
/// passage `quote`, with `note` as a silent AI stop. `minutes` is the whole article's reading time and `startPercent`
/// where the passage sits, so the row can say how long is left from the good part.
public struct SourceCatalogTaster: Codable, Equatable, Hashable, Sendable {
    public static let maxTitleLength = 120
    public static let maxSourceLength = 80
    public static let minQuoteLength = 24
    public static let maxQuoteLength = 1000
    public static let maxNoteLength = 120
    public static let maxMinutes = 600

    public var url: String
    public var title: String
    /// The pack source's display name, for example "Experimental History".
    public var source: String
    public var quote: String
    public var note: String
    public var minutes: Int
    public var startPercent: Int
    /// A podcast taster's episode (#6491); nil for an article. Its `url` is then the episode's page, `title` the
    /// episode's title, `source` the show, `minutes` the episode's length and `quote` words from its transcript.
    public var episode: SourceCatalogTasterEpisode?

    public init(
        url: String, title: String, source: String, quote: String, note: String, minutes: Int, startPercent: Int,
        episode: SourceCatalogTasterEpisode? = nil
    ) {
        self.url = url
        self.title = title
        self.source = source
        self.quote = quote
        self.note = note
        self.minutes = minutes
        self.startPercent = startPercent
        self.episode = episode
    }

    /// Minutes left from the passage to the end, at least 1.
    public var minutesFromStop: Int {
        let left = Double(minutes) * Double(100 - min(max(startPercent, 0), 100)) / 100
        return max(1, Int(left.rounded()))
    }
}

/// The episode a podcast taster plays (#6491): the show's feed and the item's GUID as the feed gives it.
public struct SourceCatalogTasterEpisode: Codable, Equatable, Hashable, Sendable {
    public var feedURL: String
    public var guid: String
    /// The show's host serves each listener a file with its own ads, so the transcript's times can run early by the ads
    /// before the passage (`scripts/check_tasters.py` measures it). The stop is then "about here", never exact.
    public var adsShiftTimes: Bool

    public init(feedURL: String, guid: String, adsShiftTimes: Bool = false) {
        self.feedURL = feedURL
        self.guid = guid
        self.adsShiftTimes = adsShiftTimes
    }

    private enum CodingKeys: String, CodingKey { case feedURL, guid, adsShiftTimes }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        feedURL = try container.decode(String.self, forKey: .feedURL)
        guid = try container.decode(String.self, forKey: .guid)
        adsShiftTimes = try container.decodeIfPresent(Bool.self, forKey: .adsShiftTimes) ?? false
    }
}

public struct SourceCatalogChartPosition: Codable, Equatable, Hashable, Sendable {
    public var provenanceId: String
    public var rank: Int
}

public struct SourceExternalIds: Codable, Equatable, Hashable, Sendable {
    public var applePodcastsId: String?
    public var podcastIndexId: String?
    public var podcastGuid: String?
    public var youtubeChannelId: String?
    public var spotifyShowId: String?

    public init(applePodcastsId: String? = nil, podcastIndexId: String? = nil, podcastGuid: String? = nil, youtubeChannelId: String? = nil, spotifyShowId: String? = nil) {
        self.applePodcastsId = applePodcastsId
        self.podcastIndexId = podcastIndexId
        self.podcastGuid = podcastGuid
        self.youtubeChannelId = youtubeChannelId
        self.spotifyShowId = spotifyShowId
    }
}

public struct SourceCatalogEntry: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var kind: SourceKind
    public var contentKind: SourceContentKind
    public var title: String
    public var author: String?
    /// Always an https feed from a public directory. Catalogs never carry private feeds (#168).
    public var feedURL: String
    public var artworkURL: String?
    public var websiteURL: String?
    public var summary: String?
    /// The first subject is the primary one.
    public var subjects: [String]
    public var explicit: Bool?
    /// ISO 8601 times of the feed's newest items as of the catalog's `generatedAt`, at most 20 (#4285). Pace is
    /// counted from these on the phone. Read them through `recentPublishedDates`.
    public var recentPublishedAt: [String]?
    public var chartPositions: [SourceCatalogChartPosition]?
    public var externalIds: SourceExternalIds?
    public var provenanceIds: [String]

    public static let maxRecentPublishedDates = 20

    public init(id: String, kind: SourceKind, contentKind: SourceContentKind, title: String, author: String? = nil, feedURL: String, artworkURL: String? = nil, websiteURL: String? = nil, summary: String? = nil, subjects: [String], explicit: Bool? = nil, recentPublishedAt: [String]? = nil, chartPositions: [SourceCatalogChartPosition]? = nil, externalIds: SourceExternalIds? = nil, provenanceIds: [String]) {
        self.id = id
        self.kind = kind
        self.contentKind = contentKind
        self.title = title
        self.author = author
        self.feedURL = feedURL
        self.artworkURL = artworkURL
        self.websiteURL = websiteURL
        self.summary = summary
        self.subjects = subjects
        self.explicit = explicit
        self.recentPublishedAt = recentPublishedAt
        self.chartPositions = chartPositions
        self.externalIds = externalIds
        self.provenanceIds = provenanceIds
    }

    /// `recentPublishedAt` as dates, in the order given. A string that isn't an ISO 8601 time is dropped.
    public var recentPublishedDates: [Date] { (recentPublishedAt ?? []).compactMap(SourceCatalogDates.parse) }

    public var primarySubject: String? { subjects.first }

    /// Best chart rank across every chart the entry appears in, for ordering.
    public var bestRank: Int { chartPositions?.map(\.rank).min() ?? Int.max }

    /// True when this build's follow path can follow the entry.
    public var isFollowable: Bool { kind.identityKind == .podcastFeed || kind.identityKind == .articleFeed }

    /// True when the first-run drawer offers the entry: followable and not marked explicit (#544,
    /// owner 2026-09-30, to keep the App Store age rating low). A show with no flag stays in.
    /// Listeners can still follow any feed themselves, and Following still finds its catalog tags.
    public var isOfferedAsStarter: Bool { isFollowable && explicit != true }
}

public struct SourceCatalog: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = "source-catalog.v1"

    public var schemaVersion: String
    public var catalogId: String
    public var contentVersion: Int
    public var title: String
    public var generatedAt: String
    public var locale: String?
    public var provenance: [SourceCatalogProvenance]
    public var subjects: [SourceCatalogSubject]
    public var starterRows: [SourceCatalogStarterRow]?
    /// Persona packs (#4285). Nil in a catalog from before packs; older builds ignore the field.
    public var packs: [SourceCatalogPack]?
    public var entries: [SourceCatalogEntry]

    /// `generatedAt` as a date, or nil when it isn't an ISO 8601 time. Pace is counted as of this moment.
    public var generatedAtDate: Date? { SourceCatalogDates.parse(generatedAt) }

    /// Subjects that have at least one entry the drawer offers, in catalog order.
    public var visibleSubjects: [SourceCatalogSubject] {
        let used = Set(entries.filter(\.isOfferedAsStarter).flatMap(\.subjects))
        return subjects.filter { used.contains($0.id) }
    }

    /// Entries for one subject chip (nil = all): the subject's starter row first,
    /// in the owner's order, then the rest by best chart rank. Only entries the drawer offers:
    /// followable and not marked explicit.
    public func entries(forSubject subjectId: String?) -> [SourceCatalogEntry] {
        let followable = entries.filter(\.isOfferedAsStarter)
        guard let subjectId else {
            return followable.enumerated().sorted { lhs, rhs in
                (lhs.element.bestRank, lhs.offset) < (rhs.element.bestRank, rhs.offset)
            }.map(\.element)
        }
        let byId = Dictionary(followable.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let starterIds = starterRows?.first { $0.subjectId == subjectId }?.entryIds ?? []
        let starters = starterIds.compactMap { byId[$0] }.filter { $0.subjects.contains(subjectId) }
        let starterSet = Set(starters.map(\.id))
        let rest = followable.enumerated()
            .filter { $0.element.subjects.contains(subjectId) && !starterSet.contains($0.element.id) }
            .sorted { lhs, rhs in
                // Shows whose primary subject this is come before those that only list it.
                let lhsKey = (lhs.element.primarySubject == subjectId ? 0 : 1, lhs.element.bestRank, lhs.offset)
                let rhsKey = (rhs.element.primarySubject == subjectId ? 0 : 1, rhs.element.bestRank, rhs.offset)
                return lhsKey < rhsKey
            }
            .map(\.element)
        return starters + rest
    }

    /// The catalog entry for a followed feed, so Following can show catalog subjects
    /// and artwork for sources that came from the drawer. Compares scheme, host and path
    /// case-insensitively and ignores a trailing slash; a feed that redirected to a new
    /// URL on follow won't match, which only loses the catalog tags.
    public func entry(matchingFeedURL feedURL: String) -> SourceCatalogEntry? {
        guard let key = Self.feedKey(feedURL) else { return nil }
        return entries.first { Self.feedKey($0.feedURL) == key }
    }

    /// The key a feed URL is matched by (`FeedURLKey`). Public so a hide kept on the phone (#4285) matches the same
    /// way a follow does.
    public static func feedKey(_ raw: String) -> String? { FeedURLKey.make(raw) }
}

/// Reads the ISO 8601 times a catalog carries, with or without fractional seconds.
enum SourceCatalogDates {
    /// The formatter only reads three fractional digits, and the schema allows any number, so the fraction is taken
    /// off first and added back.
    static func parse(_ raw: String) -> Date? {
        var base = raw
        var fraction = 0.0
        if let match = raw.range(of: #"\.[0-9]+"#, options: .regularExpression) {
            guard let value = Double("0" + raw[match]) else { return nil }
            fraction = value
            base.removeSubrange(match)
        }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: base).map { $0.addingTimeInterval(fraction) }
    }
}

public enum SourceCatalogValidationError: Error, Equatable, Sendable {
    case unsupportedSchemaVersion(String)
    case invalidHeader
    case noUsableEntries
}

public enum SourceCatalogValidator {
    /// Returns the catalog with unusable parts removed: entries whose feed isn't https,
    /// duplicate ids or feeds, unknown subjects, and starter-row ids that no longer exist.
    /// Throws only when nothing usable is left, so one bad remote entry can't blank the drawer.
    ///
    /// Feeds are not screened with `ShareableLinkPolicy`: catalog feeds come from public
    /// directories, and the policy's heuristics flag some public feeds (Amperwave paths end in
    /// 32 hex digits). Keeping private feeds out is the catalog builder's job; once followed,
    /// the policy still decides what may leave the device.
    public static func validated(_ catalog: SourceCatalog) throws -> SourceCatalog {
        guard catalog.schemaVersion == SourceCatalog.currentSchemaVersion else {
            throw SourceCatalogValidationError.unsupportedSchemaVersion(catalog.schemaVersion)
        }
        guard catalog.contentVersion > 0,
              (1...80).contains(catalog.title.count),
              catalog.catalogId.range(of: "^[a-z0-9][a-z0-9-]{0,63}$", options: .regularExpression) != nil else {
            throw SourceCatalogValidationError.invalidHeader
        }
        var result = catalog
        var seenSubjects = Set<String>()
        result.subjects = catalog.subjects.filter { !$0.id.isEmpty && !$0.title.isEmpty && seenSubjects.insert($0.id).inserted }
        var seenIds = Set<String>()
        var seenFeeds = Set<String>()
        result.entries = catalog.entries.compactMap { entry in
            var entry = entry
            entry.subjects = entry.subjects.filter(seenSubjects.contains)
            guard !entry.id.isEmpty,
                  !entry.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !entry.subjects.isEmpty,
                  isHTTPS(entry.feedURL),
                  let feedKey = SourceCatalog.feedKey(entry.feedURL),
                  seenIds.insert(entry.id).inserted,
                  seenFeeds.insert(feedKey).inserted else { return nil }
            if let artwork = entry.artworkURL, !isHTTPS(artwork) { entry.artworkURL = nil }
            if let website = entry.websiteURL, !isHTTPS(website) { entry.websiteURL = nil }
            if let dates = entry.recentPublishedAt, dates.count > SourceCatalogEntry.maxRecentPublishedDates {
                // The schema gives no order, so keep the newest 20, not the first 20. A time that doesn't parse sorts last.
                let newestFirst = dates.enumerated().sorted { lhs, rhs in
                    let (left, right) = (SourceCatalogDates.parse(lhs.element), SourceCatalogDates.parse(rhs.element))
                    switch (left, right) {
                    case let (left?, right?): return left == right ? lhs.offset < rhs.offset : left > right
                    case (.some, nil): return true
                    case (nil, .some): return false
                    case (nil, nil): return lhs.offset < rhs.offset
                    }
                }
                entry.recentPublishedAt = newestFirst.prefix(SourceCatalogEntry.maxRecentPublishedDates).map(\.element)
            }
            return entry
        }
        result.starterRows = catalog.starterRows?.compactMap { row in
            guard seenSubjects.contains(row.subjectId) else { return nil }
            var row = row
            row.entryIds = row.entryIds.filter(seenIds.contains)
            return row.entryIds.isEmpty ? nil : row
        }
        let offered = Set(result.entries.filter(\.isOfferedAsStarter).map(\.id))
        result.packs = validatedPacks(catalog.packs, offered: offered)
        guard result.entries.contains(where: \.isFollowable) else { throw SourceCatalogValidationError.noUsableEntries }
        return result
    }

    /// Packs (#4285), cleaned the way the schema and `validate-contracts.py` say a pack must be: the first of two
    /// packs with one id wins; a pack whose id isn't a lower-case slug (as the schema says), or with an empty or over-long title or an over-long summary, goes; its entry
    /// ids lose repeats, unknown ids and entries the drawer doesn't offer (explicit, or not followable here), then
    /// keep the first 12; a pack left with fewer than 4 goes. A pack is dropped, never reworded.
    static func validatedPacks(_ packs: [SourceCatalogPack]?, offered: Set<String>) -> [SourceCatalogPack]? {
        guard let packs else { return nil }
        var seenPackIds = Set<String>()
        return packs.compactMap { pack in
            var pack = pack
            // Lengths count Unicode scalars, as JSON Schema's maxLength does, so the app and the contract agree.
            guard pack.id.range(of: "^[a-z0-9][a-z0-9-]{0,39}$", options: .regularExpression) != nil,
                  !pack.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  pack.title.unicodeScalars.count <= SourceCatalogPack.maxTitleLength,
                  !pack.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  pack.summary.unicodeScalars.count <= SourceCatalogPack.maxSummaryLength,
                  seenPackIds.insert(pack.id).inserted else { return nil }
            var seenEntries = Set<String>()
            pack.entryIds = Array(pack.entryIds.filter { offered.contains($0) && seenEntries.insert($0).inserted }
                .prefix(SourceCatalogPack.maxEntries))
            guard pack.entryIds.count >= SourceCatalogPack.minEntries else { return nil }
            pack.taster = pack.taster.flatMap(validatedTaster)
            pack.podcastTaster = pack.podcastTaster.flatMap(validatedPodcastTaster)
            return pack
        }
    }

    /// A taster as the schema says it must be, or nil (#6005): an https page, a title, source and note that aren't
    /// empty or over-long, a quote of 24 to 1000 characters, 1 to 600 minutes and a start of 0 to 100 percent. An
    /// invalid taster is dropped; its pack stays. Lengths count Unicode scalars, as JSON Schema's maxLength does.
    static func validatedTaster(_ taster: SourceCatalogTaster) -> SourceCatalogTaster? {
        func filled(_ text: String, max: Int) -> Bool {
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && text.unicodeScalars.count <= max
        }
        guard isHTTPS(taster.url),
              filled(taster.title, max: SourceCatalogTaster.maxTitleLength),
              filled(taster.source, max: SourceCatalogTaster.maxSourceLength),
              filled(taster.note, max: SourceCatalogTaster.maxNoteLength),
              (SourceCatalogTaster.minQuoteLength...SourceCatalogTaster.maxQuoteLength)
                .contains(taster.quote.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.count),
              (1...SourceCatalogTaster.maxMinutes).contains(taster.minutes),
              (0...100).contains(taster.startPercent) else { return nil }
        return taster
    }

    /// An episode taster as the schema says it must be, or nil (#6491): a valid taster whose episode names an https
    /// feed and a GUID of 1 to 512 characters. An invalid one is dropped; its pack stays.
    static func validatedPodcastTaster(_ taster: SourceCatalogTaster) -> SourceCatalogTaster? {
        guard let episode = taster.episode, isHTTPS(episode.feedURL),
              (1...512).contains(episode.guid.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.count) else { return nil }
        return validatedTaster(taster)
    }

    static func isHTTPS(_ raw: String) -> Bool {
        guard let components = URLComponents(string: raw) else { return false }
        return components.scheme?.lowercased() == "https" && !(components.host ?? "").isEmpty
    }
}

/// B1 M1: whether the drawer shows a catalog entry as followed. A feed can settle on another URL
/// once followed (a redirect, or its own self link), so URL matching alone lost some follows after
/// a relaunch. An entry followed from the drawer is matched by the source id recorded when it was
/// followed; a show followed another way still matches by feed URL.
public enum CatalogFollowState {
    public static func isFollowed(
        _ entry: SourceCatalogEntry,
        in catalog: SourceCatalog,
        recordedSourceId: String?,
        subscriptions: [FeedSubscription]
    ) -> Bool {
        if let recordedSourceId, subscriptions.contains(where: { $0.source.id == recordedSourceId }) {
            return true
        }
        return subscriptions.contains { catalog.entry(matchingFeedURL: $0.source.canonicalURL)?.id == entry.id }
    }

    /// #246: the ids of every entry `isFollowed` would answer true for, in one pass. The drawer
    /// asked `isFollowed` per row per render, and each ask parsed every catalog feed URL once per
    /// subscription, which made scrolling stutter on the phone. Here each URL is parsed once.
    public static func followedEntryIds(
        in catalog: SourceCatalog,
        recordedSourceIds: [String: String],
        subscriptions: [FeedSubscription]
    ) -> Set<String> {
        let subscribedSourceIds = Set(subscriptions.map(\.source.id))
        var followed = Set(recordedSourceIds.compactMap { entryId, sourceId in
            subscribedSourceIds.contains(sourceId) ? entryId : nil
        })
        // Like `entry(matchingFeedURL:)`: a feed URL matches the first entry with that key.
        var entryIdByFeedKey: [String: String] = [:]
        for entry in catalog.entries {
            guard let key = SourceCatalog.feedKey(entry.feedURL), entryIdByFeedKey[key] == nil else { continue }
            entryIdByFeedKey[key] = entry.id
        }
        for subscription in subscriptions {
            if let key = SourceCatalog.feedKey(subscription.source.canonicalURL), let entryId = entryIdByFeedKey[key] {
                followed.insert(entryId)
            }
        }
        return followed
    }
}

/// B1 M1: what the drawer shows on a row's Follow button while it is open: a follow in flight,
/// a follow it confirmed, or a failure to show on the row.
public enum CatalogDrawerFollowState: Equatable, Sendable {
    case following
    case followed
    case failed(String)

    /// The rows' states. The drawer's own state wins, so a show it just followed reads Following
    /// before the app's subscription list catches up; other rows show Following when a live
    /// subscription matches them. Rows with neither are left out.
    public static func merged(
        drawerStates: [String: Self],
        liveFollowedEntryIds: Set<String>,
        entryIds: [String]
    ) -> [String: Self] {
        var states: [String: Self] = [:]
        for entryId in entryIds {
            if let state = drawerStates[entryId] {
                states[entryId] = state
            } else if liveFollowedEntryIds.contains(entryId) {
                states[entryId] = .followed
            }
        }
        return states
    }

    /// #646: what the drawer keeps when it opens again. A follow it confirmed earlier is left to
    /// the live subscriptions: the listener may have unfollowed that show in Following since,
    /// and the drawer is never told. Follows still in flight and failures stay on their rows.
    public static func keptOnReopening(_ drawerStates: [String: Self]) -> [String: Self] {
        drawerStates.filter { $0.value != .followed }
    }
}

/// #661: the drawer footer's count of what it followed, in words that fit each kind. The Writers
/// row follows newsletters, which aren't shows: "Following 2 shows and 1 newsletter".
public enum CatalogFollowedSummary {
    public static func text(followedKinds: [SourceContentKind]) -> String? {
        var shows = 0, newsletters = 0, others = 0
        for kind in followedKinds {
            switch kind {
            case .podcast: shows += 1
            case .newsletter: newsletters += 1
            default: others += 1
            }
        }
        let parts = [
            phrase(shows, "show", "shows"),
            phrase(newsletters, "newsletter", "newsletters"),
            phrase(others, "feed", "feeds"),
        ].compactMap { $0 }
        guard let last = parts.last else { return nil }
        let joined = parts.count == 1 ? last : parts.dropLast().joined(separator: ", ") + " and " + last
        return "Following \(joined)"
    }

    private static func phrase(_ count: Int, _ one: String, _ many: String) -> String? {
        count == 0 ? nil : "\(count) \(count == 1 ? one : many)"
    }
}

/// B1 M1: when the first-run podcast drawer opens by itself. Only a fresh install sees it
/// unasked (the Library was empty before the welcome sample was added); upgraded Libraries
/// reach it from Following. It opens by itself once.
public enum FirstRunCatalogDrawerPolicy {
    public static func opensAutomatically(libraryWasEmptyAtLaunch: Bool, hasSeenDrawer: Bool, followedSourceCount: Int) -> Bool {
        libraryWasEmptyAtLaunch && !hasSeenDrawer && followedSourceCount == 0
    }
}
