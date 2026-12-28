import XCTest
@testable import SessionKit

final class PlaybackMarginsTabLabelTests: XCTestCase {
    private func ada(_ count: Int) -> FriendMargins {
        FriendMargins(count: count, senders: [SharedMarginTally.Sender(name: "Ada", count: count)])
    }

    func testNothingReceivedLeavesTheTabPlain() {
        for count in [0, -1] {
            XCTAssertEqual(PlaybackMarginsTabLabel.title(receivedCount: count), "Margins")
        }
        XCTAssertEqual(PlaybackMarginsTabLabel.accessibilityLabel(friends: .none), "Margins")
        XCTAssertEqual(PlaybackMarginsTabLabel.largeContentTitle(friends: .none), "Margins")
    }

    func testAFriendsMarginsAreCountedAndVoiceOverSaysWhose() {
        XCTAssertEqual(PlaybackMarginsTabLabel.title(receivedCount: 1), "Margins 1")
        XCTAssertEqual(PlaybackMarginsTabLabel.title(receivedCount: 7), "Margins 7")
        XCTAssertEqual(PlaybackMarginsTabLabel.accessibilityLabel(friends: ada(1)), "Margins, 1 from Ada")
        XCTAssertEqual(PlaybackMarginsTabLabel.accessibilityLabel(friends: ada(4)), "Margins, 4 from Ada")
        XCTAssertEqual(PlaybackMarginsTabLabel.largeContentTitle(friends: ada(4)), "Margins · 4 from Ada")
    }

    func testLargeCountsStopAtTheCapSoTheTabKeepsItsWidth() {
        XCTAssertEqual(PlaybackMarginsTabLabel.title(receivedCount: 99), "Margins 99")
        XCTAssertEqual(PlaybackMarginsTabLabel.title(receivedCount: 100), "Margins 99+")
        XCTAssertEqual(PlaybackMarginsTabLabel.title(receivedCount: 4_000), "Margins 99+")
        // VoiceOver is not width-bound, so it reads the real number.
        XCTAssertEqual(PlaybackMarginsTabLabel.accessibilityLabel(friends: ada(4_000)), "Margins, 4000 from Ada")
    }

    func testTheIconOnlyTabGetsJustTheNumber() {
        XCTAssertNil(PlaybackMarginsTabLabel.countText(receivedCount: 0))
        XCTAssertEqual(PlaybackMarginsTabLabel.countText(receivedCount: 3), "3")
        XCTAssertEqual(PlaybackMarginsTabLabel.countText(receivedCount: 250), "99+")
    }

    /// #7057: a due link note is said and shown full size with the tab's name, with a friend's Margins or without.
    func testADueLinkNoteIsAddedToWhatIsSaidAndShownFullSize() {
        XCTAssertEqual(PlaybackMarginsTabLabel.accessibilityLabel(friends: .none, linkNoteDue: true), "Margins, link note due")
        XCTAssertEqual(PlaybackMarginsTabLabel.largeContentTitle(friends: .none, linkNoteDue: true), "Margins · link note due")
        XCTAssertEqual(PlaybackMarginsTabLabel.accessibilityLabel(friends: ada(4), linkNoteDue: true),
                       "Margins, 4 from Ada, link note due")
        XCTAssertEqual(PlaybackMarginsTabLabel.largeContentTitle(friends: ada(4), linkNoteDue: true),
                       "Margins · 4 from Ada · link note due")
    }
}
