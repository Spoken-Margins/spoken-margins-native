import Foundation
@testable import SessionKitSupertonic
import XCTest

/// The keeping rule for rendered chunks (#6423): what the player pins, and which chunk renders again after files
/// vanished.
final class RenderedChunkKeepingTests: XCTestCase {
    func testThePinsCoverTheChunksAheadThePlayingOneAndTheOneOnItsWay() {
        let ahead = [URL(fileURLWithPath: "/c/b.wav"), URL(fileURLWithPath: "/c/c.wav")]
        let playing = URL(fileURLWithPath: "/c/a.wav"), starting = URL(fileURLWithPath: "/c/s.wav")

        XCTAssertEqual(
            Set(RenderedChunkKeeping.pinnedFiles(renderedAhead: ahead, playing: playing, starting: starting)),
            Set(ahead + [playing, starting]))
        XCTAssertEqual(RenderedChunkKeeping.pinnedFiles(renderedAhead: [], playing: nil, starting: nil), [])
    }

    func testTheNearestMissingChunkAheadRendersAgain() {
        let order = [3, 4, 5, 6, 7]
        typealias Playhead = RenderedChunkKeeping.Playhead<Int>
        // (playhead, rendered, rendering, expected), one row per neighbouring case.
        let rows: [(String, Playhead, Set<Int>, Set<Int>, Int?)] = [
            ("all ahead gone", .playing(3), [], [], 4),
            ("the playing chunk itself is never rendered again", .playing(4), [3], [], 5),
            ("played chunks behind the playhead are not rendered again", .playing(5), [], [], 6),
            ("a gap after rendered chunks", .playing(3), [4, 5], [], 6),
            ("waiting at a seam: the awaited chunk first", .waitingFor(4), [], [], 4),
            ("waiting at a start", .waitingFor(3), [], [], 3),
            ("the nearest is rendering: its chain carries on", .playing(3), [], [4], nil),
            ("rendering further on does not stop the nearest", .playing(3), [], [6], 4),
            ("nothing missing", .playing(3), [4, 5, 6, 7], [], nil),
            ("the last chunk playing", .playing(7), [], [], nil),
            ("a playhead before the order", .playing(0), [3], [], 4),
            ("a playhead past the order", .waitingFor(9), [], [], nil),
        ]
        for (name, playhead, rendered, rendering, expected) in rows {
            XCTAssertEqual(
                RenderedChunkKeeping.firstToRenderAgain(
                    renderOrder: order, playhead: playhead,
                    isRendered: { rendered.contains($0) }, isRendering: { rendering.contains($0) }),
                expected, name)
        }
        XCTAssertNil(RenderedChunkKeeping.firstToRenderAgain(
            renderOrder: [Int](), playhead: .playing(0), isRendered: { _ in false }, isRendering: { _ in false }))
    }
}
