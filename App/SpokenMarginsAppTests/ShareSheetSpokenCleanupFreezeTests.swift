@testable import SessionKit
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// #5611: on Build 39 the owner tapped Share on Now Playing for a podcast episode he had left a few spoken Margins on,
/// and the app froze until he quit it. His Diagnostics show the share's pause at 21:02:40, then nothing (no hang line,
/// no background line) until a FrontBoard watchdog kill (0x8BADF00D) 27 s later, with no app frame above `main`: the
/// main thread never got back to its run loop and was inside UIKit or SwiftUI. A Test Desk run with written Margins
/// did not freeze. What only spoken Margins bring to the sheet is the "Remove ums and long pauses" run: every card's
/// words change at once, a "cleaning" line and a waiting Listen show, and each card changes again when its voice lands.
///
/// This presents the real Share Margins host over the real playback screen, as the playback screen's Share does, with
/// five spoken Margins on an episode and the switch on, and lets the run go through while a watcher on another thread
/// checks that the main thread keeps answering. A main thread silent for `hangLimit` is the freeze: the watcher prints
/// the main thread's stack several times, so the log names the loop, and stops the process, since nothing can unstick
/// it. A sheet that keeps redrawing with nothing changing (the slower form of the same loop) fails `waitUntilQuiet`.
@MainActor
final class ShareSheetSpokenCleanupFreezeTests: XCTestCase {
    /// The owner's phone was killed after about 27 s; a healthy sheet never leaves the main thread for even 1 s here.
    private static let hangLimit: TimeInterval = 12
    /// The longest the main thread may go without answering while the sheet opens and the run goes through.
    private static let longestAllowedGap: TimeInterval = 2.5
    private static let marginCount = 5
    private static let probe = "shareSheet"

    private var priorDecision: Any?
    private var priorEnabled: Any?
    private var revisionsBefore: Set<String> = []
    private var shareRevisions: URL?

    override func setUp() async throws {
        // The run writes its copies under the real Application Support; every folder this test adds is removed.
        let revisions = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        ).appending(path: "SpokenMargins/ShareRevisions", directoryHint: .isDirectory)
        shareRevisions = revisions
        revisionsBefore = Set((try? FileManager.default.contentsOfDirectory(atPath: revisions.path)) ?? [])
        priorDecision = UserDefaults.standard.object(forKey: ShareAutoCleanPreference.decisionRecordedKey)
        priorEnabled = UserDefaults.standard.object(forKey: ShareAutoCleanPreference.enabledKey)
        // The owner's switch was on: both of his #5600 screenshots show the run going.
        ShareAutoCleanPreference.record(enabled: true)
    }

    override func tearDown() async throws {
        for (value, key) in [(priorDecision, ShareAutoCleanPreference.decisionRecordedKey),
                             (priorEnabled, ShareAutoCleanPreference.enabledKey)] {
            if let value { UserDefaults.standard.set(value, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
        }
        guard let shareRevisions else { return }
        for name in (try? FileManager.default.contentsOfDirectory(atPath: shareRevisions.path)) ?? []
        where !revisionsBefore.contains(name) {
            try? FileManager.default.removeItem(at: shareRevisions.appending(path: name))
        }
    }

    func testShareFromNowPlayingWithSpokenMarginsBeingCleanedKeepsTheAppResponsive() async throws {
        try await assertResponsive(textSize: .large)
    }

    func testShareFromNowPlayingWithSpokenMarginsBeingCleanedKeepsTheAppResponsiveAtTheLargestTextSize() async throws {
        try await assertResponsive(textSize: .accessibility5)
    }

    // MARK: - The run

    private func assertResponsive(textSize: DynamicTypeSize, file: StaticString = #filePath, line: UInt = #line) async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        let watch = MainThreadResponsivenessWatch(label: "Share Margins, spoken Margins being cleaned, \(textSize)",
                                                  hangLimit: Self.hangLimit)
        defer { watch.finish() }
        let mounted = try mount(fixture, textSize: textSize)
        defer { mounted.close() }

        // The playback screen's Share, after its item read (`openMarginItemExport(itemID:entry: .reviewDefaults)`).
        let start = ScreenRedrawProbe.count(Self.probe)
        fixture.model.prepareShareInterjections(candidates: fixture.model.selectedItem.interjections)
        fixture.model.sharingState.draftsPreparedForExport = true
        fixture.model.sharingState.entry = .reviewDefaults
        XCTAssertTrue(fixture.model.isSharingInterjectionsPresented, "Share did not open the sheet", file: file, line: line)

        try await pollUntil { ScreenRedrawProbe.count(Self.probe) > start }
        XCTAssertGreaterThan(ScreenRedrawProbe.count(Self.probe), start, "the sheet never drew, so nothing was shown",
                             file: file, line: line)
        // The switch is on, so opening the sheet starts the run: every Margin's words are cleaned at once and its voice
        // waits in the run, which the test holds.
        try await pollUntil { await fixture.gate.heldCount == 1 }
        XCTAssertTrue(fixture.model.sharingState.isBulkPreparing, "the switch is on but no run started", file: file, line: line)

        // The voices land one by one, as on the phone, each changing its card while the sheet is up.
        try await pollUntil(timeout: .seconds(60)) {
            await fixture.gate.releaseAll()
            try await Task.sleep(for: .milliseconds(250))
            return !fixture.model.sharingState.isBulkPreparing && fixture.model.sharingState.queuedVoiceIDs.isEmpty
        }
        XCTAssertFalse(fixture.model.sharingState.isBulkPreparing, "the run never finished", file: file, line: line)
        XCTAssertTrue(fixture.model.sharingState.drafts.allSatisfy { $0.cleanedAudioURL != nil },
                      "a Margin got no voice without ums", file: file, line: line)

        try await waitUntilQuiet(file: file, line: line)
        let gap = watch.longestGap
        XCTAssertLessThan(gap, Self.longestAllowedGap,
                          "the main thread went \(String(format: "%.2f", gap)) s without answering while Share Margins "
                              + "opened and cleaned \(Self.marginCount) spoken Margins at \(textSize)", file: file, line: line)
    }

    /// The body-run count once it has not moved for 10 polls (0.4 s). A sheet that keeps redrawing never gets there.
    private func waitUntilQuiet(file: StaticString, line: UInt) async throws {
        var last = ScreenRedrawProbe.count(Self.probe)
        var quiet = 0
        try await pollUntil(timeout: .seconds(20), pollEvery: .milliseconds(40)) {
            let now = ScreenRedrawProbe.count(Self.probe)
            quiet = now == last ? quiet + 1 : 0
            last = now
            return quiet >= 10
        }
        XCTAssertGreaterThanOrEqual(quiet, 10, "Share Margins kept redrawing with nothing changing (\(last) body runs)",
                                    file: file, line: line)
    }

    // MARK: - Fixture

    private struct Fixture {
        let model: Gate1AppModel
        let coordinator: Build23SharingCoordinator
        let gate: HeldShareVoices
        let root: URL

        func cleanUp() {
            try? FileManager.default.removeItem(at: root)
        }
    }

    /// A transcript-backed episode about an hour long, paused an hour in, with five spoken Margins placed in it. Each
    /// Margin has a recording and its words with timings, ums and uhs among them, long enough that the list runs past
    /// the screen. The pause analysis finds nothing and each voice without ums waits until the test releases it.
    private func makeFixture() throws -> Fixture {
        let root = FileManager.default.temporaryDirectory.appending(path: "share-freeze-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let gate = HeldShareVoices()
        let model = Gate1AppModel(
            audioPlaybackClient: NoopAudioPlaybackClient(),
            databaseURLOverride: root.appending(path: "library.sqlite"),
            shareMarginSilenceAnalysisHandler: { _, _ in [] },
            shareMarginAudioCleanupHandler: { _, destinationURL, _ in
                try await gate.render(destinationURL: destinationURL)
            }
        )
        var item = ItemDetailState(id: "share-freeze-episode", title: "An hour-long episode", text: "")
        item.isNativeAudio = true
        item.mediaDurationMs = 4_155_115
        model.selectedItem = item.includingTimelineSource(nil)
        var snapshot = SessionSnapshot()
        snapshot.itemId = model.selectedItem.id
        snapshot.targetType = TargetType.transcriptBackedMedia.rawValue
        snapshot.status = .paused
        snapshot.currentMediaTimeMs = 3_743_558
        snapshot.currentPlaybackDurationMs = 4_155_115
        model.snapshot = snapshot

        let itemID = model.selectedItem.id
        model.selectedItem.interjections = try (0..<Self.marginCount).map { index in
            let id = "margin-freeze-\(index)"
            let audio = root.appending(path: "\(id).m4a")
            try Data([0x53, 0x4D, 0x01, 0x35]).write(to: audio)
            let words = Self.spokenWords(index)
            var segments: [AlignedTranscriptSegment] = []
            var ms = 0
            for (wordIndex, word) in words.enumerated() {
                segments.append(.init(id: "\(id)-w\(wordIndex)", text: word, startMs: ms, endMs: ms + 280))
                ms += 280 + (word.hasPrefix("um") || word.hasPrefix("uh") ? 900 : 60)
            }
            let text = words.joined(separator: " ")
            let mediaMs = 600_000 * (index + 1)
            return Interjection(
                id: id, itemId: itemID, sessionId: "session-share-freeze", targetType: .item, targetId: itemID,
                createdAt: Date(timeIntervalSince1970: TimeInterval(index + 1)), roughPercent: 14 * (index + 1),
                anchor: Anchor(anchorType: .media, startChar: 0, endChar: 0, anchorBefore: "", anchorAfter: "",
                               mediaTimeMs: mediaMs),
                audioPath: audio.path, audioStatus: "saved", transcriptionStatus: "transcribed",
                transcript: text, cleanedTranscript: nil, displayText: nil, status: "active",
                alignedTranscript: AlignedInterjectionTranscript(text: text, segments: segments)
            )
        }
        return Fixture(model: model, coordinator: Build23SharingCoordinator(model: model), gate: gate, root: root)
    }

    /// About fifty spoken words, with fillers where a person thinks aloud.
    private static func spokenWords(_ index: Int) -> [String] {
        let sentence = "So um this is the part where he says the policy, uh, actually changes who pays, and I think um "
            + "that is the whole argument, uh, so I want to hear it again later and maybe send it to my brother "
            + "because, um, he said the opposite last week."
        return "\(index + 1).".split(separator: " ").map(String.init) + sentence.split(separator: " ").map(String.init)
    }

    /// The playback screen with Share Margins presented over it from the model's flag, as the app's root presents it.
    private func mount(_ fixture: Fixture, textSize: DynamicTypeSize) throws -> MountedTree {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        window.frame = scene.screen.bounds
        window.rootViewController = UIHostingController(rootView: AnyView(
            ShareOverPlaybackHost(model: fixture.model, coordinator: fixture.coordinator)
                .environment(\.dynamicTypeSize, textSize)))
        window.makeKeyAndVisible()
        return MountedTree(window: window, previousKeyWindow: previousKeyWindow)
    }
}

private struct ShareOverPlaybackHost: View {
    @ObservedObject var model: Gate1AppModel
    let coordinator: Build23SharingCoordinator

    var body: some View {
        PlaybackScreen()
            .environmentObject(model)
            .trackedSheet(isPresented: $model.isSharingInterjectionsPresented) {
                Build23SenderSharingHost(coordinator: coordinator)
                    .environmentObject(model)
            }
    }
}

/// Each voice without ums waits until the test releases it, then writes a small copy.
private actor HeldShareVoices {
    private var held: [CheckedContinuation<Void, Never>] = []

    var heldCount: Int { held.count }

    func render(destinationURL: URL) async throws -> Int {
        await withCheckedContinuation { held.append($0) }
        try FileManager.default.createDirectory(at: destinationURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([0x01, 0x02, 0x03]).write(to: destinationURL)
        return 9_000
    }

    func releaseAll() {
        let released = held
        held = []
        released.forEach { $0.resume() }
    }
}

/// Asks the main thread to answer every 50 ms from another thread and keeps the longest silence (#5611). A silence of
/// `hangLimit` is a freeze nothing in the test can end: it prints the main thread's stack five times, half a second
/// apart, so the log names what the main thread is stuck in, then stops the process instead of waiting out the plan.
final class MainThreadResponsivenessWatch: @unchecked Sendable {
    private let lock = NSLock()
    private let label: String
    private let hangLimit: TimeInterval
    private let mainThread: pthread_t
    private var finished = false
    private var lastAnswer = Date()
    private var longest: TimeInterval = 0

    /// Call on the main thread.
    init(label: String, hangLimit: TimeInterval) {
        dispatchPrecondition(condition: .onQueue(.main))
        self.label = label
        self.hangLimit = hangLimit
        mainThread = pthread_self()
        Thread.detachNewThread { [self] in watch() }
    }

    var longestGap: TimeInterval { lock.withLock { longest } }

    func finish() { lock.withLock { finished = true } }

    private func watch() {
        while !lock.withLock({ finished }) {
            DispatchQueue.main.async { [self] in
                let now = Date()
                lock.withLock {
                    longest = max(longest, now.timeIntervalSince(lastAnswer))
                    lastAnswer = now
                }
            }
            Thread.sleep(forTimeInterval: 0.05)
            let silent = lock.withLock { finished ? 0 : Date().timeIntervalSince(lastAnswer) }
            guard silent >= hangLimit else { continue }
            var report = "MAIN THREAD FROZE (#5611): \(label): no answer for \(String(format: "%.1f", silent)) s.\n"
            for sample in 1...5 {
                let frames = MainThreadStackSampler.sample(mainThread, maxFrames: 160)
                report += "Main thread stack, sample \(sample) of 5:\n" + frames.joined(separator: "\n") + "\n"
                Thread.sleep(forTimeInterval: 0.5)
            }
            FileHandle.standardError.write(Data(report.utf8))
            print(report)
            fflush(stdout)
            Thread.sleep(forTimeInterval: 1)
            fatalError("Main thread froze for \(Int(silent)) s: \(label). The stacks are printed above (#5611).")
        }
    }
}
