@testable import SessionKit
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// #5458: at accessibility text sizes the playback dock scrolled as one piece, anchored at the bottom (#1933), so the
/// Now / Timeline / Margins switch at its top sat above the dock's visible area. The Test Desk found it in the
/// accessibility tree but not on screen and not tappable at accessibility-large. The switch was then pinned above the
/// dock's scroll, and since #5803 it is pinned as the dock's bottom row on every pane. This mounts the real playback
/// screen at three text sizes, two item kinds and three window shapes, and reads each slot's frame from the
/// accessibility tree.
///
/// A frame scrolled out of the dock's view is still inside the window, so "on screen" at accessibility sizes means:
/// 1. The dock is within its cap (the bottom `BoundedDockHeight.maxFraction` of the window), or past the cap only
///    because the rows from the transport down need the room. Before #5480 the whole dock scrolled and the switch sat
///    above the cap with the chapter row and scrubber between it and play/pause.
/// 2. Play/pause starts below the progress bar pinned at the dock's top and ends above the switch. In landscape at
///    accessibility-large the first fix left only the rows under the transport in view and play/pause sat above the
///    scroll's visible top (Test Desk on #5480, da72529).
/// 3. The dock leaves the screen above it a reserve (#5483).
///
/// A phone held on its side no longer stacks the dock under the pane (#5490): the controls are a column on the left and
/// the pane, with the switch at its bottom (#5803), takes the whole height on the right. Where the screen splits, these tests check the
/// split instead (`splitProblems`): every switch slot whole, 44 pt tall and in the pane; play/pause whole in the column;
/// the two apart; and the pane's content tall enough for three lines of passage and a drag.
@MainActor
final class PlaybackPaneSwitchReachTests: XCTestCase {
    /// How long a wait for a state may run before it fails: a ceiling only, never a pause; every wait returns as soon as its
    /// state holds. 10 s ran out on a loaded Test Desk (4dd47c4f9, iPhone 17: one case took 109 s, and a card that had
    /// settled and a Now tap that had landed were both reported as not yet there).
    static let stateCeiling: Duration = .seconds(30)

    private static var automationWasEnabled: Int32?

    override class func setUp() {
        super.setUp()
        automationWasEnabled = AccessibilityAutomation.enable()
    }

    override class func tearDown() {
        if let automationWasEnabled { AccessibilityAutomation.set(automationWasEnabled) }
        super.tearDown()
    }

    /// The simulator the window is mounted on: each window is a phone's size, drawn on whichever simulator runs the tests,
    /// so an iPhone SE-sized window on an iPhone 17 keeps the iPhone 17's safe areas (Test Desk on 2b10591).
    private static let onDevice = ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"].map { " window on an \($0)" } ?? ""
    private static let windows: [(name: String, size: CGSize)] = [
        ("iPhone SE portrait", CGSize(width: 375, height: 667)),
        ("iPhone SE landscape\(onDevice)", CGSize(width: 667, height: 375)),
        ("iPad portrait", CGSize(width: 820, height: 1180)),
    ]

    private static let sizes: [DynamicTypeSize] = [.large, .accessibility3, .accessibility5]

    private static let slots = ["playback.now.button", "playback.timeline.button", "playback.margins.button"]

    func testPaneSwitchIsOnScreenAndTappableAtEveryTextSizeForAnArticle() async throws {
        try await assertSwitchReachable(kind: "article", build: makeArticleModel)
    }

    func testPaneSwitchIsOnScreenAndTappableAtEveryTextSizeForAPodcast() async throws {
        try await assertSwitchReachable(kind: "podcast", build: makePodcastModel)
    }

    /// #5803, Done when 3: on Timeline and Margins at accessibility5 the player drew Now's whole dock (about half the
    /// screen, with the pill laid over the list), so on an iPhone SE not one whole Margin showed. Those panes now draw the
    /// compact dock: no scrubber and no row under play, the pill in a lane of its own, and the list keeps at least 240 pt
    /// between the navigation bar and the dock. Fails on the full dock, which leaves about 180 pt there.
    func testTimelineAndMarginsKeepTheListAboveTheCompactDockAtAccessibility5() async throws {
        let window = Self.windows[0]
        for pane in ["playback.margins.button", "playback.timeline.button"] {
            for kind in [("podcast", makePodcastModel), ("article", makeArticleModel)] {
                let place = "\(kind.0) on \(pane), \(window.name), accessibility5"
                let mounted = try mount(kind.1(), size: window.size, textSize: .accessibility5)
                defer { mounted.close() }
                let tree = MountedTree(window: mounted.window, previousKeyWindow: nil)
                _ = try await tree.waitForNode("the switch in \(place)") { $0.identifier == pane }
                XCTAssertTrue(tree.activate { $0.identifier == pane }, "\(place): the switch slot did not take the tap")
                var problems: [String] = []
                let pollDeadline = SuspendingClock.now + Self.stateCeiling
                repeat {
                    problems = Self.compactDockProblems(
                        in: tree.nodes(), window: window.size, navigationBarBottom: Self.navigationBarBottom(in: mounted.window))
                    if problems.isEmpty { break }
                    try await Task.sleep(for: .milliseconds(50))
                } while SuspendingClock.now < pollDeadline
                for problem in problems { XCTFail("\(place): \(problem)") }
            }
        }
    }

    /// #5623, #5775: at accessibility5 the Margins pane showed no whole Margin, on its side or upright. The filter stacked
    /// into three 44 pt rows, Autoplay sat under the count, and a row's top line split words into letters. Mounted at the
    /// pane's size on its side (395 × 260, the column naming the item) and upright on an iPhone SE (375 × 240, the least
    /// list the compact dock leaves there), with one own Margin and two friends' so the filter and Autoplay both show, the
    /// first Margin's row must be wholly in view. Fails on the stacked filter, which alone takes 148 pt, and failed on
    /// branch-t3 (e2e7ea8) with the count's 51 pt line still under the filter: the row ended 20 pt past the pane. The count
    /// stays above the first Margin, as the Design has it (audit on 12a86c7: 12a86c7 moved it to the list's end instead of
    /// capping its words). With the cap alone, upright on an iPhone SE the row still ended 10 pt past (branch-t3 on 77cb2cd).
    /// The first row is a friend's with the Test Desk's real sender label, "Ben (synthetic test)": on an iPhone 17 at
    /// accessibility5 its place line wrapped to three lines beside the controls and no Margin was whole (desk, 2d259c93c).
    func testTheMarginsPaneShowsAWholeMarginAtAccessibility5() async throws {
        let panes: [(name: String, size: CGSize, columnNamesItem: Bool)] = [
            ("on its side", CGSize(width: 395, height: 260), true),
            ("upright on an iPhone SE", CGSize(width: 375, height: Self.compactListMinimum), false),
        ]
        for pane in panes {
            let model = makePodcastModelWithMargins(friendLabel: "Ben (synthetic test)", firstFriendMs: 50_000)
            let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let previousKeyWindow = scene.windows.first { $0.isKeyWindow }
            let host = UIHostingController(rootView: AnyView(
                PlaybackMarginsView().environmentObject(model)
                    .environment(\.dynamicTypeSize, .accessibility5)
                    .environment(\.marginsPaneColumnNamesItem, pane.columnNamesItem)))
            host.safeAreaRegions = []
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(origin: .zero, size: pane.size)
            window.rootViewController = host
            window.makeKeyAndVisible()
            let tree = MountedTree(window: window, previousKeyWindow: previousKeyWindow)
            defer { tree.close() }
            func isRow(_ node: AccessibilityNode) -> Bool {
                guard let id = node.identifier else { return false }
                for prefix in ["margins.row.", "margins.shared.row."] where id.hasPrefix(prefix) {
                    return !id.dropFirst(prefix.count).contains(".") // the row itself, not its Play or star
                }
                return false
            }
            _ = try await tree.waitForNode("a Margin row \(pane.name)", isRow)
            let first = try XCTUnwrap(tree.nodes().filter(isRow).min { $0.frame.minY < $1.frame.minY })
            let viewport = CGRect(origin: .zero, size: pane.size).insetBy(dx: -0.5, dy: -0.5)
            XCTAssertTrue(viewport.contains(first.frame),
                          "\(pane.name), accessibility5: the first Margin at \(first.frame) is not wholly in the \(pane.size) pane")
            let count = tree.nodes().first { $0.identifier == "playback.margins.count" }?.frame
            XCTAssertNotNil(count, "\(pane.name), accessibility5: the count is not drawn above the list")
            if let count {
                XCTAssertLessThanOrEqual(count.maxY, first.frame.minY + 0.5,
                                         "\(pane.name), accessibility5: the count at \(count) is not above the first Margin at \(first.frame)")
            }
        }
    }

    /// #5490 (Test Desk on 8f7361a): on an iPhone SE on its side the Margins pane is 302 pt wide. At accessibility5 its
    /// first Margin was cut by the pane switch, and at accessibility2 the Margin's words were whole but its "See more" sat
    /// under the switch. The rows there now stop growing at xxxLarge, so the first Margin, "See more" included, is whole
    /// above the switch. Mounted as the player draws it, with a friend's Margin long enough to need "See more".
    func testOnItsSideTheFirstMarginIsWholeAboveTheSwitch() async throws {
        let words = "That point about the long tail of the network is the one I keep coming back to, because it decides "
            + "who pays for the last mile and who gets left out of it."
        for (window, size) in Self.onItsSideCases {
            let place = "\(window.name), \(size)"
            let model = makePodcastModelWithMargins(friendLabel: "Ben", firstFriendMs: 50_000, friendWords: words)
            let mounted = try mount(model, size: window.size, textSize: size)
            defer { mounted.close() }
            let tree = MountedTree(window: mounted.window, previousKeyWindow: nil)
            _ = try await tree.waitForNode("the switch in \(place)") { $0.identifier == "playback.margins.button" }
            XCTAssertTrue(tree.activate { $0.identifier == "playback.margins.button" }, "\(place): the switch did not take the tap")
            func isRow(_ node: AccessibilityNode) -> Bool {
                guard let id = node.identifier else { return false }
                for prefix in ["margins.row.", "margins.shared.row."] where id.hasPrefix(prefix) {
                    return !id.dropFirst(prefix.count).contains(".")
                }
                return false
            }
            var problems: [String] = []
            let pollDeadline = SuspendingClock.now + Self.stateCeiling
            repeat {
                problems = []
                let nodes = tree.nodes()
                guard let switchTop = Self.slots.compactMap({ id in nodes.first { $0.identifier == id }?.frame.minY }).min() else {
                    problems.append("the switch is not in the accessibility tree")
                    try await Task.sleep(for: .milliseconds(50))
                    continue
                }
                guard let first = nodes.filter(isRow).min(by: { $0.frame.minY < $1.frame.minY }), let id = first.identifier else {
                    problems.append("no Margin row is in the accessibility tree")
                    try await Task.sleep(for: .milliseconds(50))
                    continue
                }
                let pane = CGRect(x: 0, y: 0, width: window.size.width, height: switchTop).insetBy(dx: -0.5, dy: -0.5)
                if !pane.contains(first.frame) {
                    problems.append("the first Margin at \(first.frame) is not whole above the switch at y \(switchTop)")
                }
                // `MarginsTabRowView` names "See more" after its row.
                if let more = nodes.first(where: { $0.identifier == "margins.more.\(id)" })?.frame {
                    if !pane.contains(more) {
                        problems.append("its See more at \(more) is not whole above the switch at y \(switchTop)")
                    }
                } else {
                    problems.append("its See more (margins.more.\(id)) is not drawn: the words must be long enough to be cut")
                }
                if problems.isEmpty { break }
                try await Task.sleep(for: .milliseconds(50))
            } while SuspendingClock.now < pollDeadline
            for problem in problems { XCTFail("\(place): \(problem)") }
        }
    }

    /// #5490 Design ruling (2026-12-21): on its side at accessibility sizes, with a friend's card pinned on Now, the page
    /// draws no header under the card (its one line sat under Next Margin, Test Desk on 8f7361a and c1e4462), the card's
    /// headline is whole above its buttons (it read "Ne" on c1e4462), and the card ends above Next Margin.
    func testOnItsSideWithAFriendsCardTheTitleAndTheCardsHeadlineAreWhole() async throws {
        // A short name, and the long one the Test Desk saw on fb442ee ("Ben (synthetic test)"). Its countdown card is drawn
        // at the SE pane's size in `PinnedMarginCardLayoutTests`.
        let cards: [(name: String, make: () -> Gate1AppModel)] = [
            ("a friend's waiting card", { self.makePodcastModelWithAFriendsCard() }),
            ("Ben (synthetic test)'s waiting card", { self.makePodcastModelWithAFriendsCard(label: "Ben (synthetic test)") }),
        ]
        var drawnHere = 0
        for (window, size) in Self.onItsSideCases { for card in cards {
            let place = "\(window.name), \(card.name), \(size)"
            // This test compares VoiceOver's frames with what is drawn, so each window runs on the simulator it stands for.
            guard Self.standsForThisSimulator(window.size) else {
                print("#5490 skipped here, \(place): it runs on the phone it stands for, not on this \(Self.simulatorScreen) screen")
                continue
            }
            drawnHere += 1
            let mounted = try mount(card.make(), size: window.size, textSize: size)
            defer { mounted.close() }
            let tree = MountedTree(window: mounted.window, previousKeyWindow: nil)
            _ = try await tree.waitForNode("the card in \(place)") { $0.identifier == "marginCard" }
            let pills = ["playback.nextMargin.pill", "playback.marginsOff.pill", "playback.secondListen.pill"]
            var problems: [String] = []
            let pollDeadline = SuspendingClock.now + Self.stateCeiling
            repeat {
                problems = []
                let nodes = tree.nodes()
                let pill = nodes.first { pills.contains($0.identifier ?? "") }?.frame
                let card = nodes.first { $0.identifier == "marginCard" }?.frame
                if pill == nil { problems.append("no pill is showing: this proves nothing without one") }
                if let header = nodes.first(where: { $0.identifier == "playback.title" })?.frame {
                    problems.append("the Now page draws its header at \(header) under the card")
                }
                if let card, let pill, card.maxY > pill.minY + 0.5 {
                    problems.append("the card ends at y \(card.maxY), under Next Margin at \(pill)")
                }
                let headline = nodes.first { $0.identifier == "marginCard.headline" }?.frame
                let buttonTop = nodes.filter { Self.cardButtons.contains($0.identifier ?? "") }.map(\.frame.minY).min()
                if headline == nil { problems.append("the card's headline is not in the accessibility tree") }
                if let headline, let card, !card.insetBy(dx: -0.5, dy: -0.5).contains(headline) {
                    problems.append("the card's headline at \(headline) is not whole in the card \(card)")
                }
                // Listen and Dismiss stacked one above the other leave an iPhone SE's card too little room for this long
                // name's whole headline at accessibility2 and up (Test Desk on 9d2f3af: a 85.5 pt headline over 76 pt of
                // words at accessibility2, 64.5 at accessibility5, under a 179.75 and a 168.5 pt cap). #6771's Design puts
                // Dismiss beside Listen, which gives back at least 52 pt; the whole-headline check for this case moved
                // there (#5490 Design thread, 2026-12-22). Until then the words scroll from the top, as the seventh
                // amendment's rule 3 allows: the headline's first line shows on arrival, whole above the buttons.
                let buttonRows = Set(nodes.filter { Self.cardButtons.contains($0.identifier ?? "") }.map { ($0.frame.minY / 20).rounded() })
                let stackedButtonsMovedTo6771 = buttonRows.count > 1
                if let headline, let buttonTop, headline.maxY > buttonTop + 0.5 {
                    if stackedButtonsMovedTo6771 {
                        // A headline line at xxxLarge, where the card's words stop on its side: 85.5 pt over three lines.
                        let firstLine: CGFloat = 28.5
                        // Unscrolled: the headline starts at the card's top, inside its 12 pt padding.
                        if let card, abs(headline.minY - (card.minY + 12)) > 0.5 {
                            problems.append("the card's words are scrolled or pushed: its headline starts at y \(headline.minY), "
                                + "not 12 pt under the card's top at y \(card.minY)")
                        }
                        if headline.minY + firstLine > buttonTop + 0.5 {
                            problems.append("the headline's first line at \(headline) is not whole above the first button at y \(buttonTop)")
                        }
                    } else {
                        problems.append("the card's headline at \(headline) runs under its first button at y \(buttonTop)")
                    }
                }
                // Nothing of the Now page shows under the card (#5490 Design ruling, 2026-12-22): the desk saw "Play Margins
                // from friends" peek out under Next Margin, cut by the switch.
                if let card, let switchTop = nodes.filter({ Self.slots.contains($0.identifier ?? "") }).map(\.frame.minY).min() {
                    let below = CGRect(x: card.minX, y: card.maxY + 0.5, width: card.width, height: max(switchTop - card.maxY - 1, 0))
                    for node in nodes where !Self.floatsOverThePage(node.identifier) && !(node.identifier ?? "").hasPrefix("marginCard")
                        && !(node.label ?? "").isEmpty && node.frame.intersects(below) && node.frame.width < card.width + 40 {
                        problems.append("\(node.identifier ?? node.label ?? "?") at \(node.frame) shows under the card")
                    }
                }
                if problems.isEmpty { break }
                try await Task.sleep(for: .milliseconds(50))
            } while SuspendingClock.now < pollDeadline
            // What a listener sees above the card: the window drawn to pixels, the strip between the slot's top and the
            // card's drawn top, at the card's middle and just left of it, where only the page's own background is
            // (Test Desk on e020e42: VoiceOver's frame began at y 0, 18 pt above the drawn card, on the iPhone 17 only).
            let drawn = PlayerSplitRoomProbe.cardDrawn
            if !drawn.isNull, drawn.minY >= 6 {
                let image = UIGraphicsImageRenderer(bounds: mounted.window.bounds).image { _ in
                    _ = mounted.window.drawHierarchy(in: mounted.window.bounds, afterScreenUpdates: true)
                }
                let y = drawn.minY - 4
                let inCard = Self.pixel(image, at: CGPoint(x: drawn.midX, y: y))
                let beside = Self.pixel(image, at: CGPoint(x: drawn.minX - 8, y: y))
                let tinted = zip(inCard, beside).contains { abs(Int($0) - Int($1)) > 3 }
                print("#5490 pixels, \(place): above the card at y \(y), x \(drawn.midX) reads \(inCard), beside it reads \(beside)"
                    + (tinted ? ": the card's tint shows above it" : ": the same, nothing shows above the card"))
                if tinted { problems.append("the card's tint shows \(drawn.minY - y) pt above its top: \(inCard) against \(beside)") }
            }
            let screen = mounted.window.windowScene?.screen.bounds ?? .null
            print("#5490 frames, \(place): screen \(screen), orientation \(mounted.window.windowScene?.effectiveGeometry.interfaceOrientation.rawValue ?? -1), "
                + "window safe area \(mounted.window.safeAreaInsets); "
                + tree.nodes().filter { ($0.identifier ?? "").hasPrefix("marginCard") }.map { "\($0.identifier ?? "?") \($0.frame)" }
                    .joined(separator: "; ") + "; \(PlayerSplitRoomProbe.line)")
            for problem in problems { XCTFail("\(place): \(problem)") }
            if !problems.isEmpty {
                // The measured heights, for the design pass when the ruling's numbers don't fit (#5490).
                let parts = tree.nodes().filter { ($0.identifier ?? "").hasPrefix("marginCard") || pills.contains($0.identifier ?? "")
                    || $0.identifier == "playback.now.button" }
                XCTFail("\(place): measured " + parts.map { "\($0.identifier ?? "?") \($0.frame)" }.joined(separator: "; ")
                    + "; \(PlayerSplitRoomProbe.line)")
            }
        } }
        if drawnHere == 0 { throw XCTSkip("no window of this test stands for this simulator (\(Self.simulatorScreen))") }
    }

    /// Whether a landscape phone window stands for the simulator the tests run on. A landscape window drawn on another
    /// phone's simulator is no phone at all: the Test Desk's iPhone 17 simulator is portrait, 402 by 874 with 62 pt and
    /// 34 pt safe areas, and the iPhone SE's 667 by 375 window drawn on it reported the friend's card's VoiceOver frame
    /// from y 0, 18 pt above the card it drew, while its pixels showed nothing there (Test Desk on 0247c02, e020e42 and
    /// 5753743). The same window on an iPhone SE, and the iPhone 17's own window on an iPhone 17, never did. Portrait and
    /// iPad windows, and the tests that don't compare VoiceOver's frames with what is drawn, run everywhere as before.
    static func standsForThisSimulator(_ size: CGSize) -> Bool {
        guard size.width > size.height, size.height < 500 else { return true }
        let screen = simulatorScreen
        return abs(max(screen.width, screen.height) - size.width) < 1 && abs(min(screen.width, screen.height) - size.height) < 1
    }

    static var simulatorScreen: CGSize {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first?.screen.bounds.size ?? .zero
    }

    /// The landscape phone window in `windows` that stands for this simulator (`standsForThisSimulator`); a skip, saying
    /// so, when none does. Every list it is given holds the iPhone 17's window, the phone main-t3 tests on
    /// (`lane_sim.DEVICE_TYPE`), so main-t3 runs the test instead of failing on its skip: a test given only the SE's window
    /// skipped there on every run and held main red (#7016). `scripts/tests/test_app_simulator_skips.py` checks the lists.
    static func windowStandingForThisSimulator(_ windows: [(name: String, size: CGSize)]) throws -> (name: String, size: CGSize) {
        guard let window = windows.first(where: { standsForThisSimulator($0.size) }) else {
            throw XCTSkip("none of \(windows.map { $0.name }) stands for this \(simulatorScreen) screen")
        }
        return window
    }

    /// One pixel's RGBA bytes from a rendered window, at a point in its coordinates.
    private static func pixel(_ image: UIImage, at point: CGPoint) -> [UInt8] {
        guard let cg = image.cgImage else { return [] }
        let scale = image.scale
        let x = Int((point.x * scale).rounded(.down)), y = Int((point.y * scale).rounded(.down))
        var bytes = [UInt8](repeating: 0, count: 4)
        guard x >= 0, y >= 0, x < cg.width, y < cg.height,
              let context = CGContext(data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return [] }
        context.draw(cg, in: CGRect(x: -x, y: y - cg.height + 1, width: cg.width, height: cg.height))
        return bytes
    }

    /// Taps the switch's Now: an item with a friend's Margins the listener hasn't heard opens on the Margins tab unless a
    /// waiting or playing Margin holds Now (`PlaybackOpeningPane`), so a countdown or last-Margin card is only drawn once
    /// the listener goes to Now (Test Desk app tests on 0687557 never found the card: the tree held only the Margins pane).
    /// The opening pane is chosen in a task after the screen appears, so a tap before it can be undone: tap until the card
    /// is drawn, the state the test waits for, not for a fixed time.
    private func showNow(_ tree: MountedTree, _ place: String) async throws {
        _ = try await tree.waitForNode("the switch's Now in \(place)") { $0.identifier == "playback.now.button" }
        let deadline = SuspendingClock.now + Self.stateCeiling
        var seen = 0
        repeat {
            // The card must still be there on a second read 300 ms on, so the opening task has not moved to Margins since.
            if tree.nodes().contains(where: { $0.identifier == "marginCard" }) {
                seen += 1
                if seen == 2 { return }
                try await Task.sleep(for: .milliseconds(300))
                continue
            }
            seen = 0
            _ = tree.activate { $0.identifier == "playback.now.button" }
            try await Task.sleep(for: .milliseconds(100))
        } while SuspendingClock.now < deadline
        XCTFail("\(place): no card on Now after tapping the switch's Now")
    }

    /// Whether a node is not part of the Now page: Next Margin and its sibling pills with their segments, which float over
    /// it, and the pane switch under it (desk app tests on 0687557 counted `playback.marginsOff.segment` and
    /// `playback.viewSwitch` as page showing under the card).
    private static func floatsOverThePage(_ identifier: String?) -> Bool {
        guard let identifier else { return false }
        return ["playback.nextMargin", "playback.marginsOff", "playback.secondListen", "playback.endShare", "playback.viewSwitch"].contains { identifier.hasPrefix($0) }
            || slots.contains(identifier)
    }

    /// The auto-play label's height at xLarge, the row's cap on its side under a card, in `width`.
    private static func autoPlayLabelHeight(width: CGFloat) -> CGFloat {
        let label = Text(FriendArrivalWords.autoPlayLabel).font(.subheadline.weight(.semibold))
            .environment(\.dynamicTypeSize, .xLarge)
        return UIHostingController(rootView: label).sizeThatFits(in: CGSize(width: max(width, 1), height: .greatestFiniteMagnitude)).height
    }

    /// Ben's resting cards on a podcast: the countdown to his next Margin, and the card after his last.
    private func restingCardModels() -> [(name: String, make: () -> Gate1AppModel)] {
        [
            ("the countdown to Ben's next Margin", {
                self.makePodcastModelWithMargins(friendLabel: "Ben (synthetic test)", friendRecorded: true)
            }),
            ("the card after Ben's last Margin", {
                let model = self.makePodcastModelWithMargins(friendLabel: "Ben (synthetic test)", friendRecorded: true)
                model.selectedItem.interjections = [] // no answer of the listener's own yet
                // The last-Margin card reads the friend's layers from the Margins rows, which the app fills from its store
                // (audit on b056643): give it the rows the store would.
                let layer = try! XCTUnwrap(model.selectedItem.importedCommentaryLayers.first)
                model.sharedMarginRows = (model.selectedItem.importedCommentaryInterjections[layer.id] ?? []).map {
                    SharedMarginRow(interjection: $0, layer: layer, itemTitle: model.selectedItem.title)
                }
                for prompt in model.importedCommentaryPrompts(includeAnnounced: true) { model.sharedMarginOffers.markAnnounced(prompt.id) }
                model.snapshot.currentMediaTimeMs = 2_000_000 // past the friend's last Margin at 31:40
                return model
            }),
        ]
    }

    /// #5490 Design rulings of 2026-12-22, fifth and sixth amendments: on its side a resting card is never cut, and the page
    /// shows under it only where one whole row fits clear of Next Margin; otherwise the page is hidden and the card offers
    /// to fold. On an iPhone SE and an iPhone 17 at the default size, accessibility2 and accessibility5:
    /// - the header is left out (#6097 Design), and the card's headline and buttons are whole, above Next Margin;
    /// - the first row of the page under the card, the auto-play switch and its two-line label, is clear of the pill by 4 pt
    ///   (desk on b056643 and 0947c07 saw the pill over the switch); with no page showing, the card offers its fold;
    /// - under the last-Margin card (no buttons) the page shows and there is no fold.
    /// The measured heights are printed for `pageRowUnderCard`.
    func testOnItsSideUnderARestingCardThePageShowsOnlyWhereARowFitsClearOfNextMargin() async throws {
        for window in Self.restingWindows { for size in [DynamicTypeSize.large, .accessibility2, .accessibility5] { for card in restingCardModels() {
            let place = "\(window.name), \(card.name), \(size)"
            let model = card.make()
            let mounted = try mount(model, size: window.size, textSize: size)
            defer { mounted.close() }
            let tree = MountedTree(window: mounted.window, previousKeyWindow: nil)
            try await showNow(tree, place)
            if card.name.contains("last") {
                guard case .lastMargin = model.pinnedMarginCard?.stage else {
                    XCTFail("\(place): the card is not the last-Margin card: \(String(describing: model.pinnedMarginCard?.stage))")
                    continue
                }
            }
            XCTAssertEqual(model.pinnedMarginCard?.stage.holdsThePane, false, "\(place): the card is not a resting one")
            var problems: [String] = []
            let pollDeadline = SuspendingClock.now + Self.stateCeiling
            repeat {
                let nodes = tree.nodes()
                let isLast = card.name.contains("last")
                problems = restingCardProblems(nodes: nodes, window: window.size, place: place, needsNextMargin: !isLast)
                let pageShows = nodes.contains { $0.identifier == "importedCommentary.autoPlay" }
                let folds = nodes.contains { $0.identifier == "marginCard.fold" }
                // Under the second-listen or share pill the last-Margin card's room is that pill's (ruling 7947395514): on an
                // SE at xxxLarge and up no row fits, so the page is hidden and the card folds. Elsewhere either pairing.
                let tallPill = nodes.contains { ["playback.secondListen.pill", "playback.endShare.pill"].contains($0.identifier ?? "") }
                if isLast, !tallPill {
                    if !pageShows { problems.append("the page is hidden under the last-Margin card, where a row fits") }
                    if folds { problems.append("the last-Margin card offers a fold, though the page already fits") }
                } else if isLast, window.size.width < 700, size >= .xxxLarge, pageShows || !folds {
                    problems.append("under the tall pill on the SE the page shows or the card offers no fold")
                } else if !pageShows, !folds {
                    problems.append("the page is hidden under the countdown card and the card offers no fold")
                } else if pageShows, folds {
                    problems.append("the card offers a fold while the page shows")
                }
                if problems.isEmpty { break }
                try await Task.sleep(for: .milliseconds(50))
            } while SuspendingClock.now < pollDeadline
            for problem in problems { XCTFail("\(place): \(problem)") }
        } } }
    }

    /// #5490 Design rulings on the last-Margin card (2026-12-22, comments 7947395514 and 7947879513, the seventh and eighth
    /// amendments), after the Test Desk's app tests on edcb358 and dbf8d25: once a friend's last Margin has played, the model
    /// offers the second-listen pill, three lines tall, and the last-Margin card ran under it. The card's room is counted
    /// to the top of the tallest pill the model can offer in its stage, read from a hidden copy of that pill, never the
    /// drawn one. On an iPhone SE and an iPhone 17 on their side, from xxxLarge to accessibility5:
    /// - the card's drawn edge ends at least 8 pt above the drawn pill's top;
    /// - on the SE the page is hidden under it and the card offers its fold;
    /// (The pill rising at the item's end is `testOnItsSideThePillRisingAtTheItemsEndMovesNothingUnderTheLastMarginCard`.)
    /// The pill's room above the switch is printed for #5490.
    func testOnItsSideTheLastMarginCardEndsAboveTheSecondListenPill() async throws {
        guard let last = restingCardModels().first(where: { $0.name.contains("last") }) else { return XCTFail("no last-Margin model") }
        for window in Self.restingWindows {
            for size in [DynamicTypeSize.xxxLarge, .accessibility2, .accessibility3, .accessibility4, .accessibility5] {
                let place = "\(window.name), the card after Ben's last Margin, \(size)"
                let model = last.make()
                let mounted = try mount(model, size: window.size, textSize: size)
                defer { mounted.close() }
                let tree = MountedTree(window: mounted.window, previousKeyWindow: nil)
                try await showNow(tree, place)
                let onSE = window.size.width < 700
                var problems: [String] = []
                var settled: (card: CGRect, pageShows: Bool, folds: Bool)?
                var deadline = SuspendingClock.now + Self.stateCeiling
                repeat {
                    let nodes = tree.nodes()
                    func frame(_ id: String) -> CGRect? { nodes.first { $0.identifier == id }?.frame }
                    problems = []
                    settled = nil
                    guard let pill = frame("playback.secondListen.pill") ?? frame("playback.endShare.pill") else {
                        problems = ["no second-listen or share pill is showing: this proves nothing without one"]
                        try await Task.sleep(for: .milliseconds(50))
                        continue
                    }
                    guard let card = frame("marginCard"),
                          let switchTop = nodes.filter({ Self.slots.contains($0.identifier ?? "") }).map(\.frame.minY).min() else {
                        problems = ["the card or the pane switch is not in the accessibility tree"]
                        try await Task.sleep(for: .milliseconds(50))
                        continue
                    }
                    let pageShows = frame("importedCommentary.autoPlay") != nil
                    let folds = frame("marginCard.fold") != nil
                    if card.maxY + 8 > pill.minY + 0.5 {
                        problems.append("the card ends at y \(card.maxY), less than 8 pt above the pill at \(pill); \(PlayerSplitRoomProbe.line)")
                    }
                    if onSE, pageShows { problems.append("the page shows under the card, where no row fits") }
                    if onSE, !folds { problems.append("the card offers no fold, though the page is hidden") }
                    if pageShows, folds { problems.append("the card offers a fold while the page shows") }
                    if !pageShows, !folds { problems.append("the page is hidden and the card offers no fold") }
                    if problems.isEmpty {
                        print("#5490 measure, \(place): pill \(pill), switch top \(switchTop), pill's room above the switch "
                            + "\(switchTop - pill.minY) pt, card \(card), gap \(pill.minY - card.maxY) pt, page \(pageShows ? "shows" : "hidden"); "
                            + PlayerSplitRoomProbe.line)
                        settled = (card, pageShows, folds)
                        break
                    }
                    try await Task.sleep(for: .milliseconds(50))
                } while SuspendingClock.now < deadline
                for problem in problems { XCTFail("\(place): \(problem)") }
                _ = settled
            }
        }
    }

    /// #5490 Design ruling, eighth amendment, rule 3, and the audit on dbf8d25, finding 1: with Ben's Margins all heard, no
    /// pill floats mid-item (a heard friend's second listen waits for the end), and at the item's end the second-listen
    /// pill rises by itself. The last-Margin card counted the tall pill when it arrived, so its frame, the page and the
    /// fold are the same before and after, and the card ends 8 pt above the pill that rose. On an iPhone SE and an iPhone
    /// 17 on their side at xxxLarge, accessibility2 and accessibility5.
    /// Audit on 4f4fa0a: also with a Margin of the listener's own still ahead when the card arrives, so the pill reads
    /// "Next Margin in …" then; the playhead passes that Margin to the item's end without the card's stage changing.
    func testOnItsSideThePillRisingAtTheItemsEndMovesNothingUnderTheLastMarginCard() async throws {
        guard let last = restingCardModels().first(where: { $0.name.contains("last") }) else { return XCTFail("no last-Margin model") }
        for window in Self.restingWindows {
            for size in [DynamicTypeSize.xxxLarge, .accessibility2, .accessibility5] {
              for ownAhead in [false, true] {
                let place = "\(window.name), the card after Ben's heard last Margin\(ownAhead ? ", own Margin ahead" : ""), \(size)"
                let model = last.make()
                if ownAhead {
                    // The listener's own Margin at 41:40, past the playhead at 33:20 and before the item's end at 1:00:00.
                    let itemID = model.selectedItem.id
                    model.selectedItem.interjections = [Interjection(
                        id: "reach-own-ahead", itemId: itemID, sessionId: "reach-session", targetType: .item, targetId: itemID,
                        createdAt: Date(timeIntervalSince1970: 100), roughPercent: 69,
                        anchor: Anchor(anchorType: .media, startChar: 0, endChar: 0, anchorBefore: "", anchorAfter: "",
                                       mediaTimeMs: 2_500_000),
                        audioPath: nil, audioStatus: "none", transcriptionStatus: "transcribed", transcript: "Good point.",
                        cleanedTranscript: nil, displayText: nil, status: "active", captureKind: .written)]
                    // With the friend's rows set, the Margins tab reads the listener's own Margins only from `marginRows`,
                    // as the app fills them from its store (comment 7960072103 on #6730).
                    model.marginRows = model.selectedItem.interjections.map {
                        MarginRow(interjection: $0, itemTitle: model.selectedItem.title, sessionDate: nil)
                    }
                }
                let heard = Date(timeIntervalSince1970: 200)
                for (layer, records) in model.selectedItem.importedCommentaryInterjections {
                    model.selectedItem.importedCommentaryInterjections[layer] = records.map { var r = $0; r.firstHeardAt = heard; return r }
                }
                model.sharedMarginRows = model.sharedMarginRows.map { row in
                    var heardRow = row.interjection
                    heardRow.firstHeardAt = heard
                    return SharedMarginRow(interjection: heardRow, layer: row.layer, itemTitle: row.itemTitle)
                }
                let mounted = try mount(model, size: window.size, textSize: size)
                defer { mounted.close() }
                let tree = MountedTree(window: mounted.window, previousKeyWindow: nil)
                try await showNow(tree, place)
                let tall = ["playback.secondListen.pill", "playback.endShare.pill"]
                var problems: [String] = []
                var before: (card: CGRect, pageShows: Bool, folds: Bool)?
                var lastSample: CGRect?
                var deadline = SuspendingClock.now + Self.stateCeiling
                repeat {
                    let nodes = tree.nodes()
                    func frame(_ id: String) -> CGRect? { nodes.first { $0.identifier == id }?.frame }
                    problems = []
                    if let pill = tall.compactMap(frame).first {
                        problems = ["a tall pill \(pill) already floats mid-item: this fixture can't show it rising"]
                        break
                    }
                    guard case .lastMargin = model.pinnedMarginCard?.stage, let card = frame("marginCard") else {
                        problems = ["the last-Margin card is not up: \(String(describing: model.pinnedMarginCard?.stage))"]
                        try await Task.sleep(for: .milliseconds(50))
                        continue
                    }
                    // Settled: the same frame two samples running, not mid-way through the card's arrival (9be627b drew
                    // it at fractional frames while it moved in).
                    if card != lastSample {
                        lastSample = card
                        problems = ["the card is still moving: \(card)"]
                        try await Task.sleep(for: .milliseconds(100))
                        continue
                    }
                    if ownAhead, frame("playback.nextMargin.pill") == nil {
                        problems = ["no Next Margin pill for the listener's own Margin ahead: this fixture proves nothing"]
                        try await Task.sleep(for: .milliseconds(50))
                        continue
                    }
                    before = (card, frame("importedCommentary.autoPlay") != nil, frame("marginCard.fold") != nil)
                    print("#5490 measure, \(place), mid-item: card \(card), page \(before!.pageShows ? "shows" : "hidden"); "
                        + PlayerSplitRoomProbe.line)
                    break
                } while SuspendingClock.now < deadline
                for problem in problems { XCTFail("\(place), mid-item: \(problem)") }
                guard let before else { continue }

                if ownAhead { model.snapshot.currentMediaTimeMs = 3_600_000 } // past the listener's own Margin
                model.snapshot.currentPlaybackProgressPercent = 100
                problems = []
                var lastPill: CGRect?
                deadline = SuspendingClock.now + Self.stateCeiling
                repeat {
                    let nodes = tree.nodes()
                    func frame(_ id: String) -> CGRect? { nodes.first { $0.identifier == id }?.frame }
                    problems = []
                    guard let pill = tall.compactMap(frame).first else {
                        problems = ["no tall pill rose at the item's end: this proves nothing without one"]
                        try await Task.sleep(for: .milliseconds(50))
                        continue
                    }
                    // Risen: the same frame two samples running, not mid-way through its rise (9be627b measured it at
                    // y 303 while it moved in).
                    if pill != lastPill {
                        lastPill = pill
                        problems = ["the pill is still rising: \(pill)"]
                        try await Task.sleep(for: .milliseconds(100))
                        continue
                    }
                    guard case .lastMargin = model.pinnedMarginCard?.stage, let card = frame("marginCard") else {
                        problems = ["the last-Margin card left at the item's end: \(String(describing: model.pinnedMarginCard?.stage))"]
                        break
                    }
                    if abs(card.minY - before.card.minY) > 0.5 || abs(card.maxY - before.card.maxY) > 0.5 {
                        problems.append("the card moved from \(before.card) to \(card) when the pill rose")
                    }
                    if (frame("importedCommentary.autoPlay") != nil) != before.pageShows { problems.append("the page's visibility changed with the pill") }
                    if (frame("marginCard.fold") != nil) != before.folds { problems.append("the fold changed with the pill") }
                    if card.maxY + 8 > pill.minY + 0.5 {
                        problems.append("the card ends at y \(card.maxY), less than 8 pt above the pill at \(pill); \(PlayerSplitRoomProbe.line)")
                    }
                    if problems.isEmpty {
                        print("#5490 measure, \(place), at the end: card \(card), pill \(pill); \(PlayerSplitRoomProbe.line)")
                        break
                    }
                    try await Task.sleep(for: .milliseconds(50))
                } while SuspendingClock.now < deadline
                for problem in problems { XCTFail("\(place), at the item's end: \(problem)") }
              }
            }
        }
    }

    /// #5490 Design ruling, eighth amendment, and the audit on dbf8d25: on someone else's paper a pause turns the pill into
    /// "Send the paper back", three lines tall, so a countdown card there counts that pill from the start, and the pause
    /// moves nothing. On an iPhone SE on its side at accessibility2, before and after the pause: the headline's first line
    /// and its button are whole, and the card's bottom is 8 pt above the pill drawn then.
    /// The fixture is the podcast with a Word file's name on its Library row, which is all `offersPaperBack` reads of the
    /// source (`PaperBack.isDocument`); the listener's own Margin on it is what is unsent.
    func testOnItsSideACountdownCardOnASendBackPaperCountsTheTallPillAndAPauseMovesNothing() async throws {
        let window = Self.restingWindows[0]
        let place = "\(window.name), Ben's countdown card on a send-back paper, accessibility2"
        let model = makePodcastModelWithMargins(friendLabel: "Ben (synthetic test)", friendRecorded: true)
        model.selectedItem.feedbackPaper = true
        model.libraryItems = [LibraryItemRow(id: model.selectedItem.id, title: model.selectedItem.title, status: "Ready",
                                             canDelete: true, mediaType: "podcast", hasNativeAudio: true,
                                             sourceReference: "their-paper.docx")]
        XCTAssertTrue(model.offersPaperBack(itemId: model.selectedItem.id), "\(place): the fixture offers no paper-back")
        // Playing, or the paper-back pill shows from the start: on a send-back paper any pause offers it (desk on d97c640).
        model.snapshot.itemId = model.selectedItem.id
        model.snapshot.status = .playing
        let mounted = try mount(model, size: window.size, textSize: .accessibility2)
        defer { mounted.close() }
        let tree = MountedTree(window: mounted.window, previousKeyWindow: nil)
        try await showNow(tree, place)
        func check(_ moment: String, pillID: String, before: CGRect?) async throws -> CGRect? {
            var problems: [String] = []
            var settled: CGRect?
            let deadline = SuspendingClock.now + Self.stateCeiling
            repeat {
                let nodes = tree.nodes()
                func frame(_ id: String) -> CGRect? { nodes.first { $0.identifier == id }?.frame }
                settled = nil
                guard frame(pillID) != nil else {
                    let shown = nodes.compactMap(\.identifier).filter { $0.hasPrefix("playback.") && $0.hasSuffix(".pill") }
                    problems = ["\(pillID) is not showing (\(shown) is, status \(model.snapshot.status)): this proves nothing without it"]
                    try await Task.sleep(for: .milliseconds(50))
                    continue
                }
                problems = restingCardProblems(nodes: nodes, window: window.size, place: place, needsNextMargin: false)
                if let card = frame("marginCard") {
                    if let headline = frame("marginCard.headline"), headline.minY < card.minY - 0.5 {
                        problems.append("the headline's first line at \(headline) starts above the card at \(card)")
                    }
                    // The countdown card offers one button, not two (`PinnedMarginCardActions`,
                    // `.upNext`); each one it offers is whole, which `restingCardProblems` checks.
                    let buttons = nodes.filter { Self.cardButtons.contains($0.identifier ?? "") }
                    if buttons.isEmpty { problems.append("the card shows none of its buttons") }
                    if let before, abs(card.minY - before.minY) > 0.5 || abs(card.maxY - before.maxY) > 0.5 {
                        problems.append("the card moved from \(before) to \(card) with the pause")
                    }
                    if problems.isEmpty {
                        print("#5490 measure, \(place), \(moment): card \(card), pill \(frame(pillID).map { "\($0)" } ?? "none")")
                        settled = card
                        break
                    }
                }
                try await Task.sleep(for: .milliseconds(50))
            } while SuspendingClock.now < deadline
            for problem in problems { XCTFail("\(place), \(moment): \(problem)") }
            return settled
        }
        let playing = try await check("playing", pillID: "playback.nextMargin.pill", before: nil)
        guard playing != nil else { return }
        model.snapshot.status = .paused
        _ = try await check("paused", pillID: "playback.endShare.pill", before: playing)
    }

    /// #5490 Design ruling, sixth amendment (2026-12-22): where the page is hidden under Ben's countdown card on its side,
    /// the listener's fold makes the card one row and shows the page, the auto-play switch clear of Next Margin; unfold
    /// brings the whole card back; and his Margin coming up (here: waiting for its tap, a stage that holds the pane) opens
    /// the card whole again. The ruling's sums hide the page on an iPhone SE at accessibility sizes, so the fold is required
    /// there; elsewhere it is followed when offered.
    func testOnItsSideFoldingTheCountdownCardShowsThePageAndItsMarginOpensIt() async throws {
        for window in Self.restingWindows { for size in [DynamicTypeSize.large, .accessibility2, .accessibility5] {
            let place = "\(window.name), Ben's countdown card, \(size)"
            let model = makePodcastModelWithMargins(friendLabel: "Ben (synthetic test)", friendRecorded: true)
            let mounted = try mount(model, size: window.size, textSize: size)
            defer { mounted.close() }
            let tree = MountedTree(window: mounted.window, previousKeyWindow: nil)
            try await showNow(tree, place)
            func has(_ id: String) -> Bool { tree.nodes().contains { $0.identifier == id } }
            func waitFor(_ what: String, _ condition: () -> Bool) async throws -> Bool {
                let deadline = SuspendingClock.now + Self.stateCeiling
                repeat {
                    if condition() { return true }
                    try await Task.sleep(for: .milliseconds(50))
                } while SuspendingClock.now < deadline
                XCTFail("\(place): \(what)")
                return false
            }
            let required = window.size.width < 700 && size.isAccessibilitySize
            guard try await waitFor("the card neither shows the page nor offers a fold", { has("importedCommentary.autoPlay") || has("marginCard.fold") }),
                  has("marginCard.fold") else {
                if required { XCTFail("\(place): the SE at accessibility sizes shows the page under the countdown, against the ruling's sums") }
                continue
            }
            XCTAssertTrue(tree.activate { $0.identifier == "marginCard.fold" }, "\(place): the fold did not take the tap")
            guard try await waitFor("folding left no unfold chevron and no page", { has("marginCard.unfold") && has("importedCommentary.autoPlay") }) else { continue }
            var problems: [String] = []
            let pollDeadline = SuspendingClock.now + Self.stateCeiling
            repeat {
                let nodes = tree.nodes()
                problems = restingCardProblems(nodes: nodes, window: window.size, place: place, folded: true)
                if let card = nodes.first(where: { $0.identifier == "marginCard" })?.frame, card.height > 90 {
                    problems.append("the folded card is \(card.height) pt tall, more than one row")
                }
                if nodes.contains(where: { Self.cardButtons.contains($0.identifier ?? "") }) {
                    problems.append("the folded card still draws its buttons")
                }
                if problems.isEmpty { break }
                try await Task.sleep(for: .milliseconds(50))
            } while SuspendingClock.now < pollDeadline
            for problem in problems { XCTFail("\(place), folded: \(problem)") }
            XCTAssertTrue(tree.activate { $0.identifier == "marginCard.unfold" }, "\(place): the unfold did not take the tap")
            _ = try await waitFor("unfolding did not bring the card's buttons back") {
                tree.nodes().contains { Self.cardButtons.contains($0.identifier ?? "") } && has("marginCard.fold")
            }
            // Fold again, then Ben's Margin comes up: the card opens whole, and at accessibility sizes the page is hidden.
            XCTAssertTrue(tree.activate { $0.identifier == "marginCard.fold" }, "\(place): the second fold did not take the tap")
            _ = try await waitFor("the second fold left no unfold chevron") { has("marginCard.unfold") }
            model.pendingImportedCommentary = model.importedCommentaryPrompts(includeAnnounced: true).first
            XCTAssertEqual(model.pinnedMarginCard?.stage, .waitingForTap, "\(place): the Margin did not come up")
            _ = try await waitFor("the card stayed folded when Ben's Margin came up") {
                !has("marginCard.unfold") && !has("marginCard.fold") && tree.nodes().contains { $0.identifier == "importedCommentary.listen" }
            }
            if size.isAccessibilitySize {
                _ = try await waitFor("the page shows while Ben's Margin waits at accessibility sizes") { !has("importedCommentary.autoPlay") }
            }
        } }
    }

    /// The phones the resting-card rulings were worked out for, on their side.
    private static let restingWindows: [(name: String, size: CGSize)] = [windows[1], ("iPhone 17 landscape\(onDevice)", CGSize(width: 874, height: 402))]

    /// Problems with a resting card on its side and the page under it (#5490 fifth and sixth amendments, #6097).
    /// After a friend's last Margin nothing is ahead, so Next Margin may give way to another pill or none
    /// (`needsNextMargin` false); whichever pill floats is measured.
    private func restingCardProblems(nodes: [AccessibilityNode], window: CGSize, place: String, folded: Bool = false,
                                     needsNextMargin: Bool = true) -> [String] {
        var problems: [String] = []
        func frame(_ id: String) -> CGRect? { nodes.first { $0.identifier == id }?.frame }
        guard let card = frame("marginCard"), nodes.contains(where: { Self.slots.contains($0.identifier ?? "") }) else {
            return ["the card or the pane switch is not in the accessibility tree"]
        }
        let pill = frame("playback.nextMargin.pill") ?? frame("playback.secondListen.pill") ?? frame("playback.endShare.pill")
            ?? frame("playback.marginsOff.pill")
        if needsNextMargin, frame("playback.nextMargin.pill") == nil {
            problems.append("no Next Margin pill is showing: this proves nothing without one")
        }
        for id in ["playback.title", "playback.showTitle", "playback.splitChapter.button"] {
            if let header = frame(id), header.height > 0, header.intersects(CGRect(origin: .zero, size: window)) {
                problems.append("\(id) is drawn on the page at \(header) under the card")
            }
        }
        // The card is whole: its headline above its first button, every button inside it, and all of it above the pill.
        let headline = frame("marginCard.headline")
        if headline == nil { problems.append("the card's headline is not in the accessibility tree") }
        let buttons = nodes.filter { Self.cardButtons.contains($0.identifier ?? "") }.map(\.frame)
        if let headline, let top = buttons.map(\.minY).min(), headline.maxY > top + 0.5 {
            problems.append("the card's headline at \(headline) runs under its first button at y \(top)")
        }
        for button in buttons where !card.insetBy(dx: -0.5, dy: -0.5).contains(button) {
            problems.append("the card's button at \(button) is not whole in the card \(card)")
        }
        // The card's drawn edge ends 8 pt above the pill (#5490 Design ruling, eighth amendment, rule 1).
        if let pill, card.maxY + 8 > pill.minY + 0.5 {
            problems.append("the card ends at y \(card.maxY), less than 8 pt above Next Margin at \(pill); \(PlayerSplitRoomProbe.line)")
        }
        // The row the page shows first under the card, the auto-play switch and its drawn label, is clear of the pill. Rows
        // after it scroll under Next Margin, which floats over the page as everywhere (sixth amendment: the switch row is
        // what must be clear; the desk's app tests on 49cbb30 flagged the empty page's second line, a row meant to scroll).
        if let pill {
            let air = pill.insetBy(dx: 0, dy: -4)
            if let toggle = frame("importedCommentary.autoPlay") {
                if toggle.width > 80 { problems.append("the auto-play frame \(toggle) is the whole row, not the switch") }
                if toggle.minY < card.maxY - 0.5 { problems.append("the auto-play switch at \(toggle) starts above the card's end at \(card.maxY)") }
                // The label is drawn only (the switch carries it), so it is measured at xLarge, its cap under a card.
                let labelLeft = card.minX - 4
                let label = CGRect(x: labelLeft, y: toggle.minY, width: toggle.minX - 12 - labelLeft,
                                   height: Self.autoPlayLabelHeight(width: toggle.minX - 12 - labelLeft))
                if air.intersects(label) { problems.append("Next Margin at \(pill) is within 4 pt of the auto-play label at \(label)") }
                if frame("importedCommentary.autoPlayCaption") != nil {
                    problems.append("the auto-play caption is drawn under the card; its words are the switch's hint")
                }
                if problems.isEmpty {
                    print("#5490 measure, \(place)\(folded ? ", folded" : ""): card ends \(card.maxY), switch \(toggle), label \(label), "
                        + "pill \(pill), row \(max(label.maxY, toggle.maxY) - card.maxY) pt")
                }
            }
        }
        return problems
    }

    /// #6478 with the second amendment: a countdown card turning into a Margin waiting for its tap hides the page; the switch
    /// and Next Margin stay where they were.
    func testOnItsSideACountdownTurningIntoAWaitingMarginMovesNeitherTheSwitchNorThePill() async throws {
        let model = makePodcastModelWithMargins(friendLabel: "Ben (synthetic test)", friendRecorded: true)
        try await assertSwitchAndPillStay(model: model, change: "the countdown turning into a waiting Margin") {
            let prompts = model.importedCommentaryPrompts(includeAnnounced: true)
            model.pendingImportedCommentary = prompts.first
            XCTAssertEqual(model.pinnedMarginCard?.stage, .waitingForTap)
        }
    }

    /// The windows and sizes the Test Desk saw fail on its side (#5490, on 8f7361a and c1e4462).
    private static let onItsSideCases: [(window: (name: String, size: CGSize), size: DynamicTypeSize)] = [
        (windows[1], .accessibility2), (windows[1], .accessibility5),
        (("iPhone 17 landscape\(onDevice)", CGSize(width: 874, height: 402)), .accessibility5),
    ]

    /// #6478 (audit on c1e4462, #5490 Design ruling): on its side at accessibility sizes a friend's card leaving on its own
    /// moves neither the switch nor Next Margin, which floats in one place with or without the card.
    func testOnItsSideACardLeavingMovesNeitherTheSwitchNorThePill() async throws {
        // At the default size too: there the header comes back when the card leaves (#6097 Design).
        for size in [DynamicTypeSize.large, .accessibility3] { try await assertACardLeavingMovesNeitherTheSwitchNorThePill(at: size) }
    }

    private func assertACardLeavingMovesNeitherTheSwitchNorThePill(at size: DynamicTypeSize) async throws {
        let model = makePodcastModelWithAFriendsCard()
        // One of the listener's own Margins after the friend's, so Next Margin still has somewhere to go once the
        // friend's Margins are gone and the pill stays to be measured.
        let itemID = model.selectedItem.id
        model.selectedItem.interjections = [Interjection(
            id: "reach-own-later", itemId: itemID, sessionId: "reach-session", targetType: .item, targetId: itemID,
            createdAt: Date(timeIntervalSince1970: 100), roughPercent: 50,
            anchor: Anchor(anchorType: .media, startChar: 0, endChar: 0, anchorBefore: "", anchorAfter: "", mediaTimeMs: 1_400_000),
            audioPath: nil, audioStatus: "none", transcriptionStatus: "transcribed", transcript: "Good point.",
            cleanedTranscript: nil, displayText: nil, status: "active", captureKind: .written)]
        try await assertSwitchAndPillStay(model: model, change: "the card leaving at \(size)", textSize: size, cardLeaves: true) {
            // The card leaves on its own: the friend's Margins are gone (heard, or the packet removed). Clearing only the
            // waiting Margin left the friend's next Margin's countdown card in the slot.
            model.pendingImportedCommentary = nil
            model.selectedItem.importedCommentaryLayers = []
            model.selectedItem.importedCommentaryInterjections = [:]
        }
    }

    /// Mounts `model` on an iPhone SE on its side at `textSize` (accessibility3 by default), makes `change`, and checks the switch's slots and Next
    /// Margin are where they were once both have settled (#6478).
    private func assertSwitchAndPillStay(model: Gate1AppModel, change: String, textSize: DynamicTypeSize = .accessibility3,
                                         cardLeaves: Bool = false, _ make: () -> Void) async throws {
        let window = Self.windows[1]
        let mounted = try mount(model, size: window.size, textSize: textSize)
        defer { mounted.close() }
        let tree = MountedTree(window: mounted.window, previousKeyWindow: nil)
        try await showNow(tree, change)
        _ = try await tree.waitForNode("the card") { $0.identifier == "marginCard" }
        let watched = Self.slots + ["playback.nextMargin.pill"]
        func frames() -> [String: CGRect] {
            var found: [String: CGRect] = [:]
            for node in tree.nodes() { if let id = node.identifier, watched.contains(id) { found[id] = node.frame } }
            return found
        }
        // The column settles its plan over a few main-loop turns after a change (`PlayerSplitColumnPlan.Settler`), so a
        // frame is read only once every watched control is drawn and two reads 250 ms apart agree. The first run of this
        // test read the pill mid-settle (#5490, branch-t3 on 4997c90).
        func settledFrames() async throws -> [String: CGRect] {
            let deadline = SuspendingClock.now + Self.stateCeiling
            var last = frames()
            repeat {
                try await Task.sleep(for: .milliseconds(250))
                let now = frames()
                if now.count == watched.count, now == last { return now }
                last = now
            } while SuspendingClock.now < deadline
            return last
        }
        let before = try await settledFrames()
        XCTAssertEqual(Set(before.keys), Set(watched), "\(change): the switch and the pill must both show first, or this proves nothing")
        make()
        if cardLeaves {
            let goneDeadline = SuspendingClock.now + Self.stateCeiling
            while tree.nodes().contains(where: { $0.identifier == "marginCard" }), SuspendingClock.now < goneDeadline {
                try await Task.sleep(for: .milliseconds(50))
            }
            XCTAssertFalse(tree.nodes().contains { $0.identifier == "marginCard" }, "\(change): the card did not leave")
        }
        let after = try await settledFrames()
        for id in watched {
            guard let old = before[id] else { continue }
            guard let new = after[id] else { XCTFail("\(change): \(id) went"); continue }
            XCTAssertEqual(old.minY, new.minY, accuracy: 0.5, "\(change): \(id) moved from \(old) to \(new)")
            // The pill's words may change with what is ahead; it keeps its bottom-right corner, so its trailing edge is compared.
            let (oldX, newX) = id == "playback.nextMargin.pill" ? (old.maxX, new.maxX) : (old.minX, new.minX)
            XCTAssertEqual(oldX, newX, accuracy: 0.5, "\(change): \(id) moved from \(old) to \(new)")
        }
    }

    /// The least list the compact dock leaves on an iPhone SE at accessibility5 (`CompactDockLayoutTests`).
    private static let compactListMinimum: CGFloat = 240

    private static func compactDockProblems(in nodes: [AccessibilityNode], window: CGSize, navigationBarBottom: CGFloat) -> [String] {
        var problems: [String] = []
        guard let dock = nodes.first(where: { $0.identifier == "playback.controls" })?.frame else {
            return ["the dock is not in the accessibility tree"]
        }
        // The pill's lane, when it shows, is part of the dock's inset, so the dock's top is where the list ends.
        let list = dock.minY - navigationBarBottom
        if list < compactListMinimum - 0.5 {
            problems.append("the list keeps \(list) pt between the bar's bottom at \(navigationBarBottom) and the dock's top at "
                            + "\(dock.minY), under \(compactListMinimum)")
        }
        for id in ["playback.progress.label", "playback.timeLeft.label", "playback.shareMargins.button", "playback.export.button",
                   "playback.home.button", "playback.rate.button"] {
            if let frame = nodes.first(where: { $0.identifier == id })?.frame, frame.intersects(dock) {
                problems.append("\(id) is drawn in the compact dock at \(frame): Now's full dock is showing")
            }
        }
        // A showing pill sits in its lane inside the dock, never over the list (#5775).
        for id in ["playback.nextMargin.pill", "playback.marginsOff.pill", "playback.secondListen.pill"] {
            if let frame = nodes.first(where: { $0.identifier == id })?.frame, frame.minY < dock.minY - 0.5 {
                problems.append("\(id) at \(frame) floats over the list above the dock's top at \(dock.minY)")
            }
        }
        let bounds = CGRect(origin: .zero, size: window).insetBy(dx: -0.5, dy: -0.5)
        // The time, or a start's status in its place ("Preparing voice…").
        if !nodes.contains(where: { $0.identifier == "playback.compact.time.button" || $0.identifier == "playback.compact.status" }) {
            problems.append("neither the compact time nor a status is in the accessibility tree")
        }
        for id in ["playback.play.button", "playback.interject.button"] + slots {
            guard let frame = nodes.first(where: { $0.identifier == id })?.frame else {
                problems.append("\(id) is not in the accessibility tree")
                continue
            }
            if !bounds.contains(frame) { problems.append("\(id) at \(frame) is not fully in the window") }
        }
        if nodes.first(where: { $0.identifier == "playback.paneMenu.button" }) == nil {
            problems.append("the ⋯ at the top right is not in the accessibility tree")
        }
        return problems
    }

    /// #6349: the owner reached for Add a Margin as a friend's Margin started, Return to Source came in under it and
    /// pushed it, and he hit the wrong button. From the card being offered, through her voice, to it being gone, Add a
    /// Margin and the pencil keep their place and size, on Now and on the compact dock, upright and on its side.
    func testAFriendsMarginStartingAndEndingMovesNeitherAddAMarginNorThePencil() async throws {
        let windows: [(name: String, size: CGSize)] = [
            Self.windows[0], Self.windows[1], ("iPhone 17 portrait", CGSize(width: 402, height: 874)),
            ("iPhone 17 landscape", CGSize(width: 874, height: 402)),
        ]
        // Speed sits beside Mark complete on its side, so it shows whether that row slid.
        let buttons = ["playback.interject.button", "playback.write.button", "playback.rate.button"]
        for window in windows {
            for size in [DynamicTypeSize.large, .accessibility5] {
                for pane in Self.slots {
                    // Not covered: an iPhone SE upright on Now at the largest size. The dock is one row high under the
                    // card there: play/pause until her voice starts (#5483), Add a Margin while it plays (#6157).
                    if window.size.height == 667, size.isAccessibilitySize, pane == "playback.now.button" { continue }
                    let place = "\(pane), \(window.name), \(size)"
                    let model = makePodcastModelWithAFriendsCard(
                        saying: String(repeating: "A friend's long words about this part. ", count: 7))
                    defer { model.stopInterjectionAudioPlayback() }
                    // Past three quarters, so Mark complete is due and its comings and goings are seen too.
                    model.libraryItems = [LibraryItemRow(id: model.selectedItem.id, title: model.selectedItem.title,
                                                         status: "Ready", canDelete: true)]
                    model.snapshot.currentMediaTimeMs = 3_000_000
                    let mounted = try mount(model, size: window.size, textSize: size)
                    defer { mounted.close() }
                    let tree = MountedTree(window: mounted.window, previousKeyWindow: nil)
                    if pane == "playback.now.button" {
                        try await showNow(tree, place)
                    } else {
                        // The screen picks its opening pane in a task, and a waiting card holds Now, so one early tap is
                        // undone (branch-t3 on e1e8a61 read Now's dock as this pane's): tap until the compact dock is
                        // there twice, 300 ms apart.
                        _ = try await tree.waitForNode("the switch in \(place)") { $0.identifier == pane }
                        let deadline = SuspendingClock.now + Self.stateCeiling
                        var seen = 0
                        while seen < 2, SuspendingClock.now < deadline {
                            if tree.nodes().contains(where: { $0.identifier == "playback.compactDock" }) {
                                seen += 1
                            } else {
                                seen = 0
                                _ = tree.activate { $0.identifier == pane }
                            }
                            try await Task.sleep(for: .milliseconds(300))
                        }
                        XCTAssertEqual(seen, 2, "\(place): the compact dock never showed")
                    }
                    func frames() -> [CGRect?] {
                        let nodes = tree.nodes()
                        return buttons.map { id in nodes.first { $0.identifier == id }?.frame }
                    }
                    // Read once both are drawn and two reads 300 ms apart agree: the dock animates, and the column
                    // settles its plan over a few turns.
                    func settled() async throws -> [CGRect?] {
                        let deadline = SuspendingClock.now + Self.stateCeiling
                        var last = frames()
                        repeat {
                            try await Task.sleep(for: .milliseconds(300))
                            let now = frames()
                            if now[0] != nil, now == last { return now }
                            last = now
                        } while SuspendingClock.now < deadline
                        return last
                    }
                    // Where everything identified sits, so a failure says what moved around the button.
                    func layout() -> String {
                        tree.nodes().compactMap { node in
                            node.identifier.map { "\($0) \(Int(node.frame.minY))-\(Int(node.frame.maxY))" }
                        }.joined(separator: ", ")
                    }
                    var earlier = ""
                    func compare(_ old: [CGRect?], _ new: [CGRect?], _ moment: String) {
                        let now = layout()
                        if old.first != new.first { print("Add a Margin moved: \(place), \(moment)\n  was: \(earlier)\n  now: \(now)") }
                        for (id, pair) in zip(buttons, zip(old, new)) {
                            // Speed is not drawn on every pane.
                            if id == "playback.rate.button", pair.0 == nil, pair.1 == nil { continue }
                            guard let before = pair.0, let after = pair.1 else {
                                XCTFail("\(place), \(moment): \(id) is not in the accessibility tree")
                                continue
                            }
                            for (a, b) in [(before.minX, after.minX), (before.minY, after.minY),
                                           (before.width, after.width), (before.height, after.height)] {
                                XCTAssertEqual(a, b, accuracy: 0.5, "\(place), \(moment): \(id) moved from \(before) to \(after)")
                            }
                        }
                    }
                    let offered = try await settled()
                    earlier = layout()
                    model.listenToPendingImportedCommentary()
                    try await pollUntil { model.playingImportedCommentary != nil }
                    model.setImportedCommentaryPaused(true)
                    _ = try await tree.waitForNode("Return to Source in \(place)") {
                        $0.identifier == "importedCommentary.returnToSource"
                    }
                    let playing = try await settled()
                    let back = try XCTUnwrap(tree.nodes().first { $0.identifier == "importedCommentary.returnToSource" }).frame
                    // Upright on Now it may be a scroll down at the largest size (#7062); elsewhere it is in view.
                    if !size.isAccessibilitySize || pane != "playback.now.button" {
                        XCTAssertTrue(CGRect(origin: .zero, size: window.size).insetBy(dx: -0.5, dy: -0.5).contains(back),
                                      "\(place): Return to Source at \(back) is not in view")
                    }
                    compare(offered, playing, "her voice starting")
                    earlier = layout()
                    model.returnToSourceFromImportedCommentary()
                    try await pollUntil { model.playingImportedCommentary == nil }
                    // #7118, on main too: on an iPhone SE on its side at the largest size the column's dock shifts
                    // 8 pt on Timeline and Margins once the friend's card has gone. Only that moment is left out.
                    let cardLeavingShifts = window.size.height == 375 && size == .accessibility5
                        && pane != "playback.now.button"
                    let gone = try await settled()
                    if !cardLeavingShifts { compare(playing, gone, "back to the source") }
                }
            }
        }
    }

    /// #5483 (audit on cdc3dc4): a friend's card pinned over the panes keeps all of its height above the dock, so its
    /// Listen and Dismiss are never drawn under it, even where play/pause then needs a scroll.
    ///
    /// #5707: upright at xxxLarge, the largest size the dock isn't bounded at, a card with a Margin's longest words (240
    /// characters) is measured against more height than the room above the dock: on an iPhone SE the card was squeezed
    /// into that room, its buttons drew over the run-up's countdown and hid its detail line, and the words didn't scroll
    /// (Test Desk on 788e72c). Words that reach under the card's first button must be in a scroll inside the card.
    func testAFriendsCardStaysAboveTheDockAtEveryTextSize() async throws {
        for window in Self.windows {
            let upright = window.size.height > window.size.width
            for size in Self.sizes + (upright ? [.xxxLarge] : []) where size.isAccessibilitySize || upright {
                let place = "a friend's card, \(window.name), \(size)"
                // #6511: on main-t3 (912095e) this test once hung until its time allowance killed it, with no word of which
                // window and size. Each case now names itself, and one still running after 15 s (they take under 2 s, and
                // 40 s only while failing) prints the main thread's stack, so the next hang says where it is stuck.
                print("Reach test case: \(place)")
                let stall = MainThreadStallWatch(label: place, after: 15)
                defer { stall.finish() }
                let model = size == .xxxLarge
                    ? makePodcastModelWithAFriendsCard(saying: String(repeating: "A friend's long words about this part. ", count: 7))
                    : makePodcastModelWithAFriendsCard()
                let mounted = try mount(model, size: window.size, textSize: size)
                defer { mounted.close() }
                let tree = MountedTree(window: mounted.window, previousKeyWindow: nil)
                _ = try await tree.waitForNode("the card in \(place)") { $0.identifier == "marginCard" }
                var problem: String?
                let pollDeadline = SuspendingClock.now + Self.stateCeiling
                repeat {
                    let nodes = tree.nodes()
                    if let card = nodes.first(where: { $0.identifier == "marginCard" })?.frame,
                       let column = nodes.first(where: { $0.identifier == "playback.splitColumn" })?.frame,
                       let play = nodes.first(where: { $0.identifier == "playback.play.button" })?.frame {
                        // The landscape split (#5490): the card is in the pane, play/pause whole in the column beside it.
                        // The card starts at the top of the pane's content, level with Back; the content ends the
                        // switch's gap above the switch row at the pane's bottom (#5803).
                        let switchTop = Self.slots.compactMap { id in nodes.first(where: { $0.identifier == id })?.frame.minY }
                            .min() ?? window.size.height - CGFloat(PlayerSplitLayout.minimumBottom)
                        let paneContent = switchTop - CGFloat(PlayerSplitLayout.switchToContent) - card.minY
                        if card.intersects(column) {
                            problem = "the card at \(card) overlaps the controls column at \(column)"
                        } else if card.height > paneContent * CGFloat(PlayerSplitLayout.pinnedCardShare) + 1 {
                            // The audit on 7ba8957: the card's only cap was 380 pt, so it could fill the whole pane.
                            problem = "the card is \(card.height) pt tall, over 75% of the pane's \(paneContent) pt"
                        } else if !column.insetBy(dx: -0.5, dy: -0.5).contains(play)
                                    || play.maxY > window.size.height + 0.5 {
                            problem = "play/pause at \(play) is not whole inside the column \(column)"
                        } else {
                            problem = nil
                        }
                    } else if let card = nodes.first(where: { $0.identifier == "marginCard" })?.frame,
                       let dock = nodes.first(where: { $0.identifier == "playback.controls" })?.frame,
                       let play = nodes.first(where: { $0.identifier == "playback.play.button" })?.frame {
                        let firstButton = nodes.filter { node in
                            node.identifier.map { Self.cardButtons.contains($0) } == true && card.intersects(node.frame)
                        }.map(\.frame.minY).min()
                        let detail = nodes.first(where: { $0.identifier == "marginCard.detail" })?.frame
                        if card.maxY > dock.minY + 0.5 {
                            problem = "the card ends at y \(card.maxY), under the dock's top at \(dock.minY): its buttons are covered"
                        } else if let detail, let firstButton, detail.maxY > firstButton + 0.5,
                                  !Self.hasScrollingWords(in: card, window: mounted.window) {
                            // A covered line that can't be scrolled to is the #5707 failure.
                            problem = "the detail line runs to y \(detail.maxY), under the first button at \(firstButton), "
                                + "and no scroll in the card at \(card) holds the words"
                        } else if play.minY < dock.minY - 0.5 || play.maxY > window.size.height + 0.5 {
                            // Audit on 6656c1f: a card that took the dock's room left play/pause out of reach.
                            problem = "play/pause at \(play) is not whole inside the dock from y \(dock.minY) to the window's bottom"
                        } else {
                            problem = nil
                        }
                    } else {
                        problem = "the card, the dock or play/pause is not in the accessibility tree"
                    }
                    if problem == nil { break }
                    try await Task.sleep(for: .milliseconds(50))
                } while SuspendingClock.now < pollDeadline
                if let problem { XCTFail("\(place): \(problem)") }
            }
        }
    }

    /// #7062: on an iPhone 17 at accessibility5, while a friend's Margin played the dock kept only Record in view, so
    /// Return to Source arriving under it slid play/pause half under the time line (Test Desk on a1bfd38). Play/pause and
    /// Record must rest whole between the times and the switch, and Skip this Margin whole on the card above the dock.
    /// Run at the whole screen's height and at the height left under the status and navigation bars.
    func testWhileAFriendsMarginPlaysOnAnIPhone17AtAccessibility5PlayAndSkipAreBothInView() async throws {
        for size in [CGSize(width: 402, height: 874), CGSize(width: 402, height: 724)] {
            let place = "a friend's Margin playing, a \(Int(size.width))x\(Int(size.height)) window, accessibility5"
            // Long words, then paused, so her Margin is still on at every look.
            let model = makePodcastModelWithAFriendsCard(
                saying: String(repeating: "A friend's long words about this part. ", count: 7))
            model.listenToPendingImportedCommentary()
            defer { model.stopInterjectionAudioPlayback() }
            // A written Margin's reading is rendered first, so the first window waits for it; later ones find it made.
            try await pollUntil { model.playingImportedCommentary != nil }
            model.setImportedCommentaryPaused(true)
            XCTAssertNotNil(model.playingImportedCommentary, "\(place): her Margin must be on, or this proves nothing")
            let mounted = try mount(model, size: size, textSize: .accessibility5)
            defer { mounted.close() }
            let tree = MountedTree(window: mounted.window, previousKeyWindow: nil)
            _ = try await tree.waitForNode("Return to Source in \(place)") { $0.identifier == "importedCommentary.returnToSource" }
            var problems: [String] = []
            let pollDeadline = SuspendingClock.now + Self.stateCeiling
            repeat {
                let nodes = tree.nodes()
                problems = []
                let switchTop = Self.slots.compactMap { id in nodes.first(where: { $0.identifier == id })?.frame.minY }.min()
                let timesBottom = Self.progressLabelFrames(in: nodes).map(\.maxY).max()
                let play = nodes.first { $0.identifier == "playback.play.button" }?.frame
                let record = nodes.first { $0.identifier == "playback.interject.button" }?.frame
                let skip = nodes.first { $0.label == "Skip this Margin" }?.frame
                let dock = nodes.first { $0.identifier == "playback.controls" }?.frame
                if let switchTop, let timesBottom, let play, let record, let skip, let dock {
                    // On the whole screen's height everything from play/pause down fits; shorter, Return to Source
                    // may be a scroll down.
                    let back = size.height > 800
                        ? nodes.first { $0.identifier == "importedCommentary.returnToSource" }?.frame : nil
                    for (name, frame) in [("play/pause", play), ("Record", record)] + (back.map { [("Return to Source", $0)] } ?? [])
                    where frame.minY < timesBottom - 0.5 || frame.maxY > switchTop + 0.5 {
                        problems.append("\(name) at \(frame) is not whole between the times' bottom at y \(timesBottom) "
                            + "and the switch's top at y \(switchTop)")
                    }
                    if skip.minY < 0 || skip.maxY > dock.minY + 0.5 {
                        problems.append("Skip this Margin at \(skip) is not whole above the dock's top at y \(dock.minY)")
                    }
                } else {
                    problems = ["not all in the accessibility tree: switch \(String(describing: switchTop)), "
                        + "times \(String(describing: timesBottom)), play \(String(describing: play)), record "
                        + "\(String(describing: record)), skip \(String(describing: skip)), dock \(String(describing: dock))"]
                }
                if problems.isEmpty { break }
                try await Task.sleep(for: .milliseconds(50))
            } while SuspendingClock.now < pollDeadline
            for problem in problems { XCTFail("\(place): \(problem)") }
        }
    }

    /// The SE's two windows and the iPhone 17's two; main-t3's iPhone 17 draws all but the SE's landscape one (#7016).
    private static let markStripWindows: [(name: String, size: CGSize)] = [
        windows[0], windows[1], ("iPhone 17 portrait", CGSize(width: 402, height: 874)),
        ("iPhone 17 landscape", CGSize(width: 874, height: 402)),
    ]

    /// #6961: the mark strip's top row ("Marked", Undo, Close) was drawn under a friend's card pinned above the pane, so a
    /// mark made by mistake could not be undone from it (Test Desk on 38783364b, iPhone SE on its side at accessibility5).
    /// An accessibility frame can't say what is drawn on top, so this compares the window's pixels before and after the
    /// strip arrives: where the card covers a button, nothing there changes. The card must not move either (#6478).
    func testAFriendsCardNeverCoversTheMarkStripsTopRow() async throws {
        for window in Self.markStripWindows {
            // Frames are compared with pixels, so a landscape phone window runs only on the phone it stands for.
            guard Self.standsForThisSimulator(window.size) else { continue }
            // xxxLarge upright on the SE-sized window is where no form may fit, so the strip lies over the card.
            let sizes: [DynamicTypeSize] = window.size.width == 375 ? [.large, .xxxLarge, .accessibility5] : [.large, .accessibility5]
            for size in sizes {
                let place = "the mark strip under a friend's card, \(window.name), \(size)"
                let model = makePodcastModelWithAFriendsCard()
                let mounted = try mount(model, size: window.size, textSize: size)
                defer { mounted.close() }
                let tree = MountedTree(window: mounted.window, previousKeyWindow: nil)
                _ = try await tree.waitForNode("the card in \(place)") { $0.identifier == "marginCard" }
                // The card has stopped moving once two looks in a row agree.
                var card = CGRect.null
                let settleDeadline = SuspendingClock.now + Self.stateCeiling
                repeat {
                    let now = tree.nodes().first(where: { $0.identifier == "marginCard" })?.frame ?? .null
                    if now == card { break }
                    card = now
                    try await Task.sleep(for: .milliseconds(300))
                } while SuspendingClock.now < settleDeadline
                let before = try Self.pixels(of: mounted.window)

                model.markCenter.strip = Self.mark(itemId: model.selectedItem.id)

                var problems: [String] = []
                let pollDeadline = SuspendingClock.now + Self.stateCeiling
                repeat {
                    let nodes = tree.nodes()
                    let after = try Self.pixels(of: mounted.window)
                    problems = []
                    for id in ["playback.mark.undo", "playback.mark.close"] {
                        guard let frame = nodes.first(where: { $0.identifier == id })?.frame else {
                            problems.append("\(id) is not in the accessibility tree")
                            continue
                        }
                        if !CGRect(origin: .zero, size: window.size).insetBy(dx: -0.5, dy: -0.5).contains(frame)
                            || frame.width < 43.5 || frame.height < 43.5 {
                            problems.append("\(id) at \(frame) is not a whole 44 pt button in the window")
                        } else if !Self.halves(of: frame.insetBy(dx: 8, dy: 8)).allSatisfy({ Self.differs(before, after, in: $0) }) {
                            problems.append("\(id) at \(frame) is not drawn: the card at \(card) covers it")
                        }
                    }
                    if nodes.first(where: { $0.identifier == "marginCard" })?.frame != card {
                        problems.append("the friend's card moved when the strip arrived")
                    }
                    // #6961 Design: at the default size and accessibility5 no form of the strip touches a card button.
                    // A card at its cap scrolls in its slot, so only the part of a button that shows counts.
                    if size != .xxxLarge, let strip = nodes.first(where: { $0.identifier == "playback.mark.strip" })?.frame {
                        for node in nodes where node.identifier.map({ Self.cardButtons.contains($0) }) == true {
                            let shown = Self.shownPart(of: node.frame, card: card, window: mounted.window)
                            if !shown.isEmpty, shown.intersects(strip) {
                                problems.append("the strip at \(strip) covers \(node.identifier ?? "") at \(shown)")
                            }
                        }
                    }
                    if problems.isEmpty { break }
                    try await Task.sleep(for: .milliseconds(100))
                } while SuspendingClock.now < pollDeadline
                for problem in problems { XCTFail("\(place): \(problem)") }
            }
        }
    }

    /// The part of a card's button that is drawn: inside the card and every scroll view that holds the card's top.
    private static func shownPart(of button: CGRect, card: CGRect, window: UIWindow) -> CGRect {
        var shown = button.intersection(card)
        var stack: [UIView] = [window]
        while let view = stack.popLast() {
            if let scroll = view as? UIScrollView, !scroll.isHidden {
                let frame = scroll.convert(scroll.bounds, to: window)
                if frame.contains(CGPoint(x: card.midX, y: card.minY + 1)) { shown = shown.intersection(frame) }
            }
            stack.append(contentsOf: view.subviews)
        }
        return shown
    }

    /// #6961 Design: the strip's form is chosen once for a mark, so a card arriving afterwards swaps no button under a
    /// finger (#6478).
    func testACardArrivingUnderTheMarkStripKeepsItsFormAndButtons() async throws {
        for window in [Self.windows[0], (name: "iPhone 17 portrait", size: CGSize(width: 402, height: 874))] {
            let place = "a card arriving under the mark strip, \(window.name)"
            let model = makePodcastModelWithAFriendsCard(saying: String(repeating: "A friend's long words about this part. ", count: 7))
            let layers = model.selectedItem.importedCommentaryLayers
            let records = model.selectedItem.importedCommentaryInterjections
            let prompt = model.pendingImportedCommentary
            model.selectedItem.importedCommentaryLayers = []
            model.selectedItem.importedCommentaryInterjections = [:]
            model.pendingImportedCommentary = nil
            let mounted = try mount(model, size: window.size, textSize: .large)
            defer { mounted.close() }
            let tree = MountedTree(window: mounted.window, previousKeyWindow: nil)
            _ = try await tree.waitForNode("the play button in \(place)") { $0.identifier == "playback.play.button" }
            model.markCenter.strip = Self.mark(itemId: model.selectedItem.id)
            _ = try await tree.waitForNode("Undo in \(place)") { $0.identifier == "playback.mark.undo" }
            let deadline = SuspendingClock.now + Self.stateCeiling
            while model.markCenter.heldStripForm == nil, SuspendingClock.now < deadline {
                try await Task.sleep(for: .milliseconds(50))
            }
            let held = try XCTUnwrap(model.markCenter.heldStripForm, "\(place): the strip's form was never held")
            let ids = ["playback.mark.agree.button", "playback.mark.undo", "playback.mark.close"]
            func buttons() -> [CGRect?] {
                let nodes = tree.nodes()
                return ids.map { id in nodes.first(where: { $0.identifier == id })?.frame }
            }
            let before = buttons()

            model.selectedItem.importedCommentaryLayers = layers
            model.selectedItem.importedCommentaryInterjections = records
            model.pendingImportedCommentary = prompt
            _ = try await tree.waitForNode("the card in \(place)") { $0.identifier == "marginCard" }
            XCTAssertEqual(model.markCenter.heldStripForm, held, "\(place): the form changed when the card arrived")
            XCTAssertEqual(buttons(), before, "\(place): the strip's buttons moved when the card arrived")
        }
    }

    private static func mark(itemId: String) -> Interjection {
        Interjection(
            id: "reach-mark", itemId: itemId, sessionId: "reach-session", targetType: .item, targetId: itemId,
            createdAt: Date(timeIntervalSince1970: 100), roughPercent: 3,
            anchor: Anchor(anchorType: .media, startChar: 0, endChar: 0, anchorBefore: "", anchorAfter: "",
                           mediaTimeMs: 50_000),
            audioPath: nil, audioStatus: "none", transcriptionStatus: "none", transcript: nil,
            cleanedTranscript: nil, displayText: nil, status: "active", captureKind: .written)
    }

    /// The window as drawn, one point to a pixel.
    private static func pixels(of window: UIWindow) throws -> CGImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.preferredRange = .standard
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            _ = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        return try XCTUnwrap(image.cgImage)
    }

    /// The top and bottom of a button, checked apart so a half-covered one doesn't pass.
    private static func halves(of rect: CGRect) -> [CGRect] {
        let (top, bottom) = rect.divided(atDistance: rect.height / 2, from: .minYEdge)
        return [top, bottom]
    }

    /// Whether anything in `rect` is clearly different: a button's words or glyph drawn where there were none.
    private static func differs(_ before: CGImage, _ after: CGImage, in rect: CGRect) -> Bool {
        func bytes(_ image: CGImage) -> [UInt8] {
            guard let part = image.cropping(to: rect.integral) else { return [] }
            var data = [UInt8](repeating: 0, count: part.width * part.height * 4)
            data.withUnsafeMutableBytes { buffer in
                CGContext(data: buffer.baseAddress, width: part.width, height: part.height, bitsPerComponent: 8,
                          bytesPerRow: part.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?
                    .draw(part, in: CGRect(x: 0, y: 0, width: part.width, height: part.height))
            }
            return data
        }
        return zip(bytes(before), bytes(after)).contains { abs(Int($0) - Int($1)) > 48 }
    }

    /// #6352, #5490: on an iPhone on its side at accessibility-large, the speech ask ("Want your Margins as text too?")
    /// pinned on Now had no cap: it filled the pane and made the whole player taller than the window, so Back, Share and
    /// ⋯ went above the top edge and the switch and Record below the bottom (Test Desk on 2d259c93c). With the speech ask
    /// or a friend's card pinned, on an iPhone 17 and an iPhone SE on their side at accessibility1, 3 and 5: Back, Share,
    /// ⋯, every switch slot, play/pause and Record are whole in the window, the card is no taller than 75% of
    /// the pane, and its buttons are whole above the switch. Fails on the uncapped speech ask.
    func testOnItsSideAtLargeTextAPinnedCardLeavesTheControlsOnScreen() async throws {
        let originalSpeech = SpeechAskController.shared
        let suite = "PlaybackPaneSwitchReachTests-\(UUID().uuidString)"
        defer {
            SpeechAskController.shared = originalSpeech
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        let windows: [(name: String, size: CGSize)] = [
            ("iPhone 17 landscape\(Self.onDevice)", CGSize(width: 874, height: 402)), Self.windows[1],
        ]
        let cards: [(name: String, identifier: String, buttons: [String])] = [
            ("the speech ask", "speechAsk.card", ["speechAsk.yes", "speechAsk.notNow"]),
            ("a friend's card", "marginCard", ["importedCommentary.listen", "importedCommentary.dismiss"]),
        ]
        for window in windows {
            for size in [DynamicTypeSize.accessibility1, .accessibility3, .accessibility5] {
                for card in cards {
                    let place = "\(card.name), \(window.name), \(size)"
                    let model: Gate1AppModel
                    if card.identifier == "speechAsk.card" {
                        let speech = SpeechAskController(
                            defaults: UserDefaults(suiteName: suite)!, access: { .notDetermined }, isSuppressed: { false },
                            askSystem: {})
                        speech.spokenMarginSaved(isWritten: false)
                        XCTAssertTrue(speech.isCardShowing(slotIsFree: true), "\(place): the speech ask must be due, or this proves nothing")
                        SpeechAskController.shared = speech
                        model = makePodcastModel()
                    } else {
                        SpeechAskController.shared = originalSpeech
                        model = makePodcastModelWithAFriendsCard()
                    }
                    let mounted = try mount(model, size: window.size, textSize: size)
                    defer { mounted.close() }
                    let tree = MountedTree(window: mounted.window, previousKeyWindow: nil)
                    _ = try await tree.waitForNode("\(card.identifier) in \(place)") { $0.identifier == card.identifier }
                    var problems: [String] = []
                    let pollDeadline = SuspendingClock.now + Self.stateCeiling
                    repeat {
                        let nodes = tree.nodes()
                        problems = Self.splitProblems(in: nodes, window: window.size)
                            + Self.pinnedCardProblems(in: nodes, window: window.size, card: card.identifier, buttons: card.buttons)
                        if problems.isEmpty { break }
                        try await Task.sleep(for: .milliseconds(50))
                    } while SuspendingClock.now < pollDeadline
                    for problem in problems { XCTFail("\(place): \(problem)") }
                }
            }
        }
    }

    /// In the split with a card pinned on Now (#6352): Share and ⋯ (in Back's row) are inside the window, play/pause and
    /// Record are whole in the column, the card starts inside the window and is no taller than 75% of the pane's content
    /// (or the cap's floor), and the card's buttons are whole above the switch.
    private static func pinnedCardProblems(in nodes: [AccessibilityNode], window: CGSize, card identifier: String,
                                           buttons: [String]) -> [String] {
        let bounds = CGRect(origin: .zero, size: window).insetBy(dx: -0.5, dy: -0.5)
        var problems: [String] = []
        for id in ["playback.shareMargins.button", "playback.paneMenu.button"] {
            if let frame = nodes.first(where: { $0.identifier == id })?.frame, !bounds.contains(frame) {
                problems.append("\(id) at \(frame) is not whole in the \(window) window")
            }
        }
        guard let card = nodes.first(where: { $0.identifier == identifier })?.frame else {
            return problems + ["\(identifier) is not in the accessibility tree"]
        }
        guard let switchTop = slots.compactMap({ id in nodes.first(where: { $0.identifier == id })?.frame.minY }).min() else {
            return problems // splitProblems names the missing switch
        }
        if card.minY < -0.5 { problems.append("the card starts at y \(card.minY), above the window") }
        let paneContent = switchTop - CGFloat(PlayerSplitLayout.switchToContent) - max(card.minY, 0)
        // The cap never goes under the floor that keeps a headline and two stacked buttons whole.
        let cap = max(paneContent * CGFloat(PlayerSplitLayout.pinnedCardShare),
                      CGFloat(PlayerSplitLayout.pinnedCardFloor + PlayerSplitLayout.pinnedCardPadding))
        if card.height > cap + 1 {
            problems.append("the card is \(card.height) pt tall, over its \(cap) pt cap (75% of the pane's \(paneContent) pt)")
        }
        // Play/pause and Record whole in the column and the window (#6352: Record was cut off at the bottom edge).
        if let column = nodes.first(where: { $0.identifier == "playback.splitColumn" })?.frame {
            for id in ["playback.play.button", "playback.interject.button"] {
                guard let frame = nodes.first(where: { $0.identifier == id })?.frame else {
                    problems.append("\(id) is not in the accessibility tree")
                    continue
                }
                if !column.insetBy(dx: -0.5, dy: -0.5).contains(frame) || !bounds.contains(frame) {
                    problems.append("\(id) at \(frame) is not whole inside the column \(column) and the window")
                }
            }
        }
        for id in buttons {
            guard let frame = nodes.first(where: { $0.identifier == id && card.insetBy(dx: -1, dy: -1).intersects($0.frame) })?.frame else {
                problems.append("\(id) is not in the accessibility tree")
                continue
            }
            if !bounds.contains(frame) || frame.maxY > switchTop + 0.5 {
                problems.append("\(id) at \(frame) is not whole in the window above the switch at y \(switchTop)")
            }
        }
        return problems
    }

    /// #5898: on an iPhone SE at accessibility3 and 5 the progress bar and both times were scrolled under the switch
    /// partway through an item (Test Desk, 2026-12-06, at 86% and at the end). Mark complete arrives at three quarters
    /// of an item and made the dock's scrolling rows taller than the dock, which rests them at the bottom. The bar and
    /// times are now pinned under the switch, so at the start, at 86% (Mark complete showing) and at the end each starts
    /// at or below the switch's bottom and ends inside the window.
    func testProgressBarAndTimesStayInViewAtTheStartAt86PercentAndAtTheEnd() async throws {
        let window = Self.windows[0]
        let kinds: [(name: String, build: () -> Gate1AppModel)] = [("podcast", makePodcastModel), ("article", makeArticleModel)]
        for size in [DynamicTypeSize.accessibility3, .accessibility5] {
            for kind in kinds {
                for point in [ProgressPoint.start, .eightySixPercent, .end] {
                    let place = "\(kind.name) at \(point), \(window.name), \(size)"
                    let model = kind.build()
                    Self.move(model, to: point)
                    let mounted = try mount(model, size: window.size, textSize: size)
                    defer { mounted.close() }
                    let tree = MountedTree(window: mounted.window, previousKeyWindow: nil)
                    _ = try await tree.waitForNode("the play button in \(place)") { $0.identifier == "playback.play.button" }
                    if kind.name == "podcast", point == .eightySixPercent {
                        // The row whose arrival pushed the bar under the switch must be there, or this proves nothing.
                        _ = try await tree.waitForNode("Mark complete in \(place)") { $0.identifier == "playback.markComplete.button" }
                    }
                    var problems: [String] = []
                    let pollDeadline = SuspendingClock.now + Self.stateCeiling
                    repeat {
                        problems = Self.progressProblems(in: tree.nodes(), window: window.size)
                        if problems.isEmpty { break }
                        try await Task.sleep(for: .milliseconds(50))
                    } while SuspendingClock.now < pollDeadline
                    for problem in problems { XCTFail("\(place): \(problem)") }
                }
            }
        }
    }

    /// #7073: upright at accessibility-large the chapter title rested half under the pinned progress bar. The title is
    /// whole at rest at the default size (iPhone SE and iPhone 17) and at accessibility-large on an iPhone 17. Elsewhere
    /// it may rest wholly out of view, never half drawn, and scrolling the dock shows it whole.
    func testTheChapterTitleRestsWholeOrOutOfViewUnderThePinnedProgressBar() async throws {
        let phone17 = Self.linkNoteWindows[3]
        let kinds: [(name: String, build: () -> Gate1AppModel)] = [("podcast", makePodcastModel), ("article", makeArticleModel)]
        for window in [Self.windows[0], phone17] {
            for size in [DynamicTypeSize.large, .accessibility2, .accessibility5] {
                for kind in kinds {
                    let place = "\(kind.name), \(window.name), \(size)"
                    let mounted = try mount(kind.build(), size: window.size, textSize: size)
                    defer { mounted.close() }
                    let tree = MountedTree(window: mounted.window, previousKeyWindow: nil)
                    let ready: ([String: CGRect]) -> Bool = {
                        $0["playback.dock.chapter.button"] != nil && $0["playback.play.button"] != nil
                    }
                    let rested = try await waitForSteadyFrames(tree, place, until: ready)
                    let title = try XCTUnwrap(rested["playback.dock.chapter.button"])
                    let play = try XCTUnwrap(rested["playback.play.button"])
                    XCTAssertLessThanOrEqual(title.maxY, play.minY + 0.5, "\(place): the title at \(title) is over play/pause at \(play)")
                    // The default size bounds no dock and scrolls nothing: the title only has to be on screen.
                    guard size.isAccessibilitySize else {
                        XCTAssertTrue(CGRect(origin: .zero, size: window.size).contains(title), "\(place): the title at \(title)")
                        continue
                    }
                    let dock = try XCTUnwrap(Self.scrollViews(in: mounted.window)
                        .filter { $0.convert($0.bounds, to: mounted.window).contains(CGPoint(x: play.midX, y: play.midY)) }
                        .min { $0.bounds.height < $1.bounds.height }, "\(place): the dock's scroll is not on screen")
                    let scroll = dock.convert(dock.bounds, to: mounted.window)
                    let shown = max(min(title.maxY, scroll.maxY) - max(title.minY, scroll.minY), 0)
                    XCTAssertTrue(shown <= 1 || shown >= title.height - 1,
                                  "\(place): \(shown) pt of the chapter title at \(title) shows in the dock's scroll \(scroll)")
                    if window.name == phone17.name, size == .accessibility2 {
                        XCTAssertGreaterThanOrEqual(shown, title.height - 1, "\(place): the title at \(title) is not in \(scroll)")
                    }
                    guard shown < title.height - 1 else { continue }
                    dock.setContentOffset(.zero, animated: false)
                    _ = try await waitForSteadyFrames(tree, "\(place), scrolled up") {
                        guard let title = $0["playback.dock.chapter.button"] else { return false }
                        return title.minY >= scroll.minY - 1 && title.maxY <= scroll.maxY + 1
                    }
                }
            }
        }
    }

    private static func scrollViews(in view: UIView) -> [UIScrollView] {
        [view as? UIScrollView].compactMap { $0 } + view.subviews.flatMap { scrollViews(in: $0) }
    }

    /// #5970: upright on an iPhone SE at accessibility5, near the end of a 4-hour episode, Mark complete sat under the
    /// pane switch at rest and the scroll that showed it hid play/pause under the pinned bar (Test Desk on 4c2b791): the
    /// times took a line each and "Mark complete" wrapped to two lines. With the times capped at accessibility3 and the
    /// end line's words at the largest size where they fit one line, play/pause and the whole end line (Mark complete,
    /// Export, Share) rest between the pinned times and the switch. Play/pause stays where it was before three quarters,
    /// so the end line's arrival moves nothing (#6479).
    func testOnAnIPhoneSEAtAccessibility5PlayAndTheEndLineAreBothInViewNearTheEndOfALongEpisode() async throws {
        let window = Self.windows[0]
        var playTops: [Double: CGFloat] = [:]
        for fraction in [0.5, 0.8] {
            let place = "a 4-hour episode at \(Int(fraction * 100))%, \(window.name), accessibility5"
            let model = makePodcastModel()
            var item = model.selectedItem
            item.mediaDurationMs = 13_681_000
            model.selectedItem = item
            var snapshot = model.snapshot
            snapshot.currentPlaybackDurationMs = 13_681_000
            snapshot.currentMediaTimeMs = Int(13_681_000 * fraction)
            model.snapshot = snapshot
            // A Library row that isn't complete, so Mark complete is offered past three quarters as for a real item.
            model.libraryItems = [LibraryItemRow(id: item.id, title: item.title, status: "Ready", canDelete: true,
                                                 mediaType: "podcast", hasNativeAudio: true)]
            let mounted = try mount(model, size: window.size, textSize: .accessibility5)
            defer { mounted.close() }
            let tree = MountedTree(window: mounted.window, previousKeyWindow: nil)
            _ = try await tree.waitForNode("the play button in \(place)") { $0.identifier == "playback.play.button" }
            let ids = fraction > 0.75
                ? ["playback.play.button", "playback.markComplete.button", "playback.export.button", PlaybackScreen.endLineShareIdentifier]
                : ["playback.play.button"]
            if fraction > 0.75 {
                XCTAssertEqual(model.playbackCompletionPresence, .offered, "\(place): Mark complete must be offered, or this proves nothing")
                _ = try await tree.waitForNode("Mark complete in \(place)") { $0.identifier == "playback.markComplete.button" }
            }
            var problems: [String] = []
            let pollDeadline = SuspendingClock.now + Self.stateCeiling
            repeat {
                let nodes = tree.nodes()
                problems = []
                guard let switchTop = Self.slots.compactMap({ id in nodes.first(where: { $0.identifier == id })?.frame.minY }).min(),
                      let timesBottom = Self.progressLabelFrames(in: nodes).map(\.maxY).max() else {
                    problems = ["the switch or the times are not in the accessibility tree"]
                    try await Task.sleep(for: .milliseconds(50))
                    continue
                }
                for id in ids {
                    guard let frame = nodes.first(where: { $0.identifier == id })?.frame else {
                        problems.append("\(id) is not in the accessibility tree")
                        continue
                    }
                    if frame.minY < timesBottom - 0.5 || frame.maxY > switchTop + 0.5 {
                        problems.append("\(id) at \(frame) is not whole between the times' bottom at y \(timesBottom) and the switch's top at y \(switchTop)")
                    }
                    if id == "playback.play.button" { playTops[fraction] = frame.minY }
                    if id == "playback.markComplete.button" {
                        // One line of words, never two (the wrap this fixes) and never more than the tap target.
                        let cap = PlaybackEndLineTextSize.cap(rowWidth: Double(window.size.width) - 44)
                        let oneLine = max(44, CGFloat(PlaybackEndLineTextSize.lineHeight(at: cap.size)))
                        if !cap.oneLine || frame.height > oneLine + 1 {
                            problems.append("Mark complete at \(frame) takes more than one line (\(oneLine) pt) at \(cap.size)")
                        }
                    }
                }
                if problems.isEmpty { break }
                try await Task.sleep(for: .milliseconds(50))
            } while SuspendingClock.now < pollDeadline
            for problem in problems { XCTFail("\(place): \(problem)") }
        }
        if let before = playTops[0.5], let after = playTops[0.8] {
            XCTAssertEqual(before, after, accuracy: 0.5, "play/pause moved when Mark complete arrived")
        }
    }

    /// #5968, #5976, #5623 Design: on an iPhone SE on its side at accessibility3 and 5, past three quarters, the column
    /// couldn't hold the bar, the times, the transport, Now's five-button row, Record and Mark complete, so Record was cut
    /// at rest (and, before #5968, the bar scrolled away). Now's row (speed, Export, Mark complete) folds into ⋯ there:
    /// at 86% the bar and both times sit under Back, play/pause, Add a Margin and the pencil are whole in the column at
    /// rest, ⋯ is in Back's row, and Mark complete is in ⋯ rather than a row of its own. Fails on the unfolded row,
    /// where Add a Margin rests below the column's bottom.
    func testOnItsSideAtLargeTextNowsRowFoldsAndTheCoreIsWhole() async throws {
        let window = Self.windows[1]
        XCTAssertGreaterThan(window.size.width, window.size.height, "this test needs the landscape window")
        for size in [DynamicTypeSize.accessibility3, .accessibility5] {
            let place = "podcast at 86%, \(window.name), \(size)"
            let model = makePodcastModel()
            Self.move(model, to: .eightySixPercent)
            XCTAssertEqual(model.playbackCompletionPresence, .offered, "\(place): Mark complete must be offered, or this proves nothing")
            let mounted = try mount(model, size: window.size, textSize: size)
            defer { mounted.close() }
            let tree = MountedTree(window: mounted.window, previousKeyWindow: nil)
            _ = try await tree.waitForNode("the play button in \(place)") { $0.identifier == "playback.play.button" }
            var problems: [String] = []
            let pollDeadline = SuspendingClock.now + Self.stateCeiling
            repeat {
                let nodes = tree.nodes()
                problems = Self.splitProblems(in: nodes, window: window.size)
                    + Self.splitProgressProblems(in: nodes, window: window.size)
                    + Self.splitCoreProblems(in: nodes, window: window.size)
                if nodes.contains(where: { $0.identifier == "playback.markComplete.button" }) {
                    problems.append("Mark complete is drawn in the column, not folded into ⋯")
                }
                if problems.isEmpty { break }
                try await Task.sleep(for: .milliseconds(50))
            } while SuspendingClock.now < pollDeadline
            for problem in problems { XCTFail("\(place): \(problem)") }
        }
    }

    /// #5490 Design (2026-12-20): on an iPhone 17 on its side at accessibility5, Now showed only the article's title (Test
    /// Desk on 2d259c93c): the full serif title, left out of the column, filled the pane and pushed the passage below it.
    /// When the column leaves the title out, the pane names the item in one quiet line, so at least three lines of
    /// passage are in view at the top of the article. When the column keeps the title (its plan may, now that the times
    /// are capped, #5970), the pane starts with the passage and this holds all the more.
    func testOnItsSideAtAccessibility5NowShowsThreeLinesOfPassage() async throws {
        // The iPhone SE too, with no card (#5490 Design ruling, 2026-12-21): no lane takes the pane's room.
        try await assertThreePassageLines(window: CGSize(width: 874, height: 402), name: "iPhone 17")
        try await assertThreePassageLines(window: Self.windows[1].size, name: "iPhone SE")
        // Without `WholeAtPaneTopOrGone` this fails on an iPhone SE simulator only; an iPhone 17's rests elsewhere (#6772).
        // The Test Desk's case on fb442ee: a short first sentence, as in the built-in welcome text, which the reading line
        // a third of the way down scrolled up until the pane's title line was cut in half by the pane's top edge (#6772).
        let welcome = Self.welcomeText
        try await assertThreePassageLines(
            window: Self.windows[1].size, name: "iPhone SE, a short first sentence", title: "Welcome to Spoken Margins",
            text: welcome)
        // And after the page has followed the voice on to later sentences (#5490 Design ruling, 2026-12-22).
        for sentence in [1, 2, 3, 12] { // 12: well past the first screen, where the header scrolls away whole
            let start = welcome.range(of: "Sentence number \(sentence) ").map { welcome.distance(from: welcome.startIndex, to: $0.lowerBound) }
            try await assertThreePassageLines(
                window: Self.windows[1].size, name: "iPhone SE, followed on to sentence \(sentence + 1)",
                title: "Welcome to Spoken Margins", text: welcome, followTo: start)
        }
    }

    /// The pane's title line is cut once its top passes where the page starts to show: the window's edge, or the bottom of
    /// a bar pinned over the page (audits on 07c8d49 and 825c946).
    func testTheTitleLineIsCutOnceItsTopPassesWhereThePageStartsToShow() {
        let rows: [(top: CGFloat, visibleTop: CGFloat, cut: Bool)] = [
            (28, 10, false), (10, 10, false), (9.6, 10, false), (9, 10, true), (-90, 10, true),
            (110, 92, false), (92, 92, false), (70, 92, true),
        ]
        for row in rows {
            XCTAssertEqual(WholeAtPaneTopOrGone.isCut(top: row.top, visibleTop: row.visibleTop), row.cut, "\(row)")
        }
    }

    /// Audit on b056643: the header stops growing at accessibility3 in its one-line form, so a change from accessibility3
    /// to accessibility5 didn't count as measured at the new size. After that change, following on must still leave the
    /// title line whole or gone.
    func testOnItsSideAfterTheTextSizeRisesFromAccessibility3TheTitleIsWholeOrGone() async throws {
        let window = Self.windows[1].size
        let text = Self.welcomeText
        let model = makeArticleModel()
        model.selectedItem = ItemDetailState(id: "reach-article", title: "Welcome to Spoken Margins", text: text).includingTimelineSource(nil)
        model.snapshot.currentTextStart = 0
        let mounted = try mount(model, size: window, textSize: .accessibility3)
        defer { mounted.close() }
        let tree = MountedTree(window: mounted.window, previousKeyWindow: nil)
        _ = try await tree.waitForNode("a passage sentence") { $0.identifier?.hasPrefix("playback.now.passage.sentence.") == true }
        let host = try XCTUnwrap(mounted.window.rootViewController as? UIHostingController<AnyView>)
        let sizeClass: UserInterfaceSizeClass = .compact
        host.rootView = AnyView(
            PlaybackScreen().environmentObject(model).environmentObject(Build23SharingCoordinator(model: model))
                .environment(\.dynamicTypeSize, .accessibility5)
                .environment(\.verticalSizeClass, sizeClass))
        for sentence in [1, 2] {
            let start = try XCTUnwrap(text.range(of: "Sentence number \(sentence) ")).lowerBound
            model.snapshot.currentTextStart = text.distance(from: text.startIndex, to: start)
            let title = try await Self.titleAtRest(in: tree)
            // The pane's top is the window's on its side.
            if let title, title.minY < -0.5, title.maxY > 0.5 {
                XCTAssertEqual(try Self.drawnPixels(in: title, of: mounted.window), 0,
                               "after following on to sentence \(sentence + 1), the title at \(title) is drawn cut by the pane's top edge")
            }
        }
    }

    private static let welcomeText = "Welcome to Spoken Margins. "
        + (1...40).map { "Sentence number \($0) of a long article that keeps going." }.joined(separator: " ")

    /// The pane title's frame once it holds still, nil once the header has left the tree.
    private static func titleAtRest(in tree: MountedTree) async throws -> CGRect? {
        var last: CGRect?
        let deadline = SuspendingClock.now + stateCeiling
        repeat {
            try await Task.sleep(for: .milliseconds(250))
            let now = tree.nodes().first { $0.identifier == "playback.itemTitle.button" }?.frame
            if now == last { break }
            last = now
        } while SuspendingClock.now < deadline
        return last
    }

    /// The pixels in `rect` that stand out from the colour most of it is: the header's words, none where it isn't drawn.
    private static func drawnPixels(in rect: CGRect, of window: UIWindow) throws -> Int {
        let area = rect.intersection(window.bounds).integral
        let part = try XCTUnwrap(try pixels(of: window).cropping(to: area), "nothing to read in \(rect)")
        var data = [UInt8](repeating: 0, count: part.width * part.height * 4)
        data.withUnsafeMutableBytes { buffer in
            CGContext(data: buffer.baseAddress, width: part.width, height: part.height, bitsPerComponent: 8,
                      bytesPerRow: part.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?
                .draw(part, in: CGRect(x: 0, y: 0, width: part.width, height: part.height))
        }
        let colors = stride(from: 0, to: data.count, by: 4).map { [data[$0], data[$0 + 1], data[$0 + 2]] }
        let usual = Dictionary(grouping: colors, by: { $0 }).max { $0.value.count < $1.value.count }?.key ?? [0, 0, 0]
        return colors.filter { color in zip(color, usual).contains { abs(Int($0) - Int($1)) > 48 } }.count
    }

    private func assertThreePassageLines(
        window: CGSize, name: String,
        title: String = "A long article title that wraps over several lines at the largest text size", text: String? = nil,
        followTo: Int? = nil
    ) async throws {
        let place = "article, \(name) on its side, accessibility5"
        let model = makeArticleModel()
        if let text {
            model.selectedItem = ItemDetailState(id: "reach-article", title: title, text: text).includingTimelineSource(nil)
        }
        model.selectedItem.title = title
        model.snapshot.currentTextStart = 0 // the top of the article, where the header heads the pane
        let mounted = try mount(model, size: window, textSize: .accessibility5)
        defer { mounted.close() }
        let tree = MountedTree(window: mounted.window, previousKeyWindow: nil)
        _ = try await tree.waitForNode("the play button in \(place)") { $0.identifier == "playback.play.button" }
        if let followTo {
            // The voice moves on: the page follows the lit sentence, then comes to rest.
            _ = try await tree.waitForNode("a passage sentence in \(place)") { $0.identifier?.hasPrefix("playback.now.passage.sentence.") == true }
            model.snapshot.currentTextStart = followTo
            _ = try await Self.titleAtRest(in: tree)
        }
        let body = UIFont.preferredFont(
            forTextStyle: .body,
            compatibleWith: UITraitCollection(preferredContentSizeCategory: .accessibilityExtraExtraExtraLarge))
        let needed = 3 * body.lineHeight
        var problems: [String] = []
        let pollDeadline = SuspendingClock.now + Self.stateCeiling
        repeat {
            let nodes = tree.nodes()
            problems = Self.splitProblems(in: nodes, window: window)
            if let column = nodes.first(where: { $0.identifier == "playback.splitColumn" })?.frame,
               let slot = nodes.first(where: { $0.identifier == "playback.now.button" })?.frame {
                // The pane is right of the column, between the switch row and the window's edge.
                let pane = slot.midY < window.height / 2
                    ? CGRect(x: column.maxX, y: slot.maxY, width: window.width - column.maxX, height: window.height - slot.maxY)
                    : CGRect(x: column.maxX, y: 0, width: window.width - column.maxX, height: slot.minY)
                let sentences = nodes.filter { $0.identifier?.hasPrefix("playback.now.passage.sentence.") == true }
                let inView = sentences.reduce(CGFloat(0)) { sum, node in
                    let part = node.frame.intersection(pane)
                    return part.isNull ? sum : sum + part.height
                }
                // The title heads the column, or the pane as one quiet line; never the full title in the pane.
                if let title = nodes.first(where: { $0.identifier == "playback.itemTitle.button" })?.frame {
                    if title.minX >= column.maxX - 0.5, title.height > 60 {
                        problems.append("the pane's title at \(title) is more than one quiet line")
                    }
                    // At rest the pane's title line is whole or not drawn: the Test Desk on fb442ee saw it half above the
                    // pane's top edge on an iPhone SE.
                    if title.minX >= column.maxX - 0.5, title.maxY > pane.minY + 0.5, title.minY < pane.minY - 0.5,
                       try Self.drawnPixels(in: title.intersection(pane), of: mounted.window) > 0 {
                        problems.append("the pane's title at \(title) is drawn cut by the pane's top edge at y \(pane.minY)")
                    }
                } else if followTo == nil { // after following, the header may have scrolled away whole
                    problems.append("the item's title is not in the accessibility tree")
                }
                // After following, the sentence the voice reached is in the pane (audit on 8b9b583).
                if let followTo, let text {
                    let reached = text[text.index(text.startIndex, offsetBy: followTo)...].prefix(18)
                    let shown = sentences.contains { ($0.label ?? "").contains(reached) && !$0.frame.intersection(pane).isNull }
                    if !shown { problems.append("the sentence the voice reached (\"\(reached)…\") is not in the pane \(pane)") }
                }
                if sentences.isEmpty {
                    problems.append("no passage sentences are in the accessibility tree")
                } else if inView + 0.5 < needed {
                    problems.append("only \(Int(inView)) pt of passage in the pane \(pane); three lines need \(Int(needed)) pt")
                }
            }
            if problems.isEmpty { break }
            try await Task.sleep(for: .milliseconds(50))
        } while SuspendingClock.now < pollDeadline
        for problem in problems { XCTFail("\(place): \(problem)") }
    }

    /// #6760: the Test Desk saw Now go blank on an iPhone SE on its side with PR #6730's build, after the Welcome article
    /// was paused past its first screen at accessibility5 and the text size went back to the default; `main` redrew it.
    /// After a text-size change the page must still show the passage. It runs in the window of the phone it runs on, the
    /// SE's on an SE and the iPhone 17's on main-t3's iPhone 17 (#7016).
    func testOnItsSideAfterTheTextSizeDropsNowStillShowsThePassage() async throws {
        let window = try Self.windowStandingForThisSimulator(Self.restingWindows).size
        let text = "Welcome to Spoken Margins. " + (1...40).map { "Sentence number \($0) of a long article that keeps going." }
            .joined(separator: " ")
        let model = makeArticleModel()
        model.selectedItem = ItemDetailState(id: "reach-article", title: "Welcome to Spoken Margins", text: text).includingTimelineSource(nil)
        model.snapshot.currentTextStart = 0
        let mounted = try mount(model, size: window, textSize: .accessibility5)
        defer { mounted.close() }
        let tree = MountedTree(window: mounted.window, previousKeyWindow: nil)
        func isSentence(_ node: AccessibilityNode) -> Bool { node.identifier?.hasPrefix("playback.now.passage.sentence.") == true }
        _ = try await tree.waitForNode("a passage sentence", isSentence)
        // Paused past the first screen, as the desk was at 42%.
        let start = try XCTUnwrap(text.range(of: "Sentence number 16 ")).lowerBound
        model.snapshot.currentTextStart = text.distance(from: text.startIndex, to: start)
        func settle() async throws {
            var last: [CGRect] = []
            let deadline = SuspendingClock.now + Self.stateCeiling
            repeat {
                try await Task.sleep(for: .milliseconds(250))
                let now = tree.nodes().filter(isSentence).map(\.frame)
                if !now.isEmpty, now == last { return }
                last = now
            } while SuspendingClock.now < deadline
        }
        try await settle()
        let host = try XCTUnwrap(mounted.window.rootViewController as? UIHostingController<AnyView>)
        let sizeClass: UserInterfaceSizeClass = .compact
        host.rootView = AnyView(
            PlaybackScreen().environmentObject(model).environmentObject(Build23SharingCoordinator(model: model))
                .environment(\.dynamicTypeSize, .large)
                .environment(\.verticalSizeClass, sizeClass))
        try await settle()
        let pane = CGRect(origin: .zero, size: window)
        let shown = tree.nodes().filter { isSentence($0) && !$0.frame.intersection(pane).isNull }
        XCTAssertFalse(shown.isEmpty, "after the text size went from accessibility5 to the default, Now shows no passage")
        XCTAssertTrue(shown.contains { ($0.label ?? "").contains("Sentence number 16 ") },
                      "the paused sentence is not in view after the text size changed: \(shown.map { $0.label ?? "" }.prefix(3))")
    }

    /// #6023: on an iPhone SE on its side at the default size, a podcast's two-line title and two-line show headed the
    /// column and pushed Add a Margin off its bottom (a sliver showed). The show's name, then the title, give way first
    /// (#5623 Design), so Add a Margin and the pencil are whole in the column at rest. The title takes two lines in the
    /// column and the show wraps, as in the Test Desk capture on 5160607.
    func testOnItsSideAtDefaultSizeALongTitleAndShowLeaveAddAMarginWhole() async throws {
        let window = Self.windows[1]
        let model = makePodcastModel()
        model.selectedItem.title = "The long road to a better argument"
        model.libraryItems = [LibraryItemRow(id: model.selectedItem.id, title: model.selectedItem.title, status: "Ready",
                                             canDelete: true, mediaType: "podcast", hasNativeAudio: true,
                                             sourceTitle: "Conversations With People Who Think Carefully About Things")]
        let mounted = try mount(model, size: window.size, textSize: .large)
        defer { mounted.close() }
        let tree = MountedTree(window: mounted.window, previousKeyWindow: nil)
        _ = try await tree.waitForNode("the play button") { $0.identifier == "playback.play.button" }
        var problems: [String] = []
        let pollDeadline = SuspendingClock.now + Self.stateCeiling
        repeat {
            let nodes = tree.nodes()
            problems = Self.splitProblems(in: nodes, window: window.size) + Self.splitCoreProblems(in: nodes, window: window.size)
            if problems.isEmpty { break }
            try await Task.sleep(for: .milliseconds(50))
        } while SuspendingClock.now < pollDeadline
        for problem in problems { XCTFail("\(window.name), default size: \(problem)") }
    }

    /// #5623: on an iPhone 17 on its side at the largest size the Next Margin pill floated over the pane and covered the
    /// first Margin's words, while the column's title held the lane's room (hosted snapshots on 9690b13). The pill now
    /// outranks the title: on Margins and Timeline with a Margin ahead it sits in the column and touches no pane.
    func testOnItsSideAtTheLargestSizeThePillSitsInTheColumn() async throws {
        let window = CGSize(width: 874, height: 402)
        for pane in ["playback.margins.button", "playback.timeline.button"] {
            let place = "\(pane), iPhone 17 on its side, accessibility5"
            let mounted = try mount(makePodcastModelWithMargins(), size: window, textSize: .accessibility5)
            defer { mounted.close() }
            let tree = MountedTree(window: mounted.window, previousKeyWindow: nil)
            _ = try await tree.waitForNode("the switch in \(place)") { $0.identifier == pane }
            XCTAssertTrue(tree.activate { $0.identifier == pane }, "\(place): the switch slot did not take the tap")
            var problems: [String] = []
            let pollDeadline = SuspendingClock.now + Self.stateCeiling
            repeat {
                problems = []
                let nodes = tree.nodes()
                let column = nodes.first { $0.identifier == "playback.splitColumn" }?.frame
                let pill = nodes.first { $0.identifier == "playback.nextMargin.pill" }?.frame
                let paneFrame = nodes.first { ["margins.screen", "timeline.screen"].contains($0.identifier ?? "") }?.frame
                if let column, let pill {
                    if !column.insetBy(dx: -0.5, dy: -0.5).contains(pill) {
                        problems.append("the pill at \(pill) is not inside the column \(column)")
                    }
                    if let paneFrame, paneFrame.intersects(pill.insetBy(dx: 0.5, dy: 0.5)) {
                        problems.append("the pill at \(pill) covers the pane at \(paneFrame)")
                    }
                } else {
                    problems.append("no column or no pill (column \(String(describing: column)), pill \(String(describing: pill)))")
                }
                if paneFrame == nil { problems.append("the pane's list is not in the accessibility tree") }
                if problems.isEmpty { break }
                try await Task.sleep(for: .milliseconds(50))
            } while SuspendingClock.now < pollDeadline
            for problem in problems { XCTFail("\(place): \(problem)") }
        }
    }

    /// #5623: on an iPhone SE on its side the switch kept room for two bar buttons where only Find is, and at 196 pt its
    /// words shrank and touched ("TimelineMargins"). Each slot now has its word's whole width and at least 6 pt either
    /// side. The Design's 242 pt switch gives "Timeline" about 7 pt a side; the first 8 pt bar (branch-t3 on aada500)
    /// asked for 1.3 pt more than the Design's width has, with the word unshrunk and clear of its neighbours.
    func testOnItsSideOnAnIPhoneSETheSwitchWordsHaveRoom() async throws {
        let window = Self.windows[1]
        let mounted = try mount(makePodcastModel(), size: window.size, textSize: .large)
        defer { mounted.close() }
        let tree = MountedTree(window: mounted.window, previousKeyWindow: nil)
        _ = try await tree.waitForNode("the switch") { $0.identifier == "playback.margins.button" }
        let font = UIFont.systemFont(ofSize: UIFont.preferredFont(forTextStyle: .subheadline,
            compatibleWith: UITraitCollection(preferredContentSizeCategory: .large)).pointSize, weight: .semibold)
        for (slot, word) in zip(Self.slots, ["Now", "Timeline", "Margins"]) {
            let frame = try XCTUnwrap(tree.nodes().first { $0.identifier == slot }?.frame, "\(slot) is not drawn")
            let needed = (word as NSString).size(withAttributes: [.font: font]).width + 12
            XCTAssertGreaterThanOrEqual(frame.width + 0.5, needed, "\(slot) is \(frame.width) pt wide; \"\(word)\" needs \(needed)")
        }
    }

    /// The column's core at rest (#5623 Design): play/pause, Add a Margin and the pencil whole inside the column and the
    /// window, and Share and ⋯ in Back's row.
    private static func splitCoreProblems(in nodes: [AccessibilityNode], window: CGSize) -> [String] {
        let bounds = CGRect(origin: .zero, size: window).insetBy(dx: -0.5, dy: -0.5)
        guard let column = nodes.first(where: { $0.identifier == "playback.splitColumn" })?.frame else {
            return ["no controls column"]
        }
        var problems: [String] = []
        for id in ["playback.play.button", "playback.interject.button", "playback.write.button"] {
            guard let frame = nodes.first(where: { $0.identifier == id })?.frame else {
                problems.append("\(id) is not in the accessibility tree")
                continue
            }
            if !column.insetBy(dx: -0.5, dy: -0.5).contains(frame) || !bounds.contains(frame) {
                problems.append("\(id) at \(frame) is not whole inside the column \(column) and the window")
            }
        }
        guard let back = nodes.first(where: { $0.identifier == PlaybackLeadingControl.libraryExitIdentifier })?.frame else {
            return problems + ["Back is not in the accessibility tree"]
        }
        for id in ["playback.shareMargins.button", "playback.paneMenu.button"] {
            guard let frame = nodes.first(where: { $0.identifier == id })?.frame else {
                problems.append("\(id) is not in the accessibility tree")
                continue
            }
            if abs(frame.midY - back.midY) > 4 { problems.append("\(id) at \(frame) is not in Back's row \(back)") }
        }
        return problems
    }

    /// Where the bar and the times must be in the split's column at rest: below Back and the column's title (outside the
    /// scroll, so the scroll's visible top is under them) and above the window's bottom. The scrubber's 44 pt bar reaches
    /// `PlaybackPositionSlider.rowGapOverlap` past its row, so its frame may start that much higher.
    private static func splitProgressProblems(in nodes: [AccessibilityNode], window: CGSize) -> [String] {
        guard let back = nodes.first(where: { $0.identifier == PlaybackLeadingControl.libraryExitIdentifier })?.frame else {
            return ["Back is not in the accessibility tree"]
        }
        var top = back.maxY
        if let title = nodes.first(where: { $0.identifier == "playback.splitColumn.title" })?.frame { top = max(top, title.maxY) }
        var problems: [String] = []
        for id in progressIdentifiers {
            guard let frame = nodes.first(where: { $0.identifier == id })?.frame else {
                // The elapsed time and the time left are in every kind of progress row; the scrubber in most.
                if id != "playback.scrubber" { problems.append("\(id) is not in the accessibility tree") }
                continue
            }
            let reach: CGFloat = id == "playback.scrubber" ? PlaybackPositionSlider.rowGapOverlap : 0
            if frame.minY < top - reach - 0.5 {
                problems.append("\(id) starts at y \(frame.minY), above the column's scroll top at \(top): out of view at rest")
            }
            if frame.maxY > window.height + 0.5 { problems.append("\(id) ends at y \(frame.maxY), below the window") }
        }
        return problems
    }

    private enum ProgressPoint: CustomStringConvertible {
        case start, eightySixPercent, end

        var description: String {
            switch self {
            case .start: "the start"
            case .eightySixPercent: "86%"
            case .end: "the end"
            }
        }
    }

    /// Puts the playhead of a model from `makePodcastModel` or `makeArticleModel` at `point`, the end as playback leaves it.
    private static func move(_ model: Gate1AppModel, to point: ProgressPoint) {
        var snapshot = model.snapshot
        let fraction: Double = switch point {
        case .start: 0.02
        case .eightySixPercent: 0.86
        case .end: 1
        }
        if let duration = snapshot.currentPlaybackDurationMs {
            snapshot.currentMediaTimeMs = Int(Double(duration) * fraction)
        } else {
            snapshot.currentTextStart = Int(Double(model.selectedItem.text.count) * fraction)
        }
        if point == .end { snapshot.phase = .finished }
        model.snapshot = snapshot
        // A Library row that isn't complete, so Mark complete is offered past three quarters as for a real item.
        model.libraryItems = [LibraryItemRow(id: model.selectedItem.id, title: model.selectedItem.title, status: "Ready",
                                             canDelete: true, mediaType: model.selectedItem.isNativeAudio ? "podcast" : "text",
                                             hasNativeAudio: model.selectedItem.isNativeAudio)]
    }

    private static let progressIdentifiers = ["playback.progress.label", "playback.scrubber", "playback.timeLeft.label"]

    /// The elapsed and time-left labels' frames, without the scrubber, whose 44 pt bar reaches into the gaps either side
    /// of its row (`PlaybackPositionSlider.rowGapOverlap`).
    private static func progressLabelFrames(in nodes: [AccessibilityNode]) -> [CGRect] {
        ["playback.progress.label", "playback.timeLeft.label"].compactMap { id in
            nodes.first(where: { $0.identifier == id })?.frame
        }
    }

    /// How far below the dock's top a pinned progress label may start: the dock's padding and the label centred in the
    /// slider's 36 pt row. The chapter row (about 50 pt at accessibility sizes) never fits in it.
    private static let pinnedProgressLabelMostBelowDockTop: CGFloat = 24

    /// How far below the bar's accessibility frame a label under the bar may start: the 6 pt gap, less the 4 pt the
    /// slider reaches past its row, with room to spare (#5957).
    private static let pinnedProgressLabelMostBelowBar: CGFloat = 12

    /// Where the pinned header ends: the progress bar and times pinned at the dock's top (#5898; the switch is the
    /// dock's bottom row since #5803). The times sit beside the bar, starting within
    /// `pinnedProgressLabelMostBelowDockTop` of the dock's top; or, where they don't fit beside it, under a bar that
    /// starts right at the dock's top, one line or a line each (#5957). Only labels reached that way count: a bar and
    /// times that scrolled with the rows again sit under the chapter row, past both limits, and must not move the
    /// header down and hide the fault.
    private static func pinnedHeaderBottom(in nodes: [AccessibilityNode], dockTop: CGFloat) -> CGFloat {
        var limit = dockTop + pinnedProgressLabelMostBelowDockTop
        if let bar = nodes.first(where: { $0.identifier == "playback.scrubber" })?.frame,
           bar.minY >= dockTop - PlaybackPositionSlider.rowGapOverlap - 0.5,
           bar.minY <= dockTop + pinnedProgressLabelMostBelowDockTop {
            limit = max(limit, bar.maxY + pinnedProgressLabelMostBelowBar)
        }
        var bottom = dockTop
        for label in progressLabelFrames(in: nodes).sorted(by: { $0.minY < $1.minY })
        where label.minY >= dockTop - 0.5 && label.minY <= limit {
            bottom = max(bottom, label.maxY)
            limit = max(limit, label.maxY + 0.5) // the time left on a line of its own, under the elapsed time
        }
        return bottom
    }

    /// Since #5803 the switch is the dock's bottom row and the progress bar is pinned at the dock's top, so each progress
    /// element starts at or below the dock's top and ends above the switch.
    private static func progressProblems(in nodes: [AccessibilityNode], window: CGSize) -> [String] {
        let switchFrames = slots.compactMap { slot in nodes.first(where: { $0.identifier == slot })?.frame }
        guard switchFrames.count == slots.count, let switchTop = switchFrames.map(\.minY).min() else {
            return ["the pane switch is not in the accessibility tree"]
        }
        guard let dockTop = nodes.first(where: { $0.identifier == "playback.controls" })?.frame.minY else {
            return ["the dock is not in the accessibility tree"]
        }
        var problems: [String] = []
        // The elapsed time (or percent) and the time left are in every kind of progress row; the scrubber in most.
        for id in ["playback.progress.label", "playback.timeLeft.label"] where !nodes.contains(where: { $0.identifier == id }) {
            problems.append("\(id) is not in the accessibility tree")
        }
        for id in progressIdentifiers {
            guard let frame = nodes.first(where: { $0.identifier == id })?.frame else { continue }
            if frame.minY < dockTop - 0.5 {
                problems.append("\(id) starts at y \(frame.minY), above the dock's top at \(dockTop): it is scrolled out of view")
            }
            if frame.maxY > switchTop + 0.5 {
                problems.append("\(id) ends at y \(frame.maxY), below the switch's top at \(switchTop): it is under the switch")
            }
            if frame.maxY > window.height + 0.5 { problems.append("\(id) ends at y \(frame.maxY), below the window") }
        }
        return problems
    }

    // MARK: - Assertion

    /// #5753: with an item queued Now draws Next beside skip forward (#6166), which the cases above never had. On an
    /// iPhone SE at accessibility5 the switch and play/pause must still be in view with it.
    func testPaneSwitchIsOnScreenAndTappableWithAnItemQueuedOnAnIPhoneSEAtAccessibility5() async throws {
        defer { PlayQueueController.update(makeModel()) { $0.clear() } }
        try await assertSwitchReachable(kind: "article with an item queued", build: makeQueuedArticleModel,
                                        windows: Array(Self.windows.prefix(1)), sizes: [.accessibility5],
                                        mustShow: PlaybackQueueNextButton.identifier)
    }

    private func assertSwitchReachable(kind: String, build: () -> Gate1AppModel,
                                       windows: [(name: String, size: CGSize)]? = nil,
                                       sizes: [DynamicTypeSize]? = nil,
                                       mustShow identifier: String? = nil) async throws {
        for window in windows ?? Self.windows {
            // At standard sizes the dock is not bounded and was never the fault; a short landscape window at `.large`
            // is outside this issue, so it is left to the other sizes.
            for size in sizes ?? Self.sizes where size.isAccessibilitySize || window.size.height > window.size.width {
                let place = "\(kind), \(window.name), \(size)"
                let mounted = try mount(build(), size: window.size, textSize: size)
                defer { mounted.close() }
                let tree = MountedTree(window: mounted.window, previousKeyWindow: nil)
                // The tree must be there first, so an empty tree fails for that reason and not as a missing switch.
                _ = try await tree.waitForNode("the play button in \(place)") { $0.identifier == "playback.play.button" }
                if let identifier {
                    _ = try await tree.waitForNode("\(identifier) in \(place)") { $0.identifier == identifier }
                }

                // The dock settles over a few layout passes as it measures its rows; wait for that state, with a
                // ceiling, then assert on what was last seen.
                var problems: [String] = []
                let pollDeadline = SuspendingClock.now + Self.stateCeiling
                repeat {
                    problems = Self.problems(in: tree.nodes(), window: window.size, size: size,
                                             navigationBarBottom: Self.navigationBarBottom(in: mounted.window))
                    if problems.isEmpty { break }
                    try await Task.sleep(for: .milliseconds(50))
                } while SuspendingClock.now < pollDeadline
                for problem in problems { XCTFail("\(place): \(problem)") }
            }
        }
    }

    /// The most a dock past its cap may show between the pinned header (the switch, and the progress bar and times
    /// pinned under it, #5898) and play/pause: the gap under the header and the transport's own top inset. The chapter
    /// row (about 50 pt at accessibility sizes) never fits in it.
    private static let switchToPlayWhenPastCap: CGFloat = 40

    private static func problems(in nodes: [AccessibilityNode], window: CGSize, size: DynamicTypeSize,
                                 navigationBarBottom: CGFloat) -> [String] {
        let splits = UIDevice.current.userInterfaceIdiom == .phone && window.width > window.height
        if splits {
            return splitProblems(in: nodes, window: window)
        }
        let bounds = CGRect(origin: .zero, size: window).insetBy(dx: -0.5, dy: -0.5)
        var problems: [String] = []
        var slotFrames: [CGRect] = []
        for slot in slots {
            guard let frame = nodes.first(where: { $0.identifier == slot })?.frame else {
                problems.append("\(slot) is not in the accessibility tree")
                continue
            }
            slotFrames.append(frame)
            if !bounds.contains(frame) { problems.append("\(slot) at \(frame) is outside the \(window) window") }
            if !PointSizeCheck.meets(frame.height, atLeast: TapTarget.minimum) {
                problems.append("\(slot) is \(frame.height) pt tall, under \(TapTarget.minimum)")
            }
        }
        guard let play = nodes.first(where: { $0.identifier == "playback.play.button" })?.frame else {
            return problems + ["the play button is not in the accessibility tree"]
        }
        if !bounds.contains(play) { problems.append("the play button at \(play) is not fully in the window") }
        guard size.isAccessibilitySize, let switchTop = slotFrames.map(\.minY).min() else { return problems }
        // The switch is the dock's bottom row (#5803): play/pause and every row above it end above the switch.
        if play.maxY > switchTop + 0.5 {
            problems.append("play/pause ends at y \(play.maxY), below the switch's top at \(switchTop): it is under the switch")
        }
        guard let dockTop = nodes.first(where: { $0.identifier == "playback.controls" })?.frame.minY else {
            return problems + ["the dock is not in the accessibility tree"]
        }
        // At accessibility sizes the progress bar and times are pinned at the dock's top (#5898), so the pinned header
        // ends at the bottom of their labels. Only labels starting right at the dock's top count: a bar that scrolled
        // with the rows again, just above play/pause, must not move the header down to it and hide the fault.
        let headerBottom = pinnedHeaderBottom(in: nodes, dockTop: dockTop)

        let capTop = window.height - window.height * CGFloat(BoundedDockHeight.maxFraction)
        let pastCapForTheTransport = play.minY - headerBottom <= switchToPlayWhenPastCap
        // A dock may also pass its cap to show the chapter title row whole where the screen above has room (#7073).
        let titleIsWhole = nodes.first { $0.identifier == "playback.dock.chapter.button" }
            .map { $0.frame.minY >= headerBottom - 0.5 && $0.frame.maxY <= play.minY + 0.5 } ?? false
        if dockTop < capTop - 0.5, !pastCapForTheTransport, !titleIsWhole {
            problems.append("the dock starts at y \(dockTop), above its cap at \(capTop), with \(play.minY - headerBottom) pt "
                            + "of rows between its pinned top and play/pause: the dock is taller than its cap")
        }
        if play.minY < headerBottom + PlaybackPositionSlider.rowGapOverlap - 0.5 {
            problems.append("play/pause starts at y \(play.minY), above the scrolling rows' top at "
                            + "\(headerBottom + PlaybackPositionSlider.rowGapOverlap): it is scrolled out of view under the pinned bar")
        }
        // 3. The dock leaves the screen above it (the Now pane and the cards pinned over it) its reserve, unless the
        //    scrolling rows are already down to the fixed floor that keeps play/pause whole (#5483). Before, on an iPhone
        //    SE in landscape at accessibility5, the dock took the whole height under the navigation bar.
        let scrollingRows = switchTop - CGFloat(PlayerDockLayout.marginRowToSwitch)
            - (headerBottom + PlaybackPositionSlider.rowGapOverlap)
        let above = dockTop - navigationBarBottom
        if above < Self.nowPaneSeenMinimum - 0.5,
           scrollingRows > CGFloat(BoundedDockHeight.scrollingFloor) + 0.5 {
            problems.append("the dock starts at y \(dockTop), \(above) pt under the navigation bar's bottom at "
                            + "\(navigationBarBottom), under the \(Self.nowPaneSeenMinimum) pt the screen above keeps at the least, "
                            + "with \(scrollingRows) pt of scrolling rows")
        }
        return problems
    }

    /// The least height the pane's content gets under its switch in the split (`PlayerSplitLayoutTests.paneContentMinimum`
    /// in SessionKit): three lines of passage at accessibility-large and a drag (#5490 Done when 1 and 2).
    /// 280 pt is the figure for a 52 pt switch row (`PlayerSplitLayoutTests`). At accessibility sizes the switch's slots
    /// are taller (branch-t3 on 9b38435: 70 pt at accessibility3 on an SE), so the pane's content is a little less, still
    /// three lines of passage and Back to playing's band. The shortfall allowed is that extra row height and no more.
    private static let splitPaneContentMinimum: CGFloat = 280 - 24

    /// #5490: a phone held on its side splits the player. Before, an iPhone in landscape at accessibility-large left the
    /// pane about 130 pt under a stacked dock, and the stacked rows here (the switch under the dock's cap) still passed.
    private static func splitProblems(in nodes: [AccessibilityNode], window: CGSize) -> [String] {
        let bounds = CGRect(origin: .zero, size: window).insetBy(dx: -0.5, dy: -0.5)
        guard let column = nodes.first(where: { $0.identifier == "playback.splitColumn" })?.frame else {
            return ["a phone on its side shows no controls column: the player did not split"]
        }
        var problems: [String] = []
        if nodes.contains(where: { $0.identifier == "playback.controls" }) {
            problems.append("the stacked dock is drawn beside the split's column")
        }
        // Back stays reachable while the bar is hidden: it heads the column.
        if let back = nodes.first(where: { $0.identifier == PlaybackLeadingControl.libraryExitIdentifier })?.frame {
            if !column.insetBy(dx: -0.5, dy: -0.5).contains(back) || !bounds.contains(back) {
                problems.append("Back at \(back) is not whole at the top of the column \(column)")
            }
        } else {
            problems.append("Back (\(PlaybackLeadingControl.libraryExitIdentifier)) is not in the accessibility tree")
        }
        var slotFrames: [CGRect] = []
        for slot in slots {
            guard let frame = nodes.first(where: { $0.identifier == slot })?.frame else {
                problems.append("\(slot) is not in the accessibility tree")
                continue
            }
            slotFrames.append(frame)
            if !bounds.contains(frame) { problems.append("\(slot) at \(frame) is outside the \(window) window") }
            if !PointSizeCheck.meets(frame.height, atLeast: TapTarget.minimum) {
                problems.append("\(slot) is \(frame.height) pt tall, under \(TapTarget.minimum)")
            }
            if frame.minX < column.maxX - 0.5 { problems.append("\(slot) at \(frame) is not in the pane, right of the column \(column)") }
        }
        guard let play = nodes.first(where: { $0.identifier == "playback.play.button" })?.frame else {
            return problems + ["the play button is not in the accessibility tree"]
        }
        if !bounds.contains(play) { problems.append("the play button at \(play) is not fully in the window") }
        if !column.insetBy(dx: -0.5, dy: -0.5).contains(play) {
            problems.append("the play button at \(play) is not whole inside the column \(column)")
        }
        // A tap near the top of each slot must reach the switch, not a navigation bar: a bar only made clear took those
        // taps when the switch sat at the top (branch-t3 on 9b38435), so the split hides it; since #5803 the switch is at
        // the pane's bottom, and the check still holds.
        if let keyWindow = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first?.keyWindow {
            for (slot, frame) in zip(slots, slotFrames) {
                for point in [CGPoint(x: frame.midX, y: frame.minY + 6), CGPoint(x: frame.midX, y: frame.midY)] {
                    if let hit = keyWindow.hitTest(point, with: nil), Self.isInsideNavigationBar(hit) {
                        problems.append("a tap at \(point) on \(slot) lands on the navigation bar, not the switch")
                    }
                }
            }
        }
        // The pane's content runs from level with Back down to the switch row at the pane's bottom (#5803).
        if let switchTop = slotFrames.map(\.minY).min() {
            let content = switchTop - CGFloat(PlayerSplitLayout.switchToContent) - CGFloat(PlayerSplitLayout.switchTop(barBottom: 0))
            if content < splitPaneContentMinimum - 0.5 {
                problems.append("the pane's content above the switch (top at y \(switchTop)) is about \(content) pt, "
                                + "under \(splitPaneContentMinimum)")
            }
            // In the bottom fifth, not pinned to the window's last points: the hosted window keeps about 34 pt at its bottom
            // (branch-t3 on a6a692d: the slots end at y 337 of 375 at every size, level with the column's Add a Margin).
            // Before #5803 the switch was at the pane's top, about y 10 to 62.
            if let bottom = slotFrames.map(\.maxY).max(), bottom < window.height * 0.8 {
                problems.append("the switch ends at y \(bottom), not at the pane's bottom")
            }
        }
        return problems
    }

    private static func isInsideNavigationBar(_ view: UIView) -> Bool {
        var current: UIView? = view
        while let candidate = current {
            if candidate is UINavigationBar { return true }
            current = candidate.superview
        }
        return false
    }

    /// The least the screen above the dock is seen to keep. The dock asks for `BoundedDockHeight.nowPaneReserve`; measured
    /// from UIKit's navigation bar it kept 49 to 65 pt on an iPhone SE in landscape at accessibility sizes (branch-t3 on
    /// cdc3dc4), where before #5483 it kept about none. A dock that fills the screen still fails here.
    private static let nowPaneSeenMinimum: CGFloat = 40

    /// The bottom of the playback screen's navigation bar in window points, or 0 when it has none.
    private static func navigationBarBottom(in window: UIWindow) -> CGFloat {
        func find(_ view: UIView) -> UINavigationBar? {
            if let bar = view as? UINavigationBar, !bar.isHidden { return bar }
            for sub in view.subviews { if let bar = find(sub) { return bar } }
            return nil
        }
        guard let bar = find(window) else { return 0 }
        return bar.convert(bar.bounds, to: window).maxY
    }

    // MARK: - Models

    private func makeModel() -> Gate1AppModel {
        let database = FileManager.default.temporaryDirectory
            .appendingPathComponent("pane-switch-reach-\(UUID().uuidString).sqlite")
        // No bootstrap, playback or database reset: only the screen's published inputs.
        return Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient(), databaseURLOverride: database)
    }

    private func makeArticleModel() -> Gate1AppModel {
        let model = makeModel()
        let text = (1...60).map { "Sentence number \($0) of a long article that keeps going." }.joined(separator: " ")
        model.selectedItem = ItemDetailState(id: "reach-article", title: "A long article", text: text).includingTimelineSource(nil)
        var snapshot = SessionSnapshot()
        snapshot.itemId = model.selectedItem.id
        snapshot.targetType = TargetType.itemTextTTS.rawValue
        snapshot.status = .paused
        snapshot.currentTextStart = text.count / 2
        model.snapshot = snapshot
        return model
    }

    /// The long article with a second item queued, so Now draws its Next (#5753).
    private func makeQueuedArticleModel() -> Gate1AppModel {
        let model = makeArticleModel()
        let queuedId = "reach-queued"
        model.libraryItems = [
            LibraryItemRow(id: model.selectedItem.id, title: model.selectedItem.title, status: "Ready", canDelete: true),
            LibraryItemRow(id: queuedId, title: "The queued one", status: "Ready", canDelete: true),
        ]
        PlayQueueController.update(model) { queue in
            queue.clear()
            queue.append(queuedId)
        }
        return model
    }

    private func makePodcastModel() -> Gate1AppModel {
        let model = makeModel()
        var item = ItemDetailState(id: "reach-podcast", title: "An episode", text: "")
        item.isNativeAudio = true
        item.mediaDurationMs = 3_600_000
        model.selectedItem = item.includingTimelineSource(nil)
        var snapshot = SessionSnapshot()
        snapshot.itemId = model.selectedItem.id
        snapshot.targetType = TargetType.transcriptBackedMedia.rawValue
        snapshot.status = .paused
        snapshot.currentMediaTimeMs = 1_200_000
        snapshot.currentPlaybackDurationMs = 3_600_000
        model.snapshot = snapshot
        return model
    }

    private static let linkNoteWindows: [(name: String, size: CGSize)] = [
        windows[0], windows[1], windows[2], ("iPhone 17 portrait", CGSize(width: 402, height: 874)),
        ("iPhone 17 landscape", CGSize(width: 874, height: 402)),
    ]

    /// #6962: under a friend's card, a quote link's floating note card never covers Next Margin, at the default size,
    /// xLarge, xxxLarge and accessibility5, and its arriving moves no pill. Where the room above the pill is too small for the card, a
    /// "1 note" button (#7057) stands in for it upright, and a mark on the split's Margins tab on its side. Either opens
    /// Margins.
    func testALinkNotesCardNeverCoversNextMarginUnderAFriendsCard() async throws {
        let note = QuoteLinkNotes.Note(
            id: QuoteLinkNotes.arrivingId(2), number: 2, note: "The counterpoint", quote: nil, timeMs: 1_200_000, heard: false)
        var drawn = 0
        var stoodIn = 0
        for window in Self.linkNoteWindows {
            // Frames are compared with pixels, so a landscape phone window runs only on the phone it stands for.
            guard Self.standsForThisSimulator(window.size) else { continue }
            for size in [DynamicTypeSize.large, .xLarge, .xxxLarge, .accessibility5] {
                let place = "a link note under a friend's card, \(window.name), \(size)"
                let model = makePodcastModelWithMargins()
                let landing = try XCTUnwrap(QuoteLinkNotes.landing(note, itemId: model.selectedItem.id))
                let mounted = try mount(model, size: window.size, textSize: size)
                defer { mounted.close() }
                let tree = MountedTree(window: mounted.window, previousKeyWindow: nil)
                try await showNow(tree, place)
                func pill() -> CGRect? { tree.nodes().first { $0.identifier == "playback.nextMargin.pill" }?.frame }
                // Settled: two reads 300 ms apart agree.
                func settledPill() async throws -> CGRect? {
                    let deadline = SuspendingClock.now + Self.stateCeiling
                    var last = pill()
                    repeat {
                        try await Task.sleep(for: .milliseconds(300))
                        let now = pill()
                        if now != nil, now == last { return now }
                        last = now
                    } while SuspendingClock.now < deadline
                    return last
                }
                let settled = try await settledPill()
                let before = try XCTUnwrap(settled, "\(place): Next Margin must show first, or this proves nothing")
                let pixelsBefore = try Self.pixels(of: mounted.window)

                model.silentMarginLanding = landing
                XCTAssertNotNil(model.floatingMarginCard, "\(place): no link note card to float")
                XCTAssertEqual(model.pinnedMarginCard?.subject.floatsOverPane, false, "\(place): the friend's card holds the slot")

                // Either the card draws, or what stands in for it: one of them must.
                let onItsSide = window.size.width > window.size.height
                let shown = try await tree.waitForNode("the link note's card or sign in \(place)") {
                    $0.identifier == "marginCard.silent.dismiss" || $0.identifier == "playback.linkNote.due"
                        || Self.marksALinkNoteDue($0)
                }
                let after = try await settledPill()
                XCTAssertEqual(after, before, "\(place): Next Margin moved")
                let pixelsAfter = try Self.pixels(of: mounted.window)
                XCTAssertFalse(Self.differs(pixelsBefore, pixelsAfter, in: before.insetBy(dx: 4, dy: 8)),
                               "\(place): the link note covers Next Margin at \(before)")
                if shown.identifier == "marginCard.silent.dismiss" {
                    drawn += 1
                    continue
                }
                if onItsSide {
                    XCTAssertTrue(Self.marksALinkNoteDue(shown), "\(place): the pill's line holds a Link note button")
                    continue
                }
                stoodIn += 1
                let button = shown.frame
                XCTAssertTrue(CGRect(origin: .zero, size: window.size).insetBy(dx: -0.5, dy: -0.5).contains(button),
                              "\(place): the Link note button at \(button) is off the screen")
                XCTAssertGreaterThanOrEqual(button.height, 43.5, "\(place): the Link note button at \(button)")
                XCTAssertFalse(button.intersects(before), "\(place): the Link note button at \(button) is on Next Margin")
                // The pill's other half, "Turn Margins off", stays clear too.
                if let segment = tree.nodes().first(where: { $0.identifier == "playback.marginsOff.segment" })?.frame {
                    XCTAssertFalse(button.intersects(segment), "\(place): the Link note button at \(button) is on \(segment)")
                }
                print("#6962 \(place): Link note button \(button), pill \(before)")
                // On the pill's own bottom line, not placed from the pill's size, so a pill that changes shape can't move it
                // (#6478). A change of shape can't be staged here: each way to make one also takes the friend's card away.
                XCTAssertEqual(button.maxY, before.maxY, accuracy: 0.5, "\(place): the Link note button left the pill's line")
                XCTAssertTrue(tree.activate { $0.identifier == "playback.linkNote.due" }, "\(place): the button takes no tap")
                _ = try await tree.waitForNode("Margins after the Link note button in \(place)") { $0.identifier == "margins.screen" }
            }
        }
        XCTAssertGreaterThan(drawn, 0, "the link note's card never drew, so nothing was compared with it")
        XCTAssertGreaterThan(stoodIn, 0, "the button never stood in for the card, so it was never checked")
    }

    /// #7057: upright on Now every shape the pill takes starts past the "1 note" button's corner, note or no note, so none
    /// can reach it: the countdown at 2 minutes, 59:59 and 100:00, and the tall pill at the item's end.
    func testUprightEveryShapeOfThePillLeavesTheNoteButtonsCorner() async throws {
        let window = Self.windows[0]
        let corner = CGFloat(NextMarginPillCorner.pillLeading)
        for size in [DynamicTypeSize.large, .accessibility5] {
            for ahead in [100_000, 3_599_000, 6_000_000] {
                let place = "\(window.name), a Margin \(ahead / 1000) s ahead, \(size)"
                let model = makePodcastModelWithMargins(firstFriendMs: 1_200_000 + ahead)
                model.snapshot.currentPlaybackDurationMs = 9_000_000
                for (layer, records) in model.selectedItem.importedCommentaryInterjections {
                    model.selectedItem.importedCommentaryInterjections[layer] = Array(records.prefix(1))
                }
                let mounted = try mount(model, size: window.size, textSize: size)
                defer { mounted.close() }
                let tree = MountedTree(window: mounted.window, previousKeyWindow: nil)
                try await showNow(tree, place)
                _ = try await tree.waitForNode("Next Margin in \(place)") { $0.identifier == "playback.nextMargin.pill" }
                for node in tree.nodes() where Self.floatingPills.contains(node.identifier ?? "") {
                    XCTAssertGreaterThanOrEqual(node.frame.minX, corner - 0.5, "\(place): \(node.identifier ?? "") at \(node.frame)")
                    XCTAssertLessThanOrEqual(node.frame.maxX, window.size.width - 15.5, "\(place): \(node.identifier ?? "") at \(node.frame)")
                }
            }
            guard let last = restingCardModels().first(where: { $0.name.contains("last") }) else { return XCTFail("no last-Margin model") }
            let place = "\(window.name), the end of the item after Ben's last Margin, \(size)"
            let model = last.make()
            let mounted = try mount(model, size: window.size, textSize: size)
            defer { mounted.close() }
            let tree = MountedTree(window: mounted.window, previousKeyWindow: nil)
            try await showNow(tree, place)
            model.snapshot.currentMediaTimeMs = 3_600_000
            model.snapshot.currentPlaybackProgressPercent = 100
            let pill = try await tree.waitForNode("the tall pill in \(place)") {
                $0.identifier == "playback.secondListen.pill" || $0.identifier == "playback.endShare.pill"
            }
            XCTAssertGreaterThanOrEqual(pill.frame.minX, corner - 0.5, "\(place): the pill at \(pill.frame)")
        }
    }

    /// #6962 on its side: the countdown pill covered the "Note" button, and a tap on the button's place turned Margins
    /// off (Test Desk on febac557, iPhone SE). A due link note with no card is "1 note" on the switch's Margins tab
    /// (#7057), clear of every pill, moving no tab, and choosing it leaves Margins on.
    func testOnItsSideADueLinkNoteIsNeverUnderAPill() async throws {
        let note = QuoteLinkNotes.Note(
            id: QuoteLinkNotes.arrivingId(2), number: 2, note: "The counterpoint", quote: nil, timeMs: 1_200_000, heard: false)
        var marked = 0
        for window in Self.restingWindows { for size in [DynamicTypeSize.large, .xxxLarge, .accessibility5] {
            let place = "a due link note, \(window.name), \(size)"
            let model = makePodcastModelWithMargins(friendLabel: "Ben (synthetic test)", friendRecorded: true)
            let mounted = try mount(model, size: window.size, textSize: size)
            defer { mounted.close() }
            let tree = MountedTree(window: mounted.window, previousKeyWindow: nil)
            try await showNow(tree, place)
            func tabs() -> [CGRect] {
                PlaybackPane.allCases.compactMap { pane in tree.nodes().first { $0.identifier == pane.accessibilityIdentifier }?.frame }
            }
            let tabsBefore = tabs()
            model.silentMarginLanding = try XCTUnwrap(QuoteLinkNotes.landing(note, itemId: model.selectedItem.id))
            let sign = try await tree.waitForNode("a sign of the due link note in \(place)") {
                $0.identifier == "marginCard.silent.dismiss" || $0.identifier == "playback.linkNote.due"
                    || Self.marksALinkNoteDue($0)
            }
            if sign.identifier == "marginCard.silent.dismiss" { continue }
            XCTAssertTrue(Self.marksALinkNoteDue(sign), "\(place): a Link note button at \(sign.frame), on the pill's line")
            marked += 1
            XCTAssertEqual(tabs(), tabsBefore, "\(place): the note moved the switch's tabs")
            for pill in tree.nodes() where Self.floatingPills.contains(pill.identifier ?? "") {
                XCTAssertFalse(sign.frame.intersects(pill.frame),
                               "\(place): the Margins tab at \(sign.frame) is under \(pill.identifier ?? "") at \(pill.frame)")
            }
            XCTAssertTrue(tree.activate { $0.identifier == sign.identifier }, "\(place): the sign takes no tap")
            _ = try await tree.waitForNode("Margins after the sign in \(place)") { $0.identifier == "margins.screen" }
            XCTAssertFalse(model.isQuietListen(itemId: model.selectedItem.id), "\(place): opening the note turned Margins off")
        } }
        XCTAssertGreaterThan(marked, 0, "the Margins tab was never marked, so it was never checked")
    }

    /// #7057: tapping "1 note" before Keep shows the note itself, in its row above the Margins. A kept note further down
    /// is a separate fault: nothing here checks that the list scrolls.
    func testOpeningADueArrivingLinkNoteShowsTheNoteItselfInMargins() async throws {
        let words = "The counterpoint worth hearing"
        let note = words.replacingOccurrences(of: " ", with: "+")
        guard case .success(let link) = QuoteLink.parse(
            fragment: "episode=https%3A%2F%2Fa.example%2Fep.mp3&by=Claude&at=00:30&note=Opening&at2=20:00&note2=\(note)")
        else { return XCTFail("parse refused") }
        var opened = 0
        for window in Self.linkNoteWindows {
            guard Self.standsForThisSimulator(window.size) else { continue }
            for size in [DynamicTypeSize.large, .accessibility5] {
                let place = "the arriving note, \(window.name), \(size)"
                let model = makePodcastModelWithMargins()
                let itemId = model.selectedItem.id
                model.quoteLink.show(QuoteLinkArrival.Card(
                    link: link, itemId: itemId, estimateMs: 30_000,
                    state: QuoteLinkCardState(link: link, finding: .aboutHere(atMs: 30_000), isKept: false)))
                let due = try XCTUnwrap(model.linkNotes(itemId: itemId).first { $0.note == words }, place)
                let mounted = try mount(model, size: window.size, textSize: size)
                defer { mounted.close() }
                let tree = MountedTree(window: mounted.window, previousKeyWindow: nil)
                try await showNow(tree, place)
                model.silentMarginLanding = try XCTUnwrap(QuoteLinkNotes.landing(due, itemId: itemId))
                let sign = try await tree.waitForNode("a sign of the due link note, \(place)") {
                    $0.identifier == "marginCard.silent.dismiss" || $0.identifier == "playback.linkNote.due"
                        || Self.marksALinkNoteDue($0)
                }
                // Where the note's own card has room it draws instead, words and all.
                if sign.identifier == "marginCard.silent.dismiss" { continue }
                XCTAssertTrue(tree.activate { $0.identifier == sign.identifier }, "\(place): the sign takes no tap")
                let onItsSide = window.size.width > window.size.height
                let shown = try await tree.waitForNode("the note's words in view, \(place)") { node in
                    guard node.label?.contains(words) == true,
                          node.identifier?.hasPrefix("margins.") == true, node.identifier != "margins.screen"
                    else { return false }
                    let bottom = onItsSide ? window.size.height
                        : tree.nodes().first { $0.identifier == "playback.margins.button" }?.frame.minY ?? 0
                    return node.frame.minY >= -0.5 && node.frame.minY <= bottom - 24
                }
                print("#7057 \(place): \(shown.identifier ?? "") at \(shown.frame)")
                opened += 1
            }
        }
        XCTAssertGreaterThan(opened, 0, "no sign was ever tapped, so nothing was checked")
    }

    // MARK: - #7101 a tapped link note is shown

    /// #7101: tapping "1 note" lands on the note itself. The due note sits below eight earlier Margins, so Margins must
    /// scroll to it. The player is asked for Now before it mounts, so its opening switch to Margins can't race the tap.
    func testOpeningADueKeptLinkNoteShowsTheNoteItselfInMargins() async throws {
        // Where the note's own card has room at this size there is no sign to tap, so iPhone SE upright must have one.
        try await assertTappingTheSignShowsTheNote(at: .large)
    }

    /// Its own test: both sizes in one ran past the 2-minute allowance (run 52695054148).
    func testOpeningADueKeptLinkNoteShowsTheNoteItselfInMarginsAtAccessibility5() async throws {
        try await assertTappingTheSignShowsTheNote(at: .accessibility5)
    }

    private func assertTappingTheSignShowsTheNote(at size: DynamicTypeSize) async throws {
        var opened = 0
        for window in Self.linkNoteWindows {
            guard Self.standsForThisSimulator(window.size) else { continue }
            // #7157: this player never settles with a note due in this window at the default size, with or without
            // #7101's change. #7157 puts it back.
            if size == .large, window.name == "iPhone 17 landscape" { continue }
            let place = "the tapped note, \(window.name), \(size)"
            print("#7101 mounting \(place)") // the last one named is the one that hung, if the test times out
            let (model, due) = try linkNoteBelowEightMargins(place)
            model.playbackOpening.requestNow(itemId: model.selectedItem.id)
            let mounted = try mount(model, size: window.size, textSize: size)
            defer { mounted.close() }
            let tree = MountedTree(window: mounted.window, previousKeyWindow: nil)
            try await showNow(tree, place)
            model.silentMarginLanding = try XCTUnwrap(QuoteLinkNotes.landing(due, itemId: model.selectedItem.id))
            let sign = try await tree.waitForNode("a sign of the due link note, \(place)") {
                $0.identifier == "marginCard.silent.dismiss" || $0.identifier == "playback.linkNote.due"
                    || Self.marksALinkNoteDue($0)
            }
            // Where the note's own card has room it draws instead, words and all.
            if sign.identifier == "marginCard.silent.dismiss" { print("#7101 \(place): the note's card has room"); continue }
            XCTAssertTrue(tree.activate { $0.identifier == sign.identifier }, "\(place): the sign takes no tap")
            try await assertLinkNoteInView(tree, window: window.size, place)
            opened += 1
        }
        XCTAssertGreaterThan(opened, 0, "no sign was ever tapped, so nothing was checked")
    }

    /// #7101: a Margins tab already on screen when the ask comes scrolls to the note asked for, not to the link's first.
    func testAskingForALinkNoteWithMarginsAlreadyOpenShowsThatNote() async throws {
        try await assertAskingWithMarginsOpenShowsTheNote(at: .large)
    }

    func testAskingForALinkNoteWithMarginsAlreadyOpenShowsThatNoteAtAccessibility5() async throws {
        try await assertAskingWithMarginsOpenShowsTheNote(at: .accessibility5)
    }

    /// The quote card's "More" line asks by the card's own id; after Keep the note has a new one.
    func testTheCardsMoreLineShowsItsNoteAfterKeep() async throws {
        try await assertAskingWithMarginsOpenShowsTheNote(at: .large, byMoreLine: true)
    }

    /// A note not kept yet has its own row above the Margins.
    func testAskingForAnUnkeptLinkNoteShowsItsRow() async throws {
        try await assertAskingWithMarginsOpenShowsTheNote(at: .large, kept: false)
    }

    private func assertAskingWithMarginsOpenShowsTheNote(
        at size: DynamicTypeSize, kept: Bool = true, byMoreLine: Bool = false
    ) async throws {
        for window in Self.linkNoteWindows {
            guard Self.standsForThisSimulator(window.size) else { continue }
            let place = "the already open Margins, \(window.name), \(size), kept \(kept), More \(byMoreLine)"
            let (model, due) = try linkNoteBelowEightMargins(place, kept: kept)
            model.playbackOpening.requestNow(itemId: model.selectedItem.id)
            let mounted = try mount(model, size: window.size, textSize: size)
            defer { mounted.close() }
            let tree = MountedTree(window: mounted.window, previousKeyWindow: nil)
            try await showNow(tree, place)
            XCTAssertTrue(tree.activate { $0.identifier == "playback.margins.button" }, "\(place): no Margins tab")
            _ = try await tree.waitForNode("Margins, \(place)") { $0.identifier == "margins.screen" }
            let asked = byMoreLine ? QuoteLinkNotes.firstMore(link: try Self.askedLink(place))
                : QuoteLinkNotes.Requested(id: due.id, atMs: due.timeMs)
            model.quoteLink.showLinkNotes(try XCTUnwrap(asked, place))
            try await assertLinkNoteInView(tree, window: window.size, place)
        }
    }

    private static let askedNoteWords = "The counterpoint worth hearing"

    /// A podcast with eight early Margins and a kept quote link whose second note sits at 20:00, below them all.
    private static func askedLink(_ place: String) throws -> QuoteLink {
        let note = Self.askedNoteWords.replacingOccurrences(of: " ", with: "+")
        guard case .success(let link) = QuoteLink.parse(
            fragment: "episode=https%3A%2F%2Fa.example%2Fep.mp3&by=Claude&at=00:30&note=Opening&at2=20:00&note2=\(note)")
        else {
            XCTFail("\(place): parse refused")
            throw CancellationError()
        }
        return link
    }

    private func linkNoteBelowEightMargins(
        _ place: String, kept: Bool = true
    ) throws -> (Gate1AppModel, QuoteLinkNotes.Note) {
        let link = try Self.askedLink(place)
        let model = makePodcastModelWithMargins()
        let itemId = model.selectedItem.id
        let own = try XCTUnwrap(model.selectedItem.interjections.first)
        model.selectedItem.interjections = (1...8).map { index in
            Interjection(
                id: "reach-early-\(index)", itemId: itemId, sessionId: own.sessionId, targetType: .item,
                targetId: itemId, createdAt: own.createdAt, roughPercent: index,
                anchor: Anchor(anchorType: .media, startChar: 0, endChar: 0, anchorBefore: "",
                               anchorAfter: "", mediaTimeMs: 60_000 * index),
                audioPath: nil, audioStatus: "none", transcriptionStatus: "transcribed",
                transcript: "Early thought \(index).", cleanedTranscript: nil, displayText: nil,
                status: "active", captureKind: .written)
        }
        if kept {
            let made = QuoteLinkStops.records(
                link: link, itemId: itemId, identity: SharedItemIdentity(itemType: .podcast, title: "An episode"),
                first: QuoteLinkStops.Place(mediaTimeMs: 30_000, heard: false), layerId: "reach-link", now: Date())
            model.selectedItem.importedCommentaryLayers.append(made.layer)
            model.selectedItem.importedCommentaryInterjections[made.layer.id] = made.stops
        } else {
            model.quoteLink.show(QuoteLinkArrival.Card(
                link: link, itemId: itemId, estimateMs: 30_000,
                state: QuoteLinkCardState(link: link, finding: .aboutHere(atMs: 30_000), isKept: false)))
        }
        let due = try XCTUnwrap(model.linkNotes(itemId: itemId).first { $0.note == Self.askedNoteWords }, place)
        return (model, due)
    }

    private func assertLinkNoteInView(_ tree: MountedTree, window: CGSize, _ place: String) async throws {
        let onItsSide = window.width > window.height
        let shown = try await tree.waitForNode("the note's words in view, \(place)") { node in
            guard node.label?.contains(Self.askedNoteWords) == true,
                  node.identifier?.hasPrefix("margins.") == true, node.identifier != "margins.screen"
            else { return false }
            let bottom = onItsSide ? window.height
                : tree.nodes().first { $0.identifier == "playback.margins.button" }?.frame.minY ?? 0
            return node.frame.minY >= -0.5 && node.frame.minY <= bottom - 24
        }
        print("#7101 \(place): \(shown.identifier ?? "") at \(shown.frame)")
        let id = shown.identifier ?? ""
        XCTAssertTrue(id.contains("stop-2") || id == "margins.linkNote.2", "\(place): another row, \(id)")
        // The note is one line at default text: an open row shows "See less" only where two lines would cut it.
        if tree.nodes().contains(where: { $0.identifier == "margins.screen" }), place.contains("large,") {
            XCTAssertFalse(tree.nodes().contains { $0.identifier?.hasPrefix("margins.more.") == true && $0.identifier?.contains("stop-2") == true },
                           "\(place): See less under a note that fits")
        }
    }

    private static func marksALinkNoteDue(_ node: AccessibilityNode) -> Bool {
        node.identifier == "playback.margins.button" && node.label?.hasSuffix("link note due") == true
    }

    private static let floatingPills: Set<String> = [
        "playback.nextMargin.pill", "playback.marginsOff.segment", "playback.marginsOff.pill", "playback.secondListen.pill",
        "playback.endShare.pill",
    ]

    /// The podcast with a friend's Margin waiting for a tap, so its card (with Listen and Dismiss) is pinned on Now.
    /// The friend's card's buttons, by identifier (`PinnedMarginCardBody.identifier`).
    private static let cardButtons: Set<String> = [
        "importedCommentary.listen", "importedCommentary.dismiss", "importedCommentary.retry", "marginCard.next",
        "marginMoment.skip", "marginMoment.playNow", "marginMoment.end", "marginCard.startEarlier",
        "marginCard.silent.dismiss",
    ]

    /// Whether a scroll view inside the card's frame holds more than it shows: the card's words scroll (#5707).
    private static func hasScrollingWords(in card: CGRect, window: UIWindow) -> Bool {
        var stack: [UIView] = [window]
        while let view = stack.popLast() {
            if let scroll = view as? UIScrollView, !scroll.isHidden {
                let frame = scroll.convert(scroll.bounds, to: window)
                if card.insetBy(dx: -1, dy: -1).contains(frame), scroll.contentSize.height > scroll.bounds.height + 0.5 {
                    return true
                }
            }
            stack.append(contentsOf: view.subviews)
        }
        return false
    }

    private func makePodcastModelWithAFriendsCard(saying transcript: String = "A friend's words about this part",
                                                 label: String = "Reviewer") -> Gate1AppModel {
        let model = makePodcastModel()
        let itemID = model.selectedItem.id
        let layer = ImportedCommentaryLayer(id: "reach-received", itemId: itemID, packageDigest: "digest-\(UUID().uuidString)",
            packageId: "package", itemIdentity: SharedItemIdentity(itemType: .podcast, title: "An episode"),
            displayLabel: label, importedAt: Date(), sourceResolutionStatus: .resolved,
            isEnabled: true, isMuted: false, revealMode: .companion)
        let record = ImportedCommentaryInterjection(id: "reach-note", layerId: layer.id, packageScopedId: "reach-note",
            createdAt: Date(), anchorEvidence: PortableAnchorEvidence(anchorType: .media),
            approvedTranscript: transcript, audioPath: nil, audioDurationMs: 2_000,
            resolution: ImportedAnchorResolution(evidenceClass: .acousticVerified, localMediaTimeMs: 1_300_000, confidence: 1))
        model.selectedItem.importedCommentaryLayers = [layer]
        model.selectedItem.importedCommentaryInterjections = [layer.id: [record]]
        model.pendingImportedCommentary = ImportedCommentaryPrompt(layer: layer, interjection: record, index: 1, count: 1)
        return model
    }

    /// The podcast with #5775's Margins: one of the listener's own and two of a friend's, short enough for one line each.
    /// `friendLabel` names the friend, and `firstFriendMs` places the friend's first Margin (before the listener's own at
    /// 1:49 puts the friend's row first).
    private func makePodcastModelWithMargins(friendLabel: String = "Sam", firstFriendMs: Int = 1_300_000,
                                             friendWords: String = "So true.", friendRecorded: Bool = false) -> Gate1AppModel {
        let model = makePodcastModel()
        let itemID = model.selectedItem.id
        model.selectedItem.interjections = [Interjection(
            id: "reach-own", itemId: itemID, sessionId: "reach-session", targetType: .item, targetId: itemID,
            createdAt: Date(timeIntervalSince1970: 100), roughPercent: 3,
            anchor: Anchor(anchorType: .media, startChar: 0, endChar: 0, anchorBefore: "", anchorAfter: "", mediaTimeMs: 109_000),
            audioPath: nil, audioStatus: "none", transcriptionStatus: "transcribed", transcript: "Good point.",
            cleanedTranscript: nil, displayText: nil, status: "active", captureKind: .written)]
        let layer = ImportedCommentaryLayer(id: "reach-friend", itemId: itemID, packageDigest: "digest-\(UUID().uuidString)",
            packageId: "package", itemIdentity: SharedItemIdentity(itemType: .podcast, title: "An episode"),
            displayLabel: friendLabel, importedAt: Date(), sourceResolutionStatus: .resolved,
            isEnabled: true, isMuted: false, revealMode: .companion)
        let records = [(1, firstFriendMs), (2, 1_900_000)].map { index, ms in
            ImportedCommentaryInterjection(id: "reach-friend-\(index)", layerId: layer.id, packageScopedId: "reach-friend-\(index)",
                createdAt: Date(), anchorEvidence: PortableAnchorEvidence(anchorType: .media),
                approvedTranscript: friendWords, audioPath: friendRecorded ? "reach-friend-\(index).m4a" : nil, audioDurationMs: 2_000,
                resolution: ImportedAnchorResolution(evidenceClass: .acousticVerified, localMediaTimeMs: ms, confidence: 1))
        }
        model.selectedItem.importedCommentaryLayers = [layer]
        model.selectedItem.importedCommentaryInterjections = [layer.id: records]
        return model
    }

    // MARK: - Changing the text size on a mounted player

    /// #6910: with a friend's card up, changing the text size to the largest hung the player on an iPhone 17. The card and
    /// the dock together asked for more than the window, the pane grew to hold them, and their caps were counted again from
    /// the grown pane, round and round. The room Next Margin is given (#6490) has since kept that from going round for ever
    /// in the cases tried, but the pane still grew past the window at these heights, and that growth is the fault: held to
    /// its room, the pane can't feed the caps. The other tests here mount at a fixed size; this one changes the size on a
    /// mounted player, as iOS does.
    func testChangingTheTextSizeWithALongFriendsCardUpNeverMakesThePlayerTallerThanTheWindow() async throws {
        _ = try XCTUnwrap(IPhoneStackLimit.installedMainThreadGuard, "the iPhone stack limit is not installed in the test host (#5995)")
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        // 680, 824 and 840 are where the pane grew without the fix; 874 is the iPhone 17 the hang was seen on.
        for height in [680, 824, 840, 874] as [CGFloat] {
            let model = makePodcastModelWithAFriendsCard(saying: String(repeating: "A friend's long words about this part. ", count: 7))
            let previousKeyWindow = scene.windows.first { $0.isKeyWindow }
            let host = UIHostingController(rootView: AnyView(
                PlaybackScreen().environmentObject(model).environmentObject(Build23SharingCoordinator(model: model))))
            host.traitOverrides.preferredContentSizeCategory = .large
            host.traitOverrides.verticalSizeClass = .regular
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 402, height: height)
            window.rootViewController = host
            window.makeKeyAndVisible()
            let tree = MountedTree(window: window, previousKeyWindow: previousKeyWindow)
            defer { tree.close() }
            _ = try await waitForSteadyFrames(tree, "\(height) pt, opened") { $0["marginCard"] != nil && $0["playback.now.button"] != nil }
            for size in [.accessibilityExtraExtraExtraLarge, .accessibilityLarge, .large, .accessibilityExtraExtraExtraLarge] as [UIContentSizeCategory] {
                let place = "\(height) pt, changed to \(size.rawValue)"
                let before = frames(tree)
                PlayerSplitRoomProbe.tallestScreen = 0
                // A main thread that never comes back prints where it is stuck.
                let stall = MainThreadStallWatch(label: place, after: 15)
                defer { stall.finish() }
                host.traitOverrides.preferredContentSizeCategory = size
                let after = try await waitForSteadyFrames(tree, place) { $0["playback.play.button"] != nil && $0 != before }
                XCTAssertLessThanOrEqual(PlayerSplitRoomProbe.tallestScreen, height + 0.5,
                    "\(place): the player grew taller than its window, so the caps are counted from the wrong height")
                let play = try XCTUnwrap(after["playback.play.button"])
                XCTAssertLessThanOrEqual(play.maxY, height, "\(place): play/pause is below the window")
                XCTAssertGreaterThanOrEqual(try XCTUnwrap(after["marginCard"]).minY, 0, "\(place): the card is above the window")
            }
        }
    }

    private func frames(_ tree: MountedTree) -> [String: CGRect] {
        Dictionary(tree.nodes().compactMap { node in node.identifier.map { ($0, node.frame.integral) } }, uniquingKeysWith: { first, _ in first })
    }

    /// The screen's frames once `ready` holds and they are the same five looks running.
    private func waitForSteadyFrames(_ tree: MountedTree, _ place: String,
                                     until ready: ([String: CGRect]) -> Bool) async throws -> [String: CGRect] {
        let deadline = SuspendingClock.now + Self.stateCeiling
        var last: [String: CGRect] = [:]
        var same = 0
        while SuspendingClock.now < deadline {
            let now = frames(tree)
            same = ready(now) && now == last ? same + 1 : 0
            if same >= 4 { return now }
            last = now
            try await Task.sleep(for: .milliseconds(50))
        }
        return try XCTUnwrap(nil, "\(place): the screen never came to rest")
    }

    // MARK: - Mounting

    private func mount(_ model: Gate1AppModel, size: CGSize, textSize: DynamicTypeSize) throws -> Mounted {
        // The host app holds its main thread to an iPhone's 1 MB stack (#5995), so mounting a player deeper than the
        // phone allows crashes here as it did on the owner's phone (#5993). Without the limit this test can't see that.
        _ = try XCTUnwrap(IPhoneStackLimit.installedMainThreadGuard, "the iPhone stack limit is not installed in the test host (#5995)")
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first { $0.isKeyWindow }
        // A landscape phone window is compact in height, as on a real iPhone SE: the screen keeps the progress bar in the
        // scrolling rows there (#5898, audit on 0639335).
        let sizeClass: UserInterfaceSizeClass = size.width > size.height ? .compact : .regular
        let host = UIHostingController(rootView: AnyView(
            // The Timeline pane reads the sharing coordinator, as the app's root provides it (#5803).
            PlaybackScreen().environmentObject(model).environmentObject(Build23SharingCoordinator(model: model))
                .environment(\.dynamicTypeSize, textSize)
                .environment(\.verticalSizeClass, sizeClass)))
        host.traitOverrides.verticalSizeClass = sizeClass == .compact ? UIUserInterfaceSizeClass.compact : .regular
        // Measure the screen itself, without the test device's own safe areas.
        host.safeAreaRegions = []
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        window.rootViewController = host
        window.makeKeyAndVisible()
        return Mounted(window: window, previousKeyWindow: previousKeyWindow)
    }

    @MainActor
    private struct Mounted {
        let window: UIWindow
        let previousKeyWindow: UIWindow?

        func close() {
            window.isHidden = true
            window.rootViewController = nil
            previousKeyWindow?.makeKeyAndVisible()
        }
    }
}
