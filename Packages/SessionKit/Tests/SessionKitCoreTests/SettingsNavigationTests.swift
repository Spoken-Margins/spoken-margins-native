import XCTest
@testable import SessionKit

final class SettingsNavigationTests: XCTestCase {
    func testNoRequestKeepsThePath() {
        XCTAssertEqual(SettingsNavigation.path(current: [], request: nil), [])
        XCTAssertEqual(SettingsNavigation.path(current: [.listening, .voices], request: nil), [.listening, .voices])
        XCTAssertEqual(SettingsNavigation.path(current: [.storage], request: nil), [.storage])
    }

    /// "See why" opens the Inbox inside Notes & Files, so Back lands on the folders it belongs to (#5609).
    func testImportInboxRequestOpensItInsideNotesAndFiles() {
        XCTAssertEqual(SettingsNavigation.path(current: [], request: .importInbox), [.notesAndFiles, .importInbox])
        XCTAssertEqual(SettingsNavigation.path(current: [.listening, .voices], request: .importInbox), [.notesAndFiles, .importInbox])
        XCTAssertEqual(SettingsNavigation.path(current: [.privacy], request: .importInbox), [.notesAndFiles, .importInbox])
    }

    func testRepeatedRequestForTheShownPageKeepsOnePage() {
        XCTAssertEqual(SettingsNavigation.path(current: [.notesAndFiles, .importInbox], request: .importInbox), [.notesAndFiles, .importInbox])
        XCTAssertEqual(SettingsNavigation.path(current: [.listening, .voices], request: .voices), [.listening, .voices])
    }

    /// The Supertonic card's "Open Voices" opens Voices inside Listening.
    func testVoicesRequestOpensItInsideListening() {
        XCTAssertEqual(SettingsNavigation.path(current: [.notesAndFiles, .importInbox], request: .voices), [.listening, .voices])
        XCTAssertEqual(SettingsNavigation.path(current: [], request: .voices), [.listening, .voices])
    }

    /// A deeper page shown by hand without its group (an old path) is replaced by its full trail on request.
    func testABarePageIsReplacedByItsTrail() {
        XCTAssertEqual(SettingsNavigation.path(current: [.voices], request: .voices), [.listening, .voices])
        XCTAssertEqual(SettingsNavigation.path(current: [.importInbox], request: .importInbox), [.notesAndFiles, .importInbox])
    }

    func testEveryTrailEndsAtItsPageAndStartsAtAGroup() {
        for page in SettingsPage.allCases {
            XCTAssertEqual(page.trail.last, page)
            XCTAssertNil(page.trail.first?.parent, "\(page) trail starts at a group page")
            XCTAssertLessThanOrEqual(page.trail.count, 2, "Settings is at most two levels deep")
        }
    }
}
