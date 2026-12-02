import SessionKit
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// #4173 PR 3: the sharing star on the listener's own Margin rows on the playback screen. Mounted rows, read through the
/// accessibility tree (the helpers and the automation switch are those of `AccessibilityFixProofTests`).
@MainActor
final class MarginShareStarRowTests: XCTestCase {
    private static var automationWasEnabled: Int32?

    override class func setUp() {
        super.setUp()
        automationWasEnabled = AccessibilityAutomation.enable()
    }

    override class func tearDown() {
        if let automationWasEnabled { AccessibilityAutomation.set(automationWasEnabled) }
        super.tearDown()
    }

    func testAnOwnRowExposesTheStarAsAToggleWithItsWordsAndATapTarget() async throws {
        let row = try mount(rowView(star: .init(isStarred: false, action: {})))
        defer { row.close() }
        let star = try await row.waitForNode("the star") { $0.identifier == "margins.row.x.star" }
        XCTAssertEqual(star.label, "Star for sharing: A Margin worth sending")
        XCTAssertTrue(star.traits.contains(.toggleButton), "traits \(star.traits.rawValue)")
        XCTAssertAtLeastPoints(star.frame.height, TapTarget.minimum, "the star is \(star.frame.height) pt tall")
        XCTAssertAtLeastPoints(star.frame.width, TapTarget.minimum, "the star is \(star.frame.width) pt wide")
    }

    func testARowWithNoStarShowsNone() async throws {
        let row = try mount(rowView(star: nil))
        defer { row.close() }
        _ = try await row.waitForNode("the play button") { $0.identifier == "margins.row.x.play" }
        XCTAssertFalse(row.nodes().contains { $0.identifier?.hasSuffix(".star") == true }, "a row with no star shows one")
    }

    func testAStarredRowSaysStarredInWordsAndTheStarIsTappable() async throws {
        var taps = 0
        let row = try mount(rowView(star: .init(isStarred: true, action: { taps += 1 })))
        defer { row.close() }
        let details = try await row.waitForNode("the row's details button") { $0.identifier == "margins.row.x" }
        XCTAssertTrue(details.label?.contains("Starred") == true, "the details read \(details.label ?? "nil")")
        XCTAssertTrue(row.activate { $0.identifier == "margins.row.x.star" })
        XCTAssertEqual(taps, 1)
    }

    func testAnUnstarredRowDoesNotSayStarred() async throws {
        let row = try mount(rowView(star: .init(isStarred: false, action: {})))
        defer { row.close() }
        let details = try await row.waitForNode("the row's details button") { $0.identifier == "margins.row.x" }
        XCTAssertFalse(details.label?.contains("Starred") == true, "the details read \(details.label ?? "nil")")
        XCTAssertTrue(details.label?.contains("My Margin") == true)
    }

    /// The screen shows only an icon for "My Margin" now (owner, 2026-12-01); VoiceOver still reads whose Margin it is,
    /// the words and the place, in that order.
    func testVoiceOverStillReadsWhoseMarginTheWordsAndThePlace() async throws {
        let row = try mount(rowView(star: nil))
        defer { row.close() }
        let details = try await row.waitForNode("the row's details button") { $0.identifier == "margins.row.x" }
        XCTAssertEqual(details.label, "My Margin, A Margin worth sending, 00:01")
    }

    /// A friend's row has no star parameter at all: it reads exactly as before.
    func testAFriendsRowHasNoStar() async throws {
        let row = try mount(AnyView(PlaybackMarginRowView(title: "From Sam", detail: "00:01", isShared: true, identifier: "margins.shared.row.x",
                                                          showDetails: {}, play: {})))
        defer { row.close() }
        _ = try await row.waitForNode("the play button") { $0.identifier == "margins.shared.row.x.play" }
        XCTAssertFalse(row.nodes().contains { $0.identifier?.hasSuffix(".star") == true })
    }

    /// At every text size the words take the full row (#5301) and the star and Play sit at the trailing end of the
    /// place line above them, the star first (owner, 2026-12-01). On a line of their own under the words they added about
    /// 44 pt of empty height to every row; here they stay inside the row, centred near its top, with 44 pt targets.
    func testTheWordsTakeTheFullRowAndTheControlsSitInTheHeaderLine() async throws {
        for textSize in [DynamicTypeSize.large, .xxxLarge, .accessibility5] {
            let row = try mount(rowView(star: .init(isStarred: false, action: {})), textSize: textSize)
            defer { row.close() }
            let details = try await row.waitForNode("the row's details button") { $0.identifier == "margins.row.x" }
            let star = try await row.waitForNode("the star") { $0.identifier == "margins.row.x.star" }
            let play = try await row.waitForNode("the play button") { $0.identifier == "margins.row.x.play" }
            XCTAssertGreaterThanOrEqual(details.frame.width, 390 - 1, "at \(textSize) the words are \(details.frame.width) pt wide")
            for (name, control) in [("the star", star), ("Play", play)] {
                assertInHeaderLine(control.frame, of: details.frame, "at \(textSize) \(name)")
            }
            XCTAssertEqual(star.frame.midY, play.frame.midY, accuracy: 1, "at \(textSize) the star and Play share a line")
            XCTAssertLessThan(star.frame.maxX, play.frame.minX + 1, "at \(textSize) the star comes before Play")
            XCTAssertGreaterThanOrEqual(play.frame.maxX, 390 - 1, "at \(textSize) Play left the trailing edge (\(play.frame))")
            XCTAssertAtLeastPoints(play.frame.height, TapTarget.minimum, "at \(textSize) Play is \(play.frame.height) pt tall")
            XCTAssertAtLeastPoints(star.frame.height, TapTarget.minimum, "at \(textSize) the star is \(star.frame.height) pt tall")
        }
    }

    /// A friend's row has no star; its words take the full row too, with Play alone at the end of its header line.
    func testAFriendsRowPutsPlayInTheHeaderLine() async throws {
        let row = try mount(AnyView(PlaybackMarginRowView(title: "From Sam", detail: "00:01", isShared: true, identifier: "margins.shared.row.x",
                                                          showDetails: {}, play: {})))
        defer { row.close() }
        let details = try await row.waitForNode("the details button") { $0.identifier == "margins.shared.row.x" }
        let play = try await row.waitForNode("the play button") { $0.identifier == "margins.shared.row.x.play" }
        XCTAssertGreaterThanOrEqual(details.frame.width, 390 - 1, "the words are \(details.frame.width) pt wide")
        assertInHeaderLine(play.frame, of: details.frame, "Play")
        XCTAssertGreaterThanOrEqual(play.frame.maxX, 390 - 1, "Play left the trailing edge (\(play.frame))")
    }

    /// Now's recent Margins under a text item have a star and no Play. They share `MarginControlsInHeader`, so the star
    /// sits at the end of their place line over full-width words too.
    func testARecentMarginRowWithOnlyAStarPutsItInTheHeaderLine() async throws {
        let view = AnyView(MarginControlsInHeader { inset in
            Button {} label: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("12:04 · Tue").font(.caption).marginHeaderLine(trailingInset: inset)
                    Text("A recent Margin under the player, long enough to wrap onto a second line of the row")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityIdentifier("playback.now.recent.x")
        } controls: {
            MarginShareStarButton(isStarred: false, title: "A recent Margin", identifier: "playback.now.recent.x.star", action: {})
        })
        let row = try mount(view)
        defer { row.close() }
        let details = try await row.waitForNode("the words") { $0.identifier == "playback.now.recent.x" }
        let star = try await row.waitForNode("the star") { $0.identifier == "playback.now.recent.x.star" }
        XCTAssertGreaterThanOrEqual(details.frame.width, 390 - 1, "the words are \(details.frame.width) pt wide")
        assertInHeaderLine(star.frame, of: details.frame, "the star")
        XCTAssertGreaterThanOrEqual(star.frame.maxX, 390 - 1, "the star left the trailing edge (\(star.frame))")
        XCTAssertAtLeastPoints(star.frame.height, TapTarget.minimum, "the star is \(star.frame.height) pt tall")
    }

    /// A control in the header line is centred in the top part of the words, never under them, and its 44 pt target
    /// reaches at most 10 pt above them, into the row's top padding.
    private func assertInHeaderLine(_ control: CGRect, of words: CGRect, _ name: String, line: UInt = #line) {
        XCTAssertLessThan(control.midY - words.minY, words.height / 2, "\(name) (\(control)) is not in the top line of the words (\(words))", line: line)
        XCTAssertGreaterThanOrEqual(control.minY, words.minY - 10 - 1, "\(name) (\(control)) reaches above the row (\(words))", line: line)
        XCTAssertLessThan(control.maxY, words.maxY, "\(name) (\(control)) sits under the words (\(words))", line: line)
    }

    func testTheSpokenTitleIsCutAtSixtyCharacters() {
        let long = String(repeating: "a", count: 90)
        XCTAssertEqual(MarginShareStarButton.accessibilityLabel(title: long), "Star for sharing: " + String(repeating: "a", count: 60))
        XCTAssertEqual(MarginShareStarButton.accessibilityLabel(title: "  short \n"), "Star for sharing: short")
        XCTAssertEqual(MarginShareStarButton.accessibilityValue(isStarred: true), "Starred")
        XCTAssertEqual(MarginShareStarButton.accessibilityValue(isStarred: false), "Not starred")
    }

    // MARK: -

    private func rowView(star: PlaybackMarginRowView.Star?) -> AnyView {
        AnyView(PlaybackMarginRowView(title: "A Margin worth sending", detail: "00:01", isShared: false, identifier: "margins.row.x",
                                      star: star, showDetails: {}, play: {}))
    }

    private func mount(_ view: AnyView, textSize: DynamicTypeSize = .large, width: CGFloat = 390) throws -> MountedTree {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first { $0.isKeyWindow }
        let host = UIHostingController(rootView: AnyView(view.environment(\.dynamicTypeSize, textSize)))
        host.safeAreaRegions = []
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: width, height: 844)
        window.rootViewController = host
        window.makeKeyAndVisible()
        return MountedTree(window: window, previousKeyWindow: previousKeyWindow)
    }
}
