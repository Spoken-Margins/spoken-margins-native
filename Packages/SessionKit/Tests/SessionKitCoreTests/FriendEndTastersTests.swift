import XCTest
@testable import SessionKit

/// What a friend hears next at the end of what they were sent (#6490): two tasters, never one they have, never the
/// item's own site, the same pair for the same item (and the same pair the web picks: `friend-end-tasters.test.ts`
/// holds the same table).
final class FriendEndTastersTests: XCTestCase {
    private func listing(_ id: String, _ url: String) -> CatalogTasterListing {
        CatalogTasterListing(
            pack: SourceCatalogPack(id: id, title: id, summary: "", entryIds: []),
            taster: SourceCatalogTaster(url: url, title: id, source: id, quote: String(repeating: "q", count: 30), note: "n", minutes: 10, startPercent: 50),
            source: nil)
    }

    private lazy var four = [
        listing("a", "https://a.example.com/p/one"),
        listing("b", "https://www.b.example.org/2026/12/two/"),
        listing("c", "https://c.example.net/three"),
        listing("d", "https://d.example.com/four"),
    ]

    func testTwoDifferentTastersForAnItem() {
        let picked = FriendEndTasters.pick(from: four, seed: "item-1", itemURL: nil, haveURLs: [])
        XCTAssertEqual(picked.count, 2)
        XCTAssertNotEqual(picked[0].id, picked[1].id)
    }

    func testTheSameItemGetsTheSamePair() {
        let first = FriendEndTasters.pick(from: four, seed: "item-1", itemURL: nil, haveURLs: []).map(\.id)
        let again = FriendEndTasters.pick(from: four.reversed().reversed(), seed: "item-1", itemURL: nil, haveURLs: []).map(\.id)
        XCTAssertEqual(first, again)
    }

    /// The rotation's start, pinned so the web's 32-bit FNV-1a (`Math.imul`) can be checked against the same numbers.
    func testRotationMatchesTheWebTable() {
        XCTAssertEqual(FriendEndTasters.fnv1a(""), 2_166_136_261)
        XCTAssertEqual(FriendEndTasters.fnv1a("a"), 0xe40c292c)
        let seeds = ["item-1", "x", "abc"]
        for seed in seeds {
            let start = Int(FriendEndTasters.fnv1a(seed) % 4)
            XCTAssertEqual(FriendEndTasters.pick(from: four, seed: seed, itemURL: nil, haveURLs: []).first?.id, four[start].id, seed)
        }
    }

    func testSkipsTheItemsOwnSiteAndTheItemItself() {
        for seed in ["item-1", "x", "abc", "zz", ""] {
            let picked = FriendEndTasters.pick(from: four, seed: seed, itemURL: "https://B.example.org/other-post", haveURLs: [])
            XCTAssertFalse(picked.map(\.id).contains("b"), seed)
            XCTAssertEqual(picked.count, 2, seed)
        }
    }

    /// The same page however it was pasted: case, "www.", trailing slash, query and fragment.
    func testSkipsTastersAlreadyInTheLibrary() {
        let have = ["HTTPS://b.example.org/2026/12/two?utm_source=x#top", "http://www.a.example.com/p/one/"]
        for seed in ["item-1", "x", "abc"] {
            let ids = FriendEndTasters.pick(from: four, seed: seed, itemURL: nil, haveURLs: have).map(\.id)
            XCTAssertEqual(Set(ids), ["c", "d"], seed)
        }
    }

    func testOneLeftGivesOneAndNoneLeftGivesNone() {
        let have = four.dropLast().map(\.taster.url)
        XCTAssertEqual(FriendEndTasters.pick(from: four, seed: "s", itemURL: nil, haveURLs: have).map(\.id), ["d"])
        XCTAssertEqual(FriendEndTasters.pick(from: four, seed: "s", itemURL: nil, haveURLs: four.map(\.taster.url)), [])
        XCTAssertEqual(FriendEndTasters.pick(from: [], seed: "s", itemURL: nil, haveURLs: []), [])
    }

    /// Audit on c822c92: a taster's own AI stop layer (and "Find the good parts") made every taster's end offer "A good
    /// part next". Only a live layer a friend sent makes a friend's item.
    func testOnlyALiveLayerAFriendSentMakesAFriendsItem() {
        func layer(_ digest: String, item: String = "item", removed: Bool = false) -> ImportedCommentaryLayer {
            var layer = ImportedCommentaryLayer(
                id: digest, itemId: item, packageDigest: digest, packageId: "packet",
                itemIdentity: SharedItemIdentity(itemType: .podcast, title: "A"),
                displayLabel: "Dee (synthetic)", importedAt: Date(timeIntervalSince1970: 0))
            if removed { layer.deletedAt = Date(timeIntervalSince1970: 1) }
            return layer
        }
        let friend = layer("friend-digest")
        let aiStops = layer(ImportedCommentaryLayer.aiStopsDigestPrefix + "taster")
        let personStops = layer(ImportedCommentaryLayer.personStopsDigestPrefix + "list")
        XCTAssertTrue(FriendEndTasters.isFriendItem("item", layers: [friend]))
        XCTAssertTrue(FriendEndTasters.isFriendItem("item", layers: [aiStops, friend]))
        XCTAssertFalse(FriendEndTasters.isFriendItem("item", layers: [aiStops]), "a taster's own stops are no friend")
        XCTAssertFalse(FriendEndTasters.isFriendItem("item", layers: [personStops]))
        XCTAssertFalse(FriendEndTasters.isFriendItem("item", layers: [layer("friend-digest", removed: true)]), "a removed layer")
        XCTAssertFalse(FriendEndTasters.isFriendItem("item", layers: [layer("friend-digest", item: "other")]), "another item's")
        XCTAssertFalse(FriendEndTasters.isFriendItem("item", layers: []))
    }
}
