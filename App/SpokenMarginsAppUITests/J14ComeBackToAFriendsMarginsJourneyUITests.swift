import XCTest

// J14: a listener who already has history on an episode (heard to the end, marked complete, or never started)
// receives a friend's Margins and can still hear them and find the episode again (docs/journeys.md, J14; #4100).
// The episode is the generated offline podcast (SPOKEN_MARGINS_UI_TEST_PODCAST). The first launch seeds the listener's
// history: SPOKEN_MARGINS_UI_TEST_PODCAST_PLACE puts a saved place on the episode (1490 s of 1500 s: 99%, Continue
// resumes it at its end) and SPOKEN_MARGINS_UI_TEST_PODCAST_COMPLETED marks it complete by hand. The relaunch with
// SPOKEN_MARGINS_UI_TEST_KEEP_LIBRARY and SPOKEN_MARGINS_UI_TEST_COOP imports one Margin from "Sam" five minutes in,
// the way a co-op packet would, so the script does not cover the import path itself (an agent step in J14).
// The "last second" rows (#5701) put that Margin at 24:59.4 instead (SPOKEN_MARGINS_UI_TEST_COOP_AT_MS): the closing
// thought on an episode the listener finished. They cover docs/item-states.md rows 17, 27, 32 and 37.
// What the voices sound like stays with the owner. A moving clock or a card on screen does not prove audio.
/// What J14's two scripts share: the launch, the steps and the helpers. A protocol rather than a base class, because
/// scripts/test_inventory.py lists only classes declared directly on XCTestCase.
private protocol J14FriendsMarginsJourney: XCTestCase {
    var app: XCUIApplication! { get }
}

private extension J14FriendsMarginsJourney {
    var episodeTitle: String { "J14: An episode a friend added to" }
    var itemId: String { "item-ui-podcast" }
    /// Where the imported Margin sits (`UITestingLaunchSeed.coopMarginMediaTimeMs`).
    var friendMarginAt: Int { 300 }

    func makeApp() -> XCUIApplication {
        let app = XCUIApplication()
        // "all": a completed episode is not in the Library's default "unfinished" view (#3794, J14 step 5 "fails today"),
        // which a script can't settle; this proves the episode is findable once the filter allows it.
        app.launchArguments = ["--ui-testing",
            "-libraryContentTypeFilter", "all", "-libraryListeningStateFilter", "all",
            "-libraryOfflineStateFilter", "all", "-librarySort", "recently_added",
            "-libraryUnfinishedDefaultApplied", "YES"]
        app.launchEnvironment["SPOKEN_MARGINS_UI_TESTING"] = "1"
        app.launchEnvironment["SPOKEN_MARGINS_UI_TEST_PODCAST"] = "1"
        app.launchEnvironment["SPOKEN_MARGINS_UI_TEST_SOURCE_TITLE"] = episodeTitle
        return app
    }

    // MARK: - Steps

    /// Steps 1 and 2: the episode is in the Library with the listener's history, then a friend's Margin arrives.
    func seedThenFriendArrives(history: String, placeSeconds: Int?, completed: Bool, friendMarginAtMs: Int? = nil) {
        if let friendMarginAtMs { app.launchEnvironment["SPOKEN_MARGINS_UI_TEST_COOP_AT_MS"] = String(friendMarginAtMs) }
        if let placeSeconds { app.launchEnvironment["SPOKEN_MARGINS_UI_TEST_PODCAST_PLACE"] = String(placeSeconds) }
        if completed { app.launchEnvironment["SPOKEN_MARGINS_UI_TEST_PODCAST_COMPLETED"] = "1" }

        XCTContext.runActivity(named: "\(history), setup: The episode is in the Library with the listener's history (offline seed)") { _ in
            app.launch()
            XCTAssertTrue(revealLibraryRow(), "Seeded episode did not appear in the Library")
        }

        XCTContext.runActivity(named: "\(history), setup: Force-quit; a friend's Margin arrives (the import itself is not scripted)") { _ in
            app.terminate()
            app.launchEnvironment["SPOKEN_MARGINS_UI_TEST_KEEP_LIBRARY"] = "1"
            app.launchEnvironment["SPOKEN_MARGINS_UI_TEST_COOP"] = "1"
            app.launch()
            XCTAssertTrue(revealLibraryRow(), "The episode left the Library after the friend's Margin arrived")
        }
    }

    /// Step 3 from the item screen: open the episode, see the two choices, choose the Margins.
    func openTheItemAndChooseTheMargins(history: String) {
        XCTContext.runActivity(named: "\(history), step 2: Open the episode; it offers the friend's Margins") { _ in
            tap("library.row.\(itemId)")
            XCTAssertTrue(element("item.screen").waitForExistence(timeout: 8), "The item screen did not open")
            let marginsOnly = app.buttons["item.reviewNewMargins.button"].firstMatch
            XCTAssertTrue(marginsOnly.waitForExistence(timeout: 5), "The item screen does not offer the friend's Margins")
            XCTAssertTrue(marginsOnly.label.hasPrefix("Skip to "), "The Margins choice reads \(marginsOnly.label)")
            XCTAssertTrue(app.buttons["item.start.button"].firstMatch.exists, "The big button is missing")
            marginsOnly.tap()
        }
    }

    /// The doc's step 3 (the Margin is where it should be) and step 5 (leave playback, find the episode in the Library).
    /// Row 1's Library-row Continue is the doc's step 4, between them.
    func hearTheMarginThenFindTheEpisode(history: String, hearStep: Int, leaveStep: Int) {
        XCTContext.runActivity(named: "\(history), step \(hearStep): Choose the Margins; the friend's Margin is next, with a lead-in before it") { _ in
            XCTAssertTrue(element("playback.screen").waitForExistence(timeout: 8), "Now Playing did not open")
            XCTAssertEqual(app.buttons["playback.itemTitle.button"].label, episodeTitle, "A different item is playing")
            XCTAssertTrue(element("marginCard").waitForExistence(timeout: 8), "The Margin card did not appear")
            XCTAssertTrue(element("review.comingUp").waitForExistence(timeout: 8), "No lead-in before the friend's Margin")
            // The Margin sits at 5:00; the lead-in starts a short way before it. Past it is the fault: a start at the
            // end of the episode, with the Margin behind.
            waitUntil("The episode did not go to the friend's Margin; clock shows \(clockText())", timeout: 10) {
                self.currentPosition().map { (self.friendMarginAt - 30)...(self.friendMarginAt + 5) ~= $0 } ?? false
            }
            XCTAssertFalse(element("item.lastFailure").exists, "A playback problem was reported")
        }

        XCTContext.runActivity(named: "\(history), step \(leaveStep): Leave playback; the episode can be found in the Library (filter All)") { _ in
            tap("playback.exit.button")
            XCTAssertTrue(element("home.screen").waitForExistence(timeout: 8), "Leaving playback did not reach the Library")
            XCTAssertTrue(revealLibraryRow(), "The episode cannot be found in the Library after leaving playback")
        }
    }

    // MARK: - Helpers

    /// Scrolls the Library until the episode's row exists (#3919): a Live session an earlier test left running keeps its
    /// row at the top and the list builds no row below the first screen.
    func revealLibraryRow() -> Bool {
        guard element("home.screen").waitForExistence(timeout: 8) else { return false }
        let row = element("library.row.\(itemId)")
        if row.waitForExistence(timeout: 3) { return true }
        for _ in 0..<6 {
            app.swipeUp()
            if row.waitForExistence(timeout: 1) { return true }
        }
        return false
    }

    /// The identifier is what the app sets; some iOS versions drop it from a dialog's buttons, so fall back to its words.
    func offerButton(_ identifier: String, orLabel label: String) -> XCUIElement {
        let byIdentifier = app.buttons[identifier].firstMatch
        return byIdentifier.waitForExistence(timeout: 5) ? byIdentifier : app.buttons[label].firstMatch
    }

    /// The clock's words for a failure message, which is built before the wait: "no clock" when Now Playing isn't up.
    func clockText() -> String {
        let label = element("playback.progress.label")
        return label.exists ? label.label : "no clock"
    }

    /// The episode's elapsed-time label in seconds, without waiting, for use inside a predicate.
    func currentPosition() -> Int? {
        let label = element("playback.progress.label")
        return label.exists ? seconds(label.label) : nil
    }

    /// "m:ss", "mm:ss" or "h:mm:ss", optionally after a word such as "Recording duration".
    func seconds(_ label: String) -> Int? {
        guard let clock = label.split(separator: " ").last else { return nil }
        let parts = clock.split(separator: ":").map { Int($0) }
        guard parts.count == 2 || parts.count == 3, !parts.contains(nil) else { return nil }
        return parts.compactMap { $0 }.reduce(0) { $0 * 60 + $1 }
    }

    func tap(_ identifier: String) {
        let control = app.buttons[identifier].firstMatch
        XCTAssertTrue(control.waitForExistence(timeout: 5), "Missing control: \(identifier)")
        // Ask isHittable only until it holds: a `where` clause asked it on all four turns, a second each on the hosted Mac (#6738).
        var swipes = 0
        while !control.isHittable, swipes < 4 {
            app.swipeUp()
            swipes += 1
        }
        XCTAssertTrue(swipes < 4 || control.isHittable, "Control can't be tapped: \(identifier)")
        control.tap()
    }

    func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    func waitUntil(_ message: String, timeout: TimeInterval = 5, _ condition: @escaping () -> Bool) {
        let met = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in condition() }, object: nil)
        XCTAssertEqual(XCTWaiter().wait(for: [met], timeout: timeout), .completed, message)
    }
}

final class J14ComeBackToAFriendsMarginsJourneyUITests: XCTestCase, J14FriendsMarginsJourney {
    fileprivate var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = makeApp()
    }

    override func tearDownWithError() throws {
        app.terminate()
        app = nil
    }

    /// Row 1: the listener heard the episode to its end (a saved place at 99%). Continue on the Library row asks
    /// before it drops them at the end past the friend's Margin; hearing it first plays it in place.
    func testSavedPlaceAtTheEndAsksBeforeContinueSkipsTheFriendsMargins() throws {
        seedThenFriendArrives(history: "J14 row 1", placeSeconds: 1_490, completed: false)

        XCTContext.runActivity(named: "J14 row 1, step 4: Continue on the Library row asks about the new Margins") { _ in
            tap("queue.start.\(itemId)")
            let hear = offerButton("newMarginsOffer.review", orLabel: "Hear new Margins first")
            XCTAssertTrue(hear.waitForExistence(timeout: 5), "Continue did not offer the friend's Margin first")
            XCTAssertFalse(element("playback.screen").exists, "Continue skipped past the friend's Margin without asking")
            // The place is the very end (99%), so the way past the question is starting over (#4125, state D).
            let skip = offerButton("newMarginsOffer.skip", orLabel: "Play from the start")
            XCTAssertTrue(skip.exists, "The offer has no way to carry on without the Margin")
            // Both buttons share the identifier, so say which one this is: the label is what the listener reads.
            XCTAssertEqual(skip.label, "Play from the start", "The second choice at the very end reads \(skip.label)")
            hear.tap()
        }

        hearTheMarginThenFindTheEpisode(history: "J14 row 1", hearStep: 3, leaveStep: 5)
    }

    /// Row 1 again, from the item screen: with the place at the very end and the Margin behind it, the screen's two
    /// buttons are "Hear <friend>'s Margins first" and "Play from the start" (#4125, state D). The big one plays it.
    func testSavedPlaceAtTheEndOffersTheFriendsMarginsOnTheItemScreen() throws {
        seedThenFriendArrives(history: "J14 row 1b", placeSeconds: 1_490, completed: false)

        XCTContext.runActivity(named: "J14 row 1b, step 2: Open the episode; the big button hears the friend's Margins first") { _ in
            tap("library.row.\(itemId)")
            XCTAssertTrue(element("item.screen").waitForExistence(timeout: 8), "The item screen did not open")
            let primary = app.buttons["item.start.button"].firstMatch
            XCTAssertTrue(primary.waitForExistence(timeout: 5), "The big button is missing")
            XCTAssertTrue(primary.label.hasPrefix("Hear "), "The big button reads \(primary.label)")
            XCTAssertTrue(primary.label.contains("first"), "The big button reads \(primary.label)")
            let second = app.buttons["item.listenWithout.button"].firstMatch
            XCTAssertTrue(second.waitForExistence(timeout: 5), "The second choice is missing")
            XCTAssertEqual(second.label, "Play from the start", "At the end of the episode the second choice reads \(second.label)")
            primary.tap()
        }
        hearTheMarginThenFindTheEpisode(history: "J14 row 1b", hearStep: 3, leaveStep: 5)
    }

    /// Row 1, from the item screen's big button (owner, 2026-11-12: he expects Play to play the Margins he hasn't
    /// heard). It must not drop the listener at the end past the friend's Margin, and asks nothing: the Margin plays.
    /// Failed on `main` until #4125 was fixed.
    func testItemScreenPlayDoesNotSkipAFriendsMarginsBehindTheSavedPlace() throws {
        seedThenFriendArrives(history: "J14 row 1c", placeSeconds: 1_490, completed: false)

        XCTContext.runActivity(named: "J14 row 1c, step 2: The big button on the item screen does not skip the friend's Margin") { _ in
            tap("library.row.\(itemId)")
            XCTAssertTrue(element("item.screen").waitForExistence(timeout: 8), "The item screen did not open")
            let play = app.buttons["item.start.button"].firstMatch
            XCTAssertTrue(play.waitForExistence(timeout: 5), "The big button is missing")
            play.tap()
            waitUntil("The big button went past the friend's Margin without playing it; clock shows \(clockText())", timeout: 10) {
                self.element("review.comingUp").exists || self.element("review.playing").exists
            }
            XCTAssertFalse(app.buttons["newMarginsOffer.review"].firstMatch.exists, "The item screen asked a question instead of playing the Margin")
        }
    }

    /// Row 2: the listener marked the episode complete by hand. It has no saved place, and the Margins are still
    /// offered on its screen.
    func testMarkedCompleteStillOffersTheFriendsMargins() throws {
        seedThenFriendArrives(history: "J14 row 2", placeSeconds: nil, completed: true)
        openTheItemAndChooseTheMargins(history: "J14 row 2")
        hearTheMarginThenFindTheEpisode(history: "J14 row 2", hearStep: 3, leaveStep: 5)
    }

    /// Row 3: the listener never started the episode (J9's item screen, with a step to find the episode after).
    func testNotStartedOffersTheFriendsMargins() throws {
        seedThenFriendArrives(history: "J14 row 3", placeSeconds: nil, completed: false)
        openTheItemAndChooseTheMargins(history: "J14 row 3")
        hearTheMarginThenFindTheEpisode(history: "J14 row 3", hearStep: 3, leaveStep: 5)
    }
}

/// #5701: the same journey with the friend's Margin in the episode's last second, on an episode the listener finished
/// or marked complete. A class of its own so it can sit on probation without taking J14 with it.
final class J14LastSecondFriendsMarginJourneyUITests: XCTestCase, J14FriendsMarginsJourney {
    fileprivate var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = makeApp()
    }

    override func tearDownWithError() throws {
        app.terminate()
        app = nil
    }

    /// 0.6 s before the 25 minute episode ends, as far from the end as the owner's friend's Margin was (#5701).
    fileprivate let lastSecondMs = 1_499_400

    /// #5701, the owner's case (docs/item-states.md row 17): marked complete, a saved place shortly before the end
    /// (98%), and a friend's Margin in the episode's last second. His screen said only "Continue".
    func testACompletedEpisodePartWayOffersAMarginInItsLastSecond() throws {
        seedThenFriendArrives(history: "J14 row 17", placeSeconds: 1_481, completed: true, friendMarginAtMs: lastSecondMs)
        playAndSkipAreOffered(history: "J14 row 17")
        skipToTheLastSecondMarginAndHearIt(history: "J14 row 17")
    }

    /// #5701, row 27: the same with the place at the end (99%) and the Margin still ahead of it.
    func testACompletedEpisodeNearItsEndOffersAMarginInItsLastSecond() throws {
        seedThenFriendArrives(history: "J14 row 27", placeSeconds: 1_490, completed: true, friendMarginAtMs: lastSecondMs)
        playAndSkipAreOffered(history: "J14 row 27")
    }

    /// #5701, row 32: heard to the last second but not marked complete.
    func testAFinishedEpisodeOffersAMarginInItsLastSecond() throws {
        seedThenFriendArrives(history: "J14 row 32", placeSeconds: 1_500, completed: false, friendMarginAtMs: lastSecondMs)
        playAndSkipAreOffered(history: "J14 row 32")
    }

    /// #5701, row 37: heard to the last second and marked complete, the usual "we both heard it" share.
    func testAFinishedAndCompletedEpisodeOffersAMarginInItsLastSecond() throws {
        seedThenFriendArrives(history: "J14 row 37", placeSeconds: 1_500, completed: true, friendMarginAtMs: lastSecondMs)
        playAndSkipAreOffered(history: "J14 row 37")
        skipToTheLastSecondMarginAndHearIt(history: "J14 row 37")
    }

    /// The item screen with a friend's new Margin ahead of the place: "Play" and "Skip to <friend>'s Margins".
    private func playAndSkipAreOffered(history: String) {
        XCTContext.runActivity(named: "\(history), step 2: Open the episode; it offers Play and Skip to the friend's Margins") { _ in
            tap("library.row.\(itemId)")
            XCTAssertTrue(element("item.screen").waitForExistence(timeout: 8), "The item screen did not open")
            let marginsOnly = app.buttons["item.reviewNewMargins.button"].firstMatch
            XCTAssertTrue(marginsOnly.waitForExistence(timeout: 5), "The item screen does not offer the friend's Margins")
            XCTAssertTrue(marginsOnly.label.hasPrefix("Skip to "), "The Margins choice reads \(marginsOnly.label)")
            let primary = app.buttons["item.start.button"].firstMatch
            XCTAssertTrue(primary.waitForExistence(timeout: 5), "The big button is missing")
            XCTAssertEqual(primary.label, "Play", "The big button reads \(primary.label)")
        }
    }

    /// The Margin is 0.6 s before the end, so its voice has to play although the episode has all but run out.
    private func skipToTheLastSecondMarginAndHearIt(history: String) {
        XCTContext.runActivity(named: "\(history), step 3: Skip to the friend's Margins; the last-second Margin's voice plays") { _ in
            tap("item.reviewNewMargins.button")
            XCTAssertTrue(element("playback.screen").waitForExistence(timeout: 8), "Now Playing did not open")
            waitUntil("The friend's voice never played; clock shows \(clockText())", timeout: 40) {
                self.element("review.playing").exists
            }
            XCTAssertFalse(element("item.lastFailure").exists, "A playback problem was reported")
        }
    }
}
