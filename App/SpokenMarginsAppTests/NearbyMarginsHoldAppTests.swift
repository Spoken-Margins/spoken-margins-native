import SessionKit
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// Nearby Margins on Now holds still while it plays (#7114). Worked out from the playhead alone, the first row left
/// between two Margins and every row under it slid up, so a tap aimed at one Margin could start the next. These mount
/// the real Now list with six Margins, step the clock as play does, and read where each row's Play is.
@MainActor
final class NearbyMarginsHoldAppTests: XCTestCase {
    private var automationWasEnabled: Int32?

    override func setUp() async throws {
        try await super.setUp()
        automationWasEnabled = AccessibilityAutomation.enable()
    }

    override func tearDown() async throws {
        if let automationWasEnabled { AccessibilityAutomation.set(automationWasEnabled) }
        try await super.tearDown()
    }

    private struct Timeout: Error {}

    /// 2:00, 5:00, 8:00, 11:40, 15:00 and 18:20.
    private static let places = [("a", 120), ("b", 300), ("c", 480), ("d", 700), ("e", 900), ("f", 1_100)]

    func testEveryListedRowsPlayStaysWherePlayFindsIt() async throws {
        let windows = [CGSize(width: 402, height: 874), CGSize(width: 375, height: 667), CGSize(width: 667, height: 375)]
        for window in windows {
            for size in [DynamicTypeSize.large, .accessibility5] {
                try await check(window: window, size: size)
            }
        }
    }

    private func check(window size: CGSize, size textSize: DynamicTypeSize) async throws {
        let context = "\(size), \(textSize)"
        let model = makeModel(at: 509)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        window.rootViewController = UIHostingController(rootView: ScrollView {
            PlaybackNowView().padding(.horizontal, 22).frame(maxWidth: .infinity, alignment: .leading)
        }
        .environmentObject(model)
        .environment(\.dynamicTypeSize, textSize))
        window.makeKeyAndVisible()
        let mounted = MountedTree(window: window, previousKeyWindow: previousKeyWindow)
        defer { mounted.close() }

        func row(_ id: String) -> AccessibilityNode? {
            mounted.nodes().first { $0.identifier == "playback.now.margin.session::\(id)" }
        }
        func plays(_ ids: [String]) -> [CGRect] {
            ids.compactMap { id in mounted.nodes().first { $0.identifier == "playback.now.margin.session::\(id).play" }?.frame }
        }
        /// Waits until `id`'s row says `countdown`, so the list has been drawn at the new reading, then for it to hold.
        func drawn(_ id: String, _ countdown: String, listing ids: [String]) async throws -> [CGRect] {
            var last: [CGRect] = []
            var steady = 0
            let deadline = ContinuousClock.now + .seconds(20)
            while ContinuousClock.now < deadline {
                window.layoutIfNeeded()
                let frames = plays(ids)
                let ready = row(id)?.label?.contains(countdown) == true && frames.count == ids.count
                steady = ready && frames == last ? steady + 1 : 0
                last = frames
                if steady >= 3 { return frames }
                try await Task.sleep(for: .milliseconds(50))
            }
            XCTFail("never drew \(ids) with \(id) \(countdown) (\(context)): \(mounted.nodes().compactMap(\.identifier))")
            throw Timeout()
        }

        let listed = ["a", "b", "c", "d"]
        _ = try await drawn("d", "in 3:11", listing: listed)
        // The list is chosen again for what loads while the screen opens, a window of wall-clock time.
        try await Task.sleep(for: .seconds(ArrivalHoldLedger.openingWindow + 0.2)) // fixed-sleep ok: the product's window is a clock
        let before = try await drawn("d", "in 3:11", listing: listed)

        model.snapshot.currentMediaTimeMs = 511_000 // past the midpoint of 2:00 and 14:58: no Margin passes
        let after = try await drawn("d", "in 3:09", listing: listed)
        XCTAssertEqual(after, before, "a row moved between two Margins (\(context))")
        XCTAssertNil(row("e"), "nothing joins until the next Margin needs listing (\(context))")

        model.snapshot.currentMediaTimeMs = 701_000 // 11:40 has passed
        let joined = try await drawn("e", "in 3:19", listing: listed + ["e"])
        XCTAssertEqual(Array(joined.prefix(4)), before, "a row moved as a Margin passed (\(context))")
        XCTAssertGreaterThan(joined[4].minY, joined[3].minY, "the next Margin joins at the end (\(context))")

        // The listener's own move chooses the list afresh.
        model.listenerMovedSource()
        model.snapshot.currentMediaTimeMs = 1_000_000
        _ = try await drawn("f", "in 1:40", listing: ["c", "d", "e", "f"])
        XCTAssertNil(row("a"), "the list was chosen again around the new place (\(context))")
    }

    /// A podcast episode paused at `seconds` with the listener's six Margins: only the screen's published inputs.
    private func makeModel(at seconds: Int) -> Gate1AppModel {
        let database = FileManager.default.temporaryDirectory
            .appendingPathComponent("nearby-hold-\(UUID().uuidString).sqlite")
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient(), databaseURLOverride: database)
        var episode = ItemDetailState(id: "nearby-episode", title: "An episode", text: "")
        episode.isNativeAudio = true
        model.selectedItem = episode.includingTimelineSource(nil)
        var snapshot = SessionSnapshot()
        snapshot.itemId = model.selectedItem.id
        snapshot.targetType = TargetType.transcriptBackedMedia.rawValue
        snapshot.status = .paused
        snapshot.currentMediaTimeMs = seconds * 1_000
        model.snapshot = snapshot
        model.marginRows = Self.places.map { id, place in
            MarginRow(interjection: Interjection(
                id: id, itemId: model.selectedItem.id, sessionId: "session", targetType: .item,
                targetId: model.selectedItem.id, createdAt: Date(timeIntervalSinceNow: -86_400), roughPercent: 3,
                anchor: Anchor(anchorType: .transcript, startChar: 0, endChar: 0, anchorBefore: "", anchorAfter: "",
                               mediaTimeMs: place * 1_000),
                audioPath: nil, audioStatus: "none", transcriptionStatus: "complete", transcript: "Margin \(id)",
                cleanedTranscript: nil, displayText: "Margin \(id)", status: "active", captureKind: .written
            ), itemTitle: "An episode", sessionDate: nil)
        }
        return model
    }
}
