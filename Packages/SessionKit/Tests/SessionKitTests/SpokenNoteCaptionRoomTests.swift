import XCTest
@testable import SessionKit

/// The note's audio caption keeps the room of its longest state (#6479), so a state reached on its own (making, ready,
/// hot, failed) never moves Play note above it. The room is built from `everyCaptionShape`, which must hold every state.
final class SpokenNoteCaptionRoomTests: XCTestCase {
    /// The exhaustive switch makes a new state a compile error here until it is given a key and added to the list.
    private func key(_ state: SpokenNoteCleanState) -> String {
        switch state {
        case .asRecorded: return "asRecorded"
        case .untilPlayed: return "untilPlayed"
        case .making: return "making"
        case .needsPause: return "needsPause"
        case .ready: return "ready"
        case .nothingToRemove: return "nothingToRemove"
        case .hot: return "hot"
        case .failed(.noSpace): return "failed.noSpace"
        case .failed(.other): return "failed.other"
        }
    }

    func testEveryStateHasAShapeInTheRoom() {
        let all: Set<String> = ["asRecorded", "untilPlayed", "making", "needsPause", "ready", "nothingToRemove", "hot",
                                "failed.noSpace", "failed.other"]
        XCTAssertEqual(Set(SpokenNoteCleanState.everyCaptionShape.map(key)), all)
    }

    func testTheRoomHoldsTheLongestPercent() {
        for version in SpokenNoteAudioVersion.allCases {
            let making = SpokenNoteCleanWords.caption(.making(fraction: 1), version: version).line
            let early = SpokenNoteCleanWords.caption(.making(fraction: 0.09), version: version).line
            XCTAssertGreaterThanOrEqual(making.count, early.count, "100% is the widest percent (\(version))")
        }
    }
}
