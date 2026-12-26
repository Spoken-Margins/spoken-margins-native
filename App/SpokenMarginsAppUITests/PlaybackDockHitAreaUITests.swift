import XCTest

// #430 / #151: every playback dock control takes a tap anywhere in a 44 × 44 pt area around it. Accessibility frames
// alone can't show this: a plain SwiftUI button reports its 44 pt frame but took taps only on its glyph or word, so
// these tap by coordinate near each edge of the larger of the control's frame and a 44 pt square, then check the
// control acted. Not tapped here: Add a Margin and the pencil (filled 52 pt shapes, J3's to tap), Skim back and the
// finished-item Share; they use the same 44 pt target helper. Skim forward is tapped as the chapter row's forward
// control, where it goes to the next chapter (#460).
final class PlaybackDockHitAreaUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["--ui-testing",
            "-libraryContentTypeFilter", "all", "-libraryListeningStateFilter", "unfinished",
            "-libraryOfflineStateFilter", "all", "-librarySort", "recently_added",
            "-libraryUnfinishedDefaultApplied", "YES"]
        app.launchEnvironment["SPOKEN_MARGINS_UI_TESTING"] = "1"
    }

    override func tearDownWithError() throws {
        app.terminate()
        app = nil
    }

    /// The live-speech article seed J1 uses: it plays reliably, so Play/Pause has a state to flip.
    func testDockControlsTakeTapsAcrossTheirWholeTarget() throws {
        app.launchEnvironment["SPOKEN_MARGINS_UI_TEST_SOURCE_TITLE"] = "Dock targets"
        app.launchEnvironment["SPOKEN_MARGINS_UI_TEST_SOURCE_TEXT"] = (1...12)
            .map { "Sentence \($0) walks a little further along the path." }.joined(separator: " ")
        app.launchEnvironment["SPOKEN_MARGINS_UI_TEST_SOURCE_URL"] = "https://example.com/dock-targets"
        app.launch()
        let start = app.buttons["queue.start.item-ui-text-regression"]
        XCTAssertTrue(start.waitForExistence(timeout: 8), "The seeded article's start control is missing")
        start.tap()
        XCTAssertTrue(element("playback.screen").waitForExistence(timeout: 8), "Now Playing did not open")

        XCTContext.runActivity(named: "Play/Pause flips from each edge") { _ in
            let playPause = app.buttons["playback.play.button"]
            // Wait for the start to finish, so a missed tap can't be covered by auto-start flipping the label.
            if let stalled = app.waitForPlaybackStart(timeout: 20, requireEnabled: true) {
                XCTFail("The article never reached the visible playing state: \(stalled)")
            }
            for point in edgePoints(of: playPause) {
                let before = playPause.label
                tap(point)
                XCTAssertTrue(waitFor(playPause, "label != %@ AND label IN %@", before, ["Play", "Pause"]),
                              "A tap at \(point) did not flip \(before); the target is smaller than 44 pt there")
            }
            if playPause.label == "Pause" { playPause.tap() }
            XCTAssertTrue(waitFor(playPause, "label == %@", "Play"), "The article did not pause")
        }

        XCTContext.runActivity(named: "Each pane takes taps from each edge") { _ in
            for id in ["playback.timeline.button", "playback.margins.button", "playback.now.button"] {
                let pane = app.buttons[id].firstMatch
                XCTAssertTrue(pane.waitForExistence(timeout: 5), "\(id) is missing")
                for point in edgePoints(of: pane) {
                    if id != "playback.now.button" { app.buttons["playback.now.button"].tap() }
                    else { app.buttons["playback.timeline.button"].firstMatch.tap() }
                    // The pane must be off before the edge tap, or a missed tap would find it still selected.
                    XCTAssertTrue(waitFor(pane, "selected == false"), "\(id) stayed selected after another pane's tap")
                    tap(point)
                    XCTAssertTrue(waitFor(pane, "selected == true"), "A tap at \(point) did not select \(id)")
                }
            }
        }

        // The skip buttons are filled 62 pt circles, so this is a check that they still take a tap near their edge,
        // not a fix: the same as Play/Pause.
        XCTContext.runActivity(named: "Skip forward and back move the passage from their leading and trailing edges") { _ in
            for id in ["playback.forward.button", "playback.back.button"] {
                let skip = app.buttons[id]
                XCTAssertTrue(skip.waitForExistence(timeout: 5), "\(id) is missing")
                // Forward first, from near the start, so back always has somewhere to go.
                for point in edgePoints(of: skip).prefix(2) {
                    let before = currentSentence.identifier
                    tap(point)
                    XCTAssertTrue(waitFor(currentSentence, "identifier != %@", before),
                                  "A tap at \(point) on \(id) did not move the passage")
                }
            }
        }

        XCTContext.runActivity(named: "Speed changes from each edge") { _ in
            let rate = app.buttons["playback.rate.button"].firstMatch
            XCTAssertTrue(rate.waitForExistence(timeout: 5), "The speed control is missing")
            let original = rate.label
            for point in edgePoints(of: rate) {
                let before = rate.label
                tap(point)
                XCTAssertTrue(waitFor(rate, "label != %@", before), "A tap at \(point) did not change the speed")
            }
            for _ in 0..<12 where rate.label != original { rate.tap() }
            XCTAssertEqual(rate.label, original, "The speed did not return to where it started")
        }

        XCTContext.runActivity(named: "The article's scrubber takes a tap above and below its track") { _ in
            assertScrubberTakesTapsOffItsTrack()
        }

        XCTContext.runActivity(named: "The ⋯ opens from each edge") { _ in
            // More is the ⋯ at the top right since #6166: a menu, whose Listening options opens the sheet.
            pausePlaybackIfPlaying()
            let more = element("playback.paneMenu.button")
            XCTAssertTrue(more.waitForExistence(timeout: 5), "The ⋯ is missing")
            for point in edgePoints(of: more, minimum: 0) { // a top-bar item: the system sizes it (#6336)
                tap(point)
                let options = app.buttons["playback.paneMenu.options"]
                XCTAssertTrue(options.waitForExistence(timeout: Self.tapResultCeiling), "A tap at \(point) did not open the ⋯")
                options.tap()
                XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: Self.tapResultCeiling),
                              "Listening options did not open")
                app.buttons["Done"].tap()
                XCTAssertTrue(waitFor(app.buttons["Done"], "exists == false"), "More did not close")
            }
        }

        XCTContext.runActivity(named: "Library opens from each edge") { _ in
            for index in 0..<4 {
                let library = app.buttons["playback.exit.button"]
                XCTAssertTrue(library.waitForExistence(timeout: 5), "Library is missing")
                let point = edgePoints(of: library, minimum: 0)[index] // a top-bar item, as the ⋯
                tap(point)
                // Now Playing leaving is the proof: the Library can sit under it the whole time.
                XCTAssertTrue(waitFor(element("playback.screen"), "exists == false") && element("home.screen").exists,
                              "A tap at \(point) did not open the Library")
                let open = app.buttons["miniPlayer.open.button"]
                XCTAssertTrue(open.waitForExistence(timeout: Self.tapResultCeiling), "The mini player is missing")
                open.tap()
                XCTAssertTrue(element("playback.screen").waitForExistence(timeout: Self.tapResultCeiling),
                              "Now Playing did not reopen")
            }
        }
    }

    /// #2917: the edge swipe back must keep working now that its strip no longer sits over the leading 32 pt and
    /// shadows taps there. A drag that starts a few points from the screen edge takes Now Playing back to Library.
    func testEdgeSwipeStillGoesBackToLibrary() throws {
        app.launchEnvironment["SPOKEN_MARGINS_UI_TEST_SOURCE_TITLE"] = "Edge swipe"
        app.launchEnvironment["SPOKEN_MARGINS_UI_TEST_SOURCE_TEXT"] = (1...12)
            .map { "Sentence \($0) walks a little further along the path." }.joined(separator: " ")
        app.launchEnvironment["SPOKEN_MARGINS_UI_TEST_SOURCE_URL"] = "https://example.com/edge-swipe"
        app.launch()
        let start = app.buttons["queue.start.item-ui-text-regression"]
        XCTAssertTrue(start.waitForExistence(timeout: 8), "The seeded article's start control is missing")
        start.tap()
        XCTAssertTrue(element("playback.screen").waitForExistence(timeout: 8), "Now Playing did not open")
        // #3422: this failed on its first run and passed on the retry in three hosted runs, always with the same line.
        // The screen exists as soon as it opens, while the article is still starting and the main thread is busy; a
        // swipe sent into that, and the Library opening after it, race the start. Wait for the start to finish first,
        // as the dock test does, so the swipe is the only thing happening.
        let playPause = app.buttons["playback.play.button"]
        if let stalled = app.waitForPlaybackStart(timeout: 20, requireEnabled: true) {
            XCTFail("The article never reached the visible playing state: \(stalled)")
        }

        let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5)).withOffset(CGVector(dx: 6, dy: 0))
        let to = app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5))
        from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .default, thenHoldForDuration: 0)
        // The commit animation and the Library opening take a moment on a busy hosted runner; the wait is for them.
        let left = waitFor(element("playback.screen"), "exists == false", timeout: 15) && element("home.screen").exists
        // If it ever fails again, the line says what was on screen, so the next report has more than "did not".
        let seen = "playback.screen exists: \(element("playback.screen").exists), home.screen exists: \(element("home.screen").exists), play button: \(playPause.exists ? playPause.label : "gone")"
        XCTAssertTrue(left, "A swipe from the leading edge did not take Now Playing back to Library (\(seen))")
    }

    /// J2's downloaded 25-minute episode: the media scrubber and the seconds skips.
    func testPodcastScrubberAndSkipsTakeTapsAcrossTheirWholeTarget() throws {
        app.launchEnvironment["SPOKEN_MARGINS_UI_TEST_PODCAST"] = "1"
        app.launchEnvironment["SPOKEN_MARGINS_UI_TEST_SOURCE_TITLE"] = "Dock targets episode"
        app.launch()
        let start = app.buttons["queue.start.item-ui-podcast"]
        XCTAssertTrue(start.waitForExistence(timeout: 8), "The seeded episode's start control is missing")
        start.tap()
        XCTAssertTrue(element("playback.screen").waitForExistence(timeout: 8), "Now Playing did not open")
        let playPause = app.buttons["playback.play.button"]
        if let stalled = app.waitForPlaybackStart(timeout: 20, requireEnabled: true) {
            XCTFail("The episode never reached the visible playing state: \(stalled)")
        }
        playPause.tap()
        XCTAssertTrue(waitFor(playPause, "label == %@", "Play"), "The episode did not pause")

        XCTContext.runActivity(named: "The episode's scrubber takes a tap above and below its track") { _ in
            assertScrubberTakesTapsOffItsTrack()
        }

        XCTContext.runActivity(named: "Skip back and forward move the clock from their leading and trailing edges") { _ in
            for id in ["playback.back.button", "playback.forward.button"] {
                let skip = app.buttons[id]
                XCTAssertTrue(skip.waitForExistence(timeout: 5), "\(id) is missing")
                for point in edgePoints(of: skip).prefix(2) {
                    let before = element("playback.progress.label").label
                    tap(point)
                    XCTAssertTrue(waitFor(element("playback.progress.label"), "label != %@", before),
                                  "A tap at \(point) on \(id) did not move the clock")
                }
            }
        }
    }

    /// The bundled three-chapter article (J1 step 4's fixture): the chapter row's forward control, Skim forward going
    /// to the next chapter (#460), and the chapter title.
    func testChapterRowControlsTakeTapsAcrossTheirWholeTarget() throws {
        // Half speed, so the article can't run out between a chapter jump and the pause that follows it (#6336). A
        // launch argument, so the speed isn't saved for later scripts.
        app.launchArguments += ["-speechRate", "0.25"]
        app.launch()
        let start = app.buttons["queue.start.item-pill"]
        XCTAssertTrue(start.waitForExistence(timeout: 8), "The fixture article's start control is missing")
        start.tap()
        XCTAssertTrue(element("playback.screen").waitForExistence(timeout: 8), "Now Playing did not open")
        let playPause = app.buttons["playback.play.button"]
        if waitFor(playPause, "label == %@", "Pause", timeout: 20) { playPause.tap() }

        XCTContext.runActivity(named: "The chapter row's forward control moves on from its leading and top edges") { _ in
            let chapter = app.buttons["playback.dock.chapter.button"]
            XCTAssertTrue(chapter.waitForExistence(timeout: 5), "The chapter title is missing")
            // Named, not read off the screen: chapter one is a few seconds of speech, so a slow pause can land past it
            // (#6336).
            let firstChapter = "Ch. 1: Reasonable distrust"
            // Two single moves, each from chapter one. Leading and top are the edges a glyph-only target misses.
            for index in [0, 2] {
                // The dock can move after the first chapter change, so the position is worked out at tap time (#3152).
                let edge = ["leading", "trailing", "top", "bottom"][index]
                // Each tap starts paused in chapter one, so only the tap can change the chapter. A chapter jump starts
                // playback, and the fixture's second chapter is about 6 s of speech at normal speed: on a slow hosted Mac
                // the pause landed after the article had read into chapter three, which has no next chapter (#6336, run
                // 50981460599). A tap on the scrubber's leading end seeks back to chapter one and leaves it paused.
                pausePlaybackIfPlaying()
                XCTAssertTrue(waitFor(playPause, "label == %@", "Play"), "The article did not pause before the tap")
                if chapter.label != firstChapter {
                    let scrubber = element("playback.scrubber")
                    let track = settledFrame(of: scrubber)
                    tap(CGPoint(x: track.minX + track.width * 0.03, y: track.midY))
                    XCTAssertTrue(waitFor(chapter, "label == %@", firstChapter),
                                  "A tap at the scrubber's start did not go back to \(firstChapter)")
                    XCTAssertEqual(playPause.label, "Play", "The seek back to chapter one started playback")
                }
                // Checked only once back in chapter one: the last chapter has no next one.
                // Since #460 the next chapter is a Skim stop, so the slot right of the title shows Skim forward even
                // without a Listening Map; Next chapter shows there only when Skim has nowhere to go (#3920).
                let next = app.buttons.matching(NSPredicate(format: "identifier IN %@",
                    ["playback.skim.forward.button", "playback.nextChapter.button"])).firstMatch
                XCTAssertTrue(next.waitForExistence(timeout: 5), "Neither Skim forward nor Next chapter is showing")
                XCTAssertTrue(waitFor(next, "enabled == true"), "The chapter row's forward control is dimmed")
                let before = chapter.label
                tapEdge(of: next, index)
                XCTAssertTrue(waitFor(chapter, "label != %@", before),
                              "A tap at the \(edge) edge of \(next.identifier) did not move to the next chapter")
            }
        }

        XCTContext.runActivity(named: "The chapter title opens the item from the far end of its row") { _ in
            let chapter = app.buttons["playback.dock.chapter.button"]
            // The dock re-lays out after a chapter change, and on a slow runner it moved 48 pt up after a settled read
            // and before the tap, so a tap at the frame read earlier hit empty space (#2884, #3152). The coordinate
            // is relative to the button, so it is worked out when the tap is made, not before.
            tapTrailingEnd(of: chapter)
            XCTAssertTrue(element("item.screen").waitForExistence(timeout: Self.tapResultCeiling)
                          && waitFor(element("playback.screen"), "exists == false"),
                          "A tap at the end of the chapter row, past a short title, did not open the item")
        }
    }

    // MARK: - Helpers

    /// Taps 2 points inside the top and bottom of a 44 pt band around the track (or the scrubber's frame, if taller),
    /// at two different places along it, and checks that each tap moved the position.
    private func assertScrubberTakesTapsOffItsTrack() {
        let scrubber = element("playback.scrubber")
        XCTAssertTrue(scrubber.waitForExistence(timeout: 5), "The scrubber is missing")
        let frame = scrubber.frame
        let height = max(frame.height, 44)
        for (x, dy) in [(0.75, -(height / 2 - 2)), (0.3, height / 2 - 2)] {
            let before = element("playback.progress.label").label
            tap(CGPoint(x: frame.minX + frame.width * x, y: frame.midY + dy))
            XCTAssertTrue(waitFor(element("playback.progress.label"), "label != %@", before),
                          "A tap \(dy) points off the scrubber's centre did not seek")
        }
    }

    /// Near each edge of the larger of the control's frame and a 44 pt square around its centre: leading, trailing,
    /// top, bottom. Two points in from the edge, so rounding never lands a tap on a neighbour.
    /// Points 2 pt inside each edge of the element's target: its frame, grown to `minimum` on each axis. The dock's
    /// controls promise 44 pt targets. A top-bar item (the ⋯, Library) is sized by the system and takes taps only inside
    /// its own frame, 36 pt high on an iPhone at every build since the ⋯ moved there, so those pass `minimum: 0`; a 44 pt
    /// box put the top and bottom taps 2 pt outside the ⋯ (#6336, Test Desk bisect 2026-12-17).
    private func edgePoints(of element: XCUIElement, minimum: CGFloat = 44) -> [CGPoint] {
        let frame = settledFrame(of: element)
        let halfWidth = max(frame.width, minimum) / 2 - 2
        let halfHeight = max(frame.height, minimum) / 2 - 2
        return [CGPoint(x: frame.midX - halfWidth, y: frame.midY), CGPoint(x: frame.midX + halfWidth, y: frame.midY),
                CGPoint(x: frame.midX, y: frame.midY - halfHeight), CGPoint(x: frame.midX, y: frame.midY + halfHeight)]
    }

    /// The element's frame once two reads 0.3 s apart agree. After a chapter change the dock moves a moment later, and
    /// a coordinate tap at the old position misses (#2884). Falls back to the last read if it never settles.
    private func settledFrame(of element: XCUIElement, timeout: TimeInterval = 5) -> CGRect {
        let deadline = Date().addingTimeInterval(timeout)
        var frame = element.frame
        while Date() < deadline {
            Thread.sleep(forTimeInterval: 0.3)
            let next = element.frame
            if next == frame { return next }
            frame = next
        }
        return frame
    }

    /// Taps near one edge of `edgePoints(of:)`'s area (0 leading, 1 trailing, 2 top, 3 bottom), measured from the
    /// element's centre when the tap is made. Only the size is read earlier, and a moving dock does not change it.
    private func tapEdge(of element: XCUIElement, _ index: Int) {
        let size = element.frame.size
        let halfWidth = max(size.width, 44) / 2 - 2
        let halfHeight = max(size.height, 44) / 2 - 2
        let offsets = [CGVector(dx: -halfWidth, dy: 0), CGVector(dx: halfWidth, dy: 0),
                       CGVector(dx: 0, dy: -halfHeight), CGVector(dx: 0, dy: halfHeight)]
        element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).withOffset(offsets[index]).tap()
    }

    /// Taps 4 pt in from the element's trailing edge, at its vertical middle. XCTest resolves the element's frame
    /// when the tap is made, so a dock that moved since the last read cannot send the tap to where it used to be.
    private func tapTrailingEnd(of element: XCUIElement, inset: CGFloat = 4) {
        element.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
            .withOffset(CGVector(dx: -inset, dy: 0)).tap()
    }

    private func tap(_ point: CGPoint) {
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: point.x, dy: point.y)).tap()
    }

    /// How long a check waits for what a tap does. A ceiling, never a pause: a tap that missed never changes what is
    /// checked, however long the wait, and each check returns as soon as the change shows. Each check is made where
    /// nothing else can satisfy it: playback is paused before skips, speed, scrubber and chapter taps; a pane is seen
    /// off before its tap; Play/Pause accepts only Play or Pause, and an article that runs out reads Replay. 5 s was too close to how long the work takes on a busy hosted Mac (#6336, hosted run 50957066005): there a
    /// pane switch and a podcast skip that did land showed on screen about 5 to 6 s after the tap, and one read of
    /// the screen took up to 7 s, so the 5 s wait ran out on taps the screen recording shows working.
    static let tapResultCeiling: TimeInterval = 20

    private func waitFor(_ element: XCUIElement, _ format: String, _ args: Any...,
                         timeout: TimeInterval = PlaybackDockHitAreaUITests.tapResultCeiling) -> Bool {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: format, argumentArray: args),
                                                    object: element)
        return XCTWaiter().wait(for: [expectation], timeout: timeout) == .completed
    }

    private var currentSentence: XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND value == %@",
                                        "playback.now.passage.sentence.", "Current sentence")).firstMatch
    }

    /// Pauses the seeded article before a menu opens, so it can't run out mid-menu (#5884).
    private func pausePlaybackIfPlaying() {
        let playPause = element("playback.play.button")
        guard playPause.waitForExistence(timeout: 8) else { return }
        _ = XCTWaiter().wait(for: [XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@ OR label == %@", "Play", "Pause"), object: playPause
        )], timeout: 20)
        if playPause.label == "Pause" {
            playPause.tap()
        }
    }

    private func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }
}
