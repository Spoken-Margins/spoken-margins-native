import XCTest

// J1 step 1, by the Safari share sheet (#5522). Opens a real page in the simulator's Safari, shares it to
// Spoken Margins through the system share sheet, and checks that the extension says it sent the page and that
// the page is in the Library once the app is back in front.
//
// This is the one script that crosses the boundary that broke twice: Safari runs the extension's preprocessor
// in the page and hands its result to the extension as a property list. A result Safari can't turn into a
// property list arrives as nothing, and the extension refuses the share with "could not read this share ...
// com.apple.property-list" (#5338, #5522). Host tests run the same preprocessor on a stand-in page; only
// Safari itself does the property-list hand-off, so only this script catches that boundary.
//
// https://example.com names no author and no date, the page shape that failed in #5338, and IANA keeps it
// stable. The owner's own pages (darioamodei.com and the #5338 pages) stay with the Test Desk's real-use proof:
// a release gate should not depend on a third party's blog.
//
// Needs the network for the page. Safari's toolbar and share sheet are Apple's, not ours, so they are found by
// their English labels; when an iOS update moves them, fix the lookups here.
final class J1SafariShareJourneyUITests: XCTestCase {
    private var app: XCUIApplication!
    private let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
    private let pageURL = URL(string: "https://example.com/")!
    private let pageTitle = "Example Domain"
    private let pageWords = "This domain is for use in"

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        // The Library's default view, set explicitly so a filter an earlier script left saved can't hide the page:
        // the shared page must show where a listener first looks (#4178).
        app.launchArguments = ["--ui-testing",
            "-libraryListeningStateFilter", "unfinished", "-libraryUnfinishedDefaultApplied", "YES"]
        app.launchEnvironment["SPOKEN_MARGINS_UI_TESTING"] = "1"
    }

    override func tearDownWithError() throws {
        safari.terminate()
        app.terminate()
        app = nil
    }

    func testShareAnArticleFromSafari() throws {
        XCTContext.runActivity(named: "Start from a Library without the page") { _ in
            app.launch()
            XCTAssertTrue(element("home.screen", in: app).waitForExistence(timeout: 8), "Library did not open")
            XCTAssertFalse(labelled(pageTitle, in: app).exists, "The page is in the Library before it was shared")
        }

        XCTContext.runActivity(named: "Open the page in Safari") { _ in
            XCUIDevice.shared.system.open(pageURL)
            XCTAssertTrue(safari.wait(for: .runningForeground, timeout: 10), "Safari did not open the page")
            // The page has a title and no heading (it dropped its "Example Domain" one, #7164), so wait for its words.
            let words = safari.webViews.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", pageWords))
            XCTAssertTrue(words.firstMatch.waitForExistence(timeout: 20),
                          "Safari did not show \(pageURL.absoluteString); the simulator may have no network")
        }

        try XCTContext.runActivity(named: "Share the page to Spoken Margins") { _ in
            try openShareSheet()
            let target = shareSheetTarget()
            target.tap()
        }

        XCTContext.runActivity(named: "The share card takes the page and closes") { _ in
            // A sent share closes its card about a third of a second after "Sent ..." (ShareSheetSavedClosePolicy), too
            // fast to read reliably, so the card closing is the sent signal and the Library is the proof. A refused
            // share stays open on its error, which is caught here with its words.
            let status = element("shareExtension.status.label", in: safari)
            XCTAssertTrue(status.waitForExistence(timeout: 15), "The Spoken Margins share card did not appear")
            var lastSeen = ""
            let settled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                guard status.exists else { return true }
                lastSeen = status.label
                return lastSeen.contains("could not") || lastSeen.contains("couldn't")
            }, object: nil)
            XCTAssertEqual(XCTWaiter().wait(for: [settled], timeout: 25), .completed,
                           "The share card never closed or finished; it last said: \(lastSeen)")
            if status.exists {
                screenshot("Share card refused the page", of: safari)
                XCTFail("The share was refused, as in #5338 and #5522: \(status.label)")
            }
        }

        XCTContext.runActivity(named: "The page is in the Library") { _ in
            app.activate()
            XCTAssertTrue(element("home.screen", in: app).waitForExistence(timeout: 8), "Library did not come back")
            XCTAssertTrue(labelled(pageTitle, in: app).waitForExistence(timeout: 20),
                          "The shared page did not appear in the Library")
            screenshot("Library with the shared page", of: app)
        }
    }

    /// Safari's Share: a toolbar button on some layouts, inside the More (⋯) menu on iOS 26's compact tab bar.
    private func openShareSheet() throws {
        let direct = safari.buttons["ShareButton"]
        if direct.waitForExistence(timeout: 3), direct.isHittable {
            direct.tap()
            return
        }
        let more = safari.buttons.matching(NSPredicate(format: "label == %@ OR identifier == %@", "More", "MoreButton")).firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 5), "Safari shows neither Share nor More")
        more.tap()
        let share = safari.buttons.matching(NSPredicate(format: "label == %@", "Share")).firstMatch
        XCTAssertTrue(share.waitForExistence(timeout: 5), "Safari's More menu has no Share")
        share.tap()
    }

    /// Spoken Margins in the share sheet's row of apps, scrolling that row along if it is off the end.
    private func shareSheetTarget() -> XCUIElement {
        let target = labelled("Spoken Margins", in: safari)
        if target.waitForExistence(timeout: 8), target.isHittable { return target }
        let rowAnchor = safari.descendants(matching: .any)
            .matching(NSPredicate(format: "label IN %@", ["AirDrop", "Messages", "Mail", "Notes", "Reminders"]))
            .firstMatch
        XCTAssertTrue(rowAnchor.waitForExistence(timeout: 5), "The share sheet did not open")
        for _ in 0..<4 where !(target.exists && target.isHittable) {
            rowAnchor.swipeLeft()
        }
        if target.exists && target.isHittable { return target }
        screenshot("Share sheet without Spoken Margins", of: safari)
        XCTFail("Spoken Margins is not in the share sheet's apps row; if it is under More on this simulator, add it there and rerun")
        return target
    }

    private func element(_ identifier: String, in application: XCUIApplication) -> XCUIElement {
        application.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func labelled(_ text: String, in application: XCUIApplication) -> XCUIElement {
        application.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    private func screenshot(_ name: String, of application: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: application.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
