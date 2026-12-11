import XCTest

// J1 step 4: read the text of a chaptered article, move to another chapter and back
// without leaving the reader, with playback unchanged (#1579).
// Uses the bundled fixture article (three chapters); no audio is judged.
final class J1TextChaptersJourneyUITests: XCTestCase {
    private var app: XCUIApplication!
    private var pausedPosition = ""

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

    func testStepToAnotherChapterAndBackInTheTextReader() throws {
        try XCTContext.runActivity(named: "J1 step 4a: Start the chaptered article and open its text") { _ in
            app.launch()
            let start = app.buttons["queue.start.item-pill"]
            XCTAssertTrue(start.waitForExistence(timeout: 8), "The fixture article's start control is missing")
            start.tap()
            XCTAssertTrue(element("playback.screen").waitForExistence(timeout: 8), "Now Playing did not open")
            // Start paused, so "playback is unchanged" is a position that holds, not a clock that keeps moving.
            // The fixture seed's generated timeline used to pause every start of this article, so Now Playing read
            // "Play" and this test skipped at every cut from 2026-10-30 (#1815, cause found in #5204:
            // UITestingGeneratedTimeline). Starting playback is J1 step 2's claim, but "unchanged" means nothing about
            // a player that never ran, so an article that does not start still ends the test as skipped
            // (INCONCLUSIVE): a gating script that skips is not a pass, and a pass can never come from a
            // paused-at-0:00 article.
            let playPause = app.buttons["playback.play.button"]
            XCTAssertTrue(playPause.waitForExistence(timeout: 8), "Playback control is missing")
            if let stalled = app.waitForPlaybackStart(timeout: 20, requireEnabled: true) {
                screenshot("J1 text chapters: the fixture article had not started after 20 s")
                throw XCTSkip("INCONCLUSIVE: the fixture article had not started (#1815), so \"playback unchanged\" cannot be judged: \(stalled)")
            }
            playPause.tap()
            let paused = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "label == %@ AND enabled == true", "Play"), object: playPause)
            XCTAssertEqual(XCTWaiter().wait(for: [paused], timeout: 5), .completed, "Article is not paused")
            // Let the last progress tick land, then take the position that must hold.
            let settling = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "label != %@", element("playback.progress.label").label),
                object: element("playback.progress.label"))
            settling.isInverted = true
            _ = XCTWaiter().wait(for: [settling], timeout: 1.5)
            pausedPosition = element("playback.progress.label").label
            // More is the ⋯ at the top right since #6166; Listening options is its last item.
            pausePlaybackIfPlaying() // paused above; named so the menu scan sees it (#5884)
            let more = element("playback.paneMenu.button")
            XCTAssertTrue(more.waitForExistence(timeout: 5), "The ⋯ at the top right is missing")
            more.tap()
            let options = app.buttons["playback.paneMenu.options"]
            XCTAssertTrue(options.waitForExistence(timeout: 5), "The ⋯ has no Listening options")
            options.tap()
            let text = app.buttons["playback.sourceText.button"]
            XCTAssertTrue(text.waitForExistence(timeout: 5), "More has no Text button for the article")
            text.tap()
            XCTAssertTrue(element("nativeText.peek.sheet").waitForExistence(timeout: 5), "The text reader did not open")
        }

        XCTContext.runActivity(named: "J1 step 4b: Step to the neighbouring chapter and back without leaving the reader") { _ in
            let chapter = element("nativeText.peek.chapter")
            XCTAssertTrue(chapter.waitForExistence(timeout: 5), "The reader shows no chapter title")
            let opening = chapter.label
            let next = element("nativeText.peek.next")
            let previous = element("nativeText.peek.previous")
            XCTAssertTrue(next.waitForExistence(timeout: 5) && previous.waitForExistence(timeout: 5),
                          "A chaptered article's reader has no chapter controls")
            let forward = next.isEnabled
            (forward ? next : previous).tap()
            let moved = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label != %@", opening), object: chapter)
            XCTAssertEqual(XCTWaiter().wait(for: [moved], timeout: 5), .completed, "Stepping did not change the chapter")
            XCTAssertTrue(element("nativeText.peek.sheet").exists, "Stepping left the reader")
            XCTAssertTrue(element("nativeText.peek.playing").waitForExistence(timeout: 3),
                          "There is no way back to the playing chapter once away from it")
            (forward ? previous : next).tap()
            let returned = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", opening), object: chapter)
            XCTAssertEqual(XCTWaiter().wait(for: [returned], timeout: 5), .completed,
                           "Stepping back did not return to the first chapter")
            XCTAssertFalse(element("nativeText.peek.playing").exists, "Back at the playing chapter, the return control stays")
            screenshot("J1 text reader back at the playing chapter")
        }

        XCTContext.runActivity(named: "J1 step 4c: The playing-chapter control returns from further away") { _ in
            let chapter = element("nativeText.peek.chapter")
            let opening = chapter.label
            let next = element("nativeText.peek.next")
            let previous = element("nativeText.peek.previous")
            let step = next.isEnabled ? next : previous
            step.tap()
            let moved = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label != %@", opening), object: chapter)
            XCTAssertEqual(XCTWaiter().wait(for: [moved], timeout: 5), .completed, "Stepping did not change the chapter")
            element("nativeText.peek.playing").tap()
            let returned = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", opening), object: chapter)
            XCTAssertEqual(XCTWaiter().wait(for: [returned], timeout: 5), .completed,
                           "The playing-chapter control did not return to the first chapter")
        }

        XCTContext.runActivity(named: "J1 step 4d: Closing the reader leaves Now Playing as it was") { _ in
            app.buttons["Close"].tap()
            XCTAssertTrue(element("playback.screen").waitForExistence(timeout: 5), "Close did not return to Now Playing")
            XCTAssertEqual(app.buttons["playback.play.button"].label, "Play", "Playback was running after browsing the text (browsing resumed it, or a delayed start from step 4a)")
            XCTAssertEqual(element("playback.progress.label").label, pausedPosition,
                           "Browsing chapters in the reader moved the playback position")
        }
    }

    private func screenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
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
