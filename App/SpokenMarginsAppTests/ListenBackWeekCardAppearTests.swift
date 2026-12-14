import SessionKit
import SessionKitPersistence
import SwiftUI
import XCTest
@testable import SpokenMarginsApp

/// The Margins tab's "Your week" card comes for real Margins, with no UI-test seed (#5630).
///
/// The Test Desk wrote three Margins on two days on main aba10ad and the card never came, even after a relaunch (issue
/// comment 7688732419): `ListenBackWeekCard` hung its only `refresh` calls on a `Group` whose one child was the hidden
/// card, so they never ran. These tests mount the real card in a window, the way the tab draws it, with a fresh
/// `ListenBackWeek`, and wait for the card to leave `.hidden`.
@MainActor
final class ListenBackWeekCardAppearTests: XCTestCase {
    private var mounted: UIWindow?
    private var previousKeyWindow: UIWindow?
    private var week: ListenBackWeek?
    private var model: Gate1AppModel?

    /// The week's history and files live in the host's Application Support, not the test's folder: start and end clean.
    private func clearListenBackFolder() throws {
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        try? FileManager.default.removeItem(at: ListenBackItem.folder(applicationSupport: support))
    }

    override func setUp() async throws {
        try await super.setUp()
        try clearListenBackFolder()
    }

    override func tearDown() async throws {
        if let week, let model { week.stopPreparing(model: model) }
        try clearListenBackFolder()
        model?.pause()
        mounted?.isHidden = true
        mounted?.rootViewController = nil
        previousKeyWindow?.makeKeyAndVisible()
        mounted = nil
        week = nil
        model = nil
        try await super.tearDown()
    }

    /// The SwiftUI fact behind the bug, so a later reader can see it fail or pass on its own: a watcher on a `Group` whose
    /// only child is a false `if` is given to no view, while the same watcher on a stack with a child that is always there
    /// runs. The always-there one is waited on first, so the other had the same chance to run.
    func testAWatcherOnAGroupWhoseOnlyChildIsHiddenNeverRuns() async throws {
        let seen = Seen()
        try mount(AnyView(VStack(spacing: 0) {
            Group {
                if seen.never { Text("hidden") }
            }
            .onAppear { seen.onGroup = true }
            VStack(spacing: 0) {
                Color.clear.frame(height: 0)
                if seen.never { Text("hidden") }
            }
            .onAppear { seen.onStack = true }
        }))
        try await pollUntil { seen.onStack }
        XCTAssertTrue(seen.onStack, "the always-there stack's onAppear runs")
        XCTAssertFalse(seen.onGroup, "if this now runs, SwiftUI changed: the scan in scripts/tests can be relaxed")
    }

    /// The Desk's path, after a relaunch: the tab opens on Margins that already make a week.
    func testTheCardComesWhenTheTabOpensOnAWeekOfMargins() async throws {
        let (model, week) = try await makeModel()
        try await addWeek(model)
        try mount(AnyView(ListenBackWeekCard(week: week).environmentObject(model)))
        try await pollUntil { week.card != .hidden }
        XCTAssertNotEqual(week.card, .hidden, "3 Margins on 2 days: the card shows")
    }

    /// The Desk's path, first time: the tab is open with no Margins, then three are written across two days.
    func testTheCardComesWhenMarginsAreWrittenWhileTheTabIsOpen() async throws {
        let (model, week) = try await makeModel()
        try mount(AnyView(ListenBackWeekCard(week: week).environmentObject(model)))
        XCTAssertEqual(week.card, .hidden, "no Margins yet")
        try await addWeek(model)
        try await pollUntil { week.card != .hidden }
        XCTAssertNotEqual(week.card, .hidden, "3 Margins on 2 days written while the tab was open: the card shows")
    }

    // MARK: - Helpers

    private final class Seen {
        let never = false
        var onGroup = false
        var onStack = false
    }

    private func makeModel() async throws -> (Gate1AppModel, ListenBackWeek) {
        let root = FileManager.default.temporaryDirectory.appending(path: "listen-back-card-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient(), databaseURLOverride: root.appending(path: "library.sqlite"))
        model.resetAndSeed()
        try await pollUntil { model.store != nil }
        let week = ListenBackWeek()
        self.model = model
        self.week = week
        return (model, week)
    }

    /// Three written Margins on the seeded item: two today, one 26 hours ago, so they fall on two days of the week.
    private func addWeek(_ model: Gate1AppModel) async throws {
        let store = try XCTUnwrap(model.store)
        let itemId = model.selectedItem.id
        model.startItem(id: itemId) // a real session for the Margins, as a listener's Write a Margin has
        model.pause()
        let sessionId = try XCTUnwrap(model.snapshot.sessionId)
        let now = Date()
        let times = [now.addingTimeInterval(-26 * 3_600), now.addingTimeInterval(-60), now]
        for (index, createdAt) in times.enumerated() {
            let start = index * 40
            try store.saveInterjection(Interjection(
                id: "week-\(index)", itemId: itemId, sessionId: sessionId, targetType: .item, targetId: itemId,
                createdAt: createdAt, roughPercent: 10 * (index + 1),
                anchor: Anchor(anchorType: .text, startChar: start, endChar: start + 20, anchorBefore: "", anchorAfter: ""),
                audioPath: nil, audioStatus: "none", transcriptionStatus: "complete", transcript: "A thought \(index)",
                cleanedTranscript: nil, displayText: "A thought \(index)", status: "active", captureKind: .written))
        }
        model.refreshMarginRows()
        try await pollUntil { model.marginRows.filter { $0.interjection.id.hasPrefix("week-") }.count == 3 }
        XCTAssertEqual(model.marginRows.filter { $0.interjection.id.hasPrefix("week-") }.count, 3)
    }

    private func mount(_ view: AnyView) throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        previousKeyWindow = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        window.rootViewController = UIHostingController(rootView: ScrollView { LazyVStack(alignment: .leading, spacing: 0) { view } })
        window.makeKeyAndVisible()
        mounted = window
    }
}
