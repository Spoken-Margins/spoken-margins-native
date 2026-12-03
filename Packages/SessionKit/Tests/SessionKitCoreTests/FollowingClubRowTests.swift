import Foundation
import XCTest
@testable import SessionKit

/// A book club's row on Following (#1799, Design "Following row"): it sorts among friends and shows by its newest
/// post, a muted club sits in Quiet, a list chip hides it like a friend, and a club is following something.
final class FollowingClubRowTests: XCTestCase {
    private func date(_ seconds: Double) -> Date { Date(timeIntervalSince1970: 1_790_000_000 + seconds) }

    private func show(_ id: String, at seconds: Double) -> FollowingShowRow {
        FollowingShowRow(
            id: id, title: id, newCount: 1, newestEpisodeTitle: "Episode", newestEpisodeDate: date(seconds), dateLabel: nil,
            playEntryID: nil, playItemID: nil, newestEntryID: nil, isQuiet: false, accessibilityLabel: id)
    }

    func testAClubSitsBetweenShowsByItsNewestPost() {
        let rows = FollowingFeed.rows(friends: [], shows: [show("newer", at: 100), show("older", at: 10)])
        let club = FollowingClubRow(id: "c1", sortDate: date(50), muted: false)
        let merged = FollowingFeed.rows(rows, splicingClubs: [club], showsLoaded: true)
        XCTAssertEqual(merged.map(\.id), ["show::newer", "club::c1", "show::older"])
        XCTAssertEqual(merged[1].sortDate, date(50))
        let tie = FollowingClubRow(id: "t", sortDate: date(10), muted: false)
        XCTAssertEqual(FollowingFeed.rows(rows, splicingClubs: [tie], showsLoaded: true).map(\.id).last, "club::t",
                       "a tie keeps the show first")
        XCTAssertEqual(FollowingFeed.rows(rows, splicingClubs: [], showsLoaded: true), rows, "no clubs, no change (J13)")
        XCTAssertEqual(FollowingFeed.rows([], splicingClubs: [club], showsLoaded: false), [],
                       "nothing until the shows are in, so the club row never snaps down (#3753)")
    }

    func testClubsSortAmongThemselvesNewestFirst() {
        let older = FollowingClubRow(id: "old", sortDate: date(5), muted: false)
        let newer = FollowingClubRow(id: "new", sortDate: date(80), muted: false)
        XCTAssertEqual(FollowingFeed.rows([], splicingClubs: [older, newer], showsLoaded: true).map(\.id), ["club::new", "club::old"])
    }

    func testAMutedClubGoesToQuiet() {
        let loud = FollowingClubRow(id: "loud", sortDate: date(5), muted: false)
        let muted = FollowingClubRow(id: "muted", sortDate: date(90), muted: true)
        XCTAssertEqual(FollowingFeed.rows([], splicingClubs: [loud, muted], showsLoaded: true).map(\.id), ["club::loud"])
        XCTAssertEqual(FollowingFeed.quietClubs([loud, muted]).map(\.id), ["muted"])
    }

    func testUnderAListChipAClubIsHiddenLikeAFriend() {
        let rows = FollowingFeed.rows([], splicingClubs: [FollowingClubRow(id: "c", sortDate: date(1), muted: false)], showsLoaded: true)
        let list = FollowList(id: "l", name: "News", createdAt: date(0))
        XCTAssertEqual(FollowingByList.screen(selected: "l", lists: [list], feedRows: rows, shows: FollowingShowList(), subscriptions: []).rows, [])
        XCTAssertEqual(FollowingByList.screen(selected: nil, lists: [list], feedRows: rows, shows: FollowingShowList(), subscriptions: []).rows, rows)
    }

    func testAClubIsFollowingSomething() {
        XCTAssertFalse(FollowingFeed.showsEmptyState(true, clubCount: 1))
        XCTAssertTrue(FollowingFeed.showsEmptyState(true, clubCount: 0))
        XCTAssertFalse(FollowingFeed.showsEmptyState(false, clubCount: 0))
    }

    func testTheRowSortsByTheNewestPostElseTheJoinDate() {
        let invite = ClubInvite.random()
        var record = ClubRecord(invite: invite, name: "Thursday Readers", creatorLabel: nil, role: .joined, joinedAt: date(3))
        XCTAssertEqual(FollowingClubRow(record).sortDate, date(3))
        record.muted = true
        XCTAssertTrue(FollowingClubRow(record).muted)
        XCTAssertEqual(FollowingClubRow(record).id, invite.id)
    }
}
