import XCTest
@testable import SessionKit

/// The Nearby Margins list holds still while it plays (#7114).
final class NearbyMarginsHoldTests: XCTestCase {
    private typealias Candidate = NearbyMarginsHold.Candidate

    /// Six Margins, as the Design ran them: 2:00, 5:00, 8:00, 11:40, 15:00 and 18:20.
    private let six = zip(["a", "b", "c", "d", "e", "f"], [120.0, 300, 480, 700, 900, 1_100])
        .map { Candidate(id: $0.0, position: $0.1) }

    /// One visit to Now, read as time passes.
    private struct Screen {
        var hold = NearbyMarginsHold()
        var candidates: [Candidate]
        var margins: Set<String>?
        var marks: Set<String>?
        var deleted: Set<String> = []
        var source = "episode"
        var visit = 0
        var linkNotes: Set<String> = []
        var moves = 0
        var loading = false
        var mayGrow = true
        var now = Date(timeIntervalSince1970: 1_000)

        /// The ids listed at `playhead`, `after` seconds past the last reading.
        mutating func read(_ playhead: Double?, after: TimeInterval = 1) -> [String] {
            entries(playhead, after: after).map(\.id)
        }

        mutating func entries(_ playhead: Double?, after: TimeInterval = 1) -> [NearbyMarginsHold.Entry] {
            now += after
            return hold.update(
                .init(source: source, visit: visit, linkNoteIDs: linkNotes, moveCount: moves, playhead: playhead,
                      now: now, isLoading: loading, mayGrow: mayGrow),
                candidates: candidates,
                margins: margins ?? Set(candidates.filter { !$0.isMark }.map(\.id)),
                marks: marks ?? Set(candidates.filter(\.isMark).map(\.id)), deleted: deleted)
        }
    }

    func testPlayingPastAMidpointAndAMarginOnlyAddsAtTheEnd() {
        var screen = Screen(candidates: six)
        XCTAssertEqual(screen.read(509), ["a", "b", "c", "d"])
        // Worked out from the playhead, as before, the first row leaves at 8:31 and three rows slide up.
        XCTAssertEqual(screen.read(511), ["a", "b", "c", "d"])
        XCTAssertEqual(screen.read(699), ["a", "b", "c", "d"])
        XCTAssertEqual(screen.read(701), ["a", "b", "c", "d", "e"], "the new next Margin joins at the end")
        XCTAssertEqual(screen.read(901), ["a", "b", "c", "d", "e", "f"])
        XCTAssertEqual(screen.read(1_200), ["a", "b", "c", "d", "e", "f"], "passed rows stay")
    }

    func testFourOrFewerAreAllListed() {
        var screen = Screen(candidates: Array(six.prefix(3)))
        XCTAssertEqual(screen.read(10), ["a", "b", "c"])
        XCTAssertEqual(screen.read(400), ["a", "b", "c"])
    }

    func testEveryReasonToChooseKeepsTheLimitAndTheNextOne() {
        var screen = Screen(candidates: six)
        _ = screen.read(1)
        _ = screen.read(701)
        screen.moves += 1
        XCTAssertEqual(screen.read(1_000), ["c", "d", "e", "f"], "the listener skipped ahead")
        screen.moves += 1
        XCTAssertEqual(screen.read(100), ["a", "b", "c", "d"], "and back")

        screen = Screen(candidates: six)
        _ = screen.read(509)
        XCTAssertEqual(screen.read(701), ["a", "b", "c", "d", "e"])
        screen.visit += 1
        XCTAssertEqual(screen.read(701), ["c", "d", "e", "f"], "Now appeared again")
        screen.linkNotes = ["note"]
        screen.candidates.append(Candidate(id: "note", position: 710))
        XCTAssertEqual(screen.read(702), ["c", "d", "note", "e"], "a quote link's notes")
        screen.source = "other file"
        XCTAssertEqual(screen.read(10), ["a", "b", "c", "d"], "another item or file")
    }

    func testAnUnreadableClockKeepsTheList() {
        var screen = Screen(candidates: six)
        XCTAssertEqual(screen.read(701), ["c", "d", "e", "f"])
        XCTAssertEqual(screen.read(nil), ["c", "d", "e", "f"])
        screen.visit += 1
        XCTAssertEqual(screen.read(nil), ["c", "d", "e", "f"], "nothing is chosen at an unread clock")
        XCTAssertEqual(screen.read(10), ["a", "b", "c", "d"])
    }

    func testASeekNobodyAskedForDoesNotChooseAgain() {
        var screen = Screen(candidates: six)
        _ = screen.read(701)
        // A review's own return to its start: the count is not bumped. The new next Margin joins at the end.
        XCTAssertEqual(screen.read(20), ["c", "d", "e", "f", "a"])
        XCTAssertEqual(screen.read(22), ["c", "d", "e", "f", "a"])
    }

    func testASkipIsSeenWhenItsReadingArrives() {
        var screen = Screen(candidates: six)
        _ = screen.read(509)
        screen.moves += 1
        XCTAssertEqual(screen.read(509.2, after: 0.1), ["a", "b", "c", "d"], "still the old place")
        XCTAssertEqual(screen.read(1_000, after: 0.2), ["c", "d", "e", "f"])
    }

    func testARefusedSkipChoosesNothing() {
        var screen = Screen(candidates: six)
        _ = screen.read(509)
        screen.moves += 1
        XCTAssertEqual(screen.read(509.5, after: 0.1), ["a", "b", "c", "d"])
        XCTAssertEqual(screen.read(511, after: 1), ["a", "b", "c", "d"])
        XCTAssertEqual(screen.read(560, after: 1), ["a", "b", "c", "d"], "a later jump is not that skip")
    }

    func testWhatLoadsWhileTheScreenOpensIsChosen() {
        var screen = Screen(candidates: [])
        screen.loading = true
        XCTAssertEqual(screen.read(509), [])
        screen.candidates = Array(six.suffix(3))
        XCTAssertEqual(screen.read(510, after: 5), ["d", "e", "f"])
        screen.loading = false
        screen.candidates = six
        XCTAssertEqual(screen.read(510, after: 5), ["b", "c", "d", "e"], "chosen once more when the load ends")
        XCTAssertEqual(screen.read(100, after: 5), ["b", "c", "d", "e", "a"], "and then held")
    }

    func testADeletedMarginLeavesAndAMomentaryEmptyCandidateListDoesNot() {
        var screen = Screen(candidates: six)
        _ = screen.read(509)
        screen.margins = ["a", "c", "d", "e", "f"]
        screen.candidates.remove(at: 1)
        XCTAssertEqual(screen.read(510), ["a", "c", "d", "e"], "gone, and the list has room again")
        screen.candidates = []
        XCTAssertEqual(screen.read(511), ["a", "c", "d", "e"], "a note's clock is being read")
    }

    func testOwnMarginsMadeDuringTheVisitJoinAtTheEnd() {
        var screen = Screen(candidates: six)
        _ = screen.read(509)
        screen.candidates.append(Candidate(id: "watch", position: 30, ownCreatedAt: screen.now + 0.5))
        screen.candidates.append(Candidate(id: "old", position: 40, ownCreatedAt: .distantPast))
        XCTAssertEqual(screen.read(510), ["a", "b", "c", "d", "watch"], "an earlier one waits for the next choice")
    }

    func testAFriendsImportBehindThePlayheadWaits() {
        var screen = Screen(candidates: six)
        _ = screen.read(509)
        screen.candidates.append(Candidate(id: "friend", position: 500))
        XCTAssertEqual(screen.read(510), ["a", "b", "c", "d"])
        screen.candidates.append(Candidate(id: "ahead", position: 600))
        XCTAssertEqual(screen.read(511), ["a", "b", "c", "d", "ahead"], "the new next Margin")
    }

    func testMarginsSharingAPlaceJoinTogetherInIdOrder() {
        var screen = Screen(candidates: six + [Candidate(id: "e2", position: 900)])
        _ = screen.read(509)
        XCTAssertEqual(screen.read(701), ["a", "b", "c", "d", "e", "e2"])
    }

    func testAMarkComingIntoReachJoinsAndAnAnsweredOneKeepsItsPlace() {
        var screen = Screen(candidates: Array(six.prefix(2)) + [Candidate(id: "m", isMark: true, position: 700)])
        XCTAssertEqual(screen.read(310), ["a", "b"])
        XCTAssertEqual(screen.read(590), ["a", "b", "m"])
        // Answered: gone from the marks, and its Margin's row is not there yet.
        screen.candidates.removeLast()
        screen.marks = []
        XCTAssertEqual(screen.read(591), ["a", "b", "m"])
        screen.candidates.append(Candidate(id: "m", position: 700))
        let entries = screen.entries(592)
        XCTAssertEqual(entries.map(\.id), ["a", "b", "m"])
        XCTAssertEqual(entries.map(\.isMark), [false, false, false])
    }

    func testAnAnsweredMarkWithNoMarginLeavesAfterTwoSecondsAndADeletedOneAtOnce() {
        let mark = Candidate(id: "m", isMark: true, position: 130)
        var screen = Screen(candidates: [mark])
        XCTAssertEqual(screen.read(100), ["m"])
        screen.candidates = []
        XCTAssertEqual(screen.read(101), ["m"])
        XCTAssertNotNil(screen.hold.lingerEnds)
        XCTAssertEqual(screen.read(104, after: 2.5), [])

        screen = Screen(candidates: [mark])
        _ = screen.read(100)
        screen.candidates = []
        screen.deleted = ["m"]
        XCTAssertEqual(screen.read(101), [])
    }

    func testTheNearestTwoMarksAreListedByTime() {
        let marks = [30.0, 90, 110, 400].map { Candidate(id: "m\(Int($0))", isMark: true, position: $0) }
        var screen = Screen(candidates: marks)
        XCTAssertEqual(screen.read(100), ["m90", "m110"])
    }

    func testNothingJoinsWhileACardSitsUnderTheList() {
        var screen = Screen(candidates: six)
        _ = screen.read(509)
        screen.mayGrow = false
        XCTAssertEqual(screen.read(701), ["a", "b", "c", "d"])
        screen.mayGrow = true
        XCTAssertEqual(screen.read(702), ["a", "b", "c", "d", "e"])
    }

    func testWhatARowsHeightDependsOnIsFixedWhenItIsListed() {
        var screen = Screen(candidates: [Candidate(id: "a", position: 10, wordsPending: true)])
        _ = screen.read(1)
        screen.candidates = [Candidate(id: "a", position: 12, wordsPending: false, hasPhoto: true)]
        let entry = screen.entries(2)[0]
        XCTAssertTrue(entry.reservesWords, "its transcript arrived")
        XCTAssertFalse(entry.showsPhoto, "its photo arrived")
        XCTAssertEqual(entry.position, 12)
    }

    func testAListenedEmptyScreenTakesTheFirstThatComes() {
        var screen = Screen(candidates: [])
        XCTAssertEqual(screen.read(500), [])
        screen.candidates = [Candidate(id: "friend", position: 20)]
        XCTAssertEqual(screen.read(510), ["friend"])
    }

    func testMarginsThatLoadLateIntoAnEmptyListAreTheNearestOnes() {
        var screen = Screen(candidates: [])
        _ = screen.read(701)
        screen.candidates = six
        XCTAssertEqual(screen.read(702), ["c", "d", "e", "f"])
    }

    func testAnAnsweredMarkStillBeingWrittenOutKeepsRoomForItsWords() {
        var screen = Screen(candidates: [Candidate(id: "m", isMark: true, position: 130)])
        _ = screen.read(100)
        screen.candidates = []
        screen.marks = []
        screen.margins = ["m"]
        _ = screen.read(101)
        screen.candidates = [Candidate(id: "m", position: 130, wordsPending: true)]
        XCTAssertTrue(screen.entries(102)[0].reservesWords)
    }

    func testTheWidestCountdown() {
        XCTAssertEqual(PlaybackNowMargins.widestCountdownSuffix(isApproximate: false, durationMs: 60_000), " · in 88:88")
        XCTAssertEqual(PlaybackNowMargins.widestCountdownSuffix(isApproximate: true, durationMs: nil),
                       " · in about 8:88:88")
    }
}
