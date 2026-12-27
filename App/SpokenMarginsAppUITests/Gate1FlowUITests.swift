import XCTest
import UIKit

final class Gate1FlowUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["--ui-testing",
            "-libraryContentTypeFilter", "all", "-libraryListeningStateFilter", "unfinished",
            "-libraryOfflineStateFilter", "all", "-librarySort", "recently_added",
            "-libraryUnfinishedDefaultApplied", "YES"]
        app.launchEnvironment["SPOKEN_MARGINS_UI_TESTING"] = "1"
        launchAllowingOneStall()
    }

    /// #3479 (and #2806), widened by #3097: a launch on a fresh simulator sometimes stalls for 130 to 200 seconds and
    /// fails with "Timed out while launching application via Xcode", "Simulator device failed to launch ... No such
    /// process" or "does not have a process ID". #3479 saw it on the first launch of a run. The first-attempt failure
    /// of the AX5 editor journey on 8356f56 (hosted run 42017300552) was the same stall on the relaunch inside the
    /// test: setUp launched in 19 s, `terminate()` and `launch()` with the AX5 size then hung for 130 s and failed with
    /// "does not have a process ID" at line 656, and xcodebuild's retry passed. The launch is the flake, not the code
    /// under test, so each test may have one launch, setUp's or an in-test relaunch, fail in those three ways; that
    /// launch is then tried again as a real launch. Any other failure, a second stalled launch in the same test, and a
    /// failure of the retried launch still fail the test. Use this for every launch in this class.
    private var stalledLaunchStillAllowed = true

    private func launchAllowingOneStall() {
        guard stalledLaunchStillAllowed else { return app.launch() }
        let options = XCTExpectedFailure.Options()
        options.isStrict = false
        var stalled = false
        options.issueMatcher = { issue in
            let isStall = ["Timed out while launching", "Failed to launch", "Failed to get launch progress", "does not have a process ID"]
                .contains { issue.compactDescription.contains($0) }
            if isStall { stalled = true }
            return isStall
        }
        let keepGoing = continueAfterFailure
        continueAfterFailure = true
        XCTExpectFailure("A launch can stall on a hosted simulator (#3479, #3097)", options: options) {
            app.launch()
        }
        continueAfterFailure = keepGoing
        // The allowance is spent when a stall was seen, whatever state the app ended in.
        if stalled { stalledLaunchStillAllowed = false }
        if stalled || app.state != .runningForeground { app.launch() }
    }

    func testListeningEditionPreviewShowsSuppliedScenesBeforeImport() throws {
        // Import Listening Edition sits on the Notes & Files page since the Settings redesign (#5609, #5721).
        openSettingsPage("notesAndFiles")
        scrollToButton(containingLabel: "Import Listening Edition").tap()
        let editor = app.textViews["Listening edition JSON"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.tap()
        editor.typeText(#"{"schemaVersion":"spoken-margins.listening-edition.v1","title":"Portable test article","text":"A short source.","generator":"Fixture author","overview":"An overview","scenes":[{"title":"A scene","description":"Orientation text","summary":"Summary text","startBlock":1,"endBlock":1}]}"#)
        scrollToButton(containingLabel: "Preview").tap()
        let keyboardDismissed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: app.keyboards.firstMatch)
        XCTAssertEqual(XCTWaiter().wait(for: [keyboardDismissed], timeout: 3), .completed, "Preview left the keyboard up")
        XCTAssertTrue(app.staticTexts["Portable test article"].waitForExistence(timeout: 5))
        // The Import button is pinned to the bottom of the screen, so it is hittable without scrolling (#1472).
        let importButton = app.buttons["listeningEdition.import"]
        XCTAssertTrue(importButton.isHittable)
        XCTAssertEqual(importButton.label, "Import 1 edition")
        captureScreen(named: "listening-edition-preview")
    }

    /// #2063: a failed import answers next to the Import button, with no scrolling.
    func testListeningEditionImportErrorShowsBesideTheImportButton() throws {
        // Import Listening Edition sits on the Notes & Files page since the Settings redesign (#5609, #5721).
        openSettingsPage("notesAndFiles")
        scrollToButton(containingLabel: "Import Listening Edition").tap()
        let editor = app.textViews["Listening edition JSON"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.tap()
        editor.typeText("not json at all")
        let importButton = app.buttons["listeningEdition.import"]
        XCTAssertTrue(importButton.waitForExistence(timeout: 5))
        importButton.tap()
        let result = element("listeningEdition.result")
        XCTAssertTrue(result.waitForExistence(timeout: 5), "The import's answer must show without scrolling")
        XCTAssertTrue(result.isHittable)
        XCTAssertLessThanOrEqual(result.frame.maxY, importButton.frame.minY + 1, "The answer sits just above the Import button")
        captureScreen(named: "listening-edition-import-error")
    }

    func testLongTimelineResponseKeepsActionAboveEditorAndStartsPlayback() throws {
        app.buttons["queue.start.item-pill"].tap()
        XCTAssertTrue(element("playback.screen").waitForExistence(timeout: 8))
        pausePlaybackIfNeeded()
        openTimelineExperience()
        let editor = scrollToElement("timeline.reflection.editor")
        editor.tap()
        app.typeText(String(repeating: "This is a substantial response with a useful argument. ", count: 25))
        app.buttons["timeline.keyboard.done"].tap()
        // The dock comes back once the keyboard has left, and the Reflect box scrolls above it (#4043).
        XCTAssertTrue(app.buttons["playback.timeline.button"].waitForExistence(timeout: 4), "The playback dock did not come back")
        let action = scrollToElement("timeline.reflection.import.button")
        XCTAssertTrue(action.isHittable)
        XCTAssertLessThan(editor.frame.height, 320, "Response length must not expand the editor")
        XCTAssertLessThanOrEqual(action.frame.maxY, editor.frame.minY)
        captureScreen(named: "long-response-action-and-editor")
        action.tap()
        XCTAssertTrue(element("playback.screen").waitForExistence(timeout: 8))
        if let stalled = app.waitForPlaybackStart(timeout: 15) { XCTFail("The response never played: \(stalled)") }
    }

    func testPlaybackScrubberAcceptsPhysicalDrag() throws {
        app.terminate()
        app.launchEnvironment["SPOKEN_MARGINS_UI_TEST_SOURCE_TEXT"] = String(repeating: "A long source passage lets us seek forward and backward while playback continues. ", count: 115)
        app.launchEnvironment["SPOKEN_MARGINS_UI_TEST_SUPERTONIC"] = "1"
        launchAllowingOneStall()
        openSettingsPage("developer")
        scrollToButton(containingLabel: "Developer tools").tap()
        let record = scrollToElement("settings.developer.recordDiagnostics")
        record.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        XCTAssertEqual(record.value as? String, "1", "Diagnostic recording must be enabled")
        tapRoot("Library")
        let start = app.buttons["queue.start.item-ui-text-regression"]
        XCTAssertTrue(start.waitForExistence(timeout: 8))
        start.tap()
        let slider = app.sliders["playback.scrubber"]
        XCTAssertTrue(slider.waitForExistence(timeout: 8), app.debugDescription)
        if let stalled = app.waitForPlaybackStart(timeout: 60) {
            XCTFail("The article never played: \(stalled)")
            return
        }
        func percent() -> Double {
            Double((slider.value as? String ?? "").components(separatedBy: " ").first ?? "") ?? -1
        }
        func positionCoordinate(_ fraction: Double) -> XCUICoordinate {
            let inset = slider.frame.height / 2
            let x = inset + (slider.frame.width - 2 * inset) * fraction
            return slider.coordinate(withNormalizedOffset: CGVector(dx: x / slider.frame.width, dy: 0.5))
        }
        for target in [0.70, 0.22, 0.85] {
            let from = positionCoordinate(percent() / 100)
            let to = positionCoordinate(target)
            from.press(forDuration: 0.2, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.2)
            let expected = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                abs(percent() - target * 100) < 5
            }, object: nil)
            XCTAssertEqual(XCTWaiter().wait(for: [expected], timeout: 5), .completed,
                           "Actual drag to \(target) ended at \(String(describing: slider.value))")
            let landed = percent()
            let advances = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                percent() >= landed + 1 && percent() < landed + 8
            }, object: nil)
            XCTAssertEqual(XCTWaiter().wait(for: [advances], timeout: 25), .completed,
                           "Position stopped following playback after release at \(landed)%")
            captureScreen(named: "scrub-\(target)")
        }
        pausePlaybackIfNeeded()
        positionCoordinate(percent() / 100)
            .press(forDuration: 0.05, thenDragTo: positionCoordinate(0.4), withVelocity: .fast, thenHoldForDuration: 0)
        XCTAssertLessThan(abs(percent() - 40), 5, "Quick paused drag lost its destination")
        XCTAssertEqual(app.buttons["playback.play.button"].label, "Play", "Paused seek unexpectedly started playback")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.45))
            .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.45)))
        XCTAssertTrue(element("library.screen").waitForExistence(timeout: 5), "Edge back stopped working")
    }

    func testSeededGate1FlowHasPlaybackMiniPlayerExportAndSettings() throws {
        // Filler articles below the fixture make the Library longer than the screen, so its last row reaches the
        // mini-player unless the list keeps clear of it. With the one fixture row the check could not fail (#4314).
        let fillerCount = 16
        app.terminate()
        app.launchEnvironment["SPOKEN_MARGINS_UI_TEST_LIBRARY_FILLER"] = String(fillerCount)
        launchAllowingOneStall()
        XCTAssertTrue(element("home.screen").waitForExistence(timeout: 8))
        XCTAssertTrue(element("library.screen").exists)

        let seededStart = app.buttons["queue.start.item-pill"]
        XCTAssertTrue(seededStart.waitForExistence(timeout: 4), app.debugDescription)
        seededStart.tap()

        XCTAssertTrue(element("playback.screen").waitForExistence(timeout: 8))
        XCTAssertTrue(scrollToElement("playback.timeline.button").exists)
        openTimelineExperience()
        XCTAssertTrue(element("timeline.rail").exists)
        // A chapter or the Beginning, found by identifier: the compact Beginning row no longer says "Chapter" (#4778).
        XCTAssertTrue(scrollToChapterOrBeginningRow().exists)
        // The seeded turn sits inside a chapter that the Timeline folds away from the playhead (#3895), so open it
        // the way a listener would before looking for the row (#5007). Its row names the reply "AI Response N" (#5624).
        XCTAssertTrue(openFoldedChapters(untilButtonContaining: "AI Response").exists)
        returnToNowPlayingFromTimelineIfNeeded()
        XCTAssertTrue(element("playback.screen").waitForExistence(timeout: 8))

        // The seeded article is one paragraph, so Next moves a sentence (the default since #5535), or to the end,
        // which finishes the article for good; Back then lands on a sentence. At every cut it reached the end (#3929).
        app.buttons["playback.forward.button"].tap()
        app.buttons["playback.back.button"].tap()

        // Paused first: the ⋯ drops Export once the end line shows it, so a short article that finishes while the
        // menu is open would take Export out from under the tap (audit on cd55e5b, #5884).
        pausePlaybackIfNeeded()
        openPlaybackExport()
        XCTAssertTrue(element("export.screen").waitForExistence(timeout: 4))
        XCTAssertTrue(element("export.preview").waitForExistence(timeout: 4))

        // Opened from the player, Export's Back returns to the player (#5601); Library then shows the mini-player.
        app.buttons["export.home.button"].tap()
        XCTAssertTrue(element("playback.screen").waitForExistence(timeout: 4))
        app.buttons["playback.exit.button"].tap()
        XCTAssertTrue(element("home.screen").waitForExistence(timeout: 4))
        XCTAssertTrue(element("miniPlayer.bar").waitForExistence(timeout: 4))
        XCTAssertTrue(element("miniPlayer.close.button").exists)
        XCTAssertTrue(element("miniPlayer.interject.button").exists)
        XCTAssertTrue(element("miniPlayer.playPause.button").exists)
        // The fillers sort below the fixture article, oldest last. Scroll until the last one is in the list, then once
        // more so the list rests at its end.
        let lastRow = app.buttons["library.row.item-ui-filler-\(fillerCount)"]
        for _ in 0..<10 where !lastRow.exists { app.swipeUp() }
        XCTAssertTrue(lastRow.exists, "The Library's last row never appeared: \(app.debugDescription)")
        app.swipeUp()
        // Let the end-of-list bounce settle before reading the frame; a row under the bar may never be hittable.
        _ = waitUntil(lastRow, "hittable == true", timeout: 3)
        XCTAssertLessThanOrEqual(lastRow.frame.maxY, element("miniPlayer.bar").frame.minY,
                                 "The Library's last row must scroll clear of the mini-player")
        openLibrarySettings()

        XCTAssertTrue(element("settings.screen").waitForExistence(timeout: 4))
        // The About & Legal fold is the About page since #5609.
        openSettingsPage("about")
        XCTAssertTrue(scrollToElement("settings.ai.processing").exists)
        XCTAssertTrue(scrollToElement("settings.ai.releaseBoundary").exists)
        XCTAssertFalse(element("provider.name").exists)
        XCTAssertFalse(element("provider.apiKey.field").exists)
    }

    /// #1938: at AX5 the Margins item heading keeps its width, with Share and Share as Markdown on a row below,
    /// and the scope row's count sits under the scope menu.
    func testMarginsHeadingAndScopeRowStackAtAccessibilitySizes() throws {
        app.terminate()
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", UIContentSizeCategory.accessibilityExtraExtraExtraLarge.rawValue]
        launchAllowingOneStall()
        scrollToElement("queue.start.item-pill").tap()
        XCTAssertTrue(element("playback.screen").waitForExistence(timeout: 8))
        pausePlaybackIfNeeded()
        scrollToElement("playback.write.button").tap()
        let editor = app.textViews["writtenMargin.text"]
        XCTAssertTrue(editor.waitForExistence(timeout: 4))
        editor.tap()
        editor.typeText("A thought to find again.")
        element("writtenMargin.save.button").tap()
        XCTAssertTrue(element("playback.screen").waitForExistence(timeout: 5))
        openRootMarginsFromPlayback()
        let open = element("margins.openItem.item-pill")
        let share = element("margins.shareItem.item-pill")
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        XCTAssertTrue(share.exists)
        let window = app.windows.firstMatch.frame
        XCTAssertGreaterThanOrEqual(share.frame.minY, open.frame.maxY - 1, "Share still sits beside the item title")
        XCTAssertGreaterThanOrEqual(share.frame.height + 0.001, 44)
        XCTAssertLessThanOrEqual(share.frame.maxX, window.maxX + 1)
        XCTAssertGreaterThan(open.frame.width, window.width * 0.6, "The item title is squeezed beside the buttons")
        captureScreen(named: "margins-heading-accessibility")
    }

    /// #1935: at AX5 the banner gives its message the full width and puts Undo on its own row, 44 pt tall.
    func testFeedbackBannerPutsItsButtonsOnTheirOwnRowAtAccessibilitySizes() throws {
        app.terminate()
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", UIContentSizeCategory.accessibilityExtraExtraExtraLarge.rawValue]
        launchAllowingOneStall()
        // At AX5 the first screen holds few rows and the seeded row can sit below the fold, where the lazy list hasn't
        // built it yet, so wait for the Library, not the row, then scroll to it (#2717, #3932). A UI-test launch no
        // longer fetches the guided tour, whose row used to sit on top (#4071), but the scroll stays as the guard.
        XCTAssertTrue(element("library.screen").waitForExistence(timeout: 8))
        let row = scrollToButtonIdentified("library.row.item-pill")
        row.press(forDuration: 0.8)
        app.buttons["Mark Complete"].tap()
        let undo = element("completion.undo.button")
        XCTAssertTrue(undo.waitForExistence(timeout: 4))
        let banner = element("app.feedback.banner")
        XCTAssertTrue(banner.exists)
        let window = app.windows.firstMatch.frame
        XCTAssertGreaterThanOrEqual(undo.frame.minY, banner.frame.maxY - 1, "Undo still sits beside the message")
        XCTAssertGreaterThanOrEqual(undo.frame.height + 0.001, 44, "Undo is under 44 pt")
        XCTAssertLessThanOrEqual(undo.frame.maxX, window.maxX + 1, "Undo runs off the right edge")
        XCTAssertGreaterThan(banner.frame.width, window.width * 0.6, "The message is squeezed beside the buttons")
        captureScreen(named: "feedback-banner-accessibility")
    }

    func testLibraryUnfinishedCompletionUndoAndSearchDiscovery() throws {
        app.terminate()
        launchAllowingOneStall()
        let row = app.buttons["library.row.item-pill"]
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        XCTAssertFalse(element("library.filter.summary").exists, "the everyday view has nothing under the chips (#4698)")
        let search = app.textFields["library.search.field"]
        XCTAssertTrue(search.waitForExistence(timeout: 4))
        let searchTop = search.frame.minY
        row.press(forDuration: 0.8)
        app.buttons["Mark Complete"].tap()
        // #1149: the completion banner is the app's shared one and floats over the list.
        XCTAssertTrue(element("completion.undo.button").waitForExistence(timeout: 4))
        XCTAssertTrue(element("app.feedback.banner").exists)
        XCTAssertEqual(search.frame.minY, searchTop, accuracy: 1, "The banner must not push the Library down")
        XCTAssertFalse(row.exists)
        element("completion.undo.button").tap()
        XCTAssertTrue(row.waitForExistence(timeout: 4))
        XCTAssertEqual(search.frame.minY, searchTop, accuracy: 1, "Undo must not move the Library")
        row.press(forDuration: 0.8)
        app.buttons["Mark Complete"].tap()
        XCTAssertTrue(element("completion.undo.button").waitForExistence(timeout: 4))
        captureScreen(named: "library-completion-banner")
        // The banner dismisses itself (#123); it also covers the top of the list while it shows.
        XCTAssertTrue(element("app.feedback.banner").waitForNonExistence(timeout: 12))
        XCTAssertEqual(search.frame.minY, searchTop, accuracy: 1, "The Library must not move when the banner goes")
        captureScreen(named: "library-completion-notice-expired")
        search.tap()
        search.typeText("pill")
        XCTAssertFalse(row.exists)
        app.buttons["Include in search"].tap()
        XCTAssertTrue(row.waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["Everything"].exists)
        captureScreen(named: "library-completed-search-and-undo")
        app.buttons["Clear search"].tap()
        element("library.filters.reset").tap()
        XCTAssertTrue(element("library.filter.summary").waitForNonExistence(timeout: 4), "back to the everyday view, nothing under the chips")
    }

    func testLibraryCompactRowStaysDense() throws {
        XCTAssertTrue(element("library.screen").waitForExistence(timeout: 8))
        let open = app.buttons["library.row.item-pill"]
        let play = app.buttons["queue.start.item-pill"]
        XCTAssertTrue(open.waitForExistence(timeout: 4), app.debugDescription)
        XCTAssertTrue(play.isHittable)
        XCTAssertLessThanOrEqual(open.frame.height, 60, "The compact Library label stack expanded beyond its content")
        XCTAssertLessThanOrEqual(abs(open.frame.midY - play.frame.midY), 8, "The compact Library row controls are vertically misaligned")
        captureScreen(named: "library-compact-row")
    }

    func testDeveloperListeningMapJSONCanBeAppliedFromSettings() throws {
        XCTAssertTrue(element("home.screen").waitForExistence(timeout: 8))

        let seededItem = app.buttons["library.row.item-pill"]
        XCTAssertTrue(seededItem.waitForExistence(timeout: 4))
        seededItem.tap()
        XCTAssertTrue(element("item.screen").waitForExistence(timeout: 4))
        app.buttons["item.home.button"].tap()
        XCTAssertTrue(element("home.screen").waitForExistence(timeout: 4))
        openSettingsPage("developer")

        let editor = scrollToElement("settings.developer.mapJSON.editor")
        editor.tap()
        editor.typeText(Self.manualListeningMapJSON)

        let apply = scrollToElement("settings.developer.mapJSON.apply")
        apply.tap()
        // The keyboard covers the tab bar; at the cuts of 275ceea and 6b118db it stayed up after Apply, the Library
        // tab had no hit point and the Library never opened (#3924).
        XCTAssertTrue(waitForDisappearance(app.keyboards.firstMatch, timeout: 4), "Apply left the keyboard over the tab bar")

        tapRoot("Library")
        XCTAssertTrue(element("home.screen").waitForExistence(timeout: 4))
        app.buttons["library.row.item-pill"].tap()
        XCTAssertTrue(element("item.screen").waitForExistence(timeout: 4))
        XCTAssertTrue(scrollToElement("chapter.jump.manual-process").exists)
    }

    func testItemScreenShowsListeningActionBeforeAtMostOneMapGenerator() throws {
        XCTAssertTrue(element("home.screen").waitForExistence(timeout: 8))

        let seededItem = app.buttons["library.row.item-pill"]
        XCTAssertTrue(seededItem.waitForExistence(timeout: 4))
        seededItem.tap()
        XCTAssertTrue(element("item.screen").waitForExistence(timeout: 4))

        let listen = app.buttons["item.start.button"]
        XCTAssertTrue(listen.waitForExistence(timeout: 4))
        XCTAssertTrue(listen.isHittable, "Start or Continue Listening should be available before scrolling.")
        // #149: pinned in the lower third, within thumb reach, and still there after scrolling.
        XCTAssertGreaterThan(listen.frame.midY, app.windows.firstMatch.frame.height * 2 / 3)
        captureScreen(named: "item-listen-pinned-top")
        app.scrollViews.firstMatch.swipeUp()
        XCTAssertTrue(listen.isHittable, "The listening button should stay pinned while the page scrolls.")
        XCTAssertGreaterThan(listen.frame.midY, app.windows.firstMatch.frame.height * 2 / 3)
        captureScreen(named: "item-listen-pinned-scrolled")
        XCTAssertLessThanOrEqual(app.buttons.matching(identifier: "item.generateMap.button").count, 1)
        XCTAssertEqual(app.buttons.matching(identifier: "chapters.generateMap.button").count, 0)
    }

    func testPlaybackPullsIntoTimelineAndReflectionControlsClearTheMiniPlayerAndKeyboard() throws {
        XCTAssertTrue(element("home.screen").waitForExistence(timeout: 8))
        let seededStart = app.buttons["queue.start.item-pill"]
        XCTAssertTrue(seededStart.waitForExistence(timeout: 4))
        seededStart.tap()

        XCTAssertTrue(element("playback.screen").waitForExistence(timeout: 8))
        let timelineButton = scrollToElement("playback.timeline.button")
        XCTAssertEqual(timelineButton.label, "Timeline")
        XCTAssertFalse(timelineButton.label.contains("\n"))
        // Mid-item Export is in the ⋯ at the top right, and Share beside it, since #6166; both come into the dock with
        // Mark complete at the end of an item.
        XCTAssertFalse(app.buttons["playback.export.button"].exists, "Export is in the dock only at the end of an item")
        XCTAssertEqual(app.buttons.matching(identifier: "playback.shareMargins.button").count, 1, "One Share on the player")

        let playbackScroll = app.scrollViews.firstMatch
        let playbackControls = element("playback.controls")
        XCTAssertTrue(playbackControls.waitForExistence(timeout: 4))
        // The persistent controls are inside the reported scroll-view frame.
        // Pull the actual content, never the transport or scrubber beneath it.
        for _ in 0..<5 {
            if element("timeline.screen").exists { break }
            let origin = playbackScroll.coordinate(withNormalizedOffset: .zero)
            let visibleBottom = playbackControls.frame.minY - playbackScroll.frame.minY
            XCTAssertGreaterThan(visibleBottom, 160)
            let pullStart = origin.withOffset(CGVector(dx: playbackScroll.frame.width * 0.5, dy: visibleBottom - 20))
            let pullEnd = origin.withOffset(CGVector(dx: playbackScroll.frame.width * 0.5, dy: 140))
            pullStart.press(forDuration: 0.1, thenDragTo: pullEnd)
        }
        XCTAssertTrue(element("timeline.screen").waitForExistence(timeout: 4))

        let editor = scrollToElement("timeline.reflection.editor")
        editor.tap()
        app.typeText("Keyboard dismissal probe.")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 4))
        // The Timeline editor's own keyboard Done shows the Timeline is still up. At every cut `timeline.screen` was not
        // found at this point, though the recording shows the Timeline drawn under the keyboard (#3926).
        let keyboardDone = app.buttons["timeline.keyboard.done"]
        XCTAssertTrue(keyboardDone.waitForExistence(timeout: 2), "Focusing the reflection editor left the Timeline")
        XCTAssertTrue(editor.isHittable, "Focusing the reflection editor blanked or displaced the Timeline content")
        keyboardDone.tap()
        XCTAssertTrue(waitForDisappearance(app.keyboards.firstMatch, timeout: 4))
        // The dock comes back once the keyboard has left, with the Reflect box above it (#4043).
        XCTAssertTrue(app.buttons["playback.timeline.button"].waitForExistence(timeout: 4), "The playback dock did not come back")
        XCTAssertTrue(
            waitUntil(editor, "isHittable == true", timeout: 2),
            "Dismissing the keyboard left the Timeline scrolled into an empty region"
        )

        let importButton = scrollToElement("timeline.reflection.import.button")
        XCTAssertTrue(importButton.isHittable, "The floating Now Playing bar covers the import action")
        captureScreen(named: "timeline-reflection-clearance")

        editor.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 4))
        app.buttons["timeline.nowPlaying.button"].tap()
        XCTAssertTrue(element("playback.screen").waitForExistence(timeout: 4))
        XCTAssertTrue(waitForDisappearance(app.keyboards.firstMatch, timeout: 4))
    }

    func testFailedLocalSummaryShowsPersistentRetryAndRetryCompletes() throws {
        app.terminate()
        app.launchEnvironment["SPOKEN_MARGINS_UI_TEST_SOURCE_TITLE"] = "Summary Retry Probe"
        app.launchEnvironment["SPOKEN_MARGINS_UI_TEST_SOURCE_TEXT"] = String(
            repeating: "A bounded source sentence provides context for the listener note. ",
            count: 20
        )
        app.launchEnvironment["SPOKEN_MARGINS_UI_TEST_SOURCE_URL"] = "https://example.com/summary-retry"
        app.launchEnvironment["SPOKEN_MARGINS_UI_TEST_INTERJECTION"] = "The app should condense one interjection into its substantive claims instead of lightly cleaning up the transcript."
        app.launchEnvironment["SPOKEN_MARGINS_UI_TEST_LOCAL_SUMMARY"] = "fail_once"
        launchAllowingOneStall()

        XCTAssertTrue(element("home.screen").waitForExistence(timeout: 8))
        let start = app.buttons["queue.start.item-ui-text-regression"]
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        start.tap()
        XCTAssertTrue(element("playback.screen").waitForExistence(timeout: 8))

        openTimelineExperience()
        let summarize = scrollToElement("timeline.summary.button")
        XCTAssertTrue(summarize.isEnabled)
        summarize.tap()

        // A failure about the playing listen is the playback screen's one-line tag, not the top banner (#430).
        let failure = element("playback.feedbackTag")
        XCTAssertTrue(failure.waitForExistence(timeout: 8))
        XCTAssertTrue(failure.label.contains("Summary couldn’t finish"))
        XCTAssertTrue(app.buttons["playback.feedbackTag.retry"].isEnabled)
        XCTAssertFalse(element("app.feedback.banner").exists)

        XCTAssertTrue(summarize.waitForExistence(timeout: 4))
        XCTAssertTrue(summarize.label.contains("Retry summary"))
        XCTAssertTrue(summarize.isEnabled)
        summarize.tap()

        XCTAssertTrue(
            scrollToStaticText(containing: "Each interjection should be condensed into its substantive claims instead of receiving a cleaned transcript.")
                .waitForExistence(timeout: 8)
        )
        // The Timeline builds only what is near the screen (#6988), so bring the Reflect card back before asking.
        XCTAssertTrue(scrollToElement("timeline.reflection.import.button").exists)
        XCTAssertFalse(element("timeline.summary.button").exists)
    }

    func testAddSourcePresentsEveryTypedIntakeRoute() throws {
        XCTAssertTrue(element("home.screen").waitForExistence(timeout: 8))
        app.buttons["home.addSource.button"].tap()

        // Every way in is on screen at once, with no scrolling (#3217).
        XCTAssertTrue(element("addSource.sheet").waitForExistence(timeout: 4))
        let screenBottom = app.windows.firstMatch.frame.maxY
        for route in ["findPodcast", "importFromFiles", "quickFolder", "liveSession", "spokenNote"] {
            let tile = element("addSource.route.\(route)")
            XCTAssertTrue(tile.waitForExistence(timeout: 4), "Missing typed intake route \(route)")
            XCTAssertTrue(tile.isHittable, "\(route) needs scrolling to reach")
            XCTAssertLessThanOrEqual(tile.frame.maxY, screenBottom, "\(route) runs past the bottom of the screen")
        }
        // Documents, books, audiobooks and packets share one Files tile; there is no separate document or audiobook one.
        XCTAssertFalse(element("addSource.route.documentOrBook").exists)
        // A link or text comes in by the bar's one field (#5876): no Link or Podcast or Paste Text tile repeats it.
        XCTAssertTrue(element("sourceLink.url.field").isHittable, "The paste-or-type bar's field needs scrolling to reach")
        XCTAssertFalse(element("addSource.route.linkOrPodcast").exists)
        XCTAssertFalse(element("addSource.route.pastedText").exists)
        XCTAssertFalse(element("addSource.route.audiobook").exists)
        element("addSource.route.quickFolder").tap()
        XCTAssertTrue(scrollToElement("quickFolder.choose.button").exists)
    }

    func testAmbiguousPodcastImportImmediatelyReplacesAddSourceWithEpisodePicker() throws {
        app.terminate()
        app.launchEnvironment["SPOKEN_MARGINS_UI_TEST_AMBIGUOUS_SOURCE_LINK"] = "1"
        launchAllowingOneStall()

        XCTAssertTrue(element("home.screen").waitForExistence(timeout: 8))
        app.buttons["home.addSource.button"].tap()
        // The link is typed into the Add sheet's bar (#5876).
        let link = element("sourceLink.url.field")
        XCTAssertTrue(link.waitForExistence(timeout: 4))
        link.tap()
        link.typeText("https://open.spotify.com/episode/ambiguous-ui-test")
        app.buttons["sourceLink.import.button"].tap()

        XCTAssertTrue(
            element("sourceLink.candidateReview.sheet").waitForExistence(timeout: 4),
            "The episode picker did not replace Add Source when the first import required review."
        )
        XCTAssertTrue(app.buttons["sourceLink.candidate.0"].exists)
        XCTAssertTrue(app.buttons["sourceLink.candidate.1"].exists)

        app.buttons["Cancel"].tap()
        XCTAssertTrue(element("sourceLink.url.field").waitForExistence(timeout: 4))
        app.buttons["Close"].tap()
        XCTAssertTrue(element("home.screen").waitForExistence(timeout: 4))

        let seededStart = app.buttons["queue.start.item-pill"]
        XCTAssertTrue(seededStart.waitForExistence(timeout: 4))
        seededStart.tap()
        XCTAssertTrue(element("playback.screen").waitForExistence(timeout: 8))
        app.buttons["playback.exit.button"].tap()

        XCTAssertTrue(element("home.screen").waitForExistence(timeout: 4))
        let miniPlayer = element("miniPlayer.bar")
        XCTAssertTrue(miniPlayer.waitForExistence(timeout: 4))
        XCTAssertEqual(app.keyboards.count, 0, "The source-link field kept keyboard focus after the picker closed.")

        let window = app.windows.firstMatch
        XCTAssertTrue(window.exists)
        let bottomGap = window.frame.maxY - miniPlayer.frame.maxY
        XCTAssertLessThan(
            bottomGap,
            96,
            "The mini-player remained displaced by a stale keyboard safe-area (bottom gap: \(bottomGap))."
        )
    }

    /// #1436: only the words of the row were tappable. A tap beside them, at the row's right edge,
    /// starts it too.
    func testShareDiagnosticsRowTakesATapBesideTheWords() throws {
        XCTAssertTrue(element("home.screen").waitForExistence(timeout: 8))
        openLibrarySettings()
        // Reached with no scroll from the Settings list itself (#4781, #5609): its toolbar button.
        XCTAssertTrue(element("settings.shareDiagnostics.button").waitForExistence(timeout: 4))
        XCTAssertTrue(element("settings.shareDiagnostics.button").isHittable, "Share Diagnostics needs a scroll on the Settings list")
        openSettingsPage("help")
        let share = scrollToElement("settings.help.shareDiagnostics.button")
        XCTAssertGreaterThan(
            share.frame.width, app.windows.firstMatch.frame.width * 0.55,
            "The Share Diagnostics button is only as wide as its words."
        )

        share.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()

        let shareSheet = element("ActivityListView")
        XCTAssertTrue(shareSheet.waitForExistence(timeout: 8), "A tap beside the words did not open the share sheet.")
        dismissTopSystemSheet()
        XCTAssertTrue(waitForDisappearance(shareSheet, timeout: 5))
    }

    func testPrivateExperienceRootsPreserveNowPlayingAndStateConsentBoundaries() throws {
        XCTAssertTrue(element("library.screen").waitForExistence(timeout: 8))
        let seededStart = app.buttons["queue.start.item-pill"]
        XCTAssertTrue(seededStart.waitForExistence(timeout: 4), app.debugDescription)
        seededStart.tap()
        XCTAssertTrue(element("playback.screen").waitForExistence(timeout: 8))
        // Pause before touring the tabs (#5310). Since #5196 the fixture article keeps playing after its start tap, and
        // the simulator's synthesizer reads it to the end within this test's half minute. A finished session hides the
        // mini player by design (NarrationOwnership.miniPlayerVisibility, "session_finished"), so the bar was gone by
        // the second Following visit. A paused session is still Now Playing, which is what the tabs must keep.
        pausePlaybackIfNeeded()
        app.buttons["playback.exit.button"].tap()
        XCTAssertTrue(element("miniPlayer.bar").waitForExistence(timeout: 4))
        assertMiniPlayerClearsRootNavigation()

        tapRoot("Following")
        XCTAssertTrue(element("sources.screen").waitForExistence(timeout: 4))
        // Following opens on its entries; the feed field lives on the Follow sheet (#141, #3205).
        XCTAssertFalse(element("sources.follow.url").exists)
        let notFollowing = app.staticTexts["You’re not following anything yet"]
        XCTAssertTrue(notFollowing.waitForExistence(timeout: 4), "The fixture Library already follows a show")
        // The identifier appears twice on iOS 26.5 (a wrapper and the Button), so a descendants query finds
        // "multiple matches"; ask for the Button (#2717).
        app.buttons["sources.manageFeeds"].firstMatch.tap()
        let feedLink = app.textFields["sources.follow.url"].firstMatch
        XCTAssertTrue(feedLink.waitForExistence(timeout: 4))
        XCTAssertTrue(element("sources.follow.paste").exists)
        XCTAssertTrue(element("sources.browseCatalog").exists)
        // Read Later and Listening Edition imports are in Settings, not on this sheet.
        XCTAssertFalse(app.buttons["Read Later Services"].exists)
        XCTAssertFalse(app.buttons["Import Listening Edition"].exists)
        // Follow acts on a typed link at once and the banner offers Undo (#3205), so the guard is that it follows only
        // a feed it could read: a link it can't read follows nothing, keeps the sheet up and says why there (#4314).
        // Nothing listens on port 9 of the simulator's own host, so the fetch is refused at once, with no DNS to wait on.
        let follow = app.buttons["sources.follow.button"].firstMatch
        XCTAssertTrue(follow.exists)
        XCTAssertFalse(follow.isEnabled, "Follow is enabled with no link typed")
        feedLink.tap()
        feedLink.typeText("https://127.0.0.1:9/not-a-feed.xml")
        XCTAssertTrue(waitUntil(follow, "enabled == true"), "Follow stayed disabled with a link typed")
        follow.tap()
        XCTAssertTrue(element("sources.follow.problem").waitForExistence(timeout: 45),
                      "Follow on a link it can't read said nothing on the sheet")
        XCTAssertTrue(feedLink.exists, "The Follow sheet closed although nothing could be followed")
        XCTAssertFalse(app.buttons["following.follow.undo.button"].exists, "A link Follow can't read was followed")
        app.buttons["sources.follow.cancel"].firstMatch.tap()
        XCTAssertTrue(app.buttons["sources.manageFeeds"].firstMatch.waitForExistence(timeout: 4))
        XCTAssertTrue(notFollowing.waitForExistence(timeout: 4), "A link Follow can't read added a show")
        tapRoot("Settings")
        XCTAssertTrue(element("settings.screen").waitForExistence(timeout: 5))
        captureScreen(named: "following-settings-opened")
        tapRoot("Following")
        XCTAssertTrue(element("sources.screen").waitForExistence(timeout: 4))
        XCTAssertTrue(element("miniPlayer.bar").exists)
        assertMiniPlayerClearsRootNavigation()

        tapRoot("Margins")
        XCTAssertTrue(element("margins.screen").waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["Margins"].exists)
        XCTAssertTrue(element("miniPlayer.bar").exists)
        assertMiniPlayerClearsRootNavigation()

        tapRoot("Library")
        XCTAssertTrue(element("library.screen").waitForExistence(timeout: 4))
        XCTAssertTrue(element("miniPlayer.bar").exists)
        assertMiniPlayerClearsRootNavigation()
    }

    func testRecordingExclusivelyOwnsTheAccessibleExperience() throws {
        app.terminate()
        app.launchEnvironment["SPOKEN_MARGINS_UI_TEST_RECORDING"] = "1"
        // The generated offline podcast, as J3 uses: the simulator's synthesizer reads the seeded article to its end
        // at once, so a Margin on it is a recap Margin on a finished item, which stays paused and hides the mini
        // player (#3928). The episode keeps playing, so Save and Cancel have a source to resume.
        app.launchEnvironment["SPOKEN_MARGINS_UI_TEST_PODCAST"] = "1"
        app.launchEnvironment["SPOKEN_MARGINS_UI_TEST_SOURCE_TITLE"] = "Recording owns the screen: an episode"
        launchAllowingOneStall()

        XCTAssertTrue(element("home.screen").waitForExistence(timeout: 8))
        let seededStart = app.buttons["queue.start.item-ui-podcast"]
        XCTAssertTrue(seededStart.waitForExistence(timeout: 4), app.debugDescription)
        seededStart.tap()
        XCTAssertTrue(element("playback.screen").waitForExistence(timeout: 8))
        let playPause = element("playback.play.button")
        if let stalled = app.waitForPlaybackStart(timeout: 20, requireEnabled: true) {
            XCTFail("The episode never reached the playing state: \(stalled)")
        }
        scrollToElement("playback.interject.button").tap()

        XCTAssertTrue(element("recording.screen").waitForExistence(timeout: 4))
        XCTAssertTrue(element("recording.anchor").exists)
        XCTAssertTrue(element("recording.finish.button").exists)
        XCTAssertTrue(element("recording.cancel.button").exists)
        XCTAssertFalse(element("playback.screen").exists)
        XCTAssertFalse(element("miniPlayer.bar").exists)
        XCTAssertFalse(app.tabBars.firstMatch.exists)
        XCTAssertFalse(app.buttons["Following"].exists)
        XCTAssertFalse(app.buttons["Margins"].exists)

        let finish = element("recording.finish.button")
        XCTAssertGreaterThan(finish.frame.minY, app.frame.midY, "Save & resume sits in the bottom row, where Add a Margin was (#148)")
        XCTAssertLessThan(element("recording.cancel.button").frame.maxX, finish.frame.minX, "Cancel is the small button to the left of Save")
        // Save ignores taps for 0.5 s after the recording screen appears (#148), so wait past that window.
        _ = XCTWaiter.wait(for: [XCTestExpectation(description: "recording save guard window")], timeout: 0.6)
        finish.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).doubleTap()
        XCTAssertTrue(element("playback.screen").waitForExistence(timeout: 8))
        XCTAssertFalse(element("recording.screen").exists, "A second finish tap started another Margin")
        XCTAssertTrue(waitUntil(playPause, "label == %@", "Pause", timeout: 10), "Saving a voice Margin did not resume playback")
        pausePlaybackIfNeeded()
        openRootMarginsFromPlayback()
        XCTAssertTrue(element("margins.screen").waitForExistence(timeout: 4))
        XCTAssertTrue(element("miniPlayer.bar").exists)
        let savedMargin = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "margins.rowDetails.")).firstMatch
        XCTAssertTrue(savedMargin.waitForExistence(timeout: 4))
        savedMargin.tap()
        XCTAssertTrue(element("marginDetail.screen").waitForExistence(timeout: 4), "Tapping the saved Margin row did not open its detail")
        let timelineAction = app.buttons["Open the source"]
        let pinnedMoment = app.buttons["marginDetail.playMoment.button"]
        let detailList = element("marginDetail.screen").collectionViews.firstMatch
        for _ in 0..<5 {
            if timelineAction.isHittable && timelineAction.frame.maxY < pinnedMoment.frame.minY - 12 { break }
            detailList.swipeUp()
        }
        XCTAssertTrue(timelineAction.isHittable)
        XCTAssertLessThan(timelineAction.frame.maxY, pinnedMoment.frame.minY - 12,
                          "The detail action cannot clear its fixed playback control")
        captureScreen(named: "second-edition-margin-detail-timeline-clearance")
        timelineAction.tap()
        XCTAssertTrue(element("item.screen").waitForExistence(timeout: 4), "A Margin must open its owning Item without replacing playback")
        XCTAssertFalse(app.buttons["Open in Timeline"].exists)
        element("miniPlayer.open.button").tap()
        XCTAssertTrue(element("playback.screen").waitForExistence(timeout: 4))
        // Paused above for the Margins screen: play again, so Cancel has a playing source to put back.
        XCTAssertTrue(waitUntil(playPause, "enabled == true AND hittable == true", timeout: 5), "The play button is not ready")
        if playPause.label == "Play" { playPause.tap() }
        XCTAssertTrue(waitUntil(playPause, "label == %@", "Pause", timeout: 10), "The episode did not play again")
        scrollToElement("playback.interject.button").tap()
        XCTAssertTrue(element("recording.screen").waitForExistence(timeout: 4))
        element("recording.cancel.button").tap()
        app.alerts.buttons["Discard recording"].tap()
        XCTAssertTrue(element("playback.screen").waitForExistence(timeout: 8))
        XCTAssertFalse(element("recording.screen").exists)
        XCTAssertTrue(waitUntil(playPause, "label == %@", "Pause", timeout: 10), "Voice capture cancellation did not resume the source")
    }

    /// #1942: at AX5 with the keyboard up, the editor keeps a usable height and sits inside the screen.
    func testWrittenMarginEditorStaysUsableAtAccessibilitySizesWithTheKeyboardUp() throws {
        app.terminate()
        app.launchEnvironment["SPOKEN_MARGINS_UI_TEST_SOURCE_TITLE"] = "A listener's notebook about the art of paying attention, ordinary streets, familiar voices, and everything we might otherwise forget"
        app.launchEnvironment["SPOKEN_MARGINS_UI_TEST_SOURCE_TEXT"] = String(repeating: "Notice the small details along the way. ", count: 80)
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", UIContentSizeCategory.accessibilityExtraExtraExtraLarge.rawValue]
        launchAllowingOneStall()
        startSeededLibraryItem()
        XCTAssertTrue(element("playback.screen").waitForExistence(timeout: 8))
        pausePlaybackIfNeeded()
        scrollToElement("playback.write.button").tap()
        XCTAssertTrue(element("writtenMargin.screen").waitForExistence(timeout: 4))
        let editor = app.textViews["writtenMargin.text"]
        XCTAssertTrue(editor.waitForExistence(timeout: 4))
        editor.tap()
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 4))
        XCTAssertGreaterThanOrEqual(editor.frame.height, 100, "The editor was squeezed")
        XCTAssertLessThanOrEqual(editor.frame.maxY, keyboard.frame.minY + 1, "The editor sits under the keyboard")
        XCTAssertGreaterThanOrEqual(editor.frame.minY, app.windows.firstMatch.frame.minY, "The editor was pushed off the top")
        captureScreen(named: "written-margin-accessibility-keyboard")
    }

    /// #3547: on the Live session setup form, Done closes the keyboard, and Start Session is tappable with the
    /// keyboard still up (no scroll first).
    func testLiveSessionSetupDoneClosesTheKeyboardAndStartIsReachableWithItUp() throws {
        openLiveSessionMeetingSetup()
        let title = element("liveSession.setup.title")
        XCTAssertTrue(title.waitForExistence(timeout: 6))
        title.tap()
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 4))
        let done = app.buttons["liveSession.keyboard.done"]
        XCTAssertTrue(done.waitForExistence(timeout: 4), "No Done on the setup keyboard")
        done.tap()
        XCTAssertTrue(waitForDisappearance(app.keyboards.firstMatch, timeout: 4), "Done left the keyboard up")
        title.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 4))
        let start = app.buttons["liveSession.start"]
        XCTAssertTrue(start.isHittable, "Start Session is behind the keyboard")
        start.tap()
        XCTAssertTrue(app.buttons["liveSession.addMargin.button"].waitForExistence(timeout: 6), "One tap did not start the session")
    }

    /// #3491: the pencil opens the normal writing sheet with the keyboard up, and Save puts a row on the Margins pane.
    func testLiveSessionPencilOpensTheWritingSheetAndSaveAddsARow() throws {
        startLiveSession()
        app.buttons["liveSession.write.button"].tap()
        let editor = app.textViews["writtenMargin.text"]
        XCTAssertTrue(editor.waitForExistence(timeout: 6), "The pencil did not open the writing sheet")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 4), "The writing sheet opened with the keyboard down")
        editor.tap()
        editor.typeText("Johnny moved on to the budget.")
        // The nav-bar Save stays on screen while typing. The keyboard-bar Save (writtenMargin.save.keyboard.button)
        // never appears in the simulator's tree with the predictive bar up: it was absent at all 6 cuts (#4225).
        let save = app.buttons["writtenMargin.save.button"]
        XCTAssertTrue(save.waitForExistence(timeout: 4) && save.isHittable, "Save is not reachable with the keyboard up")
        save.tap()
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'liveSession.margin.row.'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 6), "Save did not add a Margin row")
        XCTAssertTrue(waitForDisappearance(element("writtenMargin.screen"), timeout: 4), "Save left the writing sheet up")
    }

    /// #3491: End is in the dock, so it is hittable without scrolling however many Margins the session has.
    func testLiveSessionEndIsHittableWithoutScrollingAfterManyMargins() throws {
        startLiveSession()
        for index in 0..<8 {
            app.buttons["liveSession.write.button"].tap()
            let editor = app.textViews["writtenMargin.text"]
            XCTAssertTrue(editor.waitForExistence(timeout: 6))
            editor.tap()
            editor.typeText("Margin number \(index) with enough words to fill about two lines of the row on a phone.")
            app.buttons["writtenMargin.save.button"].tap()
            XCTAssertTrue(waitForDisappearance(element("writtenMargin.screen"), timeout: 4))
            // A Cancel or a save that drops the Margin also closes the sheet; only the session's count shows it kept
            // this one (#4314). The rows sit in a lazy stack, so counting them would miss ones scrolled away.
            XCTAssertTrue(waitUntil(element("liveSession.margins.count"), "label == %@", "Margins: \(index + 1)"),
                          "Save did not keep Margin \(index + 1): \(element("liveSession.margins.count").label)")
        }
        let end = app.buttons["liveSession.endSession"]
        XCTAssertTrue(end.waitForExistence(timeout: 4))
        XCTAssertTrue(end.isHittable, "End is not reachable without scrolling")
        let window = app.windows.firstMatch.frame
        XCTAssertLessThanOrEqual(end.frame.maxY, window.maxY, "End is below the screen")
    }

    /// #2831: the End sheet stays up until its own End or Cancel closes it; nothing on the screen redraws it away. The
    /// redraw that closed it was the session clock, which now ticks every 0.5 s (LiveSessionDock's TimelineView). #4313:
    /// the test reads that clock before End and after Cancel, so it shows the clock ran 8 s (about 16 redraws) under the
    /// sheet, not merely that some time went by.
    func testLiveSessionEndSheetStaysUpWhileTheSessionClockTicks() throws {
        startLiveSession()
        let clock = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] 'session time '")).firstMatch
        XCTAssertTrue(clock.waitForExistence(timeout: 6), "The session clock is missing")
        let before = try XCTUnwrap(sessionSeconds(clock.label), "The session clock is unreadable: \(clock.label)")
        app.buttons["liveSession.endSession"].tap()
        let confirm = app.buttons["liveSession.confirmEnd"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 6), "End did not open its sheet")
        let closed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: confirm)
        // fixed-sleep ok: the claim is "stays up across 8 s of clock redraws"; the sheet hides the clock from the
        // accessibility tree, so the clock read after Cancel is what shows those redraws happened. Returns early if it closes.
        _ = XCTWaiter().wait(for: [closed], timeout: 8)
        XCTAssertTrue(confirm.exists && app.buttons["liveSession.cancelEnd"].exists, "The End sheet closed by itself")
        app.buttons["liveSession.cancelEnd"].tap()
        XCTAssertTrue(clock.waitForExistence(timeout: 6), "The session clock is missing after Cancel")
        let after = try XCTUnwrap(sessionSeconds(clock.label), "The session clock is unreadable: \(clock.label)")
        // 7, not 8: the label can trail the clock by one 0.5 s tick on each read.
        XCTAssertGreaterThanOrEqual(after, before + 7, "The session clock did not run while the End sheet was up")
    }

    /// "m:ss" or "h:mm:ss" at the end of a label such as "Session time 0:12" or "Meeting 47:30, session time 0:12".
    private func sessionSeconds(_ label: String) -> Int? {
        guard let clock = label.split(separator: " ").last else { return nil }
        let parts = clock.split(separator: ":").map { Int($0) }
        guard parts.count == 2 || parts.count == 3, !parts.contains(nil) else { return nil }
        return parts.compactMap { $0 }.reduce(0) { $0 * 60 + $1 }
    }

    /// Add Source's Live session opens on the start screen's kind tiles (#1989); Meeting, the kind the old one-page setup
    /// started on, opens the setup form in a sheet with Start Session pinned at its foot.
    private func openLiveSessionMeetingSetup() {
        app.buttons["home.addSource.button"].tap()
        scrollToElement("addSource.route.liveSession").tap()
        let meeting = app.buttons["liveSession.kind.meeting"]
        XCTAssertTrue(meeting.waitForExistence(timeout: 6), "The Live session start screen has no Meeting tile")
        meeting.tap()
    }

    private func startLiveSession() {
        openLiveSessionMeetingSetup()
        let start = app.buttons["liveSession.start"]
        XCTAssertTrue(start.waitForExistence(timeout: 6))
        start.tap()
        XCTAssertTrue(app.buttons["liveSession.addMargin.button"].waitForExistence(timeout: 6), "The session did not start")
    }

    func testWrittenMarginSaveSearchStarAndDiscardPreserveTheSource() throws {
        app.terminate()
        app.launchEnvironment["SPOKEN_MARGINS_UI_TEST_SOURCE_TITLE"] = "A walk with room to think"
        app.launchEnvironment["SPOKEN_MARGINS_UI_TEST_SOURCE_TEXT"] = String(repeating: "Notice the small details along the way. ", count: 80)
        launchAllowingOneStall()
        startSeededLibraryItem()
        XCTAssertTrue(element("playback.screen").waitForExistence(timeout: 8))
        pausePlaybackIfNeeded()
        element("playback.write.button").tap()
        XCTAssertTrue(element("writtenMargin.screen").waitForExistence(timeout: 4))
        XCTAssertFalse(element("miniPlayer.bar").exists)
        XCTAssertFalse(app.tabBars.firstMatch.exists)
        XCTAssertFalse(element("writtenMargin.save.button").isEnabled)
        let editor = app.textViews["writtenMargin.text"]
        XCTAssertTrue(editor.waitForExistence(timeout: 4))
        editor.tap()
        editor.typeText("Remember the amber doorway.")
        // #1184: a button under the keyboard can still report isHittable, so compare frames.
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 4))
        let save = element("writtenMargin.save.button")
        XCTAssertTrue(save.isHittable, "The keyboard hides Save")
        XCTAssertLessThanOrEqual(save.frame.maxY, keyboard.frame.minY, "Save sits under the keyboard")
        captureScreen(named: "second-edition-written-capture-keyboard")
        element("writtenMargin.save.button").tap()
        XCTAssertTrue(element("playback.screen").waitForExistence(timeout: 5))
        XCTAssertEqual(element("playback.play.button").label, "Play", "Saving a pre-paused note started playback")
        openRootMarginsFromPlayback()
        let search = app.textFields["margins.search.field"]
        XCTAssertTrue(search.waitForExistence(timeout: 4))
        search.tap()
        search.typeText("amber doorway")
        let note = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "margins.rowDetails.")).firstMatch
        XCTAssertTrue(note.waitForExistence(timeout: 4))
        note.tap()
        XCTAssertTrue(element("marginDetail.screen").waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["Remember the amber doorway."].exists)
        XCTAssertFalse(app.buttons["Hear my recording"].exists)
        let more = app.buttons["marginDetail.more.button"]
        XCTAssertTrue(more.waitForExistence(timeout: 3))
        more.tap()
        let copy = app.buttons["marginDetail.copyWithContext.button"]
        XCTAssertTrue(copy.waitForExistence(timeout: 3))
        captureScreen(named: "margin-detail-before-quick-tap")
        // Exercise a short touch; video evidence checks the transient button
        // highlight separately from the completion banner assertion below.
        copy.press(forDuration: 0.05)
        // A confirmation goes after 3 s (FeedbackBannerPolicy). The screenshot used to come first and took about 2 s on
        // the hosted Mac, so the banner was found and then gone by the next query, or gone before the wait (#6694).
        // Look for the banner and its words in one query, before anything else, and take the screenshot after.
        let confirmation = app.descendants(matching: .any)
            .matching(identifier: "app.feedback.banner")
            .matching(NSPredicate(format: "label CONTAINS %@", "Copied Margin with its context."))
            .firstMatch
        XCTAssertTrue(confirmation.waitForExistence(timeout: 3), "Copy confirmation must be visible inside the Margin sheet")
        captureScreen(named: "margin-detail-after-quick-tap")
        app.buttons["marginDetail.star.button"].tap()
        XCTAssertEqual(app.buttons["marginDetail.star.button"].label, "Unstar Margin")
        captureScreen(named: "second-edition-written-margin-detail")
        element("marginDetail.playMoment.button").tap()
        guard element("playback.screen").waitForExistence(timeout: 5) else {
            return XCTFail("Go to this moment did not open playback. \(recentFailureDiagnostic())")
        }
        XCTAssertTrue(app.buttons["playback.itemTitle.button"].label.contains("A walk with room to think"))
        pausePlaybackIfNeeded()
        element("playback.write.button").tap()
        XCTAssertTrue(element("writtenMargin.screen").waitForExistence(timeout: 4))
        app.textViews["writtenMargin.text"].tap()
        app.textViews["writtenMargin.text"].typeText("Discard this thought")
        app.buttons["writtenMargin.cancel.button"].tap()
        app.alerts.buttons["Keep writing"].tap()
        XCTAssertTrue(element("writtenMargin.screen").exists)
        app.buttons["writtenMargin.cancel.button"].tap()
        app.alerts.buttons["Discard Margin"].tap()
        XCTAssertTrue(element("playback.screen").waitForExistence(timeout: 5))
        XCTAssertEqual(element("playback.play.button").label, "Play")
    }

    func testPlaybackPrimaryActionsRemainVisibleWithLongTitleAndAccessibilityText() throws {
        app.terminate()
        let longTitle = "A listener's notebook about the art of paying attention, ordinary streets, familiar voices, and everything we might otherwise forget on a long walk home"
        // Ensure ordinary scrolling is possible even in the wider iPad viewport.
        // Bottom overscroll has its own navigation test.
        app.launchEnvironment["SPOKEN_MARGINS_UI_TEST_SOURCE_TITLE"] = Array(repeating: longTitle, count: 3).joined(separator: ". ")
        app.launchEnvironment["SPOKEN_MARGINS_UI_TEST_SOURCE_TEXT"] = String(repeating: "A paragraph worth listening to. ", count: 80)
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", UIContentSizeCategory.accessibilityExtraExtraExtraLarge.rawValue]
        launchAllowingOneStall()
        startSeededLibraryItem()
        XCTAssertTrue(element("playback.screen").waitForExistence(timeout: 8))
        captureScreen(named: "second-edition-native-accessibility-size")
        XCTAssertFalse(element("playback.sleepTimer.button").exists, "Maximum native Dynamic Type did not activate the accessible control layout")
        let viewport = app.windows.firstMatch.frame
        for id in ["playback.play.button", "playback.interject.button", "playback.exit.button"] {
            // The Library is a top-bar item: its Group and its Button share the identifier in one frame, and the Group
            // isn't hittable, so the Button is asked for by type (#6334).
            let control = id == "playback.exit.button" ? app.buttons[id].firstMatch : element(id)
            XCTAssertTrue(control.waitForExistence(timeout: 4), id)
            XCTAssertTrue(control.isHittable, "\(id) requires scrolling past content")
            XCTAssertTrue(viewport.contains(control.frame), "\(id) is clipped outside the viewport")
        }
        captureScreen(named: "second-edition-long-title-accessibility-controls")
        let scroll = app.scrollViews.firstMatch
        let controls = element("playback.controls")
        let titleBeforeScroll = element("playback.title").frame.minY
        let origin = scroll.coordinate(withNormalizedOffset: .zero)
        let startY = controls.frame.minY - scroll.frame.minY - 20
        origin.withOffset(CGVector(dx: scroll.frame.width * 0.5, dy: startY))
            .press(forDuration: 0.05, thenDragTo: origin.withOffset(CGVector(dx: scroll.frame.width * 0.5, dy: startY - 120)))
        XCTAssertLessThan(element("playback.title").frame.minY, titleBeforeScroll - 20,
                          "The content did not scroll independently of the fixed controls")
        XCTAssertTrue(element("playback.interject.button").isHittable, "Scrolling content moved capture away")
        XCTAssertTrue(element("playback.play.button").isHittable, "Scrolling content moved playback away")
    }

    /// #2056: at AX5 a Library row's title has the full width, with the play button on a line below it.
    func testLibraryRowTitleGetsFullWidthAtAccessibilitySizes() throws {
        app.terminate()
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", UIContentSizeCategory.accessibilityExtraExtraExtraLarge.rawValue]
        launchAllowingOneStall()
        let play = scrollToElement("queue.start.item-pill")
        XCTAssertTrue(play.isHittable)
        let open = element("library.row.item-pill")
        let viewport = app.windows.firstMatch.frame
        XCTAssertGreaterThan(open.frame.width, viewport.width * 0.8, "The row's title is squeezed beside the icon and the play button")
        XCTAssertGreaterThanOrEqual(play.frame.minY, open.frame.maxY - 1, "The play button sits below the title")
        XCTAssertGreaterThanOrEqual(play.frame.height + 0.001, 44)
        captureScreen(named: "library-row-accessibility-size")
    }

    /// The podcast seed's downloaded episode is reproducible and unprotected until it plays, so Clear is enabled and its
    /// alert must say what stays. The fixture seed had nothing to clear, so the alert went unchecked (#4314).
    func testOfflineStorageExplainsProtectionBeforeSafeClear() throws {
        app.terminate()
        app.launchEnvironment["SPOKEN_MARGINS_UI_TEST_PODCAST"] = "1"
        launchAllowingOneStall()
        XCTAssertTrue(element("home.screen").waitForExistence(timeout: 8))
        openLibrarySettings()
        XCTAssertTrue(element("settings.screen").waitForExistence(timeout: 4))
        openSettingsPage("storage")

        scrollToElement("settings.offlineStorage.button").tap()

        XCTAssertTrue(element("offlineStorage.screen").waitForExistence(timeout: 4))
        XCTAssertTrue(scrollToElement("offlineStorage.protected.row").exists)
        XCTAssertTrue(scrollToElement("offlineStorage.reproducible.row").exists)
        XCTAssertTrue(scrollToElement("offlineStorage.clearable.row").exists)
        let clear = scrollToElement("offlineStorage.clear.button")
        // The storage ledger adopts the episode on its startup scan, which may finish after the screen opens.
        XCTAssertTrue(waitUntil(clear, "enabled == true", timeout: 10), "Clear is disabled: the seeded episode is not clearable audio")
        clear.tap()
        let confirmation = app.alerts["Clear reproducible audio?"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 3))
        for promise in ["can be recreated later", "recordings, Margins, and protected active playback will remain"] {
            XCTAssertTrue(
                confirmation.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", promise)).firstMatch.exists,
                "The Clear alert does not say \"\(promise)\""
            )
        }
        confirmation.buttons["Cancel"].tap()
        XCTAssertTrue(waitForDisappearance(confirmation, timeout: 3))
    }

    func testBatchExportOffersPersistentJumpToDestination() throws {
        XCTAssertTrue(element("library.screen").waitForExistence(timeout: 8))
        app.buttons["queue.start.item-pill"].tap()
        XCTAssertTrue(element("playback.screen").waitForExistence(timeout: 8))
        // The start makes the session to export; pause it there. Left playing, the seeded article ran out while the
        // Export menu was open at d7c160a, the mini player went, and the "One file per session" tap opened nothing
        // in both tries (#5884).
        pausePlaybackIfNeeded()
        // The Export menu shows once a Margin of the listener's own exists (#5873); the fixture holds none.
        saveWrittenMarginOnPlayback("A Margin to export.")
        app.buttons["playback.exit.button"].tap()
        XCTAssertTrue(element("library.screen").waitForExistence(timeout: 4))

        tapRoot("Margins")
        XCTAssertTrue(element("margins.scope.picker").waitForExistence(timeout: 4))
        captureScreen(named: "margins-scoped-workspace")
        // One Export menu on the Margins toolbar (#3211); its second row opens the one-file-per-session screen.
        let exportMenu = app.buttons["margins.exportMenu.button"]
        XCTAssertTrue(exportMenu.waitForExistence(timeout: 2))
        exportMenu.tap()
        XCTAssertTrue(app.buttons["margins.exportAll.button"].waitForExistence(timeout: 2), "All Margins, one file is the menu's first row")
        let exportSessions = app.buttons["margins.export.button"]
        XCTAssertTrue(exportSessions.waitForExistence(timeout: 2))
        exportSessions.tap()
        XCTAssertTrue(element("batchExport.screen").waitForExistence(timeout: 4))

        let jump = app.buttons["batchExport.jumpToDestination.button"]
        XCTAssertFalse(jump.isEnabled)
        let filter = app.segmentedControls["batchExport.filter.picker"]
        XCTAssertTrue(filter.waitForExistence(timeout: 2))
        filter.buttons["All Sessions"].tap()
        element("batchExport.selectAll.button").tap()

        XCTAssertTrue(jump.isEnabled)
        jump.tap()
        XCTAssertTrue(element("batchExport.export.button").waitForExistence(timeout: 2))
        XCTAssertTrue(element("batchExport.export.button").isHittable)
        XCTAssertFalse(element("batchExport.chooseFolder.button").exists, "Export Sessions has no remembered folder (#1528)")
    }

    /// #1939: at AX5 the Export Sessions pickers become menus that stay inside the screen.
    func testBatchExportPickersBecomeMenusAtAccessibilitySizes() throws {
        app.terminate()
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", UIContentSizeCategory.accessibilityExtraExtraExtraLarge.rawValue]
        launchAllowingOneStall()
        scrollToElement("queue.start.item-pill").tap()
        XCTAssertTrue(element("playback.screen").waitForExistence(timeout: 8))
        pausePlaybackIfNeeded()  // so the article can't run out while the Export menu is open (#5884)
        saveWrittenMarginOnPlayback("A Margin to export.") // the Export menu needs one of your own (#5873)
        scrollToButtonIdentified("playback.exit.button").tap() // the Button, not its Group of the same id (#6333)
        XCTAssertTrue(element("library.screen").waitForExistence(timeout: 4))
        tapRoot("Margins")
        scrollToElement("margins.exportMenu.button").tap()
        let exportSessions = app.buttons["margins.export.button"]
        XCTAssertTrue(exportSessions.waitForExistence(timeout: 2))
        exportSessions.tap()
        XCTAssertTrue(element("batchExport.screen").waitForExistence(timeout: 4))
        let filter = scrollToElement("batchExport.filter.picker")
        XCTAssertFalse(app.segmentedControls["batchExport.filter.picker"].exists, "Still a segmented control at AX5")
        let window = app.windows.firstMatch.frame
        XCTAssertLessThanOrEqual(filter.frame.maxX, window.maxX + 1)
        XCTAssertGreaterThanOrEqual(filter.frame.height + 0.001, 44)
        captureScreen(named: "batch-export-pickers-accessibility")
    }

    private func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any)[identifier]
    }

    /// Export from the player (#6166): on the end line once Mark complete is offered, otherwise the ⋯'s item. Callers
    /// pause first, so the menu is not opened while the seeded article plays (#5884).
    private func openPlaybackExport() {
        let onEndLine = app.buttons["playback.export.button"]
        if onEndLine.exists {
            XCTAssertTrue(onEndLine.isHittable)
            onEndLine.tap()
            return
        }
        // A top-bar item: its Group and its Button share the identifier in one frame, so the Button is asked for by
        // type, as the Library is (#6333, #6627).
        let more = app.buttons["playback.paneMenu.button"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 5), "The ⋯ at the top right is missing")
        more.tap()
        let export = app.buttons["playback.paneMenu.export"]
        XCTAssertTrue(export.waitForExistence(timeout: 5), "The ⋯ has no Export")
        export.tap()
    }

    /// Pauses the source if it is playing and waits for the button to read "Play".
    ///
    /// A tap that lands while the playback screen is still laying out is dropped: the hosted Mac logged "Failed to
    /// compute hit point ... {{inf, inf}, {0.0, 0.0}}" for the first tap, and the label then stayed "Pause" for the
    /// whole wait (#3097). So tap only when the button has a frame, read the label again after each try, and tap
    /// again only while it still says "Pause" (never when it already says "Play", which would start playback again).
    private func pausePlaybackIfNeeded() {
        let playPause = element("playback.play.button")
        XCTAssertTrue(playPause.waitForExistence(timeout: 8))
        // The label reads "Pause" from .starting on (activePlaybackIsPlaying uses status.isPlaybackActive), but "Play"
        // in any state before the start reaches the engine. The old first wait accepted that "Play" at once, the loop
        // then saw "Play" and called the source paused, and nothing was tapped. Inferred, not confirmed from a run
        // (#5346): #5310's pause still left the root-tabs journey without its mini player at 30b7c83, which a start
        // that ran on and finished would explain. So give a start the chance to read "Pause" before taking "Play" as
        // paused. A source that is really paused costs this wait's ceiling, never a wrong answer.
        _ = waitUntil(playPause, "label == %@", "Pause", timeout: 10)
        _ = XCTWaiter().wait(
            for: [XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "label == %@ OR label == %@", "Play", "Pause"),
                object: playPause
            )],
            timeout: 20
        )
        var paused = false
        for attempt in 0..<3 where !paused {
            if playPause.label == "Pause", isReadyToTap(playPause) {
                playPause.tap()
            }
            paused = XCTWaiter().wait(
                for: [XCTNSPredicateExpectation(
                    predicate: NSPredicate(format: "label == %@", "Play"),
                    object: playPause
                )],
                // The first try waits as long as the old single wait did, so a slow pause is not tapped a second time.
                timeout: attempt == 0 ? 8 : 5
            ) == .completed
        }
        XCTAssertTrue(paused, "Playback did not pause: the play button still reads \(playPause.label)")
    }

    /// The banner shows only "Something went wrong" for an engine error; the raw text is the `recentFailure` row in
    /// Settings' Developer tools (Debug builds). Reads it for a failure message, so a red cut names the cause (#3930).
    /// Never asserts: the caller is already failing.
    private func recentFailureDiagnostic() -> String {
        let settings = app.buttons["Settings"].firstMatch
        guard settings.waitForExistence(timeout: 4) else { return "recentFailure: no Settings tab to read it from" }
        settings.tap()
        // Developer tools are on the Developer page of the Settings list (#5609).
        let developer = element("settings.group.developer")
        if developer.waitForExistence(timeout: 2) { developer.tap() }
        let tools = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Developer tools")).firstMatch
        for _ in 0..<12 where !isReadyToTap(tools) {
            app.swipeUp()
        }
        guard isReadyToTap(tools) else { return "recentFailure: Developer tools not found" }
        tools.tap()
        // The row's text is "<context>: <raw error>"; the banner's own copy says "Something went wrong" instead.
        let raw = NSPredicate(format: "(label CONTAINS %@ OR value CONTAINS %@) AND NOT (label CONTAINS %@)",
                              "Margin's position: ", "Margin's position: ", "Something went wrong")
        let row = app.descendants(matching: .any).matching(raw).firstMatch
        for _ in 0..<20 where !row.exists {
            app.swipeUp()
        }
        guard row.exists else { return "recentFailure: no row found" }
        return "recentFailure: \(row.label) \(row.value as? String ?? "")"
    }

    private func dismissTopSystemSheet() {
        let close = app.buttons["Close"].firstMatch
        if close.waitForExistence(timeout: 2) {
            close.tap()
            return
        }

        // The iPhone share sheet is a popover with no Close button and no `sheets` entry; a tap on the dimmed
        // region above it dismisses it (#4225: the 4 cuts since bebdcb0 failed on the empty `sheets` count here).
        let popoverDismiss = app.otherElements["PopoverDismissRegion"].firstMatch
        if popoverDismiss.exists {
            popoverDismiss.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).tap()
            return
        }

        let sheetCount = app.sheets.count
        XCTAssertGreaterThan(sheetCount, 0)
        let sheet = app.sheets.element(boundBy: sheetCount - 1)
        let start = sheet.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1))
        let end = sheet.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9))
        start.press(forDuration: 0.1, thenDragTo: end)
    }

    private func scrollTo(_ candidate: XCUIElement) -> XCUIElement {
        for _ in 0..<12 where !isReadyToTap(candidate) {
            app.swipeDown()
        }
        for _ in 0..<20 where !isReadyToTap(candidate) {
            app.swipeUp()
        }
        XCTAssertTrue(candidate.waitForExistence(timeout: 5), "Missing or unreachable element")
        return candidate
    }

    private func assertMiniPlayerClearsRootNavigation(
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let miniPlayer = element("miniPlayer.bar")
        let tabBar = app.tabBars.firstMatch
        if tabBar.exists {
            XCTAssertLessThanOrEqual(
                miniPlayer.frame.maxY,
                tabBar.frame.minY,
                "The mini-player overlaps the Library, Following, Margins, and Settings controls",
                file: file,
                line: line
            )
        } else {
            // iPad's sidebar-adaptable TabView exposes tabs at the top rather
            // than a bottom UITabBar. Verify the actual controls in both axes.
            for identifier in ["navigation.tab.library", "navigation.tab.sources", "navigation.tab.margins", "navigation.tab.settings"] {
                let matches = app.descendants(matching: .any).matching(identifier: identifier).allElementsBoundByIndex
                guard let control = matches.first(where: { $0.isHittable }) else {
                    XCTFail("Root navigation is missing or unreachable: \(identifier)", file: file, line: line)
                    return
                }
                XCTAssertFalse(miniPlayer.frame.intersects(control.frame), "The mini-player overlaps \(identifier)", file: file, line: line)
            }
        }
    }

    private func captureScreen(named name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// The Margins pane inside playback (`playback.margins.button`) lists only this source's Margins and has no search
    /// field, scope row or per-item heading since the playback shell redesign (#1475). Tests that look at the Margins
    /// page, with those parts, leave playback by its Home button and open the Margins root; the mini-player keeps the
    /// source playing. Repaired for #2717.
    /// Writes and saves one Margin from Now Playing, so screens that need a Margin of the listener's own show (#5873).
    private func saveWrittenMarginOnPlayback(_ text: String) {
        scrollToElement("playback.write.button").tap()
        let editor = app.textViews["writtenMargin.text"]
        XCTAssertTrue(editor.waitForExistence(timeout: 4))
        editor.tap()
        editor.typeText(text)
        element("writtenMargin.save.button").tap()
        XCTAssertTrue(element("playback.screen").waitForExistence(timeout: 5))
    }

    private func openRootMarginsFromPlayback() {
        // Home sits in the secondary controls row, which can be below the fold at AX5.
        scrollToButtonIdentified("playback.exit.button").tap()
        tapRoot("Margins")
        XCTAssertTrue(element("margins.screen").waitForExistence(timeout: 4), "The Margins root did not open")
    }

    private func openLibrarySettings() {
        tapRoot("Settings")
    }

    /// Settings opens on a short list of groups, each its own page (#5609). Opens one group's page, or stays on it when
    /// the tab still shows it; another page showing goes back to the list first.
    private func openSettingsPage(_ page: String) {
        openLibrarySettings()
        let pageScreen = element("settings.page.\(page)")
        if pageScreen.waitForExistence(timeout: 1) { return }
        let back = app.navigationBars.buttons["Settings"].firstMatch
        if back.exists { back.tap() }
        // Notes & Files is the in-and-out card at the top of the list, not a plain group row.
        let row = page == "notesAndFiles" ? "settings.notesFlow.card" : "settings.group.\(page)"
        scrollToElement(row).tap()
        XCTAssertTrue(pageScreen.waitForExistence(timeout: 4), "The Settings page \(page) did not open")
    }

    private func openTimelineExperience() {
        if element("playback.timeline.adjacent").exists {
            return
        }
        pullPlaybackDockDown(toReveal: app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Timeline")).firstMatch)
        let button = scrollToButton(containingLabel: "Timeline")
        XCTAssertTrue(button.isHittable, "Missing the iPhone Timeline route and iPad adjacent Timeline.")
        button.tap()
        XCTAssertTrue(element("timeline.screen").waitForExistence(timeout: 4))
    }

    /// At accessibility sizes the playback dock scrolls inside a capped height and opens scrolled to its bottom. The pane
    /// switch was its top row and started out of view (#3921); since #5803 it is pinned as the dock's bottom row, so the
    /// loop below normally finds it at once. It is kept for a target scrolled above the dock's view: this drags the dock's
    /// content down from its right margin beside the transport row, clear of the scrubber and the buttons.
    private func pullPlaybackDockDown(toReveal target: XCUIElement) {
        let play = element("playback.play.button")
        guard play.exists else { return }
        let window = app.windows.firstMatch
        for _ in 0..<4 where !isReadyToTap(target) {
            let origin = window.coordinate(withNormalizedOffset: .zero)
            let x = window.frame.width - 16
            let startY = play.frame.midY - window.frame.minY
            let endY = min(window.frame.height - 20, startY + 240)
            guard endY - startY > 60 else { return }
            origin.withOffset(CGVector(dx: x, dy: startY))
                .press(forDuration: 0.05, thenDragTo: origin.withOffset(CGVector(dx: x, dy: endY)),
                       withVelocity: .slow, thenHoldForDuration: 0.1)
        }
    }

    private func returnToNowPlayingFromTimelineIfNeeded() {
        // The top-left arrow only returns to Now while the Timeline editor hides the tab switch (#4027); otherwise the
        // Now tab does.
        let button = app.buttons["timeline.nowPlaying.button"]
        if button.exists {
            button.tap()
        } else if element("timeline.screen").exists {
            app.buttons["playback.now.button"].firstMatch.tap()
        } else {
            XCTAssertTrue(element("playback.timeline.adjacent").exists)
        }
    }

    private func tapRoot(_ name: String) {
        let button = app.buttons[name].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 4), "Missing \(name) root control")
        button.tap()
    }

    /// `isHittable` does not answer false for an element with no frame yet, as it does for one off screen: it fails
    /// the test ("Failed to determine hittability ... Activation point invalid"). That failed the first scroll after a
    /// launch at AX5 on the hosted Mac twice in a week (#2760). An element with no usable frame is not ready to tap,
    /// so the scroll loops go on and look again.
    ///
    /// The row can also go away between two reads when the list redraws after a launch: `exists`, then `frame`, are two
    /// lookups, and `frame` fails the test ("Failed to get matching snapshot: No matches found") if the element left in
    /// between (#2922). `snapshot()` is one lookup that throws instead, so a vanished element means "not ready".
    ///
    /// A frame that is valid in one lookup can still have no hit point a moment later while the screen is laying out
    /// (#3097: "Activation point invalid" from `isHittable` on the start button, 88 s into a slow hosted launch). So
    /// the frame must read the same in two lookups before `isHittable` is asked.
    private func isReadyToTap(_ candidate: XCUIElement) -> Bool {
        func usableFrame() -> CGRect? {
            guard let frame = (try? candidate.snapshot())?.frame else { return nil }
            guard !frame.isNull, !frame.isInfinite, !frame.isEmpty else { return nil }
            return frame
        }
        guard let first = usableFrame(), let second = usableFrame(), first == second else { return false }
        return candidate.isHittable
    }

    /// Starts the seeded text item from the Library's everyday view (#3424).
    ///
    /// The launch arguments in `setUpWithError` pin the Library filters, yet one hosted run found this Library on the
    /// "Completed" filter with "No matches", so the Start button was hidden behind a filter and a 60 s hunt for it
    /// failed (frame {inf, inf}). How the filter got there is not proven. A test that is about the editor, the
    /// keyboard or the playback screen should not depend on it, so the helper resets any active filter first and
    /// writes the filter it found into the test log, which will show whether it keeps happening.
    private func startSeededLibraryItem() {
        let libraryScreen = element("library.screen")
        XCTAssertTrue(libraryScreen.waitForExistence(timeout: 20), "The Library did not appear after launch")
        let reset = element("library.filters.reset")
        if reset.exists {
            let found = element("library.filter.summary").label
            XCTContext.runActivity(named: "Library opened on a filter (\(found)); resetting it (#3424)") { _ in
                reset.tap()
            }
        }
        scrollToElement("queue.start.item-ui-text-regression").tap()
    }

    /// Like `scrollToElement`, for an identifier that a wrapper and its Button can share on iOS 26.5: the Button only.
    private func scrollToButtonIdentified(_ identifier: String) -> XCUIElement {
        let candidate = app.buttons[identifier].firstMatch
        for _ in 0..<12 where !isReadyToTap(candidate) {
            app.swipeUp()
        }
        XCTAssertTrue(candidate.waitForExistence(timeout: 4), "Missing \(identifier)")
        return candidate
    }

    private func scrollToElement(_ identifier: String) -> XCUIElement {
        let candidate = element(identifier)
        for _ in 0..<12 where !isReadyToTap(candidate) {
            app.swipeUp()
        }
        XCTAssertTrue(candidate.waitForExistence(timeout: 4), "Missing \(identifier)")
        return candidate
    }

    private func scrollToStaticText(_ text: String) -> XCUIElement {
        let candidate = app.staticTexts[text]
        for _ in 0..<12 where !isReadyToTap(candidate) {
            app.swipeUp()
        }
        XCTAssertTrue(candidate.waitForExistence(timeout: 4), "Missing \(text)")
        return candidate
    }

    private func scrollToStaticText(containing text: String) -> XCUIElement {
        let predicate = NSPredicate(format: "label CONTAINS %@", text)
        let candidate = app.staticTexts.matching(predicate).firstMatch
        for _ in 0..<12 where !isReadyToTap(candidate) {
            app.swipeUp()
        }
        XCTAssertTrue(candidate.waitForExistence(timeout: 4), "Missing static text containing \(text)")
        return candidate
    }

    private func scrollToButton(containingLabel text: String) -> XCUIElement {
        let predicate = NSPredicate(format: "label CONTAINS %@", text)
        let candidate = app.buttons.matching(predicate).firstMatch
        for _ in 0..<12 where !isReadyToTap(candidate) {
            app.swipeUp()
        }
        XCTAssertTrue(candidate.waitForExistence(timeout: 4), "Missing button containing \(text)")
        return candidate
    }

    /// The fold control's VoiceOver labels, `TimelineRowLines.foldLabel` in SessionKit. This script once looked for
    /// "Expand chapter", which the control never said after #4778, so it failed whenever the seeded turn's chapter was
    /// folded (#5850). `test_ui_test_fold_labels` keeps these in step with the app.
    private static let chapterFoldExpandLabel = "Expand"
    private static let chapterFoldCollapseLabel = "Collapse"

    /// Taps each folded chapter's "Expand" chevron on screen until a button containing `text` exists, then
    /// scrolls it into reach, up or down. The Timeline folds chapters away from the playhead (#3895), so a row inside
    /// one only appears once its chapter is opened (#5007). Whether it starts folded depends on load timing: a chapter
    /// whose first row arrives after the Timeline's starting fold stays open (#5850).
    private func openFoldedChapters(untilButtonContaining text: String) -> XCUIElement {
        let target = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
        let folded = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND label == %@", "timeline.chapter.fold.", Self.chapterFoldExpandLabel))
        for _ in 0..<12 where !target.exists {
            // The topmost folded chevron may sit above the screen, so take the first one that can be tapped now.
            guard let chevron = folded.allElementsBoundByIndex.first(where: isReadyToTap) else {
                app.swipeUp()
                continue
            }
            let identifier = chevron.identifier
            chevron.tap()
            XCTAssertTrue(waitUntil(app.buttons[identifier], "label == %@", Self.chapterFoldCollapseLabel),
                          "Chapter \(identifier) did not open")
        }
        XCTAssertTrue(target.waitForExistence(timeout: 4),
                      "Missing button containing \(text) after opening the folded chapters: \(app.debugDescription)")
        for _ in 0..<12 where !isReadyToTap(target) {
            if target.frame.midY < app.frame.midY { app.swipeDown() } else { app.swipeUp() }
        }
        XCTAssertTrue(target.isHittable, "Button containing \(text) never came into reach")
        return target
    }

    /// The first Timeline chapter row or the Beginning row. Chapter rows carry the heading trait as well as the button
    /// trait (#4778), so this looks through every element, not only buttons.
    private func scrollToChapterOrBeginningRow() -> XCUIElement {
        let predicate = NSPredicate(format: "identifier BEGINSWITH 'timeline.chapter.jump.' OR identifier == 'timeline.source.beginning'")
        let candidate = app.descendants(matching: .any).matching(predicate).firstMatch
        for _ in 0..<12 where !isReadyToTap(candidate) {
            app.swipeUp()
        }
        XCTAssertTrue(candidate.waitForExistence(timeout: 4), "Missing a Timeline chapter or Beginning row")
        return candidate
    }

    private func waitForDisappearance(_ element: XCUIElement, timeout: TimeInterval) -> Bool {
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"),
            object: element
        )
        return XCTWaiter().wait(for: [expectation], timeout: timeout) == .completed
    }

    private func waitUntil(_ object: Any, _ format: String, _ args: Any..., timeout: TimeInterval = 5) -> Bool {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: format, argumentArray: args), object: object)
        return XCTWaiter().wait(for: [expectation], timeout: timeout) == .completed
    }

    private static let manualListeningMapJSON = """
    {"schemaVersion":"listening-map.v1","overview":"Manual validation map.","chapters":[{"id":"manual-opening","title":"Manual Opening","description":"The item grants distrust.","anchor":"Opening distrust is reasonable."},{"id":"manual-process","title":"Manual Process","description":"The item shifts the inspection target.","anchor":"The paper trail around the medicine is what can be inspected."}]}
    """
}
