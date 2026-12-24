import Foundation

/// What a friend hears next once they have finished what they were sent (#6490): one or two of the catalog's tasters
/// (#6005), never one they already have. The web arrival (`Web/src/app/logic/friend-end-tasters.ts`) picks with the
/// same rule; seeded with the item's page address on both, a friend meets the same pair in the browser and the app.
public enum FriendEndTasters {
    /// The heading on both surfaces, and the pill's words in the app (one name for one thing, Design/board.md 2.3).
    public static let title = "A good part next"
    /// How many are offered.
    public static let count = 2

    /// Whether `itemId` is a friend's item: it holds a live layer a friend sent. A stop layer (AI or a person's stops,
    /// which every taster and "Find the good parts" item carries) is no friend, and nor is a layer the listener removed,
    /// as `ReplyBackOffer.make` and `friendLayers` read them; the item's end offers a taster only on a friend's item.
    public static func isFriendItem(_ itemId: String, layers: [ImportedCommentaryLayer]) -> Bool {
        layers.contains { $0.itemId == itemId && $0.deletedAt == nil && !$0.isStopLayer }
    }

    /// The two places a Library item keeps an address: an article's page is in its external reference and its source
    /// URL is often empty; an episode's page is in the reference and its feed in the source URL (#6919). Every "do they
    /// already have this?" reads both.
    public struct ItemAddresses: Equatable, Sendable {
        public var reference: String?
        public var sourceURL: String?

        public init(reference: String?, sourceURL: String?) {
            self.reference = reference
            self.sourceURL = sourceURL
        }

        /// The web addresses among them, the page first. A file name or the app's own reference is none.
        public var web: [String] {
            [reference, sourceURL].compactMap { raw in
                guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
                      let scheme = URLComponents(string: raw)?.scheme?.lowercased(),
                      scheme == "http" || scheme == "https", CatalogTasters.host(raw) != nil else { return nil }
                return raw
            }
        }

        /// Whether the item is the page at `address`, however either was saved: `http` or `https`, "www.", a trailing
        /// slash, a fragment or tracking parameters. The rest of the query counts, so `?p=1` and `?p=2` are two pages.
        public func isPage(_ address: String) -> Bool {
            guard let wanted = Self.pageKey(address) else { return false }
            return web.contains { Self.pageKey($0) == wanted }
        }

        private static func pageKey(_ raw: String) -> String? {
            guard let key = SyncItemKey.canonicalSourceKey(raw), var components = URLComponents(string: key),
                  let host = CatalogTasters.host(key) else { return nil }
            components.host = host
            return components.string
        }
    }

    /// The pick for the end of a friend's item as the app makes it. Seeded with the item's page address, else its id.
    ///
    /// - Parameters:
    ///   - item: the friend's item's addresses; no taster on either's site.
    ///   - library: every Library item's addresses; a taster at any of them is skipped.
    public static func pick(
        from listings: [CatalogTasterListing], itemId: String, item: ItemAddresses?, library: [ItemAddresses]
    ) -> [CatalogTasterListing] {
        let own = item?.web ?? []
        return pick(from: listings, seed: own.first ?? itemId, itemURLs: own, haveURLs: library.flatMap(\.web))
    }

    /// Up to `count` tasters, in a stable rotation of `listings` keyed by `seed` (the item's id, or the link's on the
    /// web), so different friends meet different pairs and one friend meets the same pair each time.
    ///
    /// - Parameters:
    ///   - listings: the visible tasters, in catalog order (`CatalogTasters.listings`, which already leaves out Not for me).
    ///   - seed: the friend's item's page address, else its id.
    ///   - itemURLs: the friend's item's own addresses: a taster on one of their sites is skipped, and so is the item.
    ///   - haveURLs: addresses already in the Library; a taster there is skipped.
    public static func pick(
        from listings: [CatalogTasterListing], seed: String, itemURLs: [String], haveURLs: [String]
    ) -> [CatalogTasterListing] {
        guard !listings.isEmpty else { return [] }
        let itemHosts = Set(itemURLs.compactMap(CatalogTasters.host))
        let have = Set(haveURLs.compactMap(addressKey))
        let start = Int(fnv1a(seed) % UInt32(listings.count))
        var picked: [CatalogTasterListing] = []
        for offset in 0..<listings.count where picked.count < count {
            let listing = listings[(start + offset) % listings.count]
            if let host = CatalogTasters.host(listing.taster.url), itemHosts.contains(host) { continue }
            if let key = addressKey(listing.taster.url), have.contains(key) { continue }
            picked.append(listing)
        }
        return picked
    }

    /// An address without scheme, "www.", query, fragment or trailing slash, lowercased: the same page however it was
    /// pasted.
    static func addressKey(_ raw: String) -> String? {
        guard let components = URLComponents(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              let host = CatalogTasters.host(raw) else { return nil }
        var path = components.path
        while path.hasSuffix("/") { path.removeLast() }
        return (host + path).lowercased()
    }

    /// 32-bit FNV-1a over the seed's UTF-8 bytes; the web computes the same number with `Math.imul`.
    static func fnv1a(_ text: String) -> UInt32 {
        text.utf8.reduce(UInt32(2_166_136_261)) { ($0 ^ UInt32($1)) &* 16_777_619 }
    }
}
