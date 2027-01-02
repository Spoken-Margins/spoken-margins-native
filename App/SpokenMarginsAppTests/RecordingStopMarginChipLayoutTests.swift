import SessionKit
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// The "stop margin" chip on the recording screen (#5729), drawn and measured in the app. A simulator has no on-device
/// SpeechTranscriber, so listening never starts there and the chip can't be seen in a journey; this test sets the hint
/// itself and checks where the chip lands: above Save & resume and over it, below the timer, on screen at the largest
/// text size, and gone when listening is off. It also writes each state as a PNG, light and dark, so the look can be
/// compared with the Design's mockups (`Design/mockup-kit/stop-margin-5729.html`): to `SM_RENDER_DIR` when the run sets
/// it (`TEST_RUNNER_SM_RENDER_DIR` for xcodebuild), otherwise to a temporary folder named in the log, and as
/// attachments in the result bundle, and base64 in the log for hosted runs that keep only logs.
@MainActor
final class RecordingStopMarginChipLayoutTests: XCTestCase {
    private static let windowSize = CGSize(width: 393, height: 852)
    private static let chip = "recording.endPhrase.hint"
    private static let save = "recording.finish.button"
    private static let timer = "recording.duration.label"
    private static let writeInstead = "recording.writeInstead.button"
    private static let cancel = "recording.cancel.button"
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

    func testListeningShowsTheChipJustAboveSaveAndBelowTheTimer() async throws {
        for style in [UIUserInterfaceStyle.light, .dark] {
            let shown = try await show(.listening, style: style, size: .large, name: "listening")
            defer { shown.close() }
            let chip = try XCTUnwrap(shown.element(Self.chip), "the chip should show while listening (\(style.name))")
            XCTAssertEqual(chip.label, "Say stop margin to finish")
            try assertPlacement(of: chip, in: shown, style: style.name)
        }
    }

    func testFinishingKeepsTheChipAndSaysThePhraseWasHeard() async throws {
        for style in [UIUserInterfaceStyle.light, .dark] {
            let shown = try await show(.finishing, style: style, size: .large, name: "finishing")
            defer { shown.close() }
            let chip = try XCTUnwrap(shown.element(Self.chip), "the chip should stay while the phrase is confirmed (\(style.name))")
            XCTAssertEqual(chip.label, "Heard stop margin. Finishing")
            try assertPlacement(of: chip, in: shown, style: style.name)
        }
    }

    func testAtTheLargestTextSizeTheChipAndSaveStayOnScreen() async throws {
        for style in [UIUserInterfaceStyle.light, .dark] {
            let shown = try await show(.listening, style: style, size: .accessibility5, name: "listening-ax5")
            defer { shown.close() }
            let chip = try XCTUnwrap(shown.element(Self.chip), "the chip should show at AX5 (\(style.name))")
            try assertPlacement(of: chip, in: shown, style: "\(style.name), AX5")
        }
    }

    func testNoChipWhenListeningIsOff() async throws {
        let shown = try await show(.none, style: .light, size: .large, name: "off")
        defer { shown.close() }
        XCTAssertNil(shown.element(Self.chip), "with listening off there must be no chip: its absence says the phrase won't work")
        XCTAssertNotNil(shown.element(Self.save))
    }

    func testNoChipWhileSaving() async throws {
        let shown = try await show(.listening, style: .light, size: .large, name: "saving", isFinishing: true)
        defer { shown.close() }
        XCTAssertNil(shown.element(Self.chip), "once Save is under way the chip goes")
    }

    /// Cole, 2026-12-18: the chip popped in between Write instead and Save & resume and pushed Write instead up under a
    /// listener's finger. A button moves only when the listener caused it, so the dock's buttons sit at the same place
    /// whether listening is off, on, confirming the phrase, or saving, at the default and the largest text size.
    func testButtonsStayPutWhenTheChipComesAndGoes() async throws {
        let buttons = [Self.writeInstead, Self.cancel, Self.save]
        for size in [DynamicTypeSize.large, .accessibility5] {
            var baseline: [String: CGRect]?
            var cases: [(MarginEndPhraseHint, Bool, String)] = [
                (.none, false, "still-off"), (.listening, false, "still-listening"), (.finishing, false, "still-finishing"),
            ]
            // Saving follows the listener's own tap on Save, and at AX5 "Saving Margin…" may wrap differently from
            // "Save & resume"; the chip's part in it is checked at the default size.
            if size == .large { cases.append((.listening, true, "still-saving")) }
            for (hint, isFinishing, name) in cases {
                let shown = try await show(hint, style: .light, size: size, name: "\(name)-\(size)", isFinishing: isFinishing)
                defer { shown.close() }
                var frames: [String: CGRect] = [:]
                for id in buttons {
                    frames[id] = shown.frame(of: try XCTUnwrap(shown.element(id), "\(id) missing (\(name), \(size))"))
                }
                if let baseline {
                    for id in buttons {
                        let was = try XCTUnwrap(baseline[id]), now = try XCTUnwrap(frames[id])
                        XCTAssertEqual(was.minY, now.minY, accuracy: 0.5, "\(id) moved from \(was) to \(now) (\(name), \(size))")
                        XCTAssertEqual(was.minX, now.minX, accuracy: 0.5, "\(id) moved from \(was) to \(now) (\(name), \(size))")
                    }
                } else {
                    baseline = frames
                }
            }
        }
    }

    /// #7255: on an iPhone SE at the largest text size the dock's top edge cut the timer's digits in half.
    func testTimerIsWholeOnASmallPhoneAtTheLargestTextSize() async throws {
        let shown = try await show(.listening, style: .light, size: .accessibility5, name: "small-ax5",
                                   windowSize: CGSize(width: 375, height: 667), topInset: 20)
        defer { shown.close() }
        let timer = shown.frame(of: try XCTUnwrap(shown.element(Self.timer), "no timer"))
        let writeInstead = shown.frame(of: try XCTUnwrap(shown.element(Self.writeInstead)))
        // Write instead is the dock's top control, 12 points under the edge that covers the scrolling content.
        let dockTop = writeInstead.minY - 12
        XCTAssertGreaterThanOrEqual(timer.minY, 20 - 0.5, "the timer \(timer) is under the status bar")
        XCTAssertLessThanOrEqual(timer.maxY, dockTop + 0.5, "the dock from \(dockTop) cuts the timer \(timer)")
        let status = shown.frame(of: try XCTUnwrap(shown.element("recording.status.label"), "no status"))
        XCTAssertLessThanOrEqual(status.maxY, dockTop + 0.5, "the dock from \(dockTop) cuts the status \(status)")
        XCTAssertGreaterThan(timer.height, 44, "the timer \(timer) is not drawn at its large size")
        for id in [Self.save, Self.cancel] {
            let frame = shown.frame(of: try XCTUnwrap(shown.element(id), "\(id) missing"))
            XCTAssertTrue(shown.window.bounds.contains(frame), "\(id) \(frame) is off screen")
        }
    }

    /// With no control to hold still, nothing takes the timer's place while the microphone is stopped, so the words
    /// that say so start at the top (#7255). At this size they are longer than the room and scroll.
    func testStoppedMicrophoneWordsStartAtTheTopOnASmallPhone() async throws {
        let shown = try await show(.none, style: .light, size: .accessibility5, name: "small-ax5-stopped",
                                   windowSize: CGSize(width: 375, height: 667), topInset: 20, phase: .notCapturing)
        defer { shown.close() }
        let status = shown.frame(of: try XCTUnwrap(shown.element("recording.status.label"), "no status"))
        XCTAssertLessThanOrEqual(status.minY, 20 + 8 + 0.5, "something holds room above the status \(status)")
    }

    /// "Starting microphone" takes three lines here. It stays whole with a control under it, the case that keeps room
    /// for the timer (#7255).
    func testStartingWordsAreWholeOnASmallPhoneAtTheLargestTextSize() async throws {
        let shown = try await show(.none, style: .light, size: .accessibility5, name: "small-ax5-starting",
                                   windowSize: CGSize(width: 375, height: 667), topInset: 20, phase: .starting,
                                   lead: AnyView(Button("Photo") {}.accessibilityIdentifier("test.lead")))
        defer { shown.close() }
        let status = shown.frame(of: try XCTUnwrap(shown.element("recording.status.label"), "no status"))
        let dockTop = shown.frame(of: try XCTUnwrap(shown.element(Self.writeInstead))).minY - 12
        XCTAssertLessThanOrEqual(status.maxY, dockTop + 0.5, "the dock from \(dockTop) cuts the status \(status)")
    }

    /// The timer's room is kept while there is no time to show, so the timer appearing moves no control (#6478). The
    /// status words can wrap to more lines in one phase than another, as before, so their height is taken out.
    func testTheTimersRoomIsKeptAboveAControlWhenRecordingStarts() async throws {
        var tops: [CGFloat] = []
        for phase in [MarginRecordingScreenState.Phase.starting, .recording] {
            let shown = try await show(.none, style: .light, size: .accessibility5, name: "lead-\(phase)", phase: phase,
                                       lead: AnyView(Button("Photo") {}.accessibilityIdentifier("test.lead")))
            defer { shown.close() }
            let lead = shown.frame(of: try XCTUnwrap(shown.element("test.lead"), "no lead"))
            let status = shown.frame(of: try XCTUnwrap(shown.element("recording.status.label"), "no status"))
            tops.append(lead.minY - status.height)
        }
        XCTAssertEqual(tops[0], tops[1], accuracy: 0.5, "the timer's room changed: \(tops)")
    }

    // MARK: - Placement

    private func assertPlacement(of chip: AccessibilityNode, in shown: Shown, style: String,
                                 file: StaticString = #filePath, line: UInt = #line) throws {
        let save = try XCTUnwrap(shown.element(Self.save), file: file, line: line)
        let chipFrame = shown.frame(of: chip)
        let saveFrame = shown.frame(of: save)
        let screen = shown.window.bounds
        XCTAssertTrue(screen.contains(chipFrame), "chip \(chipFrame) is off screen \(screen) (\(style))", file: file, line: line)
        XCTAssertTrue(screen.contains(saveFrame), "Save \(saveFrame) is off screen \(screen) (\(style))", file: file, line: line)
        XCTAssertLessThanOrEqual(chipFrame.maxY, saveFrame.minY + 0.5, "the chip must sit above Save, not on it (\(style))",
                                 file: file, line: line)
        XCTAssertLessThan(saveFrame.minY - chipFrame.maxY, 24, "the chip must sit just above Save (\(style))", file: file, line: line)
        XCTAssertGreaterThan(min(chipFrame.maxX, saveFrame.maxX) - max(chipFrame.minX, saveFrame.minX), chipFrame.width * 0.8,
                             "the chip must sit over Save (\(style))", file: file, line: line)
        if let timer = shown.element(Self.timer) {
            XCTAssertGreaterThan(chipFrame.minY, shown.frame(of: timer).maxY,
                                 "the chip is by Save, no longer under the timer (\(style))", file: file, line: line)
        }
    }

    // MARK: - Showing the screen

    private func show(_ hint: MarginEndPhraseHint, style: UIUserInterfaceStyle, size: DynamicTypeSize, name: String,
                      isFinishing: Bool = false, windowSize: CGSize? = nil,
                      topInset: CGFloat? = nil, phase: MarginRecordingScreenState.Phase = .recording,
                      lead: AnyView? = nil) async throws -> Shown {
        let state = MarginRecordingScreenState(
            phase: phase,
            isFinishing: isFinishing,
            hasKeepableAudio: true,
            startedAt: Date().addingTimeInterval(-7),
            anchorCaption: "Anchored at 12:48",
            anchorIsLocked: false,
            anchorTitle: "The Quiet Engine",
            anchorSubtitle: "Harbor Review · Episode 14",
            anchorSpokenDetail: "12 minutes 48 seconds",
            justHeard: "…and the turbines kept turning long after the town had gone quiet.",
            endPhraseHint: hint
        )
        let actions = MarginRecordingScreenActions(finish: {}, cancel: {}, writeInstead: { _ in }, continuePrimer: {},
                                                   retry: {}, toggleReply: {}, disappeared: {})
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: windowSize ?? Self.windowSize)
        window.overrideUserInterfaceStyle = style
        let host = UIHostingController(
            rootView: MarginRecordingScreen(state: state, actions: actions, lead: lead).environment(\.dynamicTypeSize, size))
        window.rootViewController = host
        window.makeKeyAndVisible()
        // The hosted simulator has a taller status bar than the phone being stood in for.
        if let topInset { host.additionalSafeAreaInsets.top = topInset - window.safeAreaInsets.top }
        let shown = Shown(mounted: MountedTree(window: window, previousKeyWindow: previousKeyWindow))
        // Wait on the screen, not the clock: Save is laid out and, when the chip is due, the chip too, at the same place
        // on three looks running (its rise-in has ended).
        let chipDue = hint != .none && !isFinishing
        var last = ""
        var steady = 0
        try await pollUntil(timeout: .seconds(20), pollEvery: .milliseconds(50)) {
            window.layoutIfNeeded()
            guard let save = shown.element(Self.save) else { return false }
            let chip = shown.element(Self.chip)
            if chipDue, chip == nil { return false }
            let reading = "\(shown.frame(of: save)) \(chip.map { shown.frame(of: $0) } ?? .zero)"
            steady = reading == last ? steady + 1 : 0
            last = reading
            return steady >= 2
        }
        try keepPicture(of: window, named: "\(name)-\(style.name)")
        return shown
    }

    private func keepPicture(of window: UIWindow, named name: String) throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            _ = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = "recording-chip-5729-\(name)"
        attachment.lifetime = .keepAlways
        add(attachment)
        let folder = ProcessInfo.processInfo.environment["SM_RENDER_DIR"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("recording-chip-5729")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("recording-chip-5729-\(name).png")
        let png = try XCTUnwrap(image.pngData())
        try png.write(to: file)
        print("recording chip picture: \(file.path)")
        // A hosted run keeps only its logs, so the picture also goes to the log, base64 in short tagged lines that
        // scripts can put back together (`SMPNG <name> <chunk>`).
        let encoded = png.base64EncodedString()
        var start = encoded.startIndex
        while start < encoded.endIndex {
            let end = encoded.index(start, offsetBy: 3_000, limitedBy: encoded.endIndex) ?? encoded.endIndex
            print("SMPNG recording-chip-5729-\(name) \(encoded[start..<end])")
            start = end
        }
    }

    /// The mounted screen, looked at through the shared `MountedTree`, which reads SwiftUI's vended elements by
    /// selector (a protocol cast reads no identifier from them).
    @MainActor
    private struct Shown {
        let mounted: MountedTree
        var window: UIWindow { mounted.window }

        func element(_ identifier: String) -> AccessibilityNode? {
            mounted.nodes().first { $0.identifier == identifier }
        }

        /// A node's frame in the window's coordinates (the window sits at the screen's origin).
        func frame(of node: AccessibilityNode) -> CGRect {
            window.convert(node.frame, from: nil)
        }

        func close() { mounted.close() }
    }
}

private extension UIUserInterfaceStyle {
    var name: String { self == .dark ? "dark" : "light" }
}
