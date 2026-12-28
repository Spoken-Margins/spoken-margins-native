import Foundation

/// One pack's taster as the drawer and first run's article sheet show it (#6005): the taster, its pack, and the pack
/// source it comes from (for the row's artwork and the item page's Follow offer), when the catalog names it.
public struct CatalogTasterListing: Equatable, Sendable, Identifiable {
    public var pack: SourceCatalogPack
    public var taster: SourceCatalogTaster
    /// The pack's article source the taster's page belongs to, matched by host, else by title.
    public var source: SourceCatalogEntry?

    /// The pack's id for its article taster; "<pack>.episode" for its episode taster (#6491), so the two rows' taps
    /// never share a state.
    public var id: String { isEpisode ? pack.id + ".episode" : pack.id }
    public var minutesFromStop: Int { taster.minutesFromStop }
    /// An episode taster (#6491) rather than an article.
    public var isEpisode: Bool { taster.episode != nil }

    public init(pack: SourceCatalogPack, taster: SourceCatalogTaster, source: SourceCatalogEntry?) {
        self.pack = pack
        self.taster = taster
        self.source = source
    }
}

/// Which tasters the listener is offered, in what order (#6005). Pure functions of values.
public enum CatalogTasters {
    /// Every visible pack's taster, in the catalog's pack order (not the drawer's pushed-away order, so the article
    /// sheet's list reads the same each time). A pack hidden by Not for me hides its taster, and so does a hidden
    /// taster source: a listener who said Not for me to a writer is never offered that writer's article.
    public static func listings(in catalog: SourceCatalog, notForMe: NotForMeSnapshot) -> [CatalogTasterListing] {
        let visible = Set(CatalogPackRanking.visiblePacks(in: catalog, notForMe: notForMe).map(\.id))
        return (catalog.packs ?? []).compactMap { pack in
            guard visible.contains(pack.id) else { return nil }
            return listing(for: pack, in: catalog, notForMe: notForMe)
        }
    }

    /// The first screen's good parts (#6008): every visible pack's rows, the episodes first (recorded sound needs no
    /// Terms), then the articles, each in pack order. `listings` above is the article sheet's list and has no episodes.
    public static func firstRunListings(in catalog: SourceCatalog, notForMe: NotForMeSnapshot) -> [CatalogTasterListing] {
        let visible = Set(CatalogPackRanking.visiblePacks(in: catalog, notForMe: notForMe).map(\.id))
        let all = (catalog.packs ?? []).filter { visible.contains($0.id) }
            .flatMap { packListings(for: $0, in: catalog, notForMe: notForMe) }
        return all.filter(\.isEpisode) + all.filter { !$0.isEpisode }
    }

    /// One pack's article taster, or nil when it has none or its source is hidden. An article taster that names an
    /// episode is not an article: it is left out.
    public static func listing(for pack: SourceCatalogPack, in catalog: SourceCatalog, notForMe: NotForMeSnapshot) -> CatalogTasterListing? {
        guard let taster = pack.taster, taster.episode == nil else { return nil }
        let source = sourceEntry(for: taster, in: pack, catalog: catalog)
        if let source, notForMe.isHidden(source) { return nil }
        return CatalogTasterListing(pack: pack, taster: taster, source: source)
    }

    /// One pack's episode taster (#6491), or nil when it has none or Not for me hid its show. Its source is the pack
    /// show whose feed is the episode's feed; a show that isn't in the pack is still offered, with no artwork.
    public static func episodeListing(for pack: SourceCatalogPack, in catalog: SourceCatalog, notForMe: NotForMeSnapshot) -> CatalogTasterListing? {
        guard let taster = pack.podcastTaster, let episode = taster.episode else { return nil }
        let feedKey = FeedURLKey.make(episode.feedURL)
        let source = CatalogPackRanking.members(of: pack, in: catalog).first { entry in
            feedKey != nil && FeedURLKey.make(entry.feedURL) == feedKey
        } ?? sourceEntry(for: taster, in: pack, catalog: catalog)
        if let source, notForMe.isHidden(source) { return nil }
        return CatalogTasterListing(pack: pack, taster: taster, source: source)
    }

    /// The rows a pack's section shows (#6005, #6491): its episode taster, then its article taster.
    public static func packListings(for pack: SourceCatalogPack, in catalog: SourceCatalog, notForMe: NotForMeSnapshot) -> [CatalogTasterListing] {
        [episodeListing(for: pack, in: catalog, notForMe: notForMe), listing(for: pack, in: catalog, notForMe: notForMe)].compactMap { $0 }
    }

    /// The pack member the taster's page belongs to: the first whose website or feed has the page's host (a leading
    /// "www." ignored), else the first whose title starts with the taster's `source`.
    public static func sourceEntry(for taster: SourceCatalogTaster, in pack: SourceCatalogPack, catalog: SourceCatalog) -> SourceCatalogEntry? {
        let members = CatalogPackRanking.members(of: pack, in: catalog)
        if let host = host(taster.url) {
            if let match = members.first(where: { entry in
                [entry.websiteURL, entry.feedURL].compactMap { $0 }.compactMap(Self.host).contains(host)
            }) {
                return match
            }
        }
        let name = fold(taster.source)
        guard !name.isEmpty else { return nil }
        return members.first { fold($0.title).hasPrefix(name) }
    }

    static func host(_ raw: String) -> String? {
        guard let host = URLComponents(string: raw.trimmingCharacters(in: .whitespacesAndNewlines))?.host?.lowercased(),
              !host.isEmpty else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    private static func fold(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }
}

/// The item page's Follow offer for something heard without following (#6005): a taster's pack source, or the show an
/// unfollowed Listen played. The app knows the feed already, so "Keep up with this source?" names it without a
/// discovery. Following it goes through the ordinary follow of `source.canonicalURL`, which works out its own id.
public enum CatalogFollowSeed {
    public static let relation = "catalog_known_feed"

    public static func evidence(feedURL: String, title: String, kind: SourceIdentityKind) -> SourceCandidateEvidence? {
        let trimmed = feedURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let key = FeedURLKey.make(trimmed), let host = URLComponents(string: trimmed)?.host?.lowercased() else { return nil }
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let sourceId = "catalog-seed-" + String(key.unicodeScalars.reduce(UInt64(0xcbf29ce484222325)) { ($0 ^ UInt64($1.value)) &* 0x100000001b3 }, radix: 16)
        return SourceCandidateEvidence(
            id: "candidate-\(sourceId)",
            source: SourceIdentity(id: sourceId, kind: kind, canonicalURL: trimmed, host: host, title: name.isEmpty ? nil : name),
            evidenceURL: trimmed,
            relation: relation,
            confidence: 1
        )
    }
}

/// What a taster row says when its ▶ fails (#6491 Design): one short line per kind, ending "Try again.", in the place of
/// the row's one meta line. Every failure of either kind maps here, so an import's own longer sentence never shows cut
/// off on the row. Cancellation passes through: the row is leaving, not failing.
public enum CatalogTasterFailure {
    public static let article = "Couldn't get that article. Try again."
    public static let episode = "Couldn't get that episode. Try again."

    public static func wording(isEpisode: Bool) -> String { isEpisode ? episode : article }

    /// The error the row shows for `error`, or nil when `error` is the row's own wording or a cancellation and
    /// should be rethrown as it is.
    public static func replacement(for error: Error, isEpisode: Bool) -> SourceLinkNotPlayableError? {
        if error is CancellationError { return nil }
        let wording = wording(isEpisode: isEpisode)
        if let own = error as? SourceLinkNotPlayableError, own.message == wording { return nil }
        return SourceLinkNotPlayableError(wording)
    }
}
