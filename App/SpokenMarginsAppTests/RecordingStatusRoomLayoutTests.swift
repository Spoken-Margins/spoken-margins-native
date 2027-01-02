import SessionKit
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// The control under the recording screen's status words (a live session's photo or Paste, the reply choice) must not
/// move as the words change (#7309, the rule from #6478). At large text "Starting microphone" and "Recording Margin"
/// take different numbers of lines, so this mounts the screen in each state and compares the control's frame.
@MainActor
final class RecordingStatusRoomLayoutTests: XCTestCase {
    /// An iPhone SE and a 393-point iPhone.
    private static let windows = [CGSize(width: 375, height: 667), CGSize(width: 393, height: 852)]
    private static let sizes: [DynamicTypeSize] = [.large, .accessibility5]
    private static let lead = "test.recording.lead"
    private static let reply = "recording.replyToggle.button"
    /// Preparing first: it is the first thing a listener sees, and every later state is compared with it.
    private static let states: [(MarginRecordingScreenState.Phase, Bool, String)] = [
        (.preparing, false, "preparing"), (.starting, false, "starting"), (.recording, false, "recording"),
        (.notCapturing, false, "not capturing"), (.recording, true, "saving"),
    ]
    /// SwiftUI vends its accessibility tree in-process only with the automation flag on (`AccessibilityAutomation`).
    private var automationWasEnabled: Int32?

    override func setUp() async throws {
        try await super.setUp()
        automationWasEnabled = AccessibilityAutomation.enable()
    }

    override func tearDown() async throws {
        if let automationWasEnabled { AccessibilityAutomation.set(automationWasEnabled) }
        try await super.tearDown()
    }

    func testALiveSessionsControlStaysPutAsTheStatusWordsChange() async throws {
        let lead = AnyView(Button("Paste") {}.accessibilityIdentifier(Self.lead))
        try await assertStaysPut(Self.lead, lead: lead, reply: nil)
    }

    func testTheReplyChoiceStaysPutAsTheStatusWordsChange() async throws {
        let reply = MarginReplyChoice(suggested: try replyDraft())
        try await assertStaysPut(Self.reply, lead: nil, reply: reply)
    }

    /// Playback passes a reply choice to every recording, with nothing to answer in most. No row is drawn then, so no
    /// room is kept either: the timer sits where it does with no choice at all.
    func testAnEmptyReplyChoiceKeepsNoRoom() async throws {
        for window in Self.windows {
            let without = try await frame(of: "recording.duration.label", window: window, size: .accessibility5,
                                          phase: .recording, isFinishing: false, lead: nil, reply: nil)
            let empty = try await frame(of: "recording.duration.label", window: window, size: .accessibility5,
                                        phase: .recording, isFinishing: false, lead: nil, reply: MarginReplyChoice())
            XCTAssertEqual(without.minY, empty.minY, accuracy: 0.5, "\(Int(window.width)) points")
        }
    }

    private func replyDraft() throws -> MarginReplyDraft {
        let layer = ImportedCommentaryLayer(
            id: "layer", itemId: "item", packageDigest: String(repeating: "a", count: 64), packageId: "p",
            itemIdentity: SharedItemIdentity(itemType: .podcast, canonicalURL: "https://example.com/a", title: "A"),
            displayLabel: "Alexandra", importedAt: Date()
        )
        let margin = ImportedCommentaryInterjection(
            id: "m1", layerId: "layer", packageScopedId: "m1-scoped", createdAt: Date(),
            anchorEvidence: PortableAnchorEvidence(anchorType: .media), approvedTranscript: "Words",
            resolution: ImportedAnchorResolution(evidenceClass: .exactEdition, localMediaTimeMs: 1_000)
        )
        return try XCTUnwrap(MarginReplyDraft(parent: margin, in: layer))
    }

    private func assertStaysPut(_ identifier: String, lead: AnyView?, reply: MarginReplyChoice?,
                                file: StaticString = #filePath, line: UInt = #line) async throws {
        for window in Self.windows {
            for size in Self.sizes {
                var first: CGRect?
                for (phase, isFinishing, name) in Self.states {
                    let frame = try await frame(of: identifier, window: window, size: size, phase: phase,
                                                isFinishing: isFinishing, lead: lead, reply: reply)
                    let label = "\(name), \(Int(window.width)) points, \(size)"
                    print("recording status room: \(identifier) \(label): \(frame)")
                    guard let was = first else {
                        first = frame
                        continue
                    }
                    XCTAssertEqual(was.minY, frame.minY, accuracy: 0.5, "moved from \(was) to \(frame) (\(label))",
                                   file: file, line: line)
                }
            }
        }
    }

    private func frame(of identifier: String, window size: CGSize, size textSize: DynamicTypeSize,
                       phase: MarginRecordingScreenState.Phase, isFinishing: Bool, lead: AnyView?,
                       reply: MarginReplyChoice?) async throws -> CGRect {
        let state = MarginRecordingScreenState(
            phase: phase,
            isFinishing: isFinishing,
            hasKeepableAudio: true,
            startedAt: Date().addingTimeInterval(-7),
            anchorCaption: "Live session",
            anchorIsLocked: false,
            anchorTitle: "The Quiet Engine",
            anchorSubtitle: "Harbor Review",
            anchorSpokenDetail: "Harbor Review",
            reply: reply
        )
        let actions = MarginRecordingScreenActions(finish: {}, cancel: {}, writeInstead: { _ in }, continuePrimer: {},
                                                   retry: {}, toggleReply: {}, disappeared: {})
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        window.rootViewController = UIHostingController(
            rootView: MarginRecordingScreen(state: state, actions: actions, lead: lead)
                .environment(\.dynamicTypeSize, textSize))
        window.makeKeyAndVisible()
        let mounted = MountedTree(window: window, previousKeyWindow: previousKeyWindow)
        defer { mounted.close() }
        // Wait on the screen, not the clock: the control is at the same place on three looks running.
        var last = CGRect.null
        var steady = 0
        try await pollUntil(timeout: .seconds(20), pollEvery: .milliseconds(50)) {
            guard let node = mounted.nodes().first(where: { $0.identifier == identifier }) else { return false }
            let reading = window.convert(node.frame, from: nil)
            steady = reading == last ? steady + 1 : 0
            last = reading
            return steady >= 2
        }
        // `pollUntil` returns quietly at its deadline, and two missing frames would compare equal.
        XCTAssertFalse(last.isNull, "never found \(identifier) (\(phase), \(textSize), \(Int(size.width)) points)")
        return last
    }
}
