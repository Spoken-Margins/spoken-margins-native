import XCTest

// #5619, found on the owner's phone: inside a Library collection, tapping the Library tab left the collection open,
// however often it was tapped. One tap on the selected Library tab must go back to the Library itself; a second tap
// there changes nothing. The article is the offline seed, so no network is involved, and nothing is played.
// Whether SwiftUI hands the re-tap to the tab binding at all is what only a real tap shows; the state rule itself is
// host-tested in AppNavigationStateTests.
final class LibraryTabReselectUITests: XCTestCase {
    private var app: XCUIApplication!
    private let itemId = "item-ui-text-regression"
    private let collectionName = "Reselect 5619"

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["--ui-testing",
            "-libraryViewMode", "collections",
            "-libraryContentTypeFilter", "all", "-libraryListeningStateFilter", "unfinished",
            "-libraryOfflineStateFilter", "all", "-librarySort", "recently_added",
            "-libraryUnfinishedDefaultApplied", "YES"]
        app.launchEnvironment["SPOKEN_MARGINS_UI_TESTING"] = "1"
        app.launchEnvironment["SPOKEN_MARGINS_UI_TEST_SOURCE_TITLE"] = "5619: A short walk"
        app.launchEnvironment["SPOKEN_MARGINS_UI_TEST_SOURCE_TEXT"] = String(
            repeating: "On a short walk, notice the trees and the light along the path. ",
            count: 20
        )
        app.launchEnvironment["SPOKEN_MARGINS_UI_TEST_SOURCE_URL"] = "https://example.com/5619-article"
    }

    override func tearDownWithError() throws {
        app.terminate()
        app = nil
    }

    func testTappingTheSelectedLibraryTabLeavesAnOpenCollection() throws {
        XCTContext.runActivity(named: "Put the seeded article in a new collection") { _ in
            app.launch()
            XCTAssertTrue(element("home.screen").waitForExistence(timeout: 8), "Library did not open")
            let row = element("library.row.\(itemId)")
            XCTAssertTrue(row.waitForExistence(timeout: 5), "Seeded article did not appear in the Library")
            row.press(forDuration: 1.2)
            tap("library.addToCollection.\(itemId)")
            let field = app.textFields["collection.new.field"].firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 5), "The Add to Collection sheet has no new-collection field")
            field.tap()
            field.typeText(collectionName + "\n")
            tap("collection.done.button")
            XCTAssertTrue(element("home.screen").waitForExistence(timeout: 5), "Did not return to the Library")
        }

        XCTContext.runActivity(named: "Open the collection from the Library") { _ in
            let collectionRow = app.buttons.matching(NSPredicate(
                format: "identifier BEGINSWITH %@ AND label BEGINSWITH %@", "library.collection.", collectionName + ","
            )).firstMatch
            XCTAssertTrue(collectionRow.waitForExistence(timeout: 5), "The new collection has no row in the Library")
            collectionRow.tap()
            XCTAssertTrue(element("library.collection.screen").waitForExistence(timeout: 5), "The collection did not open")
        }

        XCTContext.runActivity(named: "One tap on the selected Library tab returns to the Library") { _ in
            libraryTab().tap()
            XCTAssertTrue(element("library.collection.screen").waitForNonExistence(timeout: 5),
                          "The collection is still open after one tap on the Library tab")
            XCTAssertTrue(element("home.screen").waitForExistence(timeout: 5), "The Library's own list is not showing")
            attachScreenshot("library-after-tab-retap")
        }

        XCTContext.runActivity(named: "A tap at the Library's root changes nothing") { _ in
            libraryTab().tap()
            XCTAssertTrue(element("home.screen").waitForExistence(timeout: 5), "The Library's list went away")
            XCTAssertFalse(element("library.collection.screen").exists, "A tap at the root opened the collection")
        }
    }

    /// The tab bar's Library button, never the collection screen's back button, which also reads "Library".
    private func libraryTab() -> XCUIElement {
        let byIdentifier = app.tabBars.buttons["navigation.tab.library"].firstMatch
        let tab = byIdentifier.exists ? byIdentifier : app.tabBars.buttons["Library"].firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 5), "The Library tab is missing")
        return tab
    }

    private func attachScreenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func tap(_ identifier: String) {
        let control = app.buttons[identifier].firstMatch
        XCTAssertTrue(control.waitForExistence(timeout: 5), "Missing control: \(identifier)")
        XCTAssertTrue(control.isHittable, "Control can't be tapped: \(identifier)")
        control.tap()
    }

    private func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }
}
