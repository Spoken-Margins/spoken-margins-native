import XCTest
@testable import SessionKit

/// #4168, #5465: after ending a live session, Save as Notes left a screen to set up a new live session. The screen now
/// closes first and, once it has gone, the save is announced once on the tab the listener came from; nothing opens an
/// item by itself. These tests moved from the app-hosted suite (#318); the app's `LiveSessionSaveNavigationTests` still
/// checks its wrapper.
final class LiveSessionFinishFlowTests: XCTestCase {
    private struct Saved: Equatable { let itemId: String }
    private static let saved = Saved(itemId: "item-live-4168")

    func testASecondTapWhileSavingDoesNotSaveAgain() {
        var finish = LiveSessionFinishFlow<Saved>()
        var announced: [Saved] = []

        XCTAssertTrue(finish.beginSaving())
        XCTAssertFalse(finish.beginSaving(), "a second tap during Saving… started another save")
        finish.saved(Self.saved, dismiss: {}, announce: { announced.append($0) })
        XCTAssertFalse(finish.beginSaving(), "a tap while the screen closes saved the session again")
        finish.screenGone { announced.append($0) }
        XCTAssertEqual(announced, [Self.saved], "a double tap posted more than one banner")
    }

    func testAFailedSaveLeavesTheSessionToSaveAgain() {
        var finish = LiveSessionFinishFlow<Saved>()
        var announced: [Saved] = []

        XCTAssertTrue(finish.beginSaving())
        finish.saveFailed()
        finish.screenGone { announced.append($0) }

        XCTAssertEqual(finish.state, .open)
        XCTAssertTrue(announced.isEmpty, "a failed save was announced")
        finish.screenAppeared()
        XCTAssertTrue(finish.beginSaving(), "after a failure the session can be saved again")
    }

    func testASavedSessionClosesTheScreenThenIsAnnouncedOnce() {
        var finish = LiveSessionFinishFlow<Saved>()
        var dismissals = 0
        var announced: [Saved] = []
        XCTAssertTrue(finish.beginSaving())

        finish.saved(Self.saved, dismiss: { dismissals += 1 }, announce: { announced.append($0) })

        XCTAssertEqual(dismissals, 1)
        XCTAssertTrue(announced.isEmpty, "the save was announced while the live session screen was still up")
        XCTAssertFalse(finish.showsSetup, "a closing screen showed the setup card for a new session")
        finish.screenGone { announced.append($0) }
        finish.screenGone { announced.append($0) }
        XCTAssertEqual(announced, [Self.saved], "the save is announced once, after the screen has gone")
        XCTAssertEqual(finish.state, .closed)
    }

    /// Back during Saving…, or the app sent to the background or the phone locked while saving (#5465 Design 5).
    func testASaveFinishingAfterTheScreenWentIsAnnouncedAtOnce() {
        var finish = LiveSessionFinishFlow<Saved>()
        var dismissals = 0
        var announced: [Saved] = []
        XCTAssertTrue(finish.beginSaving())
        finish.screenGone { announced.append($0) }

        finish.saved(Self.saved, dismiss: { dismissals += 1 }, announce: { announced.append($0) })

        XCTAssertEqual(announced, [Self.saved])
        XCTAssertEqual(dismissals, 0)
        XCTAssertFalse(finish.showsSetup)
    }

    func testAScreenBackFromItsOwnCoverWaitsToAnnounce() {
        var finish = LiveSessionFinishFlow<Saved>()
        var announced: [Saved] = []
        finish.screenGone { announced.append($0) } // the recording cover over it
        finish.screenAppeared()
        XCTAssertTrue(finish.beginSaving())

        finish.saved(Self.saved, dismiss: {}, announce: { announced.append($0) })

        XCTAssertTrue(announced.isEmpty, "the save was announced under a live session screen that was showing again")
    }

    func testDiscardingNeverShowsTheSetupCardOrAnnounces() {
        var finish = LiveSessionFinishFlow<Saved>()
        var announced: [Saved] = []

        finish.discarded()
        finish.screenGone { announced.append($0) }

        XCTAssertFalse(finish.showsSetup)
        XCTAssertTrue(announced.isEmpty)
    }

    func testAFreshScreenShowsTheSetupCardAndIsNotSaving() {
        let finish = LiveSessionFinishFlow<Saved>()
        XCTAssertTrue(finish.showsSetup)
        XCTAssertFalse(finish.isSaving)
        XCTAssertEqual(finish.state, .open)
    }

    func testASaveCannotFinishTwiceOrAfterADiscard() {
        var finish = LiveSessionFinishFlow<Saved>()
        var dismissals = 0
        XCTAssertTrue(finish.beginSaving())
        finish.saved(Self.saved, dismiss: { dismissals += 1 }, announce: { _ in })
        finish.saved(Saved(itemId: "second"), dismiss: { dismissals += 1 }, announce: { _ in })
        XCTAssertEqual(dismissals, 1, "a second finished save closed the screen again")
        XCTAssertEqual(finish.state, .saved(Self.saved), "a second finished save replaced the first")

        var discarded = LiveSessionFinishFlow<Saved>()
        discarded.discarded()
        var announced: [Saved] = []
        discarded.saved(Self.saved, dismiss: { dismissals += 1 }, announce: { announced.append($0) })
        XCTAssertEqual(discarded.state, .closed)
        XCTAssertTrue(announced.isEmpty)
    }
}
