import SwiftUI
import XCTest
@testable import SessionKit
@testable import SpokenMarginsApp

/// #943: the Live Activity drew a waveform and "PLAY" while the engine was still starting.
final class LiveActivityLoadingStateTests: XCTestCase {
    private func state(_ status: String, isRecording: Bool = false) -> Gate2LiveActivityAttributes.ContentState {
        Gate2LiveActivityAttributes.ContentState(
            title: "Episode", chapterTitle: "Opening", status: status, phase: "itemPlayback",
            progressPercent: 10, isRecording: isRecording
        )
    }

    func testOnlyStartingIsLoadingAndOnlyPlayingIsRunning() {
        XCTAssertTrue(state("starting").isLoadingAudio)
        XCTAssertFalse(state("starting").isAudioRunning)
        XCTAssertTrue(state("playing").isAudioRunning)
        XCTAssertFalse(state("playing").isLoadingAudio)
        for status in ["paused", "idle", "failed"] {
            XCTAssertFalse(state(status).isLoadingAudio, status)
            XCTAssertFalse(state(status).isAudioRunning, status)
        }
    }

    func testAStartingMarginRecordingIsNotLoadingAudio() {
        XCTAssertFalse(state("starting", isRecording: true).isLoadingAudio)
    }

    func testTheStatusStringsAreThePlaybackStatusRawValues() {
        XCTAssertEqual(PlaybackStatus.starting.rawValue, "starting")
        XCTAssertEqual(PlaybackStatus.playing.rawValue, "playing")
    }

    /// #7146: a chapterless item's card said its title twice. The second line is published blank.
    @MainActor
    func testAChapterlessCardIsPublishedWithABlankSecondLine() async {
        let published = PublishedStates()
        let controller = Gate2LiveActivityController(system: Gate2LiveActivitySystem(
            areActivitiesEnabled: { true },
            activities: { [] },
            request: { _, state, _ in
                published.add(state)
                return "card"
            }
        ))
        for chapter in ["20261229140355", "Opening"] {
            controller.publish(
                snapshot(title: "20261229140355", chapterTitle: chapter), staleDate: nil, sharedMarginPrompt: nil,
                upcomingSharedMargins: [], microphone: .capturing, marginStartOpensApp: false
            )
            await controller.waitForPendingWork()
        }
        XCTAssertEqual(published.all.map(\.chapterTitle), ["\u{00A0}", "Opening"])
    }

    /// The blank line keeps one line's height, so the card's buttons stay where they are (#6478). It is held against
    /// a one-letter line: at accessibility sizes even "Opening" wraps in this column.
    @MainActor
    func testTheBlankSecondLineKeepsTheCardsHeight() {
        for size in [DynamicTypeSize.large, .accessibility5] {
            let heights = ["\u{00A0}", "A"].map { chapter -> CGFloat in
                let card = Gate2LiveActivityAttributes.ContentState(
                    title: "Episode", chapterTitle: chapter, status: "playing", phase: "itemPlayback",
                    progressPercent: 10, isRecording: false
                )
                let host = UIHostingController(
                    rootView: Gate2LiveActivityView(state: card, isStale: false).dynamicTypeSize(size))
                return host.sizeThatFits(in: CGSize(width: 343, height: 2_000)).height
            }
            XCTAssertEqual(heights[0], heights[1], accuracy: 0.5, "\(size)")
        }
    }

    private func snapshot(title: String, chapterTitle: String) -> CompactControlSnapshot {
        CompactControlSnapshot(
            sessionId: "session", itemId: "item", targetType: TargetType.itemTextTTS.rawValue, targetId: "item",
            title: title, chapterTitle: chapterTitle, status: .playing, phase: .itemPlayback, progressPercent: 10,
            currentPlaybackProgressPercent: 10, sourceProgressPercent: 10, currentMediaTimeMs: nil,
            currentPlaybackDurationMs: nil, playbackRate: 1, isRecording: false, pendingAiJobCount: 0,
            pendingAiJobKind: nil, pendingAiJobStatus: nil, lastUserTurnType: nil, exposedCommands: [.pause],
            availableCommands: [.pause], compactSurfaceReady: true, surfaceProfileId: "lock-screen-widget"
        )
    }
}

private final class PublishedStates: @unchecked Sendable {
    private let lock = NSLock()
    private var states: [Gate2LiveActivityAttributes.ContentState] = []

    var all: [Gate2LiveActivityAttributes.ContentState] { lock.withLock { states } }

    func add(_ state: Gate2LiveActivityAttributes.ContentState) { lock.withLock { states.append(state) } }
}
