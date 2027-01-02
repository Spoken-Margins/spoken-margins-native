import XCTest

// J10: everything local works with the product server unreachable (#1842).
// Every launch passes `-SMServerHost offline.invalid` (Debug only, #2058), so server
// config, the guided-tour manifest, share links, Listening Maps and the catalog all
// fail as if the server were down. Each test seeds its own item, because the seed
// hooks take one item per launch.
// What stays with the agent run: Kitten (UI testing forces the iOS voice), importing
// the packet on a second simulator, and a podcast's Listening Map, which is opt-in
// and needs a real episode. Audio itself stays with the owner.
final class J10OfflineJourneyUITests: XCTestCase {
    private var app: XCUIApplication!
    private let articleTitle = "J10: A walk with no server"
    private let articleId = "item-ui-text-regression"
    private let ceiling = JourneyWait.ceiling
    private let note = "J10: written with the server unreachable"

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "-SMServerHost", "offline.invalid",
            "-libraryContentTypeFilter", "all", "-libraryListeningStateFilter", "unfinished",
            "-libraryOfflineStateFilter", "all", "-librarySort", "recently_added",
            "-libraryUnfinishedDefaultApplied", "YES"]
        app.launchEnvironment["SPOKEN_MARGINS_UI_TESTING"] = "1"
        // This journey covers the guided tour's fetch failing; the host above is unreachable, so it never reaches production.
        app.launchEnvironment["SPOKEN_MARGINS_UI_TEST_GUIDED_TOUR_FETCH"] = "1"
    }

    override func tearDownWithError() throws {
        app.terminate()
        app = nil
    }

    func testArticlePlaysTakesBothMarginsAndBuildsAPacketOffline() throws {
        seedArticle()
        app.launchEnvironment["SPOKEN_MARGINS_UI_TEST_RECORDING"] = "1"

        try XCTContext.runActivity(named: "J10 step 1: The article plays with the server unreachable") { _ in
            app.launch()
            XCTAssertTrue(element("home.screen").waitForExistence(timeout: ceiling), "Library did not open")
            try startArticle()
        }

        try XCTContext.runActivity(named: "J10 step 2a: Record a spoken Margin") { _ in
            tap("playback.interject.button")
            XCTAssertTrue(element("recording.screen").waitForExistence(timeout: ceiling), "Recording did not open")
            let duration = element("recording.duration.label")
            XCTAssertTrue(duration.waitForExistence(timeout: ceiling), "Recording clock is missing")
            waitUntil("Recording clock did not reach 3 s", timeout: ceiling) {
                self.seconds(duration.label).map { $0 >= 3 } ?? false
            }
            tap("recording.finish.button")
            XCTAssertTrue(element("playback.screen").waitForExistence(timeout: ceiling), "Did not return to Now Playing")
            try waitUntilPlaying("The article did not resume after the spoken Margin")
            try waitUntilAdvancing("The article is stuck after the spoken Margin")
        }

        try XCTContext.runActivity(named: "J10 step 2b: Write a Margin; both Margins show on the item") { _ in
            tap("playback.write.button")
            XCTAssertTrue(element("writtenMargin.screen").waitForExistence(timeout: ceiling), "Write a Margin did not open")
            let field = element("writtenMargin.text")
            XCTAssertTrue(field.waitForExistence(timeout: ceiling), "The Margin's text field is missing")
            field.tap()
            field.typeText(note)
            tap("writtenMargin.save.button")
            XCTAssertTrue(element("playback.screen").waitForExistence(timeout: ceiling), "Did not return to Now Playing")

            tap("playback.timeline.button")
            XCTAssertTrue(element("timeline.screen").waitForExistence(timeout: ceiling), "Timeline did not open")
            // A row's open and star buttons share the prefix, so count the rows only.
            let margins = app.descendants(matching: .any).matching(NSPredicate(
                format: "identifier BEGINSWITH %@ AND NOT (identifier CONTAINS %@) AND NOT (identifier CONTAINS %@)",
                "timeline.interjection.", ".open.", ".star."))
            waitUntil("The item does not show both Margins", timeout: ceiling) { margins.count == 2 }
            screenshot("J10 Timeline with a spoken and a written Margin")
            tap("playback.now.button")
            XCTAssertTrue(element("playback.screen").waitForExistence(timeout: ceiling), "Could not return to Now Playing")
        }

        try XCTContext.runActivity(named: "J10 step 3: Build and verify a .spokenmargins packet") { _ in
            // The Debug footer stages the exact verified file into the import review, which stands in for
            // the share sheet here. Importing it on a second simulator stays with the agent run.
            if playPause.label == "Pause" { playPause.tap() }
            waitUntil("The article did not pause before export") { self.playPause.label == "Play" }
            // Share on the playback screen opens the sheet on its review (#1507). The Export screen no longer
            // carries Share (#3211): Export is for taking Margins out for yourself.
            tap("playback.shareMargins.button")
            XCTAssertTrue(element("build23.sender.experience").waitForExistence(timeout: ceiling), "The sender flow did not open")
            let cleanUpQuestion = app.alerts["Remove ums and long pauses?"]
            if cleanUpQuestion.waitForExistence(timeout: 2) { cleanUpQuestion.buttons["Not now"].tap() } // first share only
            // The Share Margins list is the one stage of a share that isn't a reply (#4647).
            XCTAssertTrue(element("build23.sender.stage.list").waitForExistence(timeout: ceiling), "Share did not open on the Share Margins list")
            senderElement("build23.sender.preview.build").tap()
            XCTAssertTrue(element("build23.sender.recipient.verified-preview").waitForExistence(timeout: ceiling),
                          "The packet was not written and verified with the server unreachable")
            let stage = element("build23.sender.recipient-test-session")
            XCTAssertTrue(stage.waitForExistence(timeout: ceiling), "The verified packet can't be staged for import")
            stage.tap()
            // A packet that passes its check opens straight onto its item (#3291); one that fails never gets there.
            XCTAssertTrue(element("item.screen").waitForExistence(timeout: ceiling),
                          "The verified packet did not open onto its item")
            XCTAssertFalse(element("build23.recipient.experience").exists, "The packet opened the Import sheet")
            screenshot("J10 the packet built offline, opened onto its item")
        }
    }

    func testPDFPlaysOffline() throws {
        app.launchEnvironment["SPOKEN_MARGINS_UI_TEST_PDF"] = "1"

        try XCTContext.runActivity(named: "J10 step 1b: The imported PDF plays with the server unreachable") { _ in
            app.launch()
            XCTAssertTrue(element("home.screen").waitForExistence(timeout: ceiling), "Library did not open")
            let row = app.descendants(matching: .any)
                .matching(NSPredicate(format: "identifier BEGINSWITH %@", "library.row.item-obsidian-")).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: ceiling), "The PDF never finished importing into the Library")
            let itemId = String(row.identifier.dropFirst("library.row.".count))
            tap("queue.start.\(itemId)")
            XCTAssertTrue(element("playback.screen").waitForExistence(timeout: ceiling), "Now Playing did not open")
            let title = app.buttons["playback.itemTitle.button"].label
            XCTAssertTrue(title.contains("Walking Notes"), "A different item is playing: \(title)")
            try waitUntilPlaying("The PDF never reached the playing state")
            let first = try percent()
            waitUntil("The PDF's position did not advance while playing", timeout: ceiling) {
                self.currentPercent().map { $0 > first } ?? false
            }
            screenshot("J10 PDF playing offline")
        }
    }

    func testShareLinkFailsWithAMessageAndPlaybackKeepsGoing() throws {
        seedArticle()

        try XCTContext.runActivity(named: "J10 step 4: Open a share link while the article plays") { _ in
            app.launch()
            XCTAssertTrue(element("home.screen").waitForExistence(timeout: ceiling), "Library did not open")
            try startArticle()
            // The real host, so the app recognises the link; the packet is fetched from the swapped host.
            // A link without its #key is called cut off before asking the server, so it carries one
            // (ShareLinkOpeningTests pins this exact link).
            let link = try XCTUnwrap(URL(string:
                "https://spokenmargins.proximitytoprogress.com/l/0123456789abcdef0123456789abcdef#AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"))
            // `XCUIApplication.open(_:)` launches the app again (the hosted run's log shows "Launch" and a new
            // automation session at this step, #2919), which ends the article and lands on a fresh Library, so it
            // can't show playback surviving a failed link. The system opens the link, as a tap in another app would,
            // and hands it to the app that is already running.
            // Hosted simulators never route the universal link itself (Safari took it on every hosted run until
            // 2026-11-07), so the link travels inside the app's own scheme, which always reaches the app, and
            // takes the tapped link's path from there (`ShareLinkUITestHandoff`, built the same way in its tests).
            let encoded = try XCTUnwrap(link.absoluteString.addingPercentEncoding(withAllowedCharacters: .alphanumerics))
            XCUIDevice.shared.system.open(try XCTUnwrap(URL(string: "spokenmargins://ui-test-share-link?url=\(encoded)")))
            // The system may ask "Open in Spoken Margins?" first, sometimes late; wait for it or the message, so a
            // slow prompt isn't missed and a quick message isn't waited past.
            let confirm = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Open"]
            // The failure sheet (#3801), not a banner.
            let headline = element("packetOpenFailure.headline")
            let deadline = Date().addingTimeInterval(ceiling)
            while Date() < deadline, !headline.exists {
                if confirm.exists { confirm.tap(); break }
                _ = headline.waitForExistence(timeout: 0.5)
            }
            XCTAssertTrue(headline.waitForExistence(timeout: ceiling),
                          "The share link showed no message (the app is \(app.state == .runningForeground ? "in front" : "not in front"))")
            screenshot("J10 share link with the server unreachable")
            // "offline" means the fetch went to the swapped host; the real server would answer with a not-found.
            XCTAssertTrue(headline.label.localizedCaseInsensitiveContains("offline"),
                          "The share link did not fail as a network error: \(headline.label)")
            XCTAssertTrue(element("packetOpenFailure.tryAgain").exists, "An offline link offers Try Again")
            element("packetOpenFailure.close").tap()
            XCTAssertEqual(playPause.label, "Pause", "The failed share link stopped playback")
            try waitUntilAdvancing("The article is stuck after the failed share link")
        }
    }

    private var playPause: XCUIElement { app.buttons["playback.play.button"] }

    /// About six minutes, so it is still playing at the pause before Share even when the Mac is slow. At two minutes it
    /// ended during a slow tap on Pause, and the tap landed on Replay and started it again (#7178).
    private func seedArticle() {
        app.launchEnvironment["SPOKEN_MARGINS_UI_TEST_SOURCE_TITLE"] = articleTitle
        app.launchEnvironment["SPOKEN_MARGINS_UI_TEST_SOURCE_TEXT"] = Array(repeating: [
            "The path begins beside a quiet wooden gate.",
            "Morning light reaches the old oak tree.",
            "A small bird lands on the stone wall.",
            "The river bends toward the distant bridge.",
            "Willows lean above the shallow water.",
            "A bicycle waits beside the village shop."
        ].joined(separator: " "), count: 18).joined(separator: " ")
        app.launchEnvironment["SPOKEN_MARGINS_UI_TEST_SOURCE_URL"] = "https://example.com/j10-article"
    }

    private func startArticle() throws {
        tap("queue.start.\(articleId)")
        XCTAssertTrue(element("playback.screen").waitForExistence(timeout: ceiling), "Now Playing did not open")
        XCTAssertEqual(app.buttons["playback.itemTitle.button"].label, articleTitle, "A different item is playing")
        try waitUntilPlaying("The article never reached the playing state")
        try waitUntilAdvancing("The article's position did not advance while playing")
        screenshot("J10 article playing offline")
    }

    /// Scrolls the sender flow until `identifier` sits clear of whatever is pinned at its bottom, as Gate1FlowUITests does.
    ///
    /// What is pinned depends on the stage: Review on a reply sheet's select stage, Share on the list and the review
    /// stage (#2920, #4647), and the
    /// Debug "Create recipient test session" tool once a verified packet exists. The drag must start above all of
    /// them, or it lands on the pinned bar and the list never moves (the hosted run's video shows exactly that).
    private func senderElement(_ identifier: String) -> XCUIElement {
        let candidate = element(identifier)
        let sender = element("build23.sender.experience")
        XCTAssertTrue(sender.waitForExistence(timeout: ceiling), "The sender flow is missing")
        let pinned = ["build23.sender.recipient-test-session", "build23.sender.review.share", "build23.sender.select.continue"]
            .filter { $0 != identifier }
            .map { element($0) }
        func visibleBottom() -> CGFloat {
            let screenBottom = min(sender.frame.maxY - 8, app.windows.firstMatch.frame.maxY - 34)
            return pinned.filter { $0.exists && !$0.frame.isEmpty }.reduce(screenBottom) { min($0, $1.frame.minY - 12) }
        }
        func reachable() -> Bool {
            candidate.exists && candidate.isHittable
                && candidate.frame.minY >= sender.frame.minY + 12 && candidate.frame.maxY <= visibleBottom()
        }
        for _ in 0..<12 where !reachable() {
            let origin = sender.coordinate(withNormalizedOffset: .zero)
            let x = sender.frame.width - 24
            let lower = visibleBottom() - sender.frame.minY - 20
            let upper: CGFloat = 80
            let moveDown = candidate.exists && candidate.frame.minY < sender.frame.minY + 12
            origin.withOffset(CGVector(dx: x, dy: moveDown ? upper : lower))
                .press(forDuration: 0.05, thenDragTo: origin.withOffset(CGVector(dx: x, dy: moveDown ? lower : upper)))
        }
        XCTAssertTrue(candidate.waitForExistence(timeout: ceiling) && reachable(), "Can't reach \(identifier) in the sender flow")
        return candidate
    }

    private func screenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func waitUntilPlaying(_ message: String) throws {
        XCTAssertTrue(playPause.waitForExistence(timeout: ceiling), "Playback control is missing")
        if let stalled = app.waitForPlaybackStart(timeout: ceiling, requireEnabled: true) { XCTFail("\(message): \(stalled)") }
    }

    /// The article or PDF shows its position as a percentage.
    private func waitUntilAdvancing(_ message: String) throws {
        let start = try percent()
        waitUntil(message, timeout: ceiling) { self.currentPercent().map { $0 > start } ?? false }
    }

    private func percent() throws -> Int {
        let label = element("playback.progress.label")
        XCTAssertTrue(label.waitForExistence(timeout: ceiling), "The position is missing")
        return try XCTUnwrap(currentPercent(), "The position is not a percentage: \(label.label)")
    }

    private func currentPercent() -> Int? {
        let label = element("playback.progress.label")
        guard label.exists else { return nil }
        return Int(label.label.replacingOccurrences(of: "%", with: ""))
    }

    /// "m:ss" or "h:mm:ss", optionally after a word such as "Recording duration".
    private func seconds(_ label: String) -> Int? {
        guard let clock = label.split(separator: " ").last else { return nil }
        let parts = clock.split(separator: ":").map { Int($0) }
        guard parts.count == 2 || parts.count == 3, !parts.contains(nil) else { return nil }
        return parts.compactMap { $0 }.reduce(0) { $0 * 60 + $1 }
    }

    private func tap(_ identifier: String) {
        let control = app.buttons[identifier].firstMatch
        XCTAssertTrue(control.waitForExistence(timeout: ceiling), "Missing control: \(identifier)")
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

    private func waitUntil(_ message: String, timeout: TimeInterval = JourneyWait.ceiling, _ condition: @escaping () -> Bool) {
        let met = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in condition() }, object: nil)
        XCTAssertEqual(XCTWaiter().wait(for: [met], timeout: timeout), .completed, message)
    }
}
