@testable import SessionKit
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// A row moves only when the listener moved it (#6512; the owner, 2026-12-18: "never, ever have a button shift underneath
/// someone's finger"). The scrolling-list half of #6479: each test mounts a piece with an arrival absent and present and
/// fails if a control under it moves. The docks have `ButtonsStayPutTests`; the hold's rule has `ArrivalHoldLedgerTests`.
@MainActor
final class ListRowsStayPutTests: XCTestCase {
    private static let phone = CGSize(width: 393, height: 852)
    private var automationWasEnabled: Int32?

    override func setUp() async throws {
        try await super.setUp()
        automationWasEnabled = AccessibilityAutomation.enable()
    }

    override func tearDown() async throws {
        if let automationWasEnabled { AccessibilityAutomation.set(automationWasEnabled) }
        try await super.tearDown()
    }

    // MARK: - Timeline: the playing mark costs no height

    func testATimelineRowIsAsTallPlayingAsNot() {
        for size in [DynamicTypeSize.large, .accessibility3] {
            for (name, row) in timelineRows() {
                let quiet = height(row(false), size)
                let playing = height(row(true), size)
                XCTAssertEqual(quiet, playing, accuracy: 0.5,
                               "\(name) at \(size): \(quiet) pt quiet, \(playing) pt playing; every row under it moved")
            }
        }
    }

    // MARK: - Now: the status line and the scene summary keep their room

    func testNowRowsStayPutWhenTheStatusLineComesAndGoes() async throws {
        let statuses: [String?] = [nil, "Finished", "Writing out 2 Margins… one of them is long enough to need more room than a line"]
        for size in [DynamicTypeSize.large, .accessibility3] {
            var frames: [CGRect] = []
            for status in statuses {
                let view = VStack(alignment: .leading, spacing: 12) {
                    Text("The AI Bubble Question").font(.title2)
                    NowStatusLineSlot {
                        // As the screen draws them: the slot keeps subheadline room, and nothing larger goes in it.
                        if status == "Finished" {
                            Label("Finished", systemImage: "checkmark").font(.subheadline.weight(.semibold))
                        } else if let status {
                            Text(status).font(.subheadline)
                        }
                    }
                    Toggle("Play Samantha's Margins as they come", isOn: .constant(true)).accessibilityIdentifier("probe.toggle")
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 22)
                frames.append(try await frame(of: "probe.toggle", in: view, size: size))
            }
            assertSame(frames, "the auto-play switch", size)
        }
    }

    func testNearbyMarginsStayPutWhenTheSceneSummaryChanges() async throws {
        let summaries = [
            "Kevin and Casey work through the data-center math: who pays for the buildout and how long the chips last.",
            "A short one.",
            "The hosts ask whether the spending looks like the railways or the dot-com years, and what the difference means for anyone holding the debt when the music stops.",
        ]
        let room = SceneSummarySelector.roomSummaries(in: summaries.enumerated().map {
            SceneSummarySpan(sceneId: "s\($0.offset)", startMs: $0.offset * 1_000, endMs: nil, summary: $0.element)
        })
        for size in [DynamicTypeSize.large, .accessibility3] {
            var frames: [CGRect] = []
            for summary in ([nil] as [String?]) + summaries.map { $0 } {
                let view = VStack(alignment: .leading, spacing: 8) {
                    SceneSummaryRoom(room: room, summary: summary, followsChapters: true)
                    Text("Nearby Margins")
                    Button("Samantha · now") {}.accessibilityIdentifier("probe.margin")
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 22)
                frames.append(try await frame(of: "probe.margin", in: view, size: size))
            }
            assertSame(frames, "the first Nearby Margins row", size)
        }
    }

    // MARK: - Holds: an arrival while the screen shows waits; a line leaving keeps its room

    func testAButtonUnderACardThatArrivesWhileTheScreenShowsStaysPut() async throws {
        let clock = TestClock()
        let visit = ArrivalVisit(now: { clock.now })
        let arrivals = Arrivals()
        let mounted = try mount(HoldProbe(arrivals: arrivals, keepsRoom: false), visit: visit)
        defer { mounted.close() }
        let before = try await steadyFrame(of: "probe.row", in: mounted)
        clock.now += 3 // past the opening window
        arrivals.present = true
        let after = try await steadyFrame(of: "probe.row", in: mounted)
        XCTAssertEqual(before.minY, after.minY, accuracy: 0.5, "the row moved when the card came on its own")
        XCTAssertNil(mounted.nodes().first { $0.identifier == "probe.card" }, "the card waits for the next visit")

        // The next visit shows it, with nothing else on the screen redrawing.
        visit.end()
        visit.begin()
        let nextVisit = try await steadyFrame(of: "probe.card", in: mounted)
        XCTAssertGreaterThan(nextVisit.height, 0)
    }

    func testAButtonUnderALineThatLeavesOnItsOwnStaysPut() async throws {
        let clock = TestClock()
        let visit = ArrivalVisit(now: { clock.now })
        let arrivals = Arrivals()
        arrivals.present = true
        let mounted = try mount(HoldProbe(arrivals: arrivals, keepsRoom: true), visit: visit)
        defer { mounted.close() }
        let with = try await steadyFrame(of: "probe.row", in: mounted)
        clock.now += 3
        arrivals.present = false
        let without = try await steadyFrame(of: "probe.row", in: mounted)
        XCTAssertEqual(with.minY, without.minY, accuracy: 0.5, "the row moved up when the line left on its own")
    }

    func testAnArrivalWhileTheScreenIsOpeningShows() async throws {
        let clock = TestClock()
        let visit = ArrivalVisit(now: { clock.now })
        let arrivals = Arrivals()
        let mounted = try mount(HoldProbe(arrivals: arrivals, keepsRoom: false), visit: visit)
        defer { mounted.close() }
        arrivals.present = true
        let card = try await steadyFrame(of: "probe.card", in: mounted)
        XCTAssertGreaterThan(card.height, 0, "part of the screen loading, so it shows")
    }

    // MARK: - Pieces

    private final class TestClock {
        var now = Date(timeIntervalSince1970: 10_000)
    }

    private final class Arrivals: ObservableObject {
        @Published var present = false
    }

    private struct HoldProbe: View {
        @ObservedObject var arrivals: Arrivals
        let keepsRoom: Bool

        var body: some View {
            VStack(spacing: 8) {
                Spacer().frame(height: 40)
                HoldsArrival(key: "probe", isPresent: arrivals.present, keepsRoomWhenGone: keepsRoom) {
                    Text("Showing the last local snapshot\nand a second line")
                        .accessibilityIdentifier("probe.card")
                }
                Button("A row") {}.accessibilityIdentifier("probe.row")
                Spacer(minLength: 0)
            }
        }
    }

    private func timelineRows() -> [(String, (Bool) -> TimelineRailRow)] {
        let chapter = Chapter(id: "c", title: "The Quest for Sane Regulations", startChar: 0, endChar: 10, percent: 50)
        let chapterEntry = TimelineRailEntry(id: "source.chapter.c", position: 50, rank: 0, provenance: .source,
                                             title: chapter.title, detail: "", action: .chapter(chapter),
                                             positionLabel: .init(corner: "48%", spoken: "48 percent"))
        let element = SourceElement(id: "l", kind: .link, start: 0, label: "Senator Chris Van Hollen", url: "https://x.com/s")
        let linkEntry = TimelineRailEntry(id: "source.element.l", position: 50, rank: 0, provenance: .source,
                                          title: element.label, detail: "", action: .sourceElement(element))
        let words = "The survey was funded by the harbour trust and run over three winters."
        let note = FootnoteTimelineEntry(label: "3", citationStart: 0, sentenceStart: 0, noteText: words)
        let noteEntry = TimelineRailEntry(id: "footnote.3", position: 48, rank: 0, provenance: .source, title: words,
                                          detail: "", action: .footnote(note))
        return [
            ("chapter", { TimelineRailRow(entry: chapterEntry, isCurrent: $0, isFirst: false, isLast: false,
                                          currentLine: $0 ? "Playing · 12:30 · 48%" : nil, action: {}) }),
            ("folded chapter", { TimelineRailRow(entry: chapterEntry, isCurrent: false, isFirst: false, isLast: false,
                                                 hidden: .init(hiddenCount: 4, hasNew: false, containsCurrent: $0), action: {}) }),
            ("link", { TimelineRailRow(entry: linkEntry, isCurrent: $0, isFirst: false, isLast: false,
                                       currentLine: $0 ? "Playing · 12:30 · 48%" : nil, action: {}) }),
            ("footnote", { TimelineRailRow(entry: noteEntry, isCurrent: $0, isFirst: false, isLast: false,
                                           currentLine: $0 ? "Playing · 12:30 · 48%" : nil, action: {}) }),
        ]
    }

    // MARK: - Mounting

    private struct ControlMissing: Error {}

    private func height(_ view: some View, _ size: DynamicTypeSize) -> CGFloat {
        let root = view
            .frame(width: 302)
            .fixedSize(horizontal: false, vertical: true)
            .environment(\.dynamicTypeSize, size)
        return UIHostingController(rootView: root).sizeThatFits(in: CGSize(width: 302, height: 4_000)).height
    }

    private func assertSame(_ frames: [CGRect], _ name: String, _ size: DynamicTypeSize,
                            file: StaticString = #filePath, line: UInt = #line) {
        guard let first = frames.first else { return }
        for other in frames.dropFirst() {
            XCTAssertEqual(first.minY, other.minY, accuracy: 0.5, "\(name) moved from \(first) to \(other) (\(size))",
                           file: file, line: line)
        }
    }

    /// Mounts `view` at the top of a phone window and reads the control's frame once it holds still.
    private func frame(of id: String, in view: some View, size: DynamicTypeSize) async throws -> CGRect {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: Self.phone)
        window.rootViewController = UIHostingController(rootView: AnyView(view.environment(\.dynamicTypeSize, size)))
        window.makeKeyAndVisible()
        let mounted = MountedTree(window: window, previousKeyWindow: previousKeyWindow)
        defer { mounted.close() }
        return try await steadyFrame(of: id, in: mounted)
    }

    private func mount(_ view: some View, visit: ArrivalVisit) throws -> MountedTree {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: Self.phone)
        window.rootViewController = UIHostingController(rootView: AnyView(view.environment(\.arrivalVisit, visit)))
        visit.begin()
        window.makeKeyAndVisible()
        return MountedTree(window: window, previousKeyWindow: previousKeyWindow)
    }

    /// The control's frame once it holds still for two polls.
    private func steadyFrame(of id: String, in mounted: MountedTree) async throws -> CGRect {
        var last: CGRect?
        var steady = 0
        try await pollUntil(timeout: .seconds(20), pollEvery: .milliseconds(50)) {
            mounted.window.layoutIfNeeded()
            let found = mounted.nodes().first { $0.identifier == id }.map { mounted.window.convert($0.frame, from: nil) }
            guard let found else { steady = 0; last = nil; return false }
            steady = found == last ? steady + 1 : 0
            last = found
            return steady >= 2
        }
        guard let last else {
            XCTFail("never found \(id) on screen")
            throw ControlMissing()
        }
        return last
    }
}
