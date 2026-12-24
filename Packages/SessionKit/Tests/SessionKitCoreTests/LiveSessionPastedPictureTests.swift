import XCTest
@testable import SessionKit

/// #6389: when a live session offers Paste for a copied picture. The rule is a table over every fact the screen reads.
final class LiveSessionPastedPictureTests: XCTestCase {
    private func facts(
        kind: ElsewhereKind = .other, isRunning: Bool = true, isRecording: Bool = false, isCapturingPhoto: Bool = false,
        hasPhotoWaiting: Bool = false, hasImages: Bool = true, changeCount: Int = 12, baseline: Int? = 10, pasted: Int? = nil
    ) -> LiveSessionPastedPicture.Facts {
        .init(kind: kind, isRunning: isRunning, isRecording: isRecording, isCapturingPhoto: isCapturingPhoto,
              hasPhotoWaiting: hasPhotoWaiting, clipboardHasImages: hasImages, clipboardChangeCount: changeCount,
              sessionBaselineChangeCount: baseline, pastedChangeCount: pasted)
    }

    func testAPictureCopiedDuringTheSessionIsOfferedInTheDock() {
        XCTAssertTrue(LiveSessionPastedPicture.offers(at: .dock, facts()))
    }

    func testPasteNeverShowsWithNoPictureOnTheClipboard() {
        for place in [LiveSessionPastedPicture.Place.dock, .openMargin] {
            for recording in [false, true] {
                XCTAssertFalse(LiveSessionPastedPicture.offers(at: place, facts(isRecording: recording, hasImages: false)),
                               "\(place) recording \(recording)")
            }
        }
    }

    func testPasteFollowsPhotosSessionKinds() {
        for kind in ElsewhereKind.allCases {
            XCTAssertEqual(LiveSessionPastedPicture.offers(at: .dock, facts(kind: kind)), LiveSessionPhotoMargin.offers(kind), "\(kind)")
        }
    }

    func testTheDockWaitsWhileAnythingElseIsGoingOn() {
        XCTAssertFalse(LiveSessionPastedPicture.offers(at: .dock, facts(isRunning: false)), "ended")
        XCTAssertFalse(LiveSessionPastedPicture.offers(at: .dock, facts(isRecording: true)), "recording")
        XCTAssertFalse(LiveSessionPastedPicture.offers(at: .dock, facts(isCapturingPhoto: true)), "camera open or picture being read")
        XCTAssertFalse(LiveSessionPastedPicture.offers(at: .dock, facts(hasPhotoWaiting: true)), "a picture already waiting")
    }

    func testAnOpenMarginTakesAPictureWhileRecordingUntilItHasOne() {
        XCTAssertTrue(LiveSessionPastedPicture.offers(at: .openMargin, facts(isRecording: true)))
        XCTAssertTrue(LiveSessionPastedPicture.offers(at: .openMargin, facts(isRecording: false)), "the write sheet")
        XCTAssertFalse(LiveSessionPastedPicture.offers(at: .openMargin, facts(isRecording: true, hasPhotoWaiting: true)))
        XCTAssertFalse(LiveSessionPastedPicture.offers(at: .openMargin, facts(isRunning: false, isRecording: true)))
    }

    func testAPictureCopiedBeforeTheSessionIsNotOffered() {
        XCTAssertFalse(LiveSessionPastedPicture.offers(at: .dock, facts(changeCount: 10, baseline: 10)))
        XCTAssertFalse(LiveSessionPastedPicture.offers(at: .dock, facts(baseline: nil)), "no baseline yet")
    }

    func testAPastedPictureIsNotOfferedTwiceUntilANewCopy() {
        XCTAssertFalse(LiveSessionPastedPicture.offers(at: .dock, facts(changeCount: 12, pasted: 12)))
        XCTAssertTrue(LiveSessionPastedPicture.offers(at: .dock, facts(changeCount: 13, pasted: 12)))
    }

    func testEmptyAndOversizedDataIsNeverRead() {
        XCTAssertFalse(LiveSessionPastedPicture.mayRead(byteCount: 0))
        XCTAssertTrue(LiveSessionPastedPicture.mayRead(byteCount: 3_000_000))
        XCTAssertTrue(LiveSessionPastedPicture.mayRead(byteCount: LiveSessionPastedPicture.maxRawByteCount))
        XCTAssertFalse(LiveSessionPastedPicture.mayRead(byteCount: LiveSessionPastedPicture.maxRawByteCount + 1))
    }
}
