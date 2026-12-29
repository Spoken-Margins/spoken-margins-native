import Foundation
import XCTest
@testable import SessionKit

/// #6008: which ending each picture leads to, and when it is owed.
final class FirstRunPathTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suite = ""

    override func setUp() {
        super.setUp()
        suite = "FirstRunPathTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    private var store: FirstRunPathStore { FirstRunPathStore(defaults: defaults) }

    func testEachPathEndsOnItsOwnScreenAndFitsItsOwnMargin() {
        XCTAssertEqual(FirstRunPath.allCases.map(\.ending), [.grownNote, .essayPage, .sendPaperBack, .sendToSomeone])
        let plain = FirstRunPath.MarginFacts()
        XCTAssertEqual(FirstRunPath.allCases.filter { $0.fits(plain) }, [.notes])
        XCTAssertTrue(FirstRunPath.essay.fits(.init(onEssayItem: true)))
        XCTAssertTrue(FirstRunPath.feedback.fits(.init(onTheirPaper: true)))
        XCTAssertTrue(FirstRunPath.touch.fits(.init(canBeShared: true)))
    }

    func testAnEndingIsOwedOnceAndForgottenByBack() {
        store.choose(.essay)
        XCTAssertEqual(store.owedPath, .essay)
        store.forget()
        XCTAssertNil(store.owedPath)

        store.choose(.notes)
        store.markShown(.notes)
        XCTAssertNil(store.owedPath, "a shown ending is not owed again")
        store.choose(.notes)
        XCTAssertNil(store.owedPath, "nor after a replay picks the same picture")
    }

    func testFilesAddedSeparatelyForgetTheEssayButKeptOnesStay() {
        store.choose(.essay)
        store.essayFilesSeparated()
        XCTAssertNil(store.path)
        store.choose(.essay)
        store.essayItemIds = ["a"]
        store.essayFilesSeparated()
        XCTAssertEqual(store.path, .essay, "another pick's sheet must not forget a kept assignment")
    }

    func testMarkingTheirPaperSwitchesAnOwedPathToFeedback() {
        store.markedTheirPaper()
        XCTAssertNil(store.path, "no path picked, none started")
        store.choose(.notes)
        store.markedTheirPaper()
        XCTAssertEqual(store.owedPath, .feedback)
    }

    func testThePicturesStayOwedAfterTheLaunchThatDecidedIt() {
        func owed(picturesOwed: Bool, pickSeen: Bool = false) -> Bool {
            FirstRunPickPolicy.owed(
                libraryWasEmptyAtLaunch: false, hasRunBefore: true, libraryItemIds: ["welcome", "x"], seededItemIds: ["welcome"],
                followedSourceCount: 0, pickSeen: pickSeen, drawerSeen: false, heldBackByFriendFile: false,
                owedAfterFailure: false, picturesOwed: picturesOwed)
        }
        XCTAssertTrue(owed(picturesOwed: true), "killed on the pictures: shown again")
        XCTAssertFalse(owed(picturesOwed: false), "an upgrade is never owed")
        XCTAssertFalse(owed(picturesOwed: true, pickSeen: true))
    }

    func testAFriendSeesThemOnlyAfterFinishingWhatTheyWereSent() {
        func due(playable: Int = 2, unheard: Int = 0, finished: Bool = false, playing: Bool = false,
                 library: Bool = true, other: Bool = false) -> Bool {
            FirstRunFriendPictures.isDue(
                playableFriendMargins: playable, unheardPlayableMargins: unheard, itemFinished: finished,
                somethingPlaying: playing, arrivedOnLibrary: library, somethingElseDue: other)
        }
        XCTAssertTrue(due())
        XCTAssertFalse(due(unheard: 1))
        XCTAssertFalse(due(playing: true))
        XCTAssertFalse(due(library: false))
        XCTAssertFalse(due(other: true))
        XCTAssertFalse(due(playable: 0), "none can play: only finishing counts")
        XCTAssertTrue(due(playable: 0, finished: true))
    }

    func testAnOwedEndingPlaysALaterMarginBackToo() {
        func plan(owed: Bool) -> HearItLand.Plan {
            HearItLand.plan(kind: .spoken, heardFirstMargin: true, hadSavedMarginBefore: true, savedOverHeldVoice: false,
                            sourcePlaysAfterSave: true, pathEndingOwed: owed)
        }
        XCTAssertEqual(plan(owed: false), .none)
        XCTAssertEqual(plan(owed: true), .playBack)
    }

    func testAPathsEndingStandsInForTheQuestion() {
        let question = MarginDestinationQuestion(defaults: defaults)
        question.answeredByPath(.touch)
        XCTAssertEqual(question.current, .person, "Settings says what Keep in touch opened")
        XCTAssertFalse(question.shouldPresent(
            firstMarginHeardColdInstall: true, appActive: true, somethingPresented: false, recording: false,
            speechAskOutstanding: false, friendShareCardShowing: false))
    }
}

final class EssayPageBegunQuoteTests: XCTestCase {
    func testTheHearLabelNamesTheTimeWhenThereIsOne() {
        XCTAssertEqual(EssayPage.hearLabel(mediaTimeMs: 192_400), "Hear this Margin, 3:12")
        XCTAssertEqual(EssayPage.hearLabel(mediaTimeMs: nil), "Hear this Margin")
        XCTAssertEqual(EssayPage.hearLabel(mediaTimeMs: -1), "Hear this Margin")
    }
}
