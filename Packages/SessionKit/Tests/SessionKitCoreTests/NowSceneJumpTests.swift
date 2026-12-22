import Foundation
import XCTest
@testable import SessionKit

/// #5936: the rewind and fast-forward marks beside each sentence on Now, and which way a jump goes.
final class NowSceneJumpTests: XCTestCase {
    private func sentences(_ count: Int, prefix: String) -> String {
        (1...count).map { "\(prefix) sentence number \($0) says something." }.joined(separator: " ")
    }

    private struct Fixture {
        let text: String
        let chapters: [Chapter]
        func offset(of phrase: String) -> Int { (text as NSString).range(of: phrase).location }
    }

    private func fixture() -> Fixture {
        let first = sentences(12, prefix: "Opening"), second = sentences(6, prefix: "Closing")
        let text = [first, second].joined(separator: " ")
        let secondStart = first.count + 1
        return Fixture(text: text, chapters: [
            Chapter(id: "c1", title: "One", startChar: 0, endChar: secondStart, percent: 0),
            Chapter(id: "c2", title: "Two", startChar: secondStart, endChar: text.count, percent: 0)
        ])
    }

    /// Each shown row's direction, as the view computes it.
    private func directions(_ state: PlaybackNowSceneState) -> [NowSceneJump.Direction?] {
        let pivot = NowSceneJump.pivot(playingSentenceStart: state.playingSentenceID,
                                       shownSceneStart: state.shownScene.sentences.first?.start,
                                       shownIsPlaying: !state.isReadingAnotherScene)
        return state.shownScene.sentences.map { NowSceneJump.direction(rowStart: $0.start, playingSentenceStart: pivot) }
    }

    func testRowsBehindRewindRowsAheadFastForwardAndThePlayingRowHasNone() {
        XCTAssertEqual(NowSceneJump.direction(rowStart: 10, playingSentenceStart: 50), .behind)
        XCTAssertEqual(NowSceneJump.direction(rowStart: 90, playingSentenceStart: 50), .ahead)
        XCTAssertNil(NowSceneJump.direction(rowStart: 50, playingSentenceStart: 50))
        XCTAssertNil(NowSceneJump.direction(rowStart: 10, playingSentenceStart: nil), "nothing plays: no marks")
    }

    func testDirectionFollowsPlayheadNotScroll() {
        let f = fixture()
        var state = PlaybackNowSceneState(text: f.text, chapters: f.chapters)
        state.move(offset: f.offset(of: "Opening sentence number 6"))
        let following = directions(state)
        XCTAssertEqual(following.filter { $0 == .behind }.count, 5)
        XCTAssertEqual(following.filter { $0 == .ahead }.count, 6)
        XCTAssertNil(following[5], "the lit sentence offers no jump")
        // The listener scrolls up: the marks don't change, only playback moves them.
        state.listenerScrolled()
        XCTAssertEqual(directions(state), following)
        state.move(offset: f.offset(of: "Opening sentence number 7"))
        let moved = directions(state)
        XCTAssertEqual(moved[5], .behind, "the sentence just left now rewinds")
        XCTAssertNil(moved[6])
    }

    func testAnOlderSceneOnScreenIsAllBehind() {
        let f = fixture()
        var state = PlaybackNowSceneState(text: f.text, chapters: f.chapters)
        state.move(offset: f.offset(of: "Opening sentence number 12"))
        state.listenerScrolled()
        state.move(offset: f.offset(of: "Closing sentence number 1"))
        XCTAssertEqual(state.shownScene.chapterTitle, "One")
        XCTAssertNil(state.litSentence, "nothing is lit in an older scene")
        XCTAssertTrue(directions(state).allSatisfy { $0 == .behind })
        // Playback going on in the next scene keeps the same pivot, so the rows on screen draw nothing again.
        let pivot = { NowSceneJump.pivot(playingSentenceStart: state.playingSentenceID,
                                          shownSceneStart: state.shownScene.sentences.first?.start,
                                          shownIsPlaying: !state.isReadingAnotherScene) }
        let before = pivot()
        state.move(offset: f.offset(of: "Closing sentence number 2"))
        XCTAssertEqual(pivot(), before)
    }

    func testALaterSceneOnScreenIsAllAhead() {
        XCTAssertEqual(NowSceneJump.pivot(playingSentenceStart: 10, shownSceneStart: 500, shownIsPlaying: false), Int.min)
        XCTAssertEqual(NowSceneJump.direction(rowStart: 500, playingSentenceStart: Int.min), .ahead)
        XCTAssertEqual(NowSceneJump.pivot(playingSentenceStart: 10, shownSceneStart: 0, shownIsPlaying: true), 10)
    }

    func testAJumpOneSentenceAheadWhilePlayingTurnsFollowingOn() {
        let f = fixture()
        var state = PlaybackNowSceneState(text: f.text, chapters: f.chapters)
        state.move(offset: f.offset(of: "Opening sentence number 6"))
        state.listenerScrolled()
        XCTAssertFalse(state.follow.isFollowing)
        // The view moves the scene as the listener's own control before playback's next offset arrives.
        state.move(offset: f.offset(of: "Opening sentence number 7"), byListenerControl: true)
        XCTAssertTrue(state.follow.isFollowing)
        XCTAssertEqual(state.litSentence, 6)
        // Playback's own offset for the same sentence then changes nothing.
        XCTAssertFalse(state.move(offset: f.offset(of: "Opening sentence number 7") + 2))
        XCTAssertTrue(state.follow.isFollowing)
    }

    func testNoMarksDuringCaptureOnAMarginVoiceOrOnANote() {
        XCTAssertTrue(NowSceneJump.marksShown(sourcePlaying: true, voiceOrSummaryPlaying: false, capturing: false, isNote: false))
        XCTAssertFalse(NowSceneJump.marksShown(sourcePlaying: true, voiceOrSummaryPlaying: false, capturing: true, isNote: false))
        XCTAssertFalse(NowSceneJump.marksShown(sourcePlaying: false, voiceOrSummaryPlaying: false, capturing: false, isNote: false))
        XCTAssertFalse(NowSceneJump.marksShown(sourcePlaying: true, voiceOrSummaryPlaying: true, capturing: false, isNote: false),
                       "a Margin's voice plays beside the held source: no marks")
        XCTAssertFalse(NowSceneJump.marksShown(sourcePlaying: true, voiceOrSummaryPlaying: false, capturing: false, isNote: true))
    }

    func testVoiceOverNamesAndSymbols() {
        XCTAssertEqual(NowSceneJump.actionName(.behind), "Play from here, earlier")
        XCTAssertEqual(NowSceneJump.actionName(.ahead), "Play from here, later")
        XCTAssertEqual(NowSceneJump.symbol(.behind), "backward.fill")
        XCTAssertEqual(NowSceneJump.symbol(.ahead), "forward.fill")
    }
}
