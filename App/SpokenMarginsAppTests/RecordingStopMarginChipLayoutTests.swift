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
            XCTAssertEqual(chip.accessibilityLabel, "Say stop margin to finish")
            try assertPlacement(of: chip, in: shown, style: style.name)
        }
    }

    func testFinishingKeepsTheChipAndSaysThePhraseWasHeard() async throws {
        for style in [UIUserInterfaceStyle.light, .dark] {
            let shown = try await show(.finishing, style: style, size: .large, name: "finishing")
            defer { shown.close() }
            let chip = try XCTUnwrap(shown.element(Self.chip), "the chip should stay while the phrase is confirmed (\(style.name))")
            XCTAssertEqual(chip.accessibilityLabel, "Heard stop margin. Finishing")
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

    // MARK: - Placement

    private func assertPlacement(of chip: NSObject, in shown: Shown, style: String,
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
                      isFinishing: Bool = false) async throws -> Shown {
        let state = MarginRecordingScreenState(
            phase: .recording,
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
        window.frame = CGRect(origin: .zero, size: Self.windowSize)
        window.overrideUserInterfaceStyle = style
        window.rootViewController = UIHostingController(
            rootView: MarginRecordingScreen(state: state, actions: actions).environment(\.dynamicTypeSize, size))
        window.makeKeyAndVisible()
        let shown = Shown(window: window, previousKeyWindow: previousKeyWindow)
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

    private struct Shown {
        let window: UIWindow
        let previousKeyWindow: UIWindow?

        func element(_ identifier: String) -> NSObject? {
            var visited = Set<ObjectIdentifier>()
            return Self.find(identifier, in: window, visited: &visited)
        }

        /// An element's frame in the window's coordinates.
        func frame(of element: NSObject) -> CGRect {
            window.convert(element.accessibilityFrame, from: nil)
        }

        func close() {
            window.isHidden = true
            window.rootViewController = nil
            previousKeyWindow?.makeKeyAndVisible()
        }

        /// The first element at or under `root` with this accessibility identifier, through views and accessibility
        /// containers, the way a UI test looks.
        private static func find(_ identifier: String, in root: NSObject, visited: inout Set<ObjectIdentifier>) -> NSObject? {
            guard visited.insert(ObjectIdentifier(root)).inserted else { return nil }
            if (root as? UIAccessibilityIdentification)?.accessibilityIdentifier == identifier { return root }
            var children: [NSObject] = []
            if let view = root as? UIView {
                children += (view.accessibilityElements ?? []).compactMap { $0 as? NSObject }
                children += view.subviews
            }
            let count = root.accessibilityElementCount()
            if count != NSNotFound, count > 0 {
                children += (0..<count).compactMap { root.accessibilityElement(at: $0) as? NSObject }
            }
            for child in children {
                if let found = find(identifier, in: child, visited: &visited) { return found }
            }
            return nil
        }
    }
}

private extension UIUserInterfaceStyle {
    var name: String { self == .dark ? "dark" : "light" }
}
