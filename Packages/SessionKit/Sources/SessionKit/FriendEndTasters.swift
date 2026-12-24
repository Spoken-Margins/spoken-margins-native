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

    /// Up to `count` tasters, in a stable rotation of `listings` keyed by `seed` (the item's id, or the link's on the
    /// web), so different friends meet different pairs and one friend meets the same pair each time.
    ///
    /// - Parameters:
    ///   - listings: the visible tasters, in catalog order (`CatalogTasters.listings`, which already leaves out Not for me).
    ///   - seed: the friend's item's page address, else its id.
    ///   - itemURL: the friend's item's own address: a taster on the same site is skipped, and so is the item itself.
    ///   - haveURLs: addresses already in the Library; a taster there is skipped.
    public static func pick(
        from listings: [CatalogTasterListing], seed: String, itemURL: String?, haveURLs: [String]
    ) -> [CatalogTasterListing] {
        guard !listings.isEmpty else { return [] }
        let itemHost = itemURL.flatMap(CatalogTasters.host)
        let have = Set(haveURLs.compactMap(addressKey))
        let start = Int(fnv1a(seed) % UInt32(listings.count))
        var picked: [CatalogTasterListing] = []
        for offset in 0..<listings.count where picked.count < count {
            let listing = listings[(start + offset) % listings.count]
            if let itemHost, CatalogTasters.host(listing.taster.url) == itemHost { continue }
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
