import XCTest
@testable import SessionKit
@testable import SpokenMarginsApp

/// #4168, #5465: after ending a live session, Save as Notes left a screen to set up a new live session. #4168 closed the
/// screen first and then opened the item, which still swapped the root's screen while the add sheet and covers were
/// closing, and the owner still met the setup card (#5465). Now the save never swaps the root's screen: the listener
/// stays on the tab they came from (the Library on the + path), with a "Saved <title>" banner whose Open opens the item.
///
/// These tests check the model's screen and banner, and the finish wrapper. They can't see a sheet or cover being
/// presented again, which is how the setup card came back while #4168's tests passed: that part is checked on a
/// simulator (the Test Desk run in #5465's Design, section 7). The close-then-announce rules are host-tested in SessionKit
/// (`LiveSessionFinishFlowTests`, #318).
@MainActor
final class LiveSessionSaveNavigationTests: XCTestCase {
    func testSavingLeavesTheScreenUnderTheLiveSessionScreenInPlace() async throws {
        let model = makeModel()
        let before = model.screen

        try await model.saveLiveSession(makeSession(title: "Shanti call"), transcript: nil, placed: [], recordingURL: nil)

        XCTAssertEqual(before, .home)
        XCTAssertEqual(model.screen, .home, "saving swapped the screen the live session screen is a cover over")
    }

    func testAnnouncingTheSaveStaysOnTheLibraryWithAnOpenAction() async throws {
        let model = makeModel()
        let saved = try await model.saveLiveSession(makeSession(title: "Shanti call"), transcript: nil, placed: [], recordingURL: nil)

        model.announceSavedLiveSession(saved)

        XCTAssertEqual(model.screen, .home, "the save left the Library for another screen")
        XCTAssertEqual(model.statusMessage, "Saved Shanti call with 2 Margins.",
                       "the confirmation counts the session's Margins, not the transcript placements Save as Notes passes")
        XCTAssertEqual(model.feedbackEvent?.message, "Saved Shanti call with 2 Margins.")
        XCTAssertEqual(model.feedbackEvent?.action?.title, "Open")
        XCTAssertEqual(model.feedbackEvent?.action?.identifier, "liveSession.saved.open")
        XCTAssertTrue(model.libraryItems.contains { $0.id == saved.itemId }, "the saved item is not in the Library")
    }

    func testTheBannersOpenLandsOnTheSavedItem() async throws {
        let model = makeModel()
        let saved = try await model.saveLiveSession(makeSession(title: "Shanti call"), transcript: nil, placed: [], recordingURL: nil)
        model.announceSavedLiveSession(saved)
        let open = try XCTUnwrap(model.feedbackEvent?.action)

        open.perform()
        try await pollUntil { model.screen == .item }

        XCTAssertEqual(model.screen, .item)
        XCTAssertEqual(model.selectedItem.id, saved.itemId)
        XCTAssertEqual(model.selectedItem.title, "Shanti call")
        XCTAssertEqual(model.activeItemId, saved.itemId)
    }

    func testOpeningTheSavedSessionLandsOnItsItemDetail() async throws {
        let model = makeModel()
        let saved = try await model.saveLiveSession(makeSession(title: "Shanti call"), transcript: nil, placed: [], recordingURL: nil)

        await model.openSavedLiveSession(saved).value

        XCTAssertEqual(model.screen, .item)
        XCTAssertEqual(model.selectedItem.id, saved.itemId)
        XCTAssertEqual(model.activeItemId, saved.itemId)
    }

    func testASavedSessionClosesTheScreenThenIsAnnouncedOnce() {
        let finish = LiveSessionFinish()
        var dismissals = 0
        var announced: [Gate1AppModel.SavedLiveSession] = []
        XCTAssertTrue(finish.beginSaving())

        finish.saved(Self.saved, dismiss: { dismissals += 1 }, announce: { announced.append($0) })

        XCTAssertEqual(dismissals, 1)
        XCTAssertTrue(announced.isEmpty, "the save was announced while the live session screen was still up")
        XCTAssertFalse(finish.showsSetup, "a closing screen showed the setup card for a new session")
        finish.screenGone { announced.append($0) }
        finish.screenGone { announced.append($0) }
        XCTAssertEqual(announced, [Self.saved], "the save is announced once, after the screen has gone")
    }

    // MARK: - Fixtures

    private static let saved = Gate1AppModel.SavedLiveSession(itemId: "item-live-4168", title: "Shanti call", marginCount: 14)

    private func makeModel() -> Gate1AppModel {
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        model.resetAndSeed()
        return model
    }

    /// An ended session the session store doesn't hold, with two typed Margins.
    private func makeSession(title: String) -> LiveSession {
        let start = Date(timeIntervalSinceNow: -600)
        return LiveSession(
            id: "live-4168-\(UUID().uuidString)", kind: .meeting, title: title, startedAt: start, endedAt: Date(),
            margins: [
                LiveSessionMargin(id: "m1-\(UUID().uuidString)", text: "Ask about the budget", markedAt: start.addingTimeInterval(60), sessionOffsetMs: 60_000),
                LiveSessionMargin(id: "m2-\(UUID().uuidString)", text: "Follow up next week", markedAt: start.addingTimeInterval(120), sessionOffsetMs: 120_000),
            ]
        )
    }
}
