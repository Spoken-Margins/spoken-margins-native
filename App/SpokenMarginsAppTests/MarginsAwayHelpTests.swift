import SessionKit
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// "Without the screen" (#5877). The Watch row needs a paired Watch, not `WatchMarginReceiver.watchSupported`, which
/// is true on every iPhone; and the Headphones toggle is the one stored setting Settings' picker writes, both ways.
@MainActor
final class MarginsAwayHelpTests: XCTestCase {
    func testTheWatchRowShowsOnlyWithAPairedWatch() {
        XCTAssertFalse(MarginsAwayHelp.ways(watchPaired: false).contains(.watch))
        XCTAssertEqual(MarginsAwayHelp.ways(watchPaired: false).count, 6)
        XCTAssertEqual(MarginsAwayHelp.ways(watchPaired: true), MarginsAwayHelp.Way.allCases)
    }

    func testTheHeadphonesToggleWritesTheSettingsValueBothWays() {
        var stored = HeadphoneDoublePressAction.skipForward.rawValue
        let toggle = MarginsAwayHelp.headphoneToggle(Binding(get: { stored }, set: { stored = $0 }))
        XCTAssertFalse(toggle.wrappedValue)

        toggle.wrappedValue = true
        XCTAssertEqual(stored, HeadphoneDoublePressAction.addMargin.rawValue, "on is Add a Margin, the picker's value")
        XCTAssertTrue(toggle.wrappedValue)

        toggle.wrappedValue = false
        XCTAssertEqual(stored, HeadphoneDoublePressAction.skipForward.rawValue, "off is Skip forward")

        // Settings' picker changes the value: the toggle reads it.
        stored = HeadphoneDoublePressAction.addMargin.rawValue
        XCTAssertTrue(toggle.wrappedValue)
    }

    func testBothPagesLayOutWithoutAWatchAndAtTheLargestText() {
        for size in [DynamicTypeSize.large, .accessibility5] {
            for page in [AnyView(MarginsAwayHelp(watchPaired: false)), AnyView(MarginsShortcutHelp()), AnyView(MarginsButtonSetupHelp())] {
                let host = UIHostingController(rootView: NavigationStack { page }.dynamicTypeSize(size))
                let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 375, height: 667))
                window.rootViewController = host
                window.isHidden = false
                host.view.layoutIfNeeded()
                XCTAssertGreaterThan(host.sizeThatFits(in: CGSize(width: 375, height: 667)).height, 0,
                                     "the page drew nothing at \(size)")
                window.isHidden = true
                window.rootViewController = nil
            }
        }
    }
}
