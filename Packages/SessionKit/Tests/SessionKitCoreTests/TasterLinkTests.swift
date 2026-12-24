import Foundation
import XCTest
@testable import SessionKit

/// Taster links (#6514): which addresses are taster links, which pack they name, and what the app does with that pack.
final class TasterLinkTests: XCTestCase {
    private func link(_ text: String) -> TasterLink? { URL(string: text).flatMap(TasterLink.init) }
    private func isAddress(_ text: String) -> Bool { URL(string: text).map(TasterLink.isTasterLinkAddress) ?? false }

    // MARK: The address table (the Design's neighbours)

    func testTheLinkAsTheWebWritesItNamesItsPack() {
        XCTAssertEqual(link("https://spokenmargins.com/t/#pack=curious-generalist")?.packId, "curious-generalist")
        XCTAssertEqual(TasterLink(packId: "money-works")?.url.absoluteString, "https://spokenmargins.com/t/#pack=money-works")
        XCTAssertEqual(link(TasterLink(packId: "money-works")!.url.absoluteString)?.packId, "money-works", "round trip")
    }

    func testTheAddressNeighbours() {
        let rows: [(String, Bool)] = [
            ("https://spokenmargins.com/t", true),
            ("https://spokenmargins.com/t/", true),
            ("https://SPOKENMARGINS.COM/t/", true),
            ("https://spokenmargins.proximitytoprogress.com/t/", true),
            ("https://spokenmargins.com/T/", false),
            ("https://spokenmargins.com/t/x", false),
            ("https://spokenmargins.com/tt/", false),
            ("https://spokenmargins.com/t//", false),
            ("https://spokenmargins.com/l/abc", false),
            ("https://spokenmargins.com/q", false),
            ("http://spokenmargins.com/t/", false),
            ("https://app.spokenmargins.com/t/", false),
            ("https://evil.example.com/t/", false),
            ("spokenmargins://t/", false),
        ]
        for (text, expected) in rows {
            XCTAssertEqual(isAddress(text), expected, text)
        }
    }

    func testTheFragmentNeighbours() {
        let rows: [(String, String?)] = [
            ("https://spokenmargins.com/t/", nil), // no # part
            ("https://spokenmargins.com/t/#", nil),
            ("https://spokenmargins.com/t/#pack=", nil),
            ("https://spokenmargins.com/t/#pack", nil),
            ("https://spokenmargins.com/t#pack=a", "a"), // no slash
            ("https://spokenmargins.com/t/#pack=a&pack=b", "a"), // the first wins
            ("https://spokenmargins.com/t/#from=web&pack=big-questions&x=1", "big-questions"), // other keys ignored
            ("https://spokenmargins.com/t/#pack=Big-Questions", nil), // ids are lower case
            ("https://spokenmargins.com/t/#pack=big%2Dquestions", "big-questions"), // percent-encoded as written
            ("https://spokenmargins.com/t/#pack=big%20questions", nil),
            ("https://spokenmargins.com/t/#pack=big_questions", nil),
            ("https://spokenmargins.com/t/#pack=%C3%A9", nil), // not ASCII
            ("https://spokenmargins.com/t/#pack=../l/abc", nil),
            ("https://spokenmargins.com/t/#pack=https%3A%2F%2Fevil.example.com", nil), // never an address
            ("https://spokenmargins.com/t/#pack=" + String(repeating: "a", count: 64), String(repeating: "a", count: 64)),
            ("https://spokenmargins.com/t/#pack=" + String(repeating: "a", count: 65), nil),
            ("https://spokenmargins.com/t/?pack=a", nil), // a query never reaches the page's script either
        ]
        for (text, expected) in rows {
            XCTAssertEqual(link(text)?.packId, expected, text)
        }
        XCTAssertNil(TasterLink(packId: ""))
        XCTAssertNil(TasterLink(packId: "A"))
    }

    func testEveryPackInTheSitesCatalogHasAnIdALinkCanCarry() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Site/onboarding/catalog/v1/catalog.json")
        let catalog = try JSONDecoder().decode(SourceCatalog.self, from: Data(contentsOf: url))
        let packs = try XCTUnwrap(catalog.packs)
        XCTAssertFalse(packs.isEmpty)
        for pack in packs {
            XCTAssertTrue(TasterLink.isPackId(pack.id), pack.id)
            XCTAssertEqual(TasterLink(packId: pack.id).flatMap { link($0.url.absoluteString) }?.packId, pack.id)
        }
    }

    // MARK: Resolving the pack

    private static func show(_ id: String) -> SourceCatalogEntry {
        SourceCatalogEntry(id: id, kind: .podcastFeed, contentKind: .podcast, title: "Show \(id)", feedURL: "https://feeds.example.com/\(id).xml",
                           subjects: ["science"], provenanceIds: ["p"])
    }

    private static func writer(_ id: String, host: String) -> SourceCatalogEntry {
        SourceCatalogEntry(id: id, kind: .articleFeed, contentKind: .newsletter, title: "Writer \(id)", feedURL: "https://\(host)/feed",
                           websiteURL: "https://\(host)", subjects: ["science"], provenanceIds: ["p"])
    }

    private static func catalog() -> SourceCatalog {
        let taster = SourceCatalogTaster(url: "https://alpha.example.com/p/good", title: "Good", source: "Writer w-a",
                                         quote: "A passage long enough to be a quote.", note: "A note.", minutes: 10, startPercent: 50)
        let packs = [
            SourceCatalogPack(id: "a", title: "A", summary: "A.", entryIds: ["s1", "s2", "s3", "w-a"], taster: taster),
            SourceCatalogPack(id: "c", title: "C", summary: "C.", entryIds: ["s4", "s5", "s6", "s1"]),
        ]
        return SourceCatalog(
            schemaVersion: SourceCatalog.currentSchemaVersion, catalogId: "test", contentVersion: 1, title: "Test",
            generatedAt: "2026-11-14T12:00:00Z", locale: nil,
            provenance: [SourceCatalogProvenance(id: "p", kind: "hand_curated", url: nil, country: nil, appleGenreId: nil, chartUpdatedAt: nil, fetchedAt: "2026-11-14T12:00:00Z", note: nil)],
            subjects: [SourceCatalogSubject(id: "science", title: "Science")], starterRows: nil, packs: packs,
            entries: (1...6).map { show("s\($0)") } + [writer("w-a", host: "alpha.example.com")]
        )
    }

    func testAKnownPackResolvesToTheSameListingTheDrawerPlays() throws {
        let catalog = Self.catalog()
        let drawer = try XCTUnwrap(CatalogTasters.listings(in: catalog, notForMe: .empty).first { $0.id == "a" })
        XCTAssertEqual(TasterLink.resolve(packId: "a", in: catalog, notForMe: .empty), .listing(drawer))
    }

    func testAnUnknownPackOrAPackWithNoTasterIsUnknown() {
        XCTAssertEqual(TasterLink.resolve(packId: "zzz", in: Self.catalog(), notForMe: .empty), .unknown)
        XCTAssertEqual(TasterLink.resolve(packId: "c", in: Self.catalog(), notForMe: .empty), .unknown)
    }

    func testATasterWhoseSourceNotForMeHidIsHiddenNeverPlayed() {
        let notForMe = NotForMeSnapshot(hiddenEntryIds: ["w-a"])
        XCTAssertEqual(TasterLink.resolve(packId: "a", in: Self.catalog(), notForMe: notForMe), .hidden)
    }

    func testAPackNotForMeHidWhollyIsHidden() {
        let notForMe = NotForMeSnapshot(hiddenEntryIds: ["s1", "s2", "s3", "w-a"])
        XCTAssertEqual(TasterLink.resolve(packId: "a", in: Self.catalog(), notForMe: notForMe), .hidden)
    }
}
