import XCTest
@testable import SessionKit

/// #5465: after Save as Notes on a session reopened from the Lock Screen's Live Activity, a link's screen with no
/// session came up over the Library on the setup card. A link's screen never shows that card.
final class LiveSessionLinkLandingTests: XCTestCase {
    func testALinksScreenWithNoSessionClosesInsteadOfShowingTheSetupCard() {
        XCTAssertEqual(LiveSessionLinkLanding.landing(openedByLink: true, didLoad: true, hasSession: false), .close)
    }

    func testALinksScreenShowsNothingWhileItReads() {
        XCTAssertEqual(LiveSessionLinkLanding.landing(openedByLink: true, didLoad: false, hasSession: false), .waiting,
                       "the setup card flashed before the running session loaded")
    }

    func testALinksScreenShowsTheRunningSession() {
        XCTAssertEqual(LiveSessionLinkLanding.landing(openedByLink: true, didLoad: true, hasSession: true), .show)
    }

    func testAScreenFromPlusOrTheLiveRowAlwaysShows() {
        for didLoad in [false, true] {
            for hasSession in [false, true] {
                XCTAssertEqual(LiveSessionLinkLanding.landing(openedByLink: false, didLoad: didLoad, hasSession: hasSession), .show,
                               "+ > Live Session lost its setup card (didLoad \(didLoad), hasSession \(hasSession))")
            }
        }
    }
}
