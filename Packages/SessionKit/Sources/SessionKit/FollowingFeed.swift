import Foundation

/// #3343: Following's one list. Friends who sent Margins and followed shows sit together, newest first, instead of
/// every friend above every show. Quiet shows stay in their own section and are not part of this list.
public enum FollowingFeed {
    public enum Row: Identifiable, Equatable, Sendable {
        case friend(FollowingFriends.Friend)
        case show(FollowingShowRow)
        /// A followed reading list (#4341). It sorts by the newest date a paper joined it.
        case papers(PaperSourceRow)
        /// A book club (#1799). It sorts by its newest post received or made, else the start or join date.
        case club(FollowingClubRow)

        public var id: String {
            switch self {
            case .friend(let friend): "friend::\(friend.id)"
            case .show(let row): "show::\(row.id)"
            case .papers(let row): "papers::\(row.id)"
            case .club(let row): "club::\(row.id)"
            }
        }

        /// The one ordering key. A friend's is `Friend.newestAt`; a show's is its previewed episode's date
        /// (`FollowingShowRow.newestEpisodeDate`, the newest episode worth hearing). Nil sorts last.
        public var sortDate: Date? {
            switch self {
            case .friend(let friend): friend.newestAt
            case .show(let row): row.newestEpisodeDate
            case .papers(let row): row.newestJoinedAt
            case .club(let row): row.sortDate
            }
        }
    }

    /// Splices two lists that are each already newest first (`FollowingFriends.friends`, `FollowingShowRows.build`)
    /// into one. Each list keeps its own order, which carries its tie-breaks; between the lists, the newer date wins
    /// and a tie puts the friend first. Rows with no date follow every dated row.
    public static func rows(friends: [FollowingFriends.Friend], shows: [FollowingShowRow]) -> [Row] {
        var merged: [Row] = []
        merged.reserveCapacity(friends.count + shows.count)
        var f = friends[...]
        var s = shows[...]
        while let friend = f.first, let show = s.first {
            if (friend.newestAt ?? .distantPast) >= (show.newestEpisodeDate ?? .distantPast) {
                merged.append(.friend(friend))
                f = f.dropFirst()
            } else {
                merged.append(.show(show))
                s = s.dropFirst()
            }
        }
        merged += f.map(Row.friend)
        merged += s.map(Row.show)
        return merged
    }

    /// Splices the followed reading lists (#4341), already newest first (`PaperSourceRow.visible`), into Following's
    /// rows. Every row keeps its order; between the two, the newer date wins and a tie keeps the friend or show first.
    /// Rows with no date stay last. Until the show list has loaded once nothing is drawn, lists included, so the first
    /// frame is already in its final order (#3753).
    public static func rows(_ rows: [Row], splicingPapers papers: [PaperSourceRow], showsLoaded: Bool) -> [Row] {
        guard showsLoaded else { return [] }
        guard !papers.isEmpty else { return rows }
        var merged: [Row] = []
        merged.reserveCapacity(rows.count + papers.count)
        var r = rows[...]
        var p = papers[...]
        while let row = r.first, let paper = p.first {
            if (row.sortDate ?? .distantPast) >= paper.newestJoinedAt {
                merged.append(row)
                r = r.dropFirst()
            } else {
                merged.append(.papers(paper))
                p = p.dropFirst()
            }
        }
        merged += r
        merged += p.map(Row.papers)
        return merged
    }

    /// Splices the book clubs that are not muted (#1799, Design "Following row") into Following's rows, newest first.
    /// Every row keeps its order; a tie keeps the friend, show or list first. Muted clubs go to Quiet
    /// (`quietClubs`). Nothing is drawn before the show list has loaded, as for lists.
    public static func rows(_ rows: [Row], splicingClubs clubs: [FollowingClubRow], showsLoaded: Bool) -> [Row] {
        guard showsLoaded else { return [] }
        let loud = clubs.filter { !$0.muted }.sorted { $0.sortDate > $1.sortDate }
        guard !loud.isEmpty else { return rows }
        var merged: [Row] = []
        merged.reserveCapacity(rows.count + loud.count)
        var r = rows[...]
        var c = loud[...]
        while let row = r.first, let club = c.first {
            if (row.sortDate ?? .distantPast) >= club.sortDate {
                merged.append(row)
                r = r.dropFirst()
            } else {
                merged.append(.club(club))
                c = c.dropFirst()
            }
        }
        merged += r
        merged += c.map(Row.club)
        return merged
    }

    /// The muted clubs, for the Quiet section, newest first.
    public static func quietClubs(_ clubs: [FollowingClubRow]) -> [FollowingClubRow] {
        clubs.filter(\.muted).sorted { $0.sortDate > $1.sortDate }
    }

    /// A club is following something (Design "Following row"), so the empty state never shows beside one.
    public static func showsEmptyState(_ showsEmptyState: Bool, clubCount: Int) -> Bool {
        showsEmptyState && clubCount == 0
    }

    /// What the screen draws (#3753). Until the show list has loaded once, friends alone would be drawn, and the
    /// shows' newer episodes would then sort above them and push them down: the "snap". So nothing is drawn until
    /// the shows are in, and the first frame is already in its final order.
    public static func visibleRows(friends: [FollowingFriends.Friend], shows: [FollowingShowRow], showsLoaded: Bool) -> [Row] {
        showsLoaded ? rows(friends: friends, shows: shows) : []
    }

    /// Whether to say "You're not following anything yet" (#3753): only when the show list has loaded and there are
    /// really no shows (Quiet ones count) and no friends. Before the load, an empty list means "not read yet".
    public static func showsEmptyState(friends: [FollowingFriends.Friend], shows: FollowingShowList, showsLoaded: Bool) -> Bool {
        showsLoaded && shows.rows.isEmpty && shows.quiet.isEmpty && friends.isEmpty
    }

    /// Following with a followed reading list (#4341), Quiet or not, is following something. Until the lists have been
    /// read, an empty list means "not read yet", as for shows.
    public static func showsEmptyState(showsEmpty: Bool, papersLoaded: Bool, followsPapers: Bool) -> Bool {
        showsEmpty && papersLoaded && !followsPapers
    }
}

/// A book club on Following (#1799): what the feed needs to place its row. The row's words come from `ClubFeed`.
public struct FollowingClubRow: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let sortDate: Date
    public let muted: Bool

    public init(id: String, sortDate: Date, muted: Bool) {
        self.id = id
        self.sortDate = sortDate
        self.muted = muted
    }

    public init(_ record: ClubRecord) {
        self.init(id: record.clubId, sortDate: ClubFeed.sortDate(of: record), muted: record.muted)
    }
}
