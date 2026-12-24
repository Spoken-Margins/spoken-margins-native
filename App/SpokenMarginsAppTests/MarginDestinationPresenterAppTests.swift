import XCTest
import SessionKit
import SessionKitFeeds
@testable import SpokenMarginsApp

/// #4672: the root raises "Where should this go?" once, after the first Margin is heard on a cold install, and never
/// again once it has been presented, even after the app is rebuilt over the same defaults. The rules are host-tested
/// in `MarginDestinationQuestionTests`; this checks the app's wiring of them through the real model. Runs on `main-t3`.
@MainActor
final class MarginDestinationPresenterAppTests: XCTestCase {
    private var priorOnboardingSteps: Any?
    private var priorEntry: Any?
    private var priorArrival: Any?
    private var originalSpeech: SpeechAskController!
    private var suites: [String] = []

    override func setUpWithError() throws {
        try super.setUpWithError()
        let defaults = UserDefaults.standard
        priorOnboardingSteps = defaults.object(forKey: Gate1AppModel.onboardingStepsKey)
        priorEntry = defaults.object(forKey: Gate1AppModel.firstRunEntryKey)
        priorArrival = defaults.object(forKey: FirstLaunchArrival.itemIdKey)
        defaults.set(FirstRunEntry.coldInstall.rawValue, forKey: Gate1AppModel.firstRunEntryKey)
        defaults.removeObject(forKey: FirstLaunchArrival.itemIdKey)
        // iOS has answered Speech Recognition, so #4715's card is not owed and doesn't hold the sheet back.
        originalSpeech = SpeechAskController.shared
        SpeechAskController.shared = SpeechAskController(
            defaults: makeDefaults(), access: { .authorized }, isSuppressed: { false }, askSystem: {})
    }

    override func tearDownWithError() throws {
        SpeechAskController.shared = originalSpeech
        for suite in suites { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let restored: [(Any?, String)] = [
            (priorOnboardingSteps, Gate1AppModel.onboardingStepsKey),
            (priorEntry, Gate1AppModel.firstRunEntryKey),
            (priorArrival, FirstLaunchArrival.itemIdKey),
        ]
        for (value, key) in restored {
            if let value { UserDefaults.standard.set(value, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
        }
        try super.tearDownWithError()
    }

    private func makeDefaults() -> UserDefaults {
        let suite = "MarginDestinationPresenterAppTests-\(UUID().uuidString)"
        suites.append(suite)
        return UserDefaults(suiteName: suite)!
    }

    private func freshModel(heard: Bool) -> Gate1AppModel {
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        model.resetAndSeed()
        model.resetOnboardingProgressForTesting()
        if heard { model.markOnboardingSteps([.heardFirstMargin]) }
        model.screen = .playback
        return model
    }

    /// Two calm checks 2 seconds apart: the first starts the wait, the second presents.
    private func checkCalm(_ presenter: MarginDestinationPresenter, _ model: Gate1AppModel, from start: Date = Date()) {
        presenter.check(model: model, appActive: true, drawerShowing: false, liveCoverShowing: false, keyboardShowing: false, now: start)
        presenter.check(model: model, appActive: true, drawerShowing: false, liveCoverShowing: false, keyboardShowing: false,
                        now: start.addingTimeInterval(MarginDestinationPresenter.calmDelay + 0.1))
    }

    func testRisesOnceAfterTheFirstMarginIsHeardAndNotAgainAfterARebuild() {
        let defaults = makeDefaults()
        let model = freshModel(heard: true)
        let presenter = MarginDestinationPresenter(defaults: defaults, isSuppressed: { false }, uiKitPresentation: { false })
        checkCalm(presenter, model)
        XCTAssertTrue(presenter.isPresented, "a cold install whose first Margin was heard is asked")

        // The listener swipes it away; a relaunch builds a new presenter over the same defaults.
        presenter.isPresented = false
        presenter.dismissed(model: model, drawer: CatalogDrawerModel(store: nil, subscriptions: { [] }, follow: { _ in "" })) { _ in }
        let relaunched = MarginDestinationPresenter(defaults: defaults, isSuppressed: { false }, uiKitPresentation: { false })
        XCTAssertFalse(relaunched.isOwed(model: model), "shown counts as asked")
        checkCalm(relaunched, model)
        XCTAssertFalse(relaunched.isPresented, "never presented twice")
    }

    func testWaitsForTheFirstMarginAndForTwoCalmSeconds() {
        let defaults = makeDefaults()
        let notHeard = freshModel(heard: false)
        let presenter = MarginDestinationPresenter(defaults: defaults, isSuppressed: { false }, uiKitPresentation: { false })
        checkCalm(presenter, notHeard)
        XCTAssertFalse(presenter.isPresented, "nothing is asked before the first Margin")

        let model = freshModel(heard: true)
        let start = Date()
        presenter.check(model: model, appActive: true, drawerShowing: false, liveCoverShowing: false, keyboardShowing: false, now: start)
        presenter.check(model: model, appActive: true, drawerShowing: false, liveCoverShowing: false, keyboardShowing: false, now: start.addingTimeInterval(1))
        XCTAssertFalse(presenter.isPresented, "not before 2 seconds of calm")
        presenter.check(model: model, appActive: true, drawerShowing: true, liveCoverShowing: false, keyboardShowing: false, now: start.addingTimeInterval(2.5))
        XCTAssertFalse(presenter.isPresented, "the drawer is up")
        presenter.check(model: model, appActive: true, drawerShowing: false, liveCoverShowing: false, keyboardShowing: false, now: start.addingTimeInterval(3))
        XCTAssertFalse(presenter.isPresented, "the drawer closing starts the wait again")
        presenter.check(model: model, appActive: true, drawerShowing: false, liveCoverShowing: false, keyboardShowing: false, now: start.addingTimeInterval(5.1))
        XCTAssertTrue(presenter.isPresented)
    }

    /// Test Desk run of PR #5487: the sheet rose while iOS's Speech Recognition prompt, raised by the card's Yes, was
    /// still on screen. It now waits until iOS's prompt is answered.
    func testWaitsBehindIOSsSpeechPromptAfterYesUntilItIsAnswered() async {
        final class Access { var state: SpeechRecognitionAccessState = .notDetermined }
        let access = Access()
        let speech = SpeechAskController(
            defaults: makeDefaults(), access: { access.state }, isSuppressed: { false }, askSystem: {})
        SpeechAskController.shared = speech
        speech.spokenMarginSaved(isWritten: false)
        await speech.yes(model: nil).value // the card's Yes; iOS's prompt is now up and unanswered

        let model = freshModel(heard: true)
        let presenter = MarginDestinationPresenter(defaults: makeDefaults(), isSuppressed: { false }, uiKitPresentation: { false })
        checkCalm(presenter, model)
        XCTAssertFalse(presenter.isPresented, "not behind iOS's Speech Recognition prompt")

        access.state = .authorized // Allow
        checkCalm(presenter, model, from: Date().addingTimeInterval(10))
        XCTAssertTrue(presenter.isPresented, "rises once iOS's prompt is answered")
    }

    func testAnUpgradeThatHeardItsFirstMarginUnderAnEarlierBuildIsNeverAsked() {
        let defaults = makeDefaults()
        let model = freshModel(heard: true)
        let presenter = MarginDestinationPresenter(defaults: defaults, isSuppressed: { false }, uiKitPresentation: { false })
        presenter.settleUpgrade(model: model)
        checkCalm(presenter, model)
        XCTAssertFalse(presenter.isPresented, "an existing Library is never asked")
    }

    func testAFriendsArrivalIsNeverAsked() {
        UserDefaults.standard.set("item-pill", forKey: FirstLaunchArrival.itemIdKey)
        let model = freshModel(heard: true)
        let presenter = MarginDestinationPresenter(defaults: makeDefaults(), isSuppressed: { false }, uiKitPresentation: { false })
        checkCalm(presenter, model)
        XCTAssertFalse(presenter.isPresented, "a friend's arrival gets Follow this show, not the question")
    }

    // MARK: Kept news (#5554)

    private var drawer: CatalogDrawerModel { CatalogDrawerModel(store: nil, subscriptions: { [] }, follow: { _ in "" }) }

    /// A presented first-run sheet over `defaults`, then closed as `close` does.
    private func presentAndClose(_ model: Gate1AppModel, defaults: UserDefaults,
                                 close: (MarginDestinationPresenter) -> Void) -> MarginDestinationPresenter {
        let presenter = MarginDestinationPresenter(defaults: defaults, isSuppressed: { false }, uiKitPresentation: { false })
        checkCalm(presenter, model)
        XCTAssertTrue(presenter.isPresented, "precondition: the sheet is up")
        close(presenter)
        presenter.isPresented = false
        presenter.dismissed(model: model, drawer: drawer) { _ in }
        return presenter
    }

    /// A swipe with nothing chosen while the Now pane isn't showing: the card can't say it, so the banner does, with Change.
    func testASwipeWithTheNowPaneHiddenGivesTheBannerWithChange() {
        HearItLandState.shared.reset()
        defer { HearItLandState.shared.reset() }
        PlaybackPaneVisibility.shared.screenShowing = true
        PlaybackPaneVisibility.shared.nowShowing = false // the Timeline pane is up
        defer { PlaybackPaneVisibility.shared.screenShowing = false }
        let model = freshModel(heard: true)
        _ = presentAndClose(model, defaults: makeDefaults()) { _ in }
        XCTAssertEqual(model.feedbackEvent?.message, "Kept in your Margins tab.")
        XCTAssertEqual(model.feedbackEvent?.action?.title, "Change")
        XCTAssertEqual(model.feedbackEvent?.symbol, "tray.full")
        XCTAssertNil(HearItLandState.shared.aftermath.kept, "never both: the card must not also say it")
    }

    /// A tile hands the root a screen: no kept news.
    func testATileGivesNoKeptNews() {
        HearItLandState.shared.reset()
        defer { HearItLandState.shared.reset() }
        let model = freshModel(heard: true)
        _ = presentAndClose(model, defaults: makeDefaults()) { $0.pendingAction = .meetings }
        XCTAssertNotEqual(model.feedbackEvent?.message, "Kept in your Margins tab.")
        XCTAssertNil(HearItLandState.shared.aftermath.kept)
    }

    /// Your AI's Play All, opened from this sheet's Your AI step, is handed to the sheet and plays once it has closed
    /// (#6361): playing while a sheet inside the tabs was still up left it orphaned over Now Playing.
    func testAPlayAllHandedFromYourAIPlaysOnceTheSheetHasClosed() {
        HearItLandState.shared.reset()
        defer { HearItLandState.shared.reset() }
        let model = freshModel(heard: true)
        let plan = LibraryCollectionPlayPlan(label: .start, startItemID: "item-pill", queuedItemIDs: [])
        var offered: NewMarginsOfferRequest?
        let presenter = MarginDestinationPresenter(defaults: makeDefaults(), isSuppressed: { false }, uiKitPresentation: { false })
        checkCalm(presenter, model)
        XCTAssertTrue(presenter.isPresented, "precondition: the sheet is up")
        XCTAssertFalse(model.hasActiveSession, "precondition: nothing plays yet")
        presenter.pendingAction = .playCollection(AIBriefCollectionPlay(plan: plan, name: "Crash course"))
        XCTAssertFalse(model.hasActiveSession, "handing it over plays nothing while the sheet is up")
        presenter.isPresented = false
        presenter.dismissed(model: model, drawer: drawer) { offered = $0 }
        XCTAssertNil(offered, "the seeded item has no friend's Margins to ask about")
        XCTAssertTrue(model.hasActiveSession, "the collection plays once the sheet has gone")
        XCTAssertEqual(model.snapshot.itemId, "item-pill")
        XCTAssertNil(HearItLandState.shared.aftermath.kept, "a handed play is no kept news")
    }

    /// With the written card on Now, In the app turns that card into the kept card, and no banner shows (#5554 Screen 4).
    func testInTheAppWithTheWrittenCardUpTurnsTheCardKept() {
        HearItLandState.shared.reset()
        defer {
            HearItLandState.shared.reset()
            PlaybackPaneVisibility.shared.screenShowing = false
            PlaybackPaneVisibility.shared.nowShowing = false
        }
        let model = freshModel(heard: true)
        model.startItem(id: "item-pill")
        let itemId = model.snapshot.itemId ?? model.selectedItem.id
        HearItLandState.shared.aftermath.wrote(itemId: itemId, atMs: 65_000, at: Date())
        PlaybackPaneVisibility.shared.screenShowing = true
        PlaybackPaneVisibility.shared.nowShowing = true
        XCTAssertTrue(model.savedCardIsOnScreen, "precondition: the written card is on screen")
        model.feedbackEvent = nil
        let defaults = makeDefaults()
        _ = presentAndClose(model, defaults: defaults) { presenter in
            _ = presenter.question.answer(.keepHere, context: presenter.context)
            presenter.pendingAction = .keepHere
        }
        XCTAssertEqual(model.pinnedMarginCard?.stage, .savedHere(atMs: 65_000, note: .keptInApp))
        XCTAssertNil(model.feedbackEvent, "the card says it; no banner on top")
    }

    /// Audit on bd41be3: Readwise, connected from My notes, takes the Margins, so the close says nothing about the app.
    func testMyNotesThenReadwiseGivesNoKeptNews() {
        HearItLandState.shared.reset()
        let prior = UserDefaults.standard.object(forKey: "readwiseHighlightsEnabled")
        defer {
            HearItLandState.shared.reset()
            if let prior { UserDefaults.standard.set(prior, forKey: "readwiseHighlightsEnabled") }
            else { UserDefaults.standard.removeObject(forKey: "readwiseHighlightsEnabled") }
        }
        let model = freshModel(heard: true)
        _ = presentAndClose(model, defaults: makeDefaults()) { presenter in
            _ = presenter.question.answer(.notes, context: presenter.context, notesPlaces: model.marginOutput.notesPlaces)
            UserDefaults.standard.set(true, forKey: "readwiseHighlightsEnabled") // Connect, then Done
        }
        XCTAssertNotEqual(model.feedbackEvent?.message, "Kept in your Margins tab.")
        XCTAssertNil(HearItLandState.shared.aftermath.kept)
    }

    /// #4342 audit on e10e4ac: Zotero sending notes takes the Margins too, so the close says nothing about the app and
    /// "Where your Margins go" doesn't read "In the app".
    func testZoteroSendingGivesNoKeptNews() {
        HearItLandState.shared.reset()
        let keys = [ZoteroNoteSync.enabledKey, ZoteroNoteSync.keyAccessKey]
        let prior = keys.map { UserDefaults.standard.object(forKey: $0) }
        defer {
            HearItLandState.shared.reset()
            for (value, key) in zip(prior, keys) {
                if let value { UserDefaults.standard.set(value, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
            }
        }
        let model = freshModel(heard: true)
        XCTAssertFalse(ZoteroNoteSync.isSendingStored(in: makeDefaults()), "nothing stored: not sending")
        UserDefaults.standard.set(true, forKey: ZoteroNoteSync.enabledKey)
        ZoteroNoteSync.store(access: ZoteroKeyAccess(userID: 1, username: nil, library: true, notes: true, write: true),
                             in: .standard)
        XCTAssertTrue(model.marginOutput.hasNotesFolder, "Zotero sending counts as a place Margins go")
        _ = presentAndClose(model, defaults: makeDefaults()) { presenter in
            _ = presenter.question.answer(.notes, context: presenter.context, notesPlaces: model.marginOutput.notesPlaces)
        }
        XCTAssertNotEqual(model.feedbackEvent?.message, "Kept in your Margins tab.")
        XCTAssertNil(HearItLandState.shared.aftermath.kept)
    }

    /// #6339: A person, Back, a swipe with nothing sent. The presenter's close records no "A person": Notes & Files' More
    /// Places for Margins reads "In the app", and the close says where the Margins are kept.
    func testAPersonLeftUnsentIsNotRecorded() {
        HearItLandState.shared.reset()
        defer { HearItLandState.shared.reset() }
        let model = freshModel(heard: true)
        let defaults = makeDefaults()
        _ = presentAndClose(model, defaults: defaults) { presenter in
            var context = presenter.context
            context.marginOffersShare = true // the sheet's A person row, whatever the fresh model's Margin offers
            _ = presenter.question.answer(.person, context: context, notesPlaces: model.marginOutput.notesPlaces)
            presenter.question.settleStep(notesPlaces: model.marginOutput.notesPlaces)
            presenter.question.backToList() // Back
        }
        XCTAssertEqual(MarginDestinationQuestion(defaults: defaults).morePlacesValue(hasNotesFolder: model.marginOutput.hasNotesFolder),
                       model.marginOutput.hasNotesFolder ? nil : "In the app")
        XCTAssertNotEqual(defaults.string(forKey: "marginDestinationV1"), "person")
    }

    /// #6339, Test Desk on 5b2b6fa13 step 4: Settings › More Places for Margins › A person › Send this Margin, then Cancel
    /// the share. Send this Margin opening the share records "A person", after the sheet has gone; the row must read it
    /// then, not keep "In the app" until the page is opened again.
    func testTheSettingsRowReadsAnAnswerTheClosingActionRecords() {
        let model = freshModel(heard: true)
        let defaults = makeDefaults()
        let sheet = MarginDestinationSettingsSheet(defaults: defaults)
        sheet.open(model: model)
        sheet.pendingAction = .keepHere
        sheet.dismissed(model: model, drawer: CatalogDrawerModel(store: nil, subscriptions: { [] }, follow: { _ in "" }), offer: { _ in }) { _ in
            // What runMarginDestinationAction does for Send this Margin once the share opened.
            MarginDestinationQuestion(defaults: defaults).record(.person)
        }
        let expected = MarginDestinationQuestion(defaults: defaults).morePlacesValue(hasNotesFolder: model.marginOutput.hasNotesFolder)
        XCTAssertNotNil(expected, "precondition: a person shows on the row when no notes folder takes the Margins")
        XCTAssertEqual(sheet.value, expected)
    }

    /// Audit on bd41be3: the written Margin screen replaces the playback screen, so at the save the playback screen is
    /// gone (its onDisappear ran). The save must still see the card that the fresh screen will show on Now, and post no
    /// "Written Margin saved." on top of it.
    func testAWrittenFirstMarginSavedFromTheWritingScreenPostsNoSecondSavedLine() {
        HearItLandState.shared.reset()
        let priorTermsVersion = UserDefaults.standard.object(forKey: SpokenMarginsTerms.acceptanceVersionKey)
        let priorTermsDate = UserDefaults.standard.object(forKey: SpokenMarginsTerms.acceptanceDateKey)
        SpokenMarginsTerms.recordAcceptance()
        defer {
            HearItLandState.shared.reset()
            for (value, key) in [(priorTermsVersion, SpokenMarginsTerms.acceptanceVersionKey),
                                 (priorTermsDate, SpokenMarginsTerms.acceptanceDateKey)] {
                if let value { UserDefaults.standard.set(value, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
            }
        }
        let model = freshModel(heard: false)
        model.startItem(id: "item-pill")
        model.screen = .playback
        model.beginWrittenMargin()
        PlaybackPaneVisibility.shared.screenShowing = false // what PlaybackScreen's onDisappear leaves
        PlaybackPaneVisibility.shared.nowShowing = false
        model.feedbackEvent = nil
        model.saveWrittenMargin(text: "My first written Margin")
        guard case .savedHere? = model.pinnedMarginCard?.stage else {
            return XCTFail("precondition: the written card shows, got \(String(describing: model.pinnedMarginCard?.stage))")
        }
        XCTAssertNotEqual(model.feedbackEvent?.message, "Written Margin saved.", "the card already says it")
    }
}
