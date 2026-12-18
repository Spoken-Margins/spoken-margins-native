import Foundation

/// One pack's taster as the drawer and first run's article sheet show it (#6005): the taster, its pack, and the pack
/// source it comes from (for the row's artwork and the item page's Follow offer), when the catalog names it.
public struct CatalogTasterListing: Equatable, Sendable, Identifiable {
    public var pack: SourceCatalogPack
    public var taster: SourceCatalogTaster
    /// The pack's article source the taster's page belongs to, matched by host, else by title.
    public var source: SourceCatalogEntry?

    public var id: String { pack.id }
    public var minutesFromStop: Int { taster.minutesFromStop }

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

    /// One pack's taster, or nil when it has none or its source is hidden.
    public static func listing(for pack: SourceCatalogPack, in catalog: SourceCatalog, notForMe: NotForMeSnapshot) -> CatalogTasterListing? {
        guard let taster = pack.taster else { return nil }
        let source = sourceEntry(for: taster, in: pack, catalog: catalog)
        if let source, notForMe.isHidden(source) { return nil }
        return CatalogTasterListing(pack: pack, taster: taster, source: source)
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
