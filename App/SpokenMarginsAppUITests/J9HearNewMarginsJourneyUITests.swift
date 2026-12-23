import XCTest

// J9: a friend's new Margin, shared while the listener was already further on, is offered when they press
// Continue. It plays in place with a lead-in, then the episode goes back to where they left off.
// The episode is the generated offline podcast (SPOKEN_MARGINS_UI_TEST_PODCAST). Step 2 saves one of the
// listener's own Margins with the stand-in recorder, step 3 relaunches with SPOKEN_MARGINS_UI_TEST_KEEP_LIBRARY
// and SPOKEN_MARGINS_UI_TEST_COOP, which imports one new Margin from "Sam" five minutes into the episode, the
// way a co-op packet would. What the voices sound like and whether the lead-in sounds right stay with the owner.
// A moving clock or a card on screen does not prove audio.
final class J9HearNewMarginsJourneyUITests: XCTestCase {
    private var app: XCUIApplication!
    private let episodeTitle = "J9: An episode a friend added to"
    private let itemId = "item-ui-podcast"
    /// Where the imported Margin sits (`UITestingLaunchSeed.coopMarginMediaTimeMs`), and the lead-in before it.
    private let friendMarginAt = 300
    private let leadIn = 10
    /// "Play this moment" and Skim seek 30 s before the Margin (`MarginMomentSequence.defaultLeadInMs`, #1577).
    private let momentLeadIn = 30

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["--ui-testing",
            "-libraryContentTypeFilter", "all", "-libraryListeningStateFilter", "unfinished",
            "-libraryOfflineStateFilter", "all", "-librarySort", "recently_added",
            "-libraryUnfinishedDefaultApplied", "YES"]
        app.launchEnvironment["SPOKEN_MARGINS_UI_TESTING"] = "1"
        app.launchEnvironment["SPOKEN_MARGINS_UI_TEST_PODCAST"] = "1"
        app.launchEnvironment["SPOKEN_MARGINS_UI_TEST_RECORDING"] = "1"
        app.launchEnvironment["SPOKEN_MARGINS_UI_TEST_SOURCE_TITLE"] = episodeTitle
    }

    override func tearDownWithError() throws {
        app.terminate()
        app = nil
    }

    func testHearAFriendsNewMarginThenCarryOnWhereYouWere() throws {
        var pausedSeconds = 0

        XCTContext.runActivity(named: "J9 step 1: The episode is in the Library (offline seed)") { _ in
            app.launch()
            XCTAssertTrue(element("home.screen").waitForExistence(timeout: 8), "Library did not open")
            XCTAssertTrue(revealLibraryRow(), "Seeded episode did not appear in the Library")
        }

        try XCTContext.runActivity(named: "J9 step 2: Listen to about 20:00, save a Margin of your own and pause") { _ in
            tap("queue.start.\(itemId)")
            XCTAssertTrue(element("playback.screen").waitForExistence(timeout: 8), "Now Playing did not open")
            XCTAssertEqual(app.buttons["playback.itemTitle.button"].label, episodeTitle, "A different item is playing")
            try waitUntilPlaying("Episode never reached the playing state")
            try scrub(to: 0.8)
            waitUntil("Scrub did not land near 20:00; clock shows \(self.currentPosition().map(String.init) ?? "nothing") s", timeout: 10) {
                self.currentPosition().map { (17 * 60...23 * 60).contains($0) } ?? false
            }

            tap("playback.interject.button")
            XCTAssertTrue(element("recording.screen").waitForExistence(timeout: 5), "Recording did not open")
            let duration = element("recording.duration.label")
            XCTAssertTrue(duration.waitForExistence(timeout: 5), "Recording clock is missing")
            waitUntil("Recording clock did not reach 5 s", timeout: 15) { self.seconds(duration.label).map { $0 >= 5 } ?? false }
            tap("recording.finish.button")
            XCTAssertTrue(element("playback.screen").waitForExistence(timeout: 8), "Did not return to Now Playing")

            // The episode carries on after a recording; pause it where it is.
            XCTAssertTrue(playPause.waitForExistence(timeout: 5), "Playback control is missing")
            waitUntil("Episode did not carry on after the Margin was saved", timeout: 10) { self.playPause.label == "Pause" }
            playPause.tap()
            waitUntil("Episode did not reach the paused state") { self.playPause.label == "Play" }
            pausedSeconds = try position()
            XCTAssertTrue((17 * 60...25 * 60).contains(pausedSeconds), "Episode paused at \(pausedSeconds) s, not near 20:00")
        }

        XCTContext.runActivity(named: "J9 step 3: Force-quit; a friend's Margin from before this point arrives; press Continue") { _ in
            app.terminate()
            app.launchEnvironment["SPOKEN_MARGINS_UI_TEST_KEEP_LIBRARY"] = "1"
            app.launchEnvironment["SPOKEN_MARGINS_UI_TEST_COOP"] = "1"
            app.launch()
            XCTAssertTrue(element("home.screen").waitForExistence(timeout: 8), "Library did not reopen")
            XCTAssertTrue(revealLibraryRow(), "Episode is missing from the Library after relaunch")
            tap("queue.start.\(itemId)")

            // The identifier is what the app sets; some iOS versions drop it from a dialog's buttons, so fall back to its words.
            let hear = offerButton("newMarginsOffer.review", orLabel: "Hear new Margins first")
            XCTAssertTrue(hear.waitForExistence(timeout: 5), "Continue did not offer the new Margin first")
            XCTAssertFalse(element("playback.screen").exists, "Continue skipped past the new Margin without asking")
            XCTAssertTrue(offerButton("newMarginsOffer.skip", orLabel: "Listen without them").exists,
                          "The offer has no way to carry on without the new Margin")
            hear.tap()
        }

        XCTContext.runActivity(named: "J9 step 4: The friend's Margin plays in place after a lead-in") { _ in
            XCTAssertTrue(element("playback.screen").waitForExistence(timeout: 8), "Now Playing did not open")
            XCTAssertTrue(element("marginCard").waitForExistence(timeout: 8), "The review card did not appear")
            XCTAssertFalse(element("review.progress").exists, "One Margin is never counted \"1 of 1\" (#3597)")
            XCTAssertTrue(element("review.comingUp").waitForExistence(timeout: 5), "No lead-in before the friend's Margin")
            waitUntil("The lead-in did not start about \(leadIn) s before the Margin; clock shows \(self.currentPosition().map(String.init) ?? "nothing") s", timeout: 10) {
                self.currentPosition().map { ($0 >= self.friendMarginAt - self.leadIn - 10) && $0 <= self.friendMarginAt + 2 } ?? false
            }
            XCTAssertTrue(element("review.playing").waitForExistence(timeout: 25), "The friend's Margin never started playing")
            XCTAssertFalse(element("item.lastFailure").exists, "A playback problem was reported")
        }

        try XCTContext.runActivity(named: "J9 step 5: The episode carries on from where you were") { _ in
            waitUntil("The review card did not go away after the Margin", timeout: 25) { !self.element("review.playing").exists }
            try waitUntilPlaying("The episode did not carry on after the review")
            let resumed = try position()
            XCTAssertTrue(abs(resumed - pausedSeconds) <= 35,
                          "Episode carried on at \(resumed) s, not where you left off (\(pausedSeconds) s)")
            let start = resumed
            waitUntil("The episode clock is stuck after the review", timeout: 8) { self.currentPosition().map { $0 > start } ?? false }
            XCTAssertFalse(element("item.lastFailure").exists, "A playback problem was reported")
        }
    }

    /// #3219: the item screen of an item with a friend's unheard Margin offers two labelled choices. The big one opens the
    /// arrival preview first on an item the listener hasn't started (owner's prototype v3, #5680), and its "Start from the
    /// beginning" starts the episode at once, without the "New Margins to hear" question.
    /// "At once" is read off the episode: it reaches the playing state and its clock moves. Only then is the question's
    /// absence checked, because the question would have stopped it from playing (#4315).
    func testItemScreenOffersTwoChoicesForAFriendsNewMargin() throws {
        XCTContext.runActivity(named: "J9 item screen, step 1: The episode is in the Library (offline seed)") { _ in
            app.launch()
            XCTAssertTrue(revealLibraryRow(), "Seeded episode did not appear in the Library")
        }

        XCTContext.runActivity(named: "J9 item screen, step 2: Force-quit; a friend's Margin arrives; open the item") { _ in
            app.terminate()
            app.launchEnvironment["SPOKEN_MARGINS_UI_TEST_KEEP_LIBRARY"] = "1"
            app.launchEnvironment["SPOKEN_MARGINS_UI_TEST_COOP"] = "1"
            app.launch()
            XCTAssertTrue(revealLibraryRow(), "The episode left the Library after the friend's Margin arrived")
            tap("library.row.\(itemId)")
            XCTAssertTrue(element("item.screen").waitForExistence(timeout: 8), "The item screen did not open")
        }

        try XCTContext.runActivity(named: "J9 item screen, step 3: Two choices; the big one opens the preview, and its start plays at once") { _ in
            let play = app.buttons["item.start.button"].firstMatch
            XCTAssertTrue(play.waitForExistence(timeout: 5), "The big button is missing")
            XCTAssertEqual(play.label, "Play")
            let marginsOnly = app.buttons["item.reviewNewMargins.button"].firstMatch
            XCTAssertTrue(marginsOnly.exists, "The second choice is missing")
            XCTAssertTrue(marginsOnly.label.hasPrefix("Skip to "), "The second choice reads \(marginsOnly.label)")
            XCTAssertTrue(element("item.friendIntro.sender").exists, "The item doesn't say who sent the Margins")
            XCTAssertTrue(element("item.friendIntro.explanation").exists, "The item doesn't say what a Margin is")
            XCTAssertFalse(
                app.buttons["item.markCompleteVisible.button"].exists,
                "Mark complete leads the item before the friend's Margins are heard"
            )
            // #3788: on arrival the friend sees the intro, not "Mark complete" and not a placement status, in any element.
            for words in ["Mark complete", "Placing in your copy", "Matching positions in your episode"] {
                let shown = NSPredicate(format: "label CONTAINS[c] %@", words)
                XCTAssertEqual(app.descendants(matching: .any).matching(shown).count, 0, "\"\(words)\" shows on arrival")
            }
            XCTAssertFalse(element("item.arrival.waitingLine").exists, "The waiting line shows with nothing to wait for")
            // #3855: each fact once above the Play choices. Scroll to the bottom first so the imported-layer card is in the tree;
            // one friend, one layer, so the card's own "From Sam" line is dropped and the count line carries the "1 Margin".
            for _ in 0..<4 { app.swipeUp() }
            let screen = element("item.screen")
            // Any element type: a card's single VoiceOver element is not necessarily reported as static text. The item's own
            // Margins section further down is headed by the count of every Margin on it, a friend's alone included (#5685);
            // it is the list, not the arrival, so it is left out of the arrival's once-each count (#5766).
            func count(labelPrefix: String) -> Int {
                screen.descendants(matching: .any).matching(NSPredicate(
                    format: "label BEGINSWITH %@ AND identifier != %@", labelPrefix, "item.margins.heading")).count
            }
            XCTAssertEqual(count(labelPrefix: "From "), 1, "The sender's name is said more than once before Play")
            XCTAssertEqual(count(labelPrefix: "1 Margin"), 1, "\"1 Margin\" is said more than once before Play")
            // The card keeps its one VoiceOver element and its id, with the sender sentence dropped (#3855).
            let provenance = screen.descendants(matching: .any).matching(NSPredicate(
                format: "identifier BEGINSWITH 'build23.imported.layer.' AND identifier ENDSWITH '.provenance'")).firstMatch
            XCTAssertTrue(provenance.exists, "The imported card lost its VoiceOver element")
            XCTAssertFalse(provenance.label.hasPrefix("From "), "The card still says who sent it: \(provenance.label)")
            play.tap()
            // Not started yet, with a friend's Margin unheard: the arrival preview comes first (#5680).
            XCTAssertTrue(element("arrival.screen").waitForExistence(timeout: 8), "Play did not open the arrival preview")
            tap("arrival.startBeginning")
            XCTAssertTrue(element("playback.screen").waitForExistence(timeout: 8), "The episode did not start")
            // The friend's Margin is still unheard, so the screen may open on the Margins tab (#5680); the title is on Now.
            if !app.buttons["playback.itemTitle.button"].waitForExistence(timeout: 3) { tap("playback.now.button") }
            XCTAssertEqual(app.buttons["playback.itemTitle.button"].label, episodeTitle, "A different item is playing")
            try waitUntilPlaying("Start from the beginning opened the episode but it never reached the playing state")
            let start = try position()
            waitUntil("The episode clock is stuck after Start from the beginning", timeout: 8) { self.currentPosition().map { $0 > start } ?? false }
            XCTAssertFalse(app.buttons["newMarginsOffer.review"].exists, "Start from the beginning asked a question before playing")
            XCTAssertFalse(element("item.lastFailure").exists, "A playback problem was reported")
        }
    }

    /// #4447: the owner's report from his phone. A friend's Margin sits well behind where he is listening, and on the
    /// playback screen he could not seek back to it from the Margins tab and found no Skim arrows. Before this there was
    /// no step for either, so both could break unseen. The listener is paused at about 20:00; Sam's Margin is at 5:00.
    /// This presses the friend row's Play on the Margins tab and checks that the episode lands at the Margin's 30 s lead-in (270 s).
    func testMarginsTabPlayReachesAFriendsMarginFromFarPast() throws {
        try openTheEpisodeFarPastAFriendsMargin(step: "J9 Margins tab")

        try XCTContext.runActivity(named: "J9 Margins tab, step 4: The friend's row has an enabled Play that seeks back to the Margin") { _ in
            tap("playback.margins.button")
            let friendPlay = app.buttons.matching(NSPredicate(
                format: "identifier BEGINSWITH %@ AND identifier ENDSWITH %@", "margins.shared.row.", ".play"
            )).firstMatch
            XCTAssertTrue(friendPlay.waitForExistence(timeout: 8), "The friend's Margin has no Play button on the Margins tab")
            XCTAssertTrue(friendPlay.isEnabled, "The friend's Margin is listed with a Play button that is disabled")
            XCTAssertTrue(friendPlay.isHittable, "The friend's Play button can't be tapped")
            let before = try position()
            friendPlay.tap()
            // The episode jumps to the lead-in before the Margin, then plays on or waits on the card. Both are inside this window.
            waitUntil("A tap on the friend's Margin did not take the episode from \(before) s to its Margin at \(friendMarginAt) s; clock shows \(self.currentPosition().map(String.init) ?? "nothing") s", timeout: 15) {
                self.currentPosition().map { ($0 >= self.friendMarginAt - self.momentLeadIn - 5) && $0 <= self.friendMarginAt + 5 } ?? false
            }
            XCTAssertFalse(element("item.lastFailure").exists, "A playback problem was reported")
        }
    }

    /// #4934: the same position, but the friend's Margin is a written one that is never read aloud
    /// (`SPOKEN_MARGINS_UI_TEST_COOP_SILENT`, `UITestingLaunchSeed.coopSilentInterjection`). Its row on the Margins tab has
    /// a Go-to button, not Play: the tap lands at the Margin's own place (5:00, no lead-in) and the episode plays on with no
    /// voice. The pinned card on Now shows the words and a Dismiss. That nothing is spoken is the owner's by ear.
    func testMarginsTabGoesToASilentFriendMarginWithNoVoice() throws {
        try openTheEpisodeFarPastAFriendsMargin(step: "J9 silent Go-to", silentFriend: true)

        try XCTContext.runActivity(named: "J9 silent Go-to, step 4: The friend's row has a Go-to that lands at the Margin and plays on") { _ in
            tap("playback.margins.button")
            let goTo = app.buttons.matching(NSPredicate(
                format: "identifier BEGINSWITH %@ AND identifier ENDSWITH %@", "margins.shared.row.", ".play"
            )).firstMatch
            XCTAssertTrue(goTo.waitForExistence(timeout: 8), "The friend's silent Margin has no button on the Margins tab")
            XCTAssertTrue(goTo.isEnabled, "The friend's silent Margin is listed with a button that is disabled")
            XCTAssertTrue(goTo.isHittable, "The button can't be tapped")
            XCTAssertTrue(goTo.label.hasPrefix("Go to this moment"), "The button says \(goTo.label), not Go to this moment")
            let before = try position()
            goTo.tap()
            waitUntil("Go-to did not take the episode from \(before) s to the Margin at \(friendMarginAt) s; clock shows \(self.currentPosition().map(String.init) ?? "nothing") s", timeout: 15) {
                self.currentPosition().map { ($0 >= self.friendMarginAt - 5) && $0 <= self.friendMarginAt + 20 } ?? false
            }
            XCTAssertTrue(element("marginCard").waitForExistence(timeout: 8), "The pinned card did not appear on Now")
            XCTAssertTrue(app.buttons["marginCard.silent.dismiss"].firstMatch.exists, "The card has no Dismiss")
            XCTAssertFalse(element("review.playing").exists, "A voice started for a Margin that is never read aloud")
            XCTAssertFalse(element("item.lastFailure").exists, "A playback problem was reported")
            try waitUntilPlaying("The episode did not play on after Go-to")
        }
    }

    /// #4447: the same position, the same friend. Skim's two arrows are on the playback screen beside the chapter
    /// title, and Skim backward goes to the friend's Margin. A hidden arrow (no row) is the owner's other symptom.
    func testSkimArrowsAreOnTheNowScreenAndGoBackToAFriendsMargin() throws {
        try openTheEpisodeFarPastAFriendsMargin(step: "J9 Skim")

        try XCTContext.runActivity(named: "J9 Skim, step 4: Both arrows are drawn, and backward goes to the Margin") { _ in
            let backward = app.buttons["playback.skim.backward.button"].firstMatch
            let forward = app.buttons["playback.skim.forward.button"].firstMatch
            XCTAssertTrue(backward.waitForExistence(timeout: 8), "No Skim backward arrow, with a friend's Margin behind the listener")
            XCTAssertTrue(forward.exists, "No Skim forward arrow")
            XCTAssertTrue(backward.isEnabled, "Skim backward is dimmed, with a friend's Margin behind the listener")
            XCTAssertTrue(backward.isHittable, "Skim backward can't be tapped")
            let before = try position()
            backward.tap()
            waitUntil("Skim backward did not go to the friend's Margin at \(friendMarginAt) s from \(before) s; clock shows \(self.currentPosition().map(String.init) ?? "nothing") s", timeout: 15) {
                self.currentPosition().map { ($0 >= self.friendMarginAt - self.momentLeadIn - 5) && $0 <= self.friendMarginAt + 5 } ?? false
            }
            XCTAssertFalse(element("item.lastFailure").exists, "A playback problem was reported")
        }
    }

    /// #4934: Skim stops at a friend's Margin that is never read aloud, in both directions. From the owner's position (saved near
    /// 20:00, the friend's written Margin at 5:00 with reading off) Skim backward lands at 5:00 itself, with no lead-in, plays on
    /// and shows the card; a second backward press does not land there again. From well before it, Skim forward lands at 5:00 too.
    /// That nothing is spoken is the owner's by ear.
    func testSkimGoesToASilentFriendMarginBothWays() throws {
        try openTheEpisodeFarPastAFriendsMargin(step: "J9 silent Skim", silentFriend: true)

        try XCTContext.runActivity(named: "J9 silent Skim, step 4: Backward lands on the Margin's own place and plays on") { _ in
            let backward = app.buttons["playback.skim.backward.button"].firstMatch
            XCTAssertTrue(backward.waitForExistence(timeout: 8), "No Skim backward arrow, with a friend's silent Margin behind the listener")
            XCTAssertTrue(backward.isEnabled, "Skim backward is dimmed: the silent Margin is not a stop")
            let before = try position()
            backward.tap()
            waitUntil("Skim backward did not go to the silent Margin at \(friendMarginAt) s from \(before) s; clock shows \(self.currentPosition().map(String.init) ?? "nothing") s", timeout: 15) {
                self.currentPosition().map { ($0 >= self.friendMarginAt - 5) && $0 <= self.friendMarginAt + 20 } ?? false
            }
            XCTAssertTrue(element("marginCard").waitForExistence(timeout: 8), "The pinned card did not appear on Now")
            XCTAssertTrue(app.buttons["marginCard.silent.dismiss"].firstMatch.exists, "The card has no Dismiss")
            XCTAssertFalse(element("review.playing").exists, "A voice started for a Margin that is never read aloud")
            XCTAssertFalse(element("item.lastFailure").exists, "A playback problem was reported")
            try waitUntilPlaying("The episode did not play on after Skim went to the silent Margin")
        }

        try XCTContext.runActivity(named: "J9 silent Skim, step 5: Forward from before the Margin lands on it") { _ in
            try scrub(to: 0.1)
            waitUntil("Scrub did not land near 2:30; clock shows \(self.currentPosition().map(String.init) ?? "nothing") s", timeout: 10) {
                self.currentPosition().map { $0 < self.friendMarginAt - 60 } ?? false
            }
            let forward = app.buttons["playback.skim.forward.button"].firstMatch
            XCTAssertTrue(forward.waitForExistence(timeout: 8), "No Skim forward arrow")
            XCTAssertTrue(forward.isEnabled, "Skim forward is dimmed: the silent Margin ahead is not a stop")
            forward.tap()
            waitUntil("Skim forward did not go to the silent Margin at \(friendMarginAt) s; clock shows \(self.currentPosition().map(String.init) ?? "nothing") s", timeout: 15) {
                self.currentPosition().map { ($0 >= self.friendMarginAt - 5) && $0 <= self.friendMarginAt + 20 } ?? false
            }
            XCTAssertTrue(element("marginCard").waitForExistence(timeout: 8), "The pinned card did not appear on Now")
            XCTAssertFalse(element("item.lastFailure").exists, "A playback problem was reported")
        }
    }

    /// The owner's position for #4447: saved near 20:00 and paused, then a friend's Margin from 5:00 arrives and he
    /// chooses "Listen without them", so the Margin is behind him and the Now screen is where he is.
    private func openTheEpisodeFarPastAFriendsMargin(step: String, silentFriend: Bool = false) throws {
        XCTContext.runActivity(named: "\(step), step 1: The episode is in the Library (offline seed)") { _ in
            app.launch()
            XCTAssertTrue(element("home.screen").waitForExistence(timeout: 8), "Library did not open")
            XCTAssertTrue(revealLibraryRow(), "Seeded episode did not appear in the Library")
        }

        try XCTContext.runActivity(named: "\(step), step 2: Listen to about 20:00 and pause") { _ in
            tap("queue.start.\(itemId)")
            XCTAssertTrue(element("playback.screen").waitForExistence(timeout: 8), "Now Playing did not open")
            try waitUntilPlaying("Episode never reached the playing state")
            try scrub(to: 0.8)
            waitUntil("Scrub did not land near 20:00; clock shows \(self.currentPosition().map(String.init) ?? "nothing") s", timeout: 10) {
                self.currentPosition().map { (17 * 60...23 * 60).contains($0) } ?? false
            }
            playPause.tap()
            waitUntil("Episode did not reach the paused state") { self.playPause.label == "Play" }
        }

        try XCTContext.runActivity(named: "\(step), step 3: Force-quit; a friend's Margin from before this point arrives; carry on without it") { _ in
            app.terminate()
            app.launchEnvironment["SPOKEN_MARGINS_UI_TEST_KEEP_LIBRARY"] = "1"
            app.launchEnvironment["SPOKEN_MARGINS_UI_TEST_COOP"] = "1"
            if silentFriend { app.launchEnvironment["SPOKEN_MARGINS_UI_TEST_COOP_SILENT"] = "1" }
            app.launch()
            XCTAssertTrue(element("home.screen").waitForExistence(timeout: 8), "Library did not reopen")
            XCTAssertTrue(revealLibraryRow(), "Episode is missing from the Library after relaunch")
            tap("queue.start.\(itemId)")
            let skip = offerButton("newMarginsOffer.skip", orLabel: "Listen without them")
            if silentFriend {
                // Whether a note nobody reads aloud is offered as new is #3402's rule, not this step's: take the offer if it comes.
                if skip.waitForExistence(timeout: 5) { skip.tap() }
            } else {
                XCTAssertTrue(skip.waitForExistence(timeout: 5), "Continue did not offer a way to carry on without the new Margin")
                skip.tap()
            }
            XCTAssertTrue(element("playback.screen").waitForExistence(timeout: 8), "Now Playing did not open")
            // With the friend's Margin still unheard the player may open on Margins, whose compact dock has no scrubber or
            // skim (#5803); the steps after this one start from Now.
            if app.buttons["playback.now.button"].firstMatch.waitForExistence(timeout: 2) { tap("playback.now.button") }
            try waitUntilPlaying("The episode never carried on without the friend's Margin")
            playPause.tap()
            waitUntil("Episode did not reach the paused state") { self.playPause.label == "Play" }
            let at = try position()
            XCTAssertTrue((17 * 60...25 * 60).contains(at), "Episode carried on at \(at) s, not near 20:00")
        }
    }

    /// #3597 (large type, #1933): the Margin card on Now is as tall as its words, keeps every button on the screen and
    /// reachable, leaves the playback controls reachable, and never calls the episode an "item" or the review a "review",
    /// in the lead-in and while the friend's Margin plays, at the largest accessibility text size. The words and the
    /// buttons of each stage are host-tested (`PinnedMarginCardTests`); this is the layout half. Attachments carry the
    /// card's size per stage for the desk to read.
    func testTheMarginCardFitsAtTheLargestTextSize() throws {
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", UIContentSizeCategory.accessibilityExtraExtraExtraLarge.rawValue]
        XCTContext.runActivity(named: "J9 large text, step 1: The episode is in the Library (offline seed)") { _ in
            app.launch()
            XCTAssertTrue(revealLibraryRow(), "Seeded episode did not appear in the Library")
        }

        XCTContext.runActivity(named: "J9 large text, step 2: Force-quit; a friend's Margin arrives; hear only the new Margin") { _ in
            app.terminate()
            app.launchEnvironment["SPOKEN_MARGINS_UI_TEST_KEEP_LIBRARY"] = "1"
            app.launchEnvironment["SPOKEN_MARGINS_UI_TEST_COOP"] = "1"
            app.launch()
            XCTAssertTrue(revealLibraryRow(), "The episode left the Library after the friend's Margin arrived")
            tap("library.row.\(itemId)")
            XCTAssertTrue(element("item.screen").waitForExistence(timeout: 8), "The item screen did not open")
            tap("item.reviewNewMargins.button")
            XCTAssertTrue(element("playback.screen").waitForExistence(timeout: 8), "Now Playing did not open")
        }

        XCTContext.runActivity(named: "J9 large text, step 3: The lead-in card fits, and its buttons can be tapped") { _ in
            XCTAssertTrue(element("review.comingUp").waitForExistence(timeout: 8), "No lead-in before the friend's Margin")
            assertCardFits(stage: "lead-in", buttons: ["marginMoment.end"], oneOf: ["marginCard.next", "marginMoment.playNow"])
            // #4171: "Start a minute earlier" is left off at accessibility3 and above, so the stacked card keeps its budget.
            XCTAssertFalse(app.buttons["marginCard.startEarlier"].exists, "Start a minute earlier is drawn at the largest text size")
        }

        XCTContext.runActivity(named: "J9 large text, step 4: The playing card fits, with one button to skip the Margin") { _ in
            XCTAssertTrue(element("review.playing").waitForExistence(timeout: 25), "The friend's Margin never started playing")
            assertCardFits(stage: "playing", buttons: ["marginMoment.skip"], oneOf: [])
            XCTAssertFalse(app.buttons["marginCard.startEarlier"].exists, "Start a minute earlier is drawn at the largest text size")
        }
    }

    /// The card is on the screen, no taller than 75% of it, its buttons are hittable and inside it, the last row sits
    /// close under the card's bottom edge (no blank row), the dock's play button is still reachable, and no line or
    /// button of it says "item" or "review". Everything is read in one quick pass first, because the lead-in lasts only
    /// about 10 s and its Stop goes away when the voice starts; the assertions then run on what was read.
    private func assertCardFits(stage: String, buttons identifiers: [String], oneOf alternatives: [String]) {
        let card = element("marginCard")
        XCTAssertTrue(card.waitForExistence(timeout: 5), "No Margin card in the \(stage) stage")
        let window = app.windows.firstMatch.frame
        let frame = card.frame
        var wanted = identifiers
        if let main = alternatives.first(where: { app.buttons[$0].firstMatch.exists }) { wanted.insert(main, at: 0) }
        let buttons = wanted.map { id -> (id: String, exists: Bool, hittable: Bool, frame: CGRect) in
            let button = app.buttons[id].firstMatch
            return (id, button.exists, button.exists && button.isHittable, button.exists ? button.frame : .zero)
        }
        let playReachable = playPause.exists && playPause.isHittable
        let words = (card.staticTexts.allElementsBoundByIndex.map(\.label) + card.buttons.allElementsBoundByIndex.map(\.label))
            .joined(separator: " | ")

        XCTAssertTrue(window.contains(frame), "The \(stage) card is off the screen: \(frame) in \(window)")
        XCTAssertLessThan(frame.height, window.height * 0.75, "The \(stage) card takes more than 75% of the screen: \(frame.height) of \(window.height)")
        if !alternatives.isEmpty {
            XCTAssertEqual(wanted.count, identifiers.count + 1, "The \(stage) card has none of its main buttons: \(alternatives)")
        }
        for button in buttons {
            XCTAssertTrue(button.exists, "The \(stage) card lost a button: \(button.id)")
            XCTAssertTrue(button.hittable, "The \(stage) card's button can't be tapped: \(button.id)")
            XCTAssertTrue(frame.insetBy(dx: -2, dy: -2).contains(button.frame), "\(button.id) sticks out of the \(stage) card: \(button.frame) in \(frame)")
        }
        if let lowest = buttons.filter(\.exists).map({ $0.frame.maxY }).max() {
            XCTAssertLessThanOrEqual(frame.maxY - lowest, 32, "A blank row sits under the \(stage) card's last button: \(frame.maxY - lowest) pt")
        }
        XCTAssertTrue(playReachable, "The dock's play button is out of reach under the \(stage) card")
        // A card that exposes no text or button labels would pass the check below without reading anything (#4315).
        XCTAssertFalse(words.replacingOccurrences(of: "|", with: "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                       "The \(stage) card exposes no text or button labels to read for \"item\" or \"review\"")
        XCTAssertNil(words.lowercased().range(of: #"\b(item|review)\b"#, options: .regularExpression), "The \(stage) card says item or review: \(words)")
        let note = XCTAttachment(string: "\(stage): card \(Int(frame.height)) pt of \(Int(window.height)) pt; words: \(words)")
        note.name = "J9 large text, \(stage) card"
        note.lifetime = .keepAlways
        add(note)
    }

    private var playPause: XCUIElement { app.buttons["playback.play.button"] }

    /// Scrolls the Library until the episode's row exists (#3919). The seed resets the database but not the Live
    /// sessions, which are files, so a Live session an earlier test left running keeps its row at the top. At the
    /// largest text size that row and the search box fill the first screen, and the list builds no row below it.
    private func revealLibraryRow() -> Bool {
        guard element("home.screen").waitForExistence(timeout: 8) else { return false }
        let row = element("library.row.\(itemId)")
        if row.waitForExistence(timeout: 3) { return true }
        for _ in 0..<6 {
            app.swipeUp()
            if row.waitForExistence(timeout: 1) { return true }
        }
        return false
    }

    private func offerButton(_ identifier: String, orLabel label: String) -> XCUIElement {
        let byIdentifier = app.buttons[identifier].firstMatch
        return byIdentifier.waitForExistence(timeout: 5) ? byIdentifier : app.buttons[label].firstMatch
    }

    private func waitUntilPlaying(_ message: String) throws {
        XCTAssertTrue(playPause.waitForExistence(timeout: 5), "Playback control is missing")
        if let stalled = app.waitForPlaybackStart(timeout: 10, requireEnabled: true) { XCTFail("\(message): \(stalled)") }
    }

    /// Taps the position slider at a fraction of its width, as a listener would.
    private func scrub(to fraction: CGFloat) throws {
        let scrubber = element("playback.scrubber")
        XCTAssertTrue(scrubber.waitForExistence(timeout: 5), "Episode scrubber is missing")
        XCTAssertTrue(scrubber.isEnabled, "Episode scrubber is disabled")
        scrubber.coordinate(withNormalizedOffset: CGVector(dx: fraction, dy: 0.5)).tap()
    }

    /// The episode's elapsed-time label in seconds.
    /// The episode's clock: Now's scrubber label, or on Timeline and Margins the compact dock's time (#5803), which VoiceOver
    /// reads as "30 minutes 25 seconds of 41 minutes 36 seconds".
    private func position() throws -> Int {
        let label = element("playback.progress.label")
        let compact = element("playback.compact.time.button")
        waitUntil("Episode clock is missing", timeout: 5) { label.exists || compact.exists }
        if label.exists { return try XCTUnwrap(seconds(label.label), "Episode clock is not a time: \(label.label)") }
        return try XCTUnwrap(spokenSeconds(compact.label), "Episode clock is not a time: \(compact.label)")
    }

    /// The same, without waiting, for use inside a predicate.
    private func currentPosition() -> Int? {
        let label = element("playback.progress.label")
        if label.exists { return seconds(label.label) }
        let compact = element("playback.compact.time.button")
        return compact.exists ? spokenSeconds(compact.label) : nil
    }

    /// The elapsed part of "1 hour 2 minutes 5 seconds of …".
    private func spokenSeconds(_ label: String) -> Int? {
        guard let elapsed = label.components(separatedBy: " of ").first else { return nil }
        let words = elapsed.split(separator: " ")
        guard words.count >= 2, words.count % 2 == 0 else { return nil }
        var total = 0
        for index in stride(from: 0, to: words.count, by: 2) {
            guard let value = Int(words[index]) else { return nil }
            switch words[index + 1] {
            case "hour", "hours": total += value * 3_600
            case "minute", "minutes": total += value * 60
            case "second", "seconds": total += value
            default: return nil
            }
        }
        return total
    }

    /// "m:ss", "mm:ss" or "h:mm:ss", optionally after a word such as "Recording duration".
    private func seconds(_ label: String) -> Int? {
        guard let clock = label.split(separator: " ").last else { return nil }
        let parts = clock.split(separator: ":").map { Int($0) }
        guard parts.count == 2 || parts.count == 3, !parts.contains(nil) else { return nil }
        return parts.compactMap { $0 }.reduce(0) { $0 * 60 + $1 }
    }

    private func tap(_ identifier: String) {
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

    private func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func waitUntil(_ message: String, timeout: TimeInterval = 5, _ condition: @escaping () -> Bool) {
        let met = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in condition() }, object: nil)
        XCTAssertEqual(XCTWaiter().wait(for: [met], timeout: timeout), .completed, message)
    }
}
