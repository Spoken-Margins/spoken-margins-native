import Foundation
import SessionKit

/// What **Share collection** would send, and what it leaves out (#7215): one snapshot taken at the tap. The sheet draws it
/// and the file is written from it, so the file is what the picture showed. No feed or update address is in any word here
/// beyond a host.
public struct ShareCollectionContents: Identifiable, Sendable {
    public struct Show: Equatable, Sendable, Identifiable {
        public var id: String
        public var title: String

        public init(id: String, title: String) {
            self.id = id
            self.title = title
        }
    }

    /// One square of the picture.
    public enum Tile: Equatable, Sendable, Identifiable {
        case show(Show)
        /// "+6": the shows there was no room for.
        case more(Int)
        /// One tile for all the update links.
        case updateLink

        public var id: String {
            switch self {
            case .show(let show): return "show:" + show.id
            case .more: return "more"
            case .updateLink: return "link"
            }
        }

        public var isMore: Bool {
            if case .more = self { return true }
            return false
        }
    }

    public let list: FollowList
    private let subscriptions: [FeedSubscription]
    private let links: [ListLink]
    private let rules: [ListeningRule]

    /// The shows the file writes, in its order.
    public let sent: [Show]
    /// The private shows it leaves out.
    public let leftOut: [Show]
    public let sentUpdateLinks: [ListLink]
    public let leftOutUpdateLinks: [ListLink]
    public let ruleCount: Int

    public var id: String { list.id }

    public init(list: FollowList, subscriptions: [FeedSubscription], links: [ListLink], rules: [ListeningRule]) {
        self.list = list
        self.subscriptions = subscriptions
        self.links = links
        self.rules = rules
        // The same members, order and private test as `OPMLExporter.exportList`.
        let members = subscriptions
            .filter { list.contains(feedKey: FeedURLKey.make($0.source.canonicalURL) ?? $0.source.canonicalURL) }
            .sorted { ($0.source.title ?? "").localizedCaseInsensitiveCompare($1.source.title ?? "") == .orderedAscending }
        var sent: [Show] = [], leftOut: [Show] = []
        for subscription in members {
            let show = Show(id: subscription.id, title: FollowingShowRows.displayTitle(of: subscription))
            if ShareableLinkPolicy.shareableLink(subscription.source.canonicalURL) != nil {
                sent.append(show)
            } else {
                leftOut.append(show)
            }
        }
        self.sent = sent
        self.leftOut = leftOut
        let listLinks = ListLinkScreens.links(ofList: list.id, in: links)
        sentUpdateLinks = listLinks.filter { OPMLExporter.writesInclude($0.url) }
        leftOutUpdateLinks = listLinks.filter { !OPMLExporter.writesInclude($0.url) }
        ruleCount = OPMLExporter.shareableRuleCount(list, subscriptions: subscriptions, rules: rules)
    }

    public var leavesSomethingOut: Bool { !leftOut.isEmpty || !leftOutUpdateLinks.isEmpty }
    public var hasNothingToSend: Bool { leavesSomethingOut && sent.isEmpty && sentUpdateLinks.isEmpty }
    public var goesStraightToShareSheet: Bool { ruleCount == 0 && !leavesSomethingOut }

    public func export(includeRules: Bool, createdAt: Date = Date()) -> OPMLExport {
        OPMLExporter.exportList(
            list, subscriptions: subscriptions, links: links, rules: includeRules ? rules : nil, createdAt: createdAt)
    }

    public var fileName: String { OPMLExporter.fileName(for: ListLinkNaming.sharedName(of: list, links: links)) }

    /// The file has 4 places.
    public var fileTiles: [Tile] { Self.tiles(sent, hasLink: !sentUpdateLinks.isEmpty, places: 4) }
    /// Outside it there are 3.
    public var outsideTiles: [Tile] { Self.tiles(leftOut, hasLink: !leftOutUpdateLinks.isEmpty, places: 3) }

    /// Update links keep a place first. Shows that don't fit give their last place to "+n".
    private static func tiles(_ shows: [Show], hasLink: Bool, places: Int) -> [Tile] {
        let room = places - (hasLink ? 1 : 0)
        var tiles = shows.count <= room
            ? shows.map(Tile.show)
            : shows.prefix(room - 1).map(Tile.show) + [.more(shows.count - (room - 1))]
        if hasLink { tiles.append(.updateLink) }
        return tiles
    }

    /// Why something is left out: private feeds first, then update links.
    public var sentences: [String] {
        var sentences: [String] = []
        if !leftOut.isEmpty { sentences.append(ListLinkWords.privateFeedsLeftOut(leftOut.count)) }
        if !leftOutUpdateLinks.isEmpty { sentences.append(ListLinkWords.updateLinksLeftOut(leftOutUpdateLinks.count)) }
        return sentences
    }

    /// Under the locked tiles: the shows' names (two, then "and n more"), then each different host of a left-out link.
    public var leftOutLines: [String] {
        let titles = leftOut.map(\.title)
        var lines: [String] = []
        if titles.count > 2 {
            lines.append("\(titles[0]), \(titles[1]) and \(titles.count - 2) more")
        } else if !titles.isEmpty {
            lines.append(titles.joined(separator: ", "))
        }
        return lines + updateHostLines
    }

    /// "Updates from gist.github.com", never the address. A link with no host gets no line.
    private var updateHostLines: [String] {
        var seen = Set<String>()
        return leftOutUpdateLinks.compactMap { link in
            guard let host = URLComponents(string: link.url)?.host, !host.isEmpty else { return nil }
            let name = ListLinkWords.host(link.url)
            return seen.insert(name.lowercased()).inserted ? "Updates from \(name)" : nil
        }
    }

    public var voiceOverLabel: String {
        var parts = sentences
        let named = leftOut.map(\.title) + updateHostLines
        if !named.isEmpty { parts.append("Left out: \(named.joined(separator: ", ")).") }
        var goes: [String] = []
        if !sent.isEmpty { goes.append(sent.count == 1 ? "1 show" : "\(sent.count) shows") }
        if !sentUpdateLinks.isEmpty {
            goes.append(sentUpdateLinks.count == 1 ? "1 update link" : "\(sentUpdateLinks.count) update links")
        }
        parts.append(goes.isEmpty ? "\(ListLinkWords.nothingToSend)." : "In the file: \(goes.joined(separator: " and ")).")
        return parts.joined(separator: " ")
    }
}
