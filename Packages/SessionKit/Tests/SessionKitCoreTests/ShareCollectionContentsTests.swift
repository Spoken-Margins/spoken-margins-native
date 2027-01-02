import Foundation
import XCTest
@testable import SessionKit
@testable import SessionKitFeeds

/// #7215: what **Share collection** sends and what it says it leaves out. One snapshot makes the picture and the file.
final class ShareCollectionContentsTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_790_000_000)
    private let marker = "quietharbourlantern"
    private var privateAddress: String { "https://lists.example.com/private/\(marker)" }

    private func show(_ n: Int, title: String? = nil, private isPrivate: Bool = false) -> FeedSubscription {
        let url = isPrivate ? "https://feeds.example.com/show\(n).xml?token=\(marker)" : "https://feeds.example.com/show\(n).xml"
        return FeedSubscription(
            id: "sub\(n)",
            source: SourceIdentity(id: "s\(n)", kind: .podcastFeed, canonicalURL: url, host: "feeds.example.com",
                                   title: title ?? String(format: "Show %02d", n)),
            state: .active, createdAt: now)
    }

    private func list(_ shows: [FeedSubscription], name: String = "Commute") -> FollowList {
        FollowList(id: "l", name: name, members: shows.map { FollowListEditing.member(for: $0) })
    }

    private func link(_ id: String, _ url: String, title: String = "Picks", accepted: [FeedSubscription] = []) -> ListLink {
        ListLink(id: id, listId: "l", url: url, title: title, role: .include,
                 acceptedMembers: accepted.map { FollowListEditing.member(for: $0) })
    }

    private func contents(
        _ shows: [FeedSubscription], links: [ListLink] = [], rules: [ListeningRule] = [], name: String = "Commute"
    ) -> ShareCollectionContents {
        ShareCollectionContents(list: list(shows, name: name), subscriptions: shows, links: links, rules: rules)
    }

    private func text(_ export: OPMLExport) -> String { String(decoding: export.data, as: UTF8.self) }

    /// Every word the sheet shows or speaks, but for its title, which is the listener's own collection name.
    private func words(_ contents: ShareCollectionContents) -> String {
        (contents.sentences + contents.leftOutLines + [contents.voiceOverLabel, contents.fileName]).joined(separator: "\n")
    }

    func testOnePrivateShowInThreeIsSaidBeforeAnythingIsSent() {
        let made = contents([show(1), show(2), show(3, title: "Night Desk", private: true)])
        XCTAssertFalse(made.goesStraightToShareSheet)
        XCTAssertEqual(made.sentences, ["1 private feed is left out: its link works like a password."])
        XCTAssertEqual(made.leftOutLines, ["Night Desk"])
        XCTAssertEqual(
            made.voiceOverLabel,
            "1 private feed is left out: its link works like a password. Left out: Night Desk. In the file: 2 shows.")
    }

    func testTheFileHoldsWhatThePictureShowedInEveryStartingState() throws {
        let publicLink = link("p", "https://friend.example/tech.opml")
        let privateLink = link("q", privateAddress)
        let rule = ListeningRule(id: "r", action: .skip, words: ["sport"], scope: .list("l"), isOn: true, createdAt: now)
        let states: [(String, ShareCollectionContents, straight: Bool, nothing: Bool)] = [
            ("all public", contents([show(1), show(2)]), true, false),
            ("public with rules", contents([show(1)], rules: [rule]), false, false),
            ("some private", contents([show(1), show(2, private: true)]), false, false),
            ("some private with rules", contents([show(1), show(2, private: true)], rules: [rule]), false, false),
            ("all private", contents([show(1, private: true)]), false, true),
            ("all private, public link", contents([show(1, private: true)], links: [publicLink]), false, false),
            ("public shows, private link", contents([show(1)], links: [privateLink]), false, false),
            ("empty", contents([], rules: [rule]), true, false),
            ("empty, private link", contents([], links: [privateLink]), false, true),
        ]
        for (name, made, straight, nothing) in states {
            XCTAssertEqual(made.goesStraightToShareSheet, straight, name)
            XCTAssertEqual(made.hasNothingToSend, nothing, name)
            let export = made.export(includeRules: true, createdAt: now)
            let document = try OPMLParser.parse(export.data)
            XCTAssertEqual(document.feeds.map(\.title), made.sent.map(\.title), name)
            XCTAssertEqual(export.withheldPrivateCount, made.leftOut.count, name)
            XCTAssertEqual(document.includes.map(\.url), made.sentUpdateLinks.map(\.url), name)
            XCTAssertFalse(text(export).contains(marker), name)
            XCTAssertFalse(words(made).contains(marker), name)
        }
    }

    func testAPrivateShowLeavesNoTitleOrAddressInTheFile() {
        let made = contents([show(1), show(2, title: "Night Desk", private: true)])
        let file = text(made.export(includeRules: false))
        XCTAssertFalse(file.contains("Night Desk"))
        XCTAssertFalse(file.contains("show2.xml"))
    }

    func testSingularPluralAndBothKinds() {
        let two = contents(
            [show(1, private: true), show(2, private: true)],
            links: [link("a", privateAddress), link("b", "https://other.example/premium/x.opml")])
        XCTAssertEqual(two.sentences, [
            "2 private feeds are left out: their links work like a password.",
            "2 update links are left out: they work like passwords.",
        ])
        XCTAssertEqual(two.leftOutLines, ["Show 01, Show 02", "Updates from lists.example.com", "Updates from other.example"])
        XCTAssertTrue(two.voiceOverLabel.hasSuffix("Nothing to send."))
        let linkOnly = contents([show(1)], links: [link("a", privateAddress)])
        XCTAssertEqual(linkOnly.sentences, ["1 update link is left out: it works like a password."])
        XCTAssertEqual(
            linkOnly.voiceOverLabel,
            "1 update link is left out: it works like a password. Left out: Updates from lists.example.com. In the file: 1 show.")
        let many = contents((1...4).map { show($0, private: true) })
        XCTAssertEqual(many.leftOutLines, ["Show 01, Show 02 and 2 more"])
        let both = contents([show(1), show(2), show(3, private: true)], links: [link("p", "https://friend.example/tech.opml")])
        XCTAssertTrue(both.voiceOverLabel.hasSuffix("In the file: 2 shows and 1 update link."))
    }

    private func shape(_ tiles: [ShareCollectionContents.Tile]) -> [String] {
        tiles.map {
            switch $0 {
            case .show(let show): return String(show.id.dropFirst(3))
            case .more(let count): return "+\(count)"
            case .updateLink: return "link"
            }
        }
    }

    func testTiles() {
        let publicLink = [link("p", "https://friend.example/tech.opml")]
        let privateLink = [link("q", privateAddress)]
        func file(_ count: Int, _ links: [ListLink] = []) -> [String] {
            shape(contents((1...count).map { show($0) }, links: links).fileTiles)
        }
        XCTAssertEqual(file(3), ["1", "2", "3"])
        XCTAssertEqual(file(4), ["1", "2", "3", "4"])
        XCTAssertEqual(file(5), ["1", "2", "3", "+2"])
        XCTAssertEqual(file(13), ["1", "2", "3", "+10"])
        XCTAssertEqual(file(3, publicLink), ["1", "2", "3", "link"])
        XCTAssertEqual(file(4, publicLink), ["1", "2", "+2", "link"])
        func outside(_ count: Int, _ links: [ListLink] = []) -> [String] {
            shape(contents((1...count).map { show($0, private: true) }, links: links).outsideTiles)
        }
        XCTAssertEqual(outside(1), ["1"])
        XCTAssertEqual(outside(3), ["1", "2", "3"])
        XCTAssertEqual(outside(4), ["1", "2", "+2"])
        XCTAssertEqual(outside(1, privateLink), ["1", "link"])
        XCTAssertEqual(outside(3, privateLink), ["1", "+2", "link"])
        XCTAssertEqual(outside(4, privateLink), ["1", "+3", "link"])
    }

    func testAPrivateAddressGivesOnlyItsHost() throws {
        let shows = [show(1)]
        XCTAssertEqual(ListLinkWords.listTitle(documentTitle: nil, url: privateAddress), "lists.example.com")
        XCTAssertEqual(ListLinkWords.listTitle(documentTitle: nil, url: "https://friend.example/tech.opml"), "tech")
        let longPart = String(repeating: "lantern-", count: 7)
        // Names already saved: the last part, cut to 40, or with a number.
        let saved: [(name: String, address: String)] = [
            (ListLinkNaming.name(forTitle: marker, existing: []), privateAddress),
            (ListLinkNaming.name(forTitle: marker, existing: [FollowList(name: marker)]), privateAddress),
            (ListLinkNaming.name(forTitle: longPart, existing: []), "https://lists.example.com/private/\(longPart)"),
        ]
        for (name, address) in saved {
            let old = link("o", address, title: ListLinkNaming.name(forTitle: name, existing: []), accepted: shows)
            let made = contents(shows, links: [old], name: name)
            let file = text(made.export(includeRules: false))
            for part in [marker, "lantern-"] {
                XCTAssertFalse(file.contains(part), name)
                XCTAssertFalse(made.fileName.contains(part), name)
                XCTAssertFalse(words(made).contains(part), name)
            }
            XCTAssertEqual(made.fileName, "lists.example.com.opml", name)
            XCTAssertFalse(file.contains("sm:via"), name)
            let document = try OPMLParser.parse(made.export(includeRules: false).data)
            XCTAssertEqual(document.title, "lists.example.com")
            XCTAssertEqual(document.feeds.map(\.categories), [["lists.example.com"]])
            let all = text(OPMLExporter.exportAllFollows(shows, lists: [made.list], links: [old]))
            XCTAssertFalse(all.contains(marker) || all.contains("lantern-"), name)
        }
        // A name the listener chose stays.
        XCTAssertEqual(contents(shows, links: [link("o", privateAddress)], name: "Walks").fileName, "Walks.opml")
    }

    func testViaNamesAnIncludedLink() throws {
        let shows = [show(1)]
        let made = contents(shows, links: [
            link("a", privateAddress, title: marker, accepted: shows),
            link("b", "https://friend.example/tech.opml", title: "Tech picks", accepted: shows),
        ])
        XCTAssertEqual(try OPMLParser.parse(made.export(includeRules: false).data).feeds.map(\.sm.via), ["Tech picks"])
    }

    func testOnlyRulesThatReachASentShowAreCounted() {
        let privateShow = show(2, private: true)
        let onPrivate = ListeningRule(
            id: "a", action: .skip, words: ["x"], scope: .show(FollowListEditing.member(for: privateShow)), isOn: true, createdAt: now)
        let onList = ListeningRule(id: "b", action: .skip, words: ["y"], scope: .list("l"), isOn: true, createdAt: now)
        XCTAssertEqual(contents([show(1), privateShow], rules: [onPrivate, onList]).ruleCount, 1)
        XCTAssertEqual(contents([privateShow], rules: [onPrivate, onList]).ruleCount, 0)
    }
}
