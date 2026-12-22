import Foundation
import XCTest
@testable import SessionKit

/// "Where should your Margins go?" (#4672, #5554): asked once, after the first Margin has been heard on a cold install; each
/// answer leads to exactly one setup; the answer stays in UserDefaults on the phone.
final class MarginDestinationQuestionTests: XCTestCase {
    typealias Context = MarginDestinationQuestion.Context

    private var suites: [String] = []

    /// A defaults suite of its own, removed afterwards. Rebuilding a question over the same suite is a relaunch.
    private func makeDefaults() -> UserDefaults {
        let suite = "MarginDestinationQuestionTests.\(UUID().uuidString)"
        suites.append(suite)
        return UserDefaults(suiteName: suite)!
    }

    /// A listener who answered "An AI" before #5604 took it off the list for new answers.
    private func choseAI() -> UserDefaults {
        let defaults = makeDefaults()
        defaults.set("ai", forKey: "marginDestinationV1")
        return defaults
    }

    /// My notes, finished: a notes folder is set up in its step (#6339: nothing is stored until then).
    @discardableResult
    private func chooseNotes(_ q: MarginDestinationQuestion, context: Context = Context()) -> MarginDestinationSetup {
        let setup = q.answer(.notes, context: context)
        q.settleStep(notesPlaces: ["grown:new"])
        return setup
    }

    override func tearDown() {
        for suite in suites { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        suites = []
        super.tearDown()
    }

    private func present(_ q: MarginDestinationQuestion, heard: Bool = true, active: Bool = true,
                         something: Bool = false, recording: Bool = false, speech: Bool = false,
                         friendCard: Bool = false) -> Bool {
        q.shouldPresent(firstMarginHeardColdInstall: heard, appActive: active, somethingPresented: something,
                        recording: recording, speechAskOutstanding: speech, friendShareCardShowing: friendCard)
    }

    // MARK: shouldPresent

    /// #6004 "Connected first": My notes picked in Settings before the first Margin still lets the sheet rise once,
    /// but only while a grown-notes folder is connected, and never after it has been shown or for another answer.
    func testMyNotesFromSettingsWithAGrownFolderStillRisesOnce() {
        let defaults = makeDefaults()
        let settings = MarginDestinationQuestion(defaults: defaults)
        XCTAssertEqual(chooseNotes(settings, context: Context(fromSettings: true)), .notesStep)
        let q = MarginDestinationQuestion(defaults: defaults)
        func rises(_ connected: Bool) -> Bool {
            q.shouldPresent(firstMarginHeardColdInstall: true, appActive: true, somethingPresented: false,
                            recording: false, speechAskOutstanding: false, friendShareCardShowing: false,
                            grownNotesConnected: connected)
        }
        XCTAssertFalse(rises(false), "an old notes folder alone keeps the old rule: answered means never asked")
        XCTAssertTrue(rises(true))
        q.markPresented()
        XCTAssertFalse(rises(true), "once only")

        let other = makeDefaults()
        _ = MarginDestinationQuestion(defaults: other).answer(.keepHere, context: Context(fromSettings: true))
        XCTAssertFalse(MarginDestinationQuestion(defaults: other).shouldPresent(
            firstMarginHeardColdInstall: true, appActive: true, somethingPresented: false, recording: false,
            speechAskOutstanding: false, friendShareCardShowing: false, grownNotesConnected: true))
    }

    func testPresentsWhenEveryConditionHolds() {
        XCTAssertTrue(present(MarginDestinationQuestion(defaults: makeDefaults())))
    }

    func testEachConditionAloneKeepsItFromPresenting() {
        let rows: [(String, (MarginDestinationQuestion) -> Bool)] = [
            ("first Margin not heard on a cold install", { self.present($0, heard: false) }),
            ("app inactive", { self.present($0, active: false) }),
            ("something presented", { self.present($0, something: true) }),
            ("recording", { self.present($0, recording: true) }),
            ("speech ask outstanding", { self.present($0, speech: true) }),
            ("friend share card showing", { self.present($0, friendCard: true) }),
        ]
        for (name, check) in rows {
            XCTAssertFalse(check(MarginDestinationQuestion(defaults: makeDefaults())), name)
        }
    }

    func testSpeechAskTable() {
        // (outstanding, expected): outstanding = due and not yet answered, on screen or not.
        let rows: [(String, Bool, Bool)] = [
            ("due, unanswered, on screen", true, false),
            ("due, unanswered, off screen", true, false),
            ("due and answered", false, true),
            ("not due", false, true),
        ]
        for (name, outstanding, expected) in rows {
            XCTAssertEqual(present(MarginDestinationQuestion(defaults: makeDefaults()), speech: outstanding),
                           expected, name)
        }
    }

    func testSpeechAskAnsweredThenRelaunchedPresents() {
        let defaults = makeDefaults()
        XCTAssertFalse(present(MarginDestinationQuestion(defaults: defaults), speech: true))
        XCTAssertFalse(present(MarginDestinationQuestion(defaults: defaults), speech: true), "relaunch, still unanswered")
        XCTAssertTrue(present(MarginDestinationQuestion(defaults: defaults), speech: false), "answered, relaunched")
    }

    func testBackgroundThenForegroundPresentsWhenActive() {
        let q = MarginDestinationQuestion(defaults: makeDefaults())
        XCTAssertFalse(present(q, active: false))
        XCTAssertTrue(present(q, active: true))
    }

    func testRelaunchBeforePresentingStillPresents() {
        let defaults = makeDefaults()
        XCTAssertTrue(present(MarginDestinationQuestion(defaults: defaults)))
        XCTAssertTrue(present(MarginDestinationQuestion(defaults: defaults)), "never marked presented")
    }

    func testPresentedOnceAcrossARelaunch() {
        let defaults = makeDefaults()
        MarginDestinationQuestion(defaults: defaults).markPresented()
        XCTAssertFalse(present(MarginDestinationQuestion(defaults: defaults)))
        XCTAssertFalse(present(MarginDestinationQuestion(defaults: defaults)))
    }

    func testMarkPresentedIsStoredUnderItsKey() {
        let defaults = makeDefaults()
        MarginDestinationQuestion(defaults: defaults).markPresented()
        XCTAssertTrue(defaults.bool(forKey: "marginDestinationPresentedV1"))
    }

    // MARK: answers and setups

    func testEachAnswerReturnsItsSetup() {
        let context = Context(marginOffersShare: true, quizAvailable: true)
        let rows: [(MarginDestination, MarginDestinationSetup)] = [
            (.keepHere, .none),
            (.notes, .notesStep),
            (.person, .personStep(sendThisMargin: true, findSomething: true, note: nil)),
            (.ai, .yourAIStep),
        ]
        for (answer, setup) in rows {
            // "An AI" is offered only to a listener who already chose it (#5604).
            let q = MarginDestinationQuestion(defaults: answer == .ai ? choseAI() : makeDefaults())
            var asked = context
            if answer == .ai { asked.fromSettings = true }
            XCTAssertEqual(q.answer(answer, context: asked), setup, answer.rawValue)
            // #6339: only In the app is recorded at the tap; a step's answer is held until the step is finished.
            XCTAssertEqual(q.pendingAnswer, answer.opensStep ? answer : nil, answer.rawValue)
            q.completeStep()
            XCTAssertEqual(q.current, answer, answer.rawValue)
        }
    }

    func testRawValuesAreStable() {
        XCTAssertEqual(MarginDestination.allCases.map(\.rawValue), ["keep_here", "notes", "person", "ai", "club"])
    }

    func testAnswerIsStoredUnderItsKey() {
        let defaults = makeDefaults()
        chooseNotes(MarginDestinationQuestion(defaults: defaults))
        XCTAssertEqual(defaults.string(forKey: "marginDestinationV1"), "notes")
    }

    func testAnswerSurvivesARelaunch() {
        let defaults = makeDefaults()
        chooseNotes(MarginDestinationQuestion(defaults: defaults))
        XCTAssertEqual(MarginDestinationQuestion(defaults: defaults).current, .notes)
    }

    func testDoubleTapOpensOneSetupAndRecordsOneAnswer() {
        let q = MarginDestinationQuestion(defaults: makeDefaults())
        XCTAssertEqual(q.answer(.notes, context: Context()), .notesStep)
        XCTAssertEqual(q.answer(.notes, context: Context()), .none)
        XCTAssertEqual(q.answer(.keepHere, context: Context()), .none, "a second tap on another row is part of the burst")
        XCTAssertEqual(q.pendingAnswer, .notes)
        XCTAssertNil(q.current, "nothing stored before the step is finished (#6339)")
    }

    /// #5610: An AI pushes a step; Back to the list and My notes must open My notes and replace the answer, from
    /// Settings and on first run alike. Since #5604 only a listener who chose An AI before sees it.
    func testBackToTheListLetsTheListenerPickAgain() {
        for context in [Context(fromSettings: true)] {
            let q = MarginDestinationQuestion(defaults: choseAI())
            XCTAssertEqual(q.answer(.ai, context: context), .yourAIStep)
            XCTAssertEqual(q.answer(.notes, context: context), .none, "still the burst before Back")
            q.backToList()
            XCTAssertEqual(q.answer(.notes, context: context), .notesStep, "fromSettings \(context.fromSettings)")
            XCTAssertEqual(q.pendingAnswer, .notes)
            XCTAssertEqual(q.current, .ai, "An AI, Back, My notes: nothing replaced until My notes is set up (#6339)")
            XCTAssertEqual(q.answer(.keepHere, context: context), .none, "one answer per visit to the list")
        }
        // From Settings: My notes, Back, then A book club replaces it (#5873: the first run doesn't offer a club).
        let context = Context(fromSettings: true, clubScreenExists: true)
        let q = MarginDestinationQuestion(defaults: makeDefaults())
        XCTAssertEqual(q.answer(.notes, context: context), .notesStep)
        XCTAssertEqual(q.answer(.club, context: context), .none, "still the burst before Back")
        q.backToList()
        XCTAssertEqual(q.answer(.club, context: context), .clubStep)
        XCTAssertEqual(q.pendingAnswer, .club)
        q.completeStep()
        XCTAssertEqual(q.current, .club)
    }

    func testBackToTheListBeforeAnyAnswerChangesNothingOnFirstRun() {
        let defaults = makeDefaults()
        chooseNotes(MarginDestinationQuestion(defaults: defaults))
        let q = MarginDestinationQuestion(defaults: defaults)
        q.backToList()
        XCTAssertEqual(q.answer(.keepHere, context: Context()), .none, "an answer stored by an earlier sheet still stands")
        XCTAssertEqual(q.current, .notes)
    }

    func testFirstTimeAnswerAfterAnAnswerWasStoredDoesNothing() {
        let defaults = makeDefaults()
        chooseNotes(MarginDestinationQuestion(defaults: defaults))
        let again = MarginDestinationQuestion(defaults: defaults)
        XCTAssertEqual(again.answer(.keepHere, context: Context()), .none)
        XCTAssertEqual(again.current, .notes)
    }

    // MARK: Leaving a step unfinished (#6339)

    /// How the listener leaves a step without finishing it.
    private enum Leave: CaseIterable {
        /// Back to the list, then the sheet closes (a swipe on first run, Cancel in Settings).
        case backThenClose
        /// The sheet closes from inside the step.
        case closeFromStep
    }

    /// One sheet: open `destination`'s step, leave it unfinished, close the sheet the way the presenters do
    /// (`settleStep`, then `skip`). `notesPlaces` stays the same throughout: nothing was set up.
    private func openAndLeave(_ destination: MarginDestination, context: Context, leave: Leave, defaults: UserDefaults,
                              notesPlaces: Set<String>) -> MarginDestinationSetup {
        let q = MarginDestinationQuestion(defaults: defaults)
        let setup = q.answer(destination, context: context, notesPlaces: notesPlaces)
        if leave == .backThenClose {
            q.settleStep(notesPlaces: notesPlaces)
            q.backToList()
        }
        q.settleStep(notesPlaces: notesPlaces)
        q.skip(context: context)
        return setup
    }

    /// Done when 1, 3 and 5: a row per destination with a step, per way out, per earlier answer, with and without a notes
    /// folder already set up. The stored answer, the Settings value and the checkmark read as they did before the sheet,
    /// and across a relaunch. Before #6339 the tap stored the answer, so "A person", Back, a swipe read "A person".
    func testLeavingAnyStepUnfinishedLeavesTheAnswerAsItWas() {
        let stepDestinations: [MarginDestination] = [.notes, .person, .ai, .club]
        let earlier: [String?] = [nil, "skipped", "keep_here", "notes", "person", "ai", "club"]
        let firstRun = Context(marginOffersShare: true, clubScreenExists: true)
        let settings = Context(marginOffersShare: true, fromSettings: true, clubScreenExists: true)
        var opened = 0
        for destination in stepDestinations {
            for stored in earlier {
                for context in [firstRun, settings] {
                    // The first-run sheet is only ever shown with no answer stored.
                    if !context.fromSettings && stored != nil { continue }
                    for folders in [Set<String>(), ["grown:old"]] {
                        for leave in Leave.allCases {
                            let defaults = makeDefaults()
                            if let stored { defaults.set(stored, forKey: "marginDestinationV1") }
                            let before = MarginDestinationQuestion(defaults: defaults)
                            let hasFolder = !folders.isEmpty
                            let valueBefore = before.settingsValue(hasNotesFolder: hasFolder)
                            let tickBefore = before.displayedAnswer(hasNotesFolder: hasFolder)
                            let row = "\(destination.rawValue) from \(stored ?? "nil") settings=\(context.fromSettings) "
                                + "folder=\(hasFolder) \(leave)"

                            let setup = openAndLeave(destination, context: context, leave: leave, defaults: defaults,
                                                     notesPlaces: folders)
                            guard setup != .none else { continue } // a hidden answer (An AI, a first-run club)
                            opened += 1

                            let after = MarginDestinationQuestion(defaults: defaults) // a relaunch
                            // A first-run swipe records "skipped", which reads "In the app" (#5554), as it always did.
                            let expected = stored ?? (context.fromSettings ? nil : "skipped")
                            XCTAssertEqual(defaults.string(forKey: "marginDestinationV1"), expected, row)
                            if stored != nil || context.fromSettings {
                                XCTAssertEqual(after.settingsValue(hasNotesFolder: hasFolder), valueBefore, row)
                                XCTAssertEqual(after.displayedAnswer(hasNotesFolder: hasFolder), tickBefore, row)
                            } else {
                                XCTAssertEqual(after.settingsValue(hasNotesFolder: hasFolder),
                                               hasFolder ? "My notes" : "In the app", row)
                            }
                        }
                    }
                }
            }
        }
        XCTAssertGreaterThan(opened, 40, "the table reached the steps it means to check")
    }

    /// The issue's own steps: A person → Send it to someone → Back → swipe. Settings reads "In the app", never "A person".
    func testAPersonThenBackThenASwipeReadsInTheApp() {
        let defaults = makeDefaults()
        let q = MarginDestinationQuestion(defaults: defaults)
        XCTAssertEqual(q.answer(.person, context: Context(marginOffersShare: true)),
                       .personStep(sendThisMargin: true, findSomething: false, note: nil))
        q.settleStep(notesPlaces: [])
        q.backToList()
        q.settleStep(notesPlaces: [])
        q.skip(context: Context())
        let relaunched = MarginDestinationQuestion(defaults: defaults)
        XCTAssertEqual(relaunched.morePlacesValue, "In the app")
        XCTAssertNotEqual(relaunched.displayedAnswer(hasNotesFolder: false), .person)
        XCTAssertTrue(relaunched.showsKeptNews(handedAction: false, hasNotesFolder: false), "#5554 kept news after a swipe")
    }

    /// Done when 2: finishing the step still records the answer.
    func testFinishingAStepRecordsItsAnswer() {
        // A person: Send this Margin.
        let person = makeDefaults()
        let q1 = MarginDestinationQuestion(defaults: person)
        _ = q1.answer(.person, context: Context(marginOffersShare: true))
        q1.completeStep()
        q1.settleStep(notesPlaces: [])
        q1.skip(context: Context())
        XCTAssertEqual(MarginDestinationQuestion(defaults: person).current, .person)

        // My notes: a folder set up in the step, then the sheet closes (Done) or Back.
        for back in [false, true] {
            let notes = makeDefaults()
            notes.set("person", forKey: "marginDestinationV1")
            let q2 = MarginDestinationQuestion(defaults: notes)
            _ = q2.answer(.notes, context: Context(fromSettings: true), notesPlaces: ["grown:old"])
            q2.settleStep(notesPlaces: ["grown:old", "readwise"])
            if back { q2.backToList() }
            XCTAssertEqual(MarginDestinationQuestion(defaults: notes).current, .notes, "back \(back)")
        }

        // A book club, started after the sheet handed over.
        let club = makeDefaults()
        let q3 = MarginDestinationQuestion(defaults: club)
        _ = q3.answer(.club, context: Context(fromSettings: true, clubScreenExists: true))
        q3.settleStep(notesPlaces: [])
        XCTAssertNil(MarginDestinationQuestion(defaults: club).current, "handing over to the New book club sheet records nothing")
        MarginDestinationQuestion(defaults: club).record(.club)
        XCTAssertEqual(MarginDestinationQuestion(defaults: club).current, .club)
    }

    /// Done when 3 and #5641: a notes folder that was already there, or picked again, doesn't make My notes the answer.
    func testMyNotesWithOnlyAnExistingFolderRecordsNothing() {
        let defaults = makeDefaults()
        defaults.set("person", forKey: "marginDestinationV1")
        let q = MarginDestinationQuestion(defaults: defaults)
        _ = q.answer(.notes, context: Context(fromSettings: true), notesPlaces: ["grown:old"])
        q.settleStep(notesPlaces: ["grown:old"])
        XCTAssertEqual(MarginDestinationQuestion(defaults: defaults).current, .person)
    }

    /// #5610 still holds: An AI, Back, then My notes set up records My notes.
    func testAnAIBackThenMyNotesRecordsMyNotes() {
        let defaults = choseAI()
        let q = MarginDestinationQuestion(defaults: defaults)
        let context = Context(fromSettings: true)
        XCTAssertEqual(q.answer(.ai, context: context), .yourAIStep)
        q.settleStep(notesPlaces: [])
        q.backToList()
        XCTAssertEqual(q.answer(.notes, context: context), .notesStep)
        q.settleStep(notesPlaces: ["grown:new"])
        XCTAssertEqual(MarginDestinationQuestion(defaults: defaults).current, .notes)
    }

    // MARK: A person

    func testPersonVisibilityTable() {
        // (offersShare, welcome, quiz, expected)
        let rows: [(Bool, Bool, Bool, Bool)] = [
            (false, false, false, false),
            (true, false, false, true),
            (true, true, false, false),
            (false, true, false, false),
            (false, false, true, true),
            (true, true, true, true),
            (false, true, true, true),
            (true, false, true, true),
        ]
        for (share, welcome, quiz, expected) in rows {
            let q = MarginDestinationQuestion(defaults: makeDefaults())
            let context = Context(marginOffersShare: share, isWelcomeItem: welcome, quizAvailable: quiz)
            XCTAssertEqual(q.visibleAnswers(context: context).contains(.person), expected,
                           "share \(share) welcome \(welcome) quiz \(quiz)")
        }
    }

    func testPersonStepOnTheWelcomeItemWithTheQuiz() {
        let q = MarginDestinationQuestion(defaults: makeDefaults())
        let context = Context(marginOffersShare: true, isWelcomeItem: true, quizAvailable: true)
        XCTAssertEqual(q.answer(.person, context: context),
                       .personStep(sendThisMargin: false, findSomething: true, note: .welcomeStaysHere))
    }

    func testPersonStepOnAShowWithNoQuiz() {
        let q = MarginDestinationQuestion(defaults: makeDefaults())
        XCTAssertEqual(q.answer(.person, context: Context(marginOffersShare: true)),
                       .personStep(sendThisMargin: true, findSomething: false, note: nil))
    }

    func testAHiddenPersonCannotBeAnswered() {
        let defaults = makeDefaults()
        let q = MarginDestinationQuestion(defaults: defaults)
        XCTAssertEqual(q.answer(.person, context: Context(isWelcomeItem: true)), .none)
        XCTAssertNil(q.current)
        XCTAssertNil(defaults.string(forKey: "marginDestinationV1"))
        XCTAssertEqual(q.answer(.notes, context: Context()), .notesStep, "a refused answer does not use up the sheet")
    }

    func testSettingsShowsPersonWhenItIsTheCurrentAnswer() {
        let defaults = makeDefaults()
        let first = MarginDestinationQuestion(defaults: defaults)
        _ = first.answer(.person, context: Context(quizAvailable: true))
        first.completeStep()
        let settings = Context(fromSettings: true)
        let q = MarginDestinationQuestion(defaults: defaults)
        XCTAssertTrue(q.visibleAnswers(context: settings).contains(.person))
        XCTAssertFalse(q.visibleAnswers(context: Context()).contains(.person), "only Settings keeps it")
        XCTAssertEqual(q.answer(.person, context: settings),
                       .personStep(sendThisMargin: false, findSomething: false, note: .shareFromMarginsTab))
    }

    func testSettingsPersonNoteIsTheWelcomeOneOnTheWelcomeItem() {
        let q = MarginDestinationQuestion(defaults: makeDefaults())
        let context = Context(isWelcomeItem: true, quizAvailable: true, fromSettings: true)
        XCTAssertEqual(q.answer(.person, context: context),
                       .personStep(sendThisMargin: false, findSomething: true, note: .welcomeStaysHere))
    }

    func testSettingsPersonStepOffersSendWhenTheMarginCanBeShared() {
        let q = MarginDestinationQuestion(defaults: makeDefaults())
        XCTAssertEqual(q.answer(.person, context: Context(marginOffersShare: true, fromSettings: true)),
                       .personStep(sendThisMargin: true, findSomething: false, note: .shareFromMarginsTab))
    }

    // MARK: Club

    // MARK: An AI (#5604)

    /// "An AI" left the first-run sheet: a new answer can't pick it, but a listener who chose it still sees it ticked and
    /// keeps their route.
    func testAnAIIsOfferedOnlyToAListenerWhoChoseIt() {
        let fresh = MarginDestinationQuestion(defaults: makeDefaults())
        for context in [Context(), Context(fromSettings: true), Context(marginOffersShare: true, quizAvailable: true)] {
            XCTAssertFalse(fresh.visibleAnswers(context: context).contains(.ai))
        }
        XCTAssertEqual(fresh.answer(.ai, context: Context()), .none, "a hidden answer records nothing")
        XCTAssertNil(fresh.current)
        let returning = MarginDestinationQuestion(defaults: choseAI())
        XCTAssertEqual(returning.current, .ai, "a stored \"ai\" still reads")
        XCTAssertEqual(returning.settingsValue, "An AI")
        XCTAssertTrue(returning.visibleAnswers(context: Context(fromSettings: true)).contains(.ai))
        XCTAssertEqual(returning.answer(.ai, context: Context(fromSettings: true)), .yourAIStep, "it still opens Your AI")
    }

    func testClubIsHiddenUntilItHasAScreen() {
        let q = MarginDestinationQuestion(defaults: makeDefaults())
        XCTAssertEqual(q.visibleAnswers(context: Context(fromSettings: true)), [.keepHere, .notes])
        XCTAssertEqual(q.visibleAnswers(context: Context(fromSettings: true, clubScreenExists: true)), [.keepHere, .notes, .club])
    }

    /// #5873: a book club is not a first-session job. The first-run sheet never offers it to a new answer; Settings
    /// always does, and a listener who already chose it still sees it, ticked, on either.
    func testFirstRunSheetDoesNotOfferAClub() {
        let defaults = makeDefaults()
        let q = MarginDestinationQuestion(defaults: defaults)
        let firstRun = Context(clubScreenExists: true)
        XCTAssertEqual(q.visibleAnswers(context: firstRun), [.keepHere, .notes])
        XCTAssertEqual(q.answer(.club, context: firstRun), .none, "a hidden club cannot be answered")
        XCTAssertNil(defaults.string(forKey: "marginDestinationV1"))
        XCTAssertEqual(q.answer(.club, context: Context(fromSettings: true, clubScreenExists: true)), .clubStep)
        q.record(.club) // a club started from the New book club sheet (#6339)
        let returning = MarginDestinationQuestion(defaults: defaults)
        XCTAssertEqual(returning.visibleAnswers(context: firstRun), [.keepHere, .notes, .club], "a stored club still shows")
    }

    func testAnswersKeepTheirOrder() {
        let q = MarginDestinationQuestion(defaults: makeDefaults())
        let context = Context(marginOffersShare: true, quizAvailable: true, fromSettings: true, clubScreenExists: true)
        XCTAssertEqual(q.visibleAnswers(context: context), [.keepHere, .notes, .person, .club])
        XCTAssertEqual(MarginDestinationQuestion(defaults: choseAI()).visibleAnswers(context: context), [.keepHere, .notes, .person, .ai, .club])
    }

    func testAHiddenClubCannotBeAnswered() {
        let defaults = makeDefaults()
        let q = MarginDestinationQuestion(defaults: defaults)
        XCTAssertEqual(q.answer(.club, context: Context()), .none)
        XCTAssertNil(defaults.string(forKey: "marginDestinationV1"))
    }

    // MARK: More to try

    func testMoreToTryTable() {
        let q = MarginDestinationQuestion(defaults: makeDefaults())
        XCTAssertEqual(q.moreToTry(quizAvailable: false, meetingsAvailable: false), [.bringMyShows])
        XCTAssertEqual(q.moreToTry(quizAvailable: true, meetingsAvailable: false), [.bringMyShows, .findSomething])
        XCTAssertEqual(q.moreToTry(quizAvailable: false, meetingsAvailable: true), [.bringMyShows, .meetings])
        XCTAssertEqual(q.moreToTry(quizAvailable: true, meetingsAvailable: true),
                       [.bringMyShows, .meetings, .findSomething])
    }

    func testMoreToTryRecordsNothing() {
        let defaults = makeDefaults()
        let q = MarginDestinationQuestion(defaults: defaults)
        _ = q.moreToTry(quizAvailable: true, meetingsAvailable: true)
        XCTAssertNil(defaults.string(forKey: "marginDestinationV1"))
    }

    // MARK: Skip

    /// #5554 overturns #4672 Default 5: a swipe keeps the Margins in the app, so Settings says so instead of "Not chosen".
    func testSkipRecordsSkippedAndReadsAsInTheApp() {
        let defaults = makeDefaults()
        let q = MarginDestinationQuestion(defaults: defaults)
        q.skip(context: Context())
        XCTAssertEqual(defaults.string(forKey: "marginDestinationV1"), "skipped")
        XCTAssertNil(q.current)
        XCTAssertEqual(q.settingsValue, "In the app")
        XCTAssertEqual(q.displayedAnswer(hasNotesFolder: false), .keepHere)
    }

    func testSkipFromSettingsRecordsNothing() {
        let defaults = makeDefaults()
        let q = MarginDestinationQuestion(defaults: defaults)
        q.skip(context: Context(fromSettings: true))
        XCTAssertNil(defaults.string(forKey: "marginDestinationV1"))
    }

    func testSkipFromSettingsKeepsTheCurrentAnswer() {
        let defaults = choseAI()
        let q = MarginDestinationQuestion(defaults: defaults)
        q.skip(context: Context(fromSettings: true))
        XCTAssertEqual(q.current, .ai)
    }

    func testSkipNeverOverwritesAnAnswer() {
        let defaults = makeDefaults()
        chooseNotes(MarginDestinationQuestion(defaults: defaults))
        MarginDestinationQuestion(defaults: defaults).skip(context: Context())
        XCTAssertEqual(MarginDestinationQuestion(defaults: defaults).current, .notes)
    }

    func testSkipDoesNotCountAsPresented() {
        let defaults = makeDefaults()
        MarginDestinationQuestion(defaults: defaults).skip(context: Context())
        XCTAssertNotNil(defaults.string(forKey: "marginDestinationV1"))
        XCTAssertFalse(defaults.bool(forKey: "marginDestinationPresentedV1"), "only markPresented counts as asked")
    }

    // MARK: Settings

    func testSettingsCanChangeTheAnswer() {
        let defaults = makeDefaults()
        _ = MarginDestinationQuestion(defaults: defaults).answer(.keepHere, context: Context())
        let settings = MarginDestinationQuestion(defaults: defaults)
        XCTAssertEqual(chooseNotes(settings, context: Context(fromSettings: true)), .notesStep)
        XCTAssertEqual(MarginDestinationQuestion(defaults: defaults).current, .notes)
    }

    func testSettingsCanChangeAfterSkipping() {
        let defaults = makeDefaults()
        MarginDestinationQuestion(defaults: defaults).skip(context: Context())
        let settings = MarginDestinationQuestion(defaults: defaults)
        XCTAssertEqual(chooseNotes(settings, context: Context(fromSettings: true)), .notesStep)
        XCTAssertEqual(settings.current, .notes)
    }

    /// #5554 Design, Screen 5: the value comes from what is really set up. Every stored value, with a notes folder and
    /// without: a folder always reads "My notes"; `notes` with no folder (My notes, Back, a swipe) reads "In the app".
    func testSettingsValueTable() {
        let rows: [(stored: String?, noFolder: String, folder: String)] = [
            (nil, "Not chosen", "My notes"),
            ("skipped", "In the app", "My notes"),
            ("keep_here", "In the app", "My notes"),
            ("notes", "In the app", "My notes"),
            ("person", "A person", "My notes"),
            ("ai", "An AI", "My notes"),
            ("club", "A book club", "My notes"),
            ("", "Not chosen", "My notes"),
            ("AI", "Not chosen", "My notes"),
            ("somethingFromALaterBuild", "Not chosen", "My notes"),
        ]
        for row in rows {
            let defaults = makeDefaults()
            if let stored = row.stored { defaults.set(stored, forKey: "marginDestinationV1") }
            let q = MarginDestinationQuestion(defaults: defaults)
            XCTAssertEqual(q.settingsValue(hasNotesFolder: false), row.noFolder, row.stored ?? "nil")
            XCTAssertEqual(q.settingsValue, row.noFolder, row.stored ?? "nil")
            XCTAssertEqual(q.settingsValue(hasNotesFolder: true), row.folder, row.stored ?? "nil")
        }
    }

    /// The checkmark in the Settings form sits on the answer the value names (#5554).
    func testDisplayedAnswerMatchesTheValue() {
        let rows: [(String?, Bool, MarginDestination?)] = [
            (nil, false, nil), (nil, true, .notes),
            ("skipped", false, .keepHere), ("keep_here", false, .keepHere), ("keep_here", true, .notes),
            ("notes", false, .keepHere), ("notes", true, .notes),
            ("ai", false, .ai), ("person", false, .person), ("club", false, .club),
            ("somethingFromALaterBuild", false, nil),
        ]
        for (stored, folder, expected) in rows {
            let defaults = makeDefaults()
            if let stored { defaults.set(stored, forKey: "marginDestinationV1") }
            XCTAssertEqual(MarginDestinationQuestion(defaults: defaults).displayedAnswer(hasNotesFolder: folder), expected,
                           "\(stored ?? "nil") folder=\(folder)")
        }
    }

    // MARK: Kept news (#5554)

    /// The first-run close says "Kept in your Margins tab." only when nothing was handed to the root, the Margins stay in
    /// the app, and no folder exists. Settings never shows it.
    func testShowsKeptNewsTable() {
        let rows: [(stored: String?, handed: Bool, folder: Bool, fromSettings: Bool, shows: Bool, why: String)] = [
            ("skipped", false, false, false, true, "a swipe with nothing chosen"),
            ("keep_here", false, false, false, true, "In the app"),
            ("notes", false, false, false, true, "My notes, Back, a swipe: no folder chosen"),
            ("notes", false, true, false, false, "the notes step's Done: a folder"),
            ("keep_here", false, true, false, false, "In the app with a folder already set"),
            ("ai", false, false, false, false, "the rules link stores ai"),
            ("person", false, false, false, false, "A person"),
            ("keep_here", true, false, false, false, "a tile handed an action"),
            ("skipped", true, false, false, false, "a tile, then the swipe that closed it"),
            ("keep_here", false, false, true, false, "Settings' In the app"),
            (nil, false, false, false, false, "never answered"),
        ]
        for row in rows {
            let defaults = makeDefaults()
            if let stored = row.stored { defaults.set(stored, forKey: "marginDestinationV1") }
            let q = MarginDestinationQuestion(defaults: defaults)
            XCTAssertEqual(
                q.showsKeptNews(handedAction: row.handed, hasNotesFolder: row.folder, fromSettings: row.fromSettings),
                row.shows, row.why)
        }
    }

    /// The real first-run sequence: a swipe with nothing chosen records "skipped", which then shows the kept news.
    func testSwipeOnFirstRunShowsKeptNews() {
        let defaults = makeDefaults()
        let q = MarginDestinationQuestion(defaults: defaults)
        q.skip(context: Context())
        XCTAssertTrue(q.showsKeptNews(handedAction: false, hasNotesFolder: false))
    }

    /// In the app finishes in one tap, so only its row has no chevron (#5554 Design, Screen 2).
    func testOnlyInTheAppFinishesInOneTap() {
        XCTAssertEqual(MarginDestination.allCases.filter { !$0.opensStep }, [.keepHere])
    }

    /// #5553 + #5554: "More Places for Margins" shows nothing when a notes folder takes the Margins or nothing was asked;
    /// otherwise the Settings value, so a swipe and `notes` with no folder read "In the app".
    func testMorePlacesValueTable() {
        let rows: [(String?, String?)] = [
            (nil, nil), ("", nil), ("somethingFromALaterBuild", nil),
            ("skipped", "In the app"), ("notes", "In the app"), ("keep_here", "In the app"),
            ("person", "A person"), ("ai", "An AI"), ("club", "A book club"),
        ]
        for (stored, expected) in rows {
            let defaults = makeDefaults()
            if let stored { defaults.set(stored, forKey: "marginDestinationV1") }
            let q = MarginDestinationQuestion(defaults: defaults)
            XCTAssertEqual(q.morePlacesValue(hasNotesFolder: false), expected, stored ?? "nil")
            XCTAssertEqual(q.morePlacesValue, expected, stored ?? "nil")
            XCTAssertNil(q.morePlacesValue(hasNotesFolder: true), "a folder: \(stored ?? "nil")")
        }
    }

    func testAnUnknownStoredValueReadsAsNoCurrentAnswer() {
        let defaults = makeDefaults()
        defaults.set("somethingFromALaterBuild", forKey: "marginDestinationV1")
        XCTAssertNil(MarginDestinationQuestion(defaults: defaults).current)
    }

    func testANonStringStoredValueReadsAsNotChosen() {
        let defaults = makeDefaults()
        defaults.set(42, forKey: "marginDestinationV1")
        XCTAssertEqual(MarginDestinationQuestion(defaults: defaults).settingsValue, "Not chosen")
    }

    // MARK: Asked means asked

    func testAnAnsweredQuestionIsNotPresentedAgainEvenIfNeverMarkedPresented() {
        let defaults = makeDefaults()
        _ = MarginDestinationQuestion(defaults: defaults).answer(.keepHere, context: Context())
        XCTAssertFalse(present(MarginDestinationQuestion(defaults: defaults)))
    }

    func testASkippedQuestionIsNotPresentedAgain() {
        let defaults = makeDefaults()
        MarginDestinationQuestion(defaults: defaults).skip(context: Context())
        XCTAssertFalse(present(MarginDestinationQuestion(defaults: defaults)))
    }

    // MARK: Condition 1 from the stored first-run facts

    func testColdInstallHeardIsAskedAndEveryOtherStartIsNot() {
        let rows: [(heard: Bool, entry: FirstRunEntry?, friend: Bool, asked: Bool, name: String)] = [
            (true, .coldInstall, false, true, "cold install, first Margin heard"),
            (false, .coldInstall, false, false, "cold install, not heard yet"),
            (true, .coldInstall, true, false, "fresh install that a friend's file or link opened"),
            (true, .friendArrival, false, false, "entry stored as a friend's arrival"),
            (true, nil, false, false, "upgrade or returning listener: no entry stored"),
            (false, nil, true, false, "nothing holds"),
        ]
        for row in rows {
            XCTAssertEqual(
                MarginDestinationQuestion.firstMarginHeardOnColdInstall(
                    heardFirstMargin: row.heard, entry: row.entry, friendArrivalItemRemembered: row.friend),
                row.asked, row.name)
        }
    }

    /// Audit on dc9d695, finding 4: a cold install that a club invite opened was asked on top of the friend's arrival,
    /// because only a friend's item counted.
    func testAColdInstallThatJoinedAClubIsNotAsked() {
        let defaults = makeDefaults()
        var arrival = FirstLaunchArrival(defaults: defaults)
        XCTAssertFalse(arrival.friendArrived)
        arrival.recordClubJoin()
        XCTAssertTrue(FirstLaunchArrival(defaults: defaults).friendArrived)
        XCTAssertNil(FirstLaunchArrival(defaults: defaults).itemId, "a join names no item, so no Follow card")
        XCTAssertFalse(MarginDestinationQuestion.firstMarginHeardOnColdInstall(
            heardFirstMargin: true, entry: .coldInstall, friendArrivalItemRemembered: FirstLaunchArrival(defaults: defaults).friendArrived))
    }

    // MARK: Upgrade

    func testAnUpgradeThatHeardItsFirstMarginBeforeIsNeverAsked() {
        let defaults = makeDefaults()
        MarginDestinationQuestion(defaults: defaults).settleUpgrade(heardFirstMarginAlready: true)
        XCTAssertFalse(present(MarginDestinationQuestion(defaults: defaults)), "heard under an earlier build counts as asked")
    }

    func testAColdInstallIsStillAskedAfterItsFirstLaunchSettles() {
        let defaults = makeDefaults()
        let q = MarginDestinationQuestion(defaults: defaults)
        q.settleUpgrade(heardFirstMarginAlready: false)
        // Later in the same install the first Margin is heard; settling again does nothing.
        q.settleUpgrade(heardFirstMarginAlready: true)
        XCTAssertTrue(present(MarginDestinationQuestion(defaults: defaults)))
    }
}
