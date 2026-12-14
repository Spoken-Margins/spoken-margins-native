import XCTest
@testable import SessionKit

/// #6276: back from Now Playing, the playing podcast's row said "9 min" under the swipe, "86%" when it landed and
/// "9 min" again after the Library read. The live place gives the row the words the read will give it.
final class LibraryRowLivePlaceTests: XCTestCase {
    private func podcastRow(percent: Int?, placeMs: Int?) -> LibraryItemRow {
        var row = LibraryItemRow(
            id: "ep", title: "Episode", status: "ready", canDelete: true,
            hasContinuationSession: percent != nil, continuationProgressPercent: percent, mediaType: "podcast"
        )
        row.mediaDurationMs = 60 * 60_000
        row.continuationMediaTimeMs = placeMs
        return row
    }

    func testThePlayingPodcastRowSaysTheTimeLeftTheReadWillSay() {
        // Saved at 50:00 by the last read; playback has since reached 51:30 (85%).
        var row = podcastRow(percent: 83, placeMs: 50 * 60_000)
        LibraryRowLivePlace.apply(to: &row, progressPercent: 85, mediaTimeMs: 51 * 60_000 + 30_000)

        let read = podcastRow(percent: 85, placeMs: 51 * 60_000 + 30_000)
        XCTAssertEqual(LibraryRowLines(row: row).progress, LibraryRowLines(row: read).progress)
        XCTAssertEqual(LibraryRowLines(row: row).progress, "9 min", "the time left, never the bare percent")
        XCTAssertEqual(row.continuationMediaTimeMs, 51 * 60_000 + 30_000)
    }

    func testWithNoLivePlaceTheRowSaysThePercentNotAStaleTimeLeft() {
        // #4062: the saved place is older than the percent, so "N min left" from it would be wrong.
        var row = podcastRow(percent: 83, placeMs: 50 * 60_000)
        LibraryRowLivePlace.apply(to: &row, progressPercent: 85, mediaTimeMs: nil)
        XCTAssertNil(row.continuationMediaTimeMs)
        XCTAssertEqual(LibraryRowLines(row: row).progress, "85%")
    }

    func testATextRowNeverTakesAMediaPlace() {
        var row = LibraryItemRow(id: "a", title: "Article", status: "ready", canDelete: true, continuationProgressPercent: 10)
        row.textCharacterCount = 20_000
        LibraryRowLivePlace.apply(to: &row, progressPercent: 40, mediaTimeMs: 90_000)
        XCTAssertNil(row.continuationMediaTimeMs, "a voice's time reading a text is not a place in it")
        XCTAssertEqual(row.continuationProgressPercent, 40)
        XCTAssertTrue(row.hasContinuationSession)
    }

    func testANegativeTimeIsTheStart() {
        var row = podcastRow(percent: nil, placeMs: nil)
        LibraryRowLivePlace.apply(to: &row, progressPercent: 1, mediaTimeMs: -40)
        XCTAssertEqual(row.continuationMediaTimeMs, 0)
    }
}
