import AVFoundation
@testable import SessionKit
import SessionKitSharing
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// Throwaway, never merged (#5462): seeds one voice Margin with a real audio recording and two long word gaps, opens
/// Share Margins with a long-pause check that throws (what `-SMFailPauseAnalysis` does), turns on Remove ums and long
/// pauses so the word timing and the real render run, and prints what the card says (`SMCARD` lines, `SMNODE` labels)
/// and how it looks (`SMSHOT` base64 PNG chunks) into the test log.
@MainActor
final class PauseCheckFailedCardLookTests: XCTestCase {
    func testPauseCheckFailedCard() async throws {
        let was = AccessibilityAutomation.enable()
        defer { if let was { AccessibilityAutomation.set(was) } }
        // The listener said "Remove them" to the first-time alert on an earlier share, so the switch opens stored on.
        ShareAutoCleanPreference.record(enabled: true)
        let model = try makeModel()
        let coordinator = Build23SharingCoordinator(model: model)
        let view = SheetHost {
            Build23SenderSharingExperience(coordinator: coordinator)
                .environmentObject(model)
        }
        let mounted = try mount(AnyView(view))
        defer { mounted.close() }

        _ = try await mounted.waitForNode("review") { $0.identifier == "build23.sender.review.share" }
        for margin in coordinator.snapshot.margins {
            coordinator.send(.setIncluded(id: margin.id, included: true))
        }
        coordinator.send(.setPrivateSharingRightsConfirmed(true))
        coordinator.send(.setAutoCleanSelectedEnabled(true))
        try await pollUntil(timeout: .seconds(90)) {
            !model.sharingState.isBulkPreparing && model.sharingState.bulkPreparationCompleted >= 1
        }
        try await settle(mounted.window)
        print("SMCARD run completed=\(model.sharingState.bulkPreparationCompleted) failed=\(model.sharingState.bulkPreparationFailureCount)")
        for margin in coordinator.snapshot.margins {
            print("SMCARD margin=\(margin.id) version=\(margin.displayedVersion) wordsRemoved=\(margin.wordsRemoved) pausesShortened=\(margin.pausesShortened) message=\(margin.preparationMessage ?? "nil")")
            print("SMCARD margin=\(margin.id) summary=\(ShareCleanupWords.changeSummary(wordsRemoved: margin.wordsRemoved, pausesShortened: margin.pausesShortened) ?? "nil")")
            print("SMCARD margin=\(margin.id) pauseTokensStruck=\(margin.reviewTokens.filter { $0.kind == .pause && $0.isRemoved }.count)")
        }
        for draft in model.sharingState.drafts {
            print("SMCARD draft=\(draft.id) representation=\(draft.representationChoice) cleanedFile=\(draft.cleanedAudioURL != nil)")
        }
        try await shots("pause-check-failed", mounted, coordinator: coordinator)
    }

    /// The card scrolled so its words and the line under them are in view, then the screen's end.
    private func shots(_ name: String, _ mounted: MountedTree, coordinator: Build23SharingCoordinator) async throws {
        dumpNodes("\(name)-open", mounted)
        shot("\(name)-a-open", mounted.window)
        guard let scroll = verticalScrollViews(in: top(mounted.window).view).first else {
            return print("SMNODE \(name) no scroll view scrolls")
        }
        let id = coordinator.snapshot.margins.first?.id ?? ""
        if let words = mounted.nodes().first(where: { $0.identifier == "build23.sender.margin.wordsLabel.\(id)" }) {
            let sheetTop = top(mounted.window).view.convert(CGPoint.zero, to: nil).y
            let offset = scroll.contentOffset.y + words.frame.minY - (sheetTop + 140)
            scroll.setContentOffset(CGPoint(x: 0, y: max(-scroll.adjustedContentInset.top, offset)), animated: false)
            try await settle(mounted.window)
            dumpNodes("\(name)-card", mounted)
            shot("\(name)-b-card", mounted.window)
        } else {
            print("SMNODE \(name) no words label")
        }
        let bottom = scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom
        scroll.setContentOffset(CGPoint(x: 0, y: bottom), animated: false)
        try await settle(mounted.window)
        dumpNodes("\(name)-end", mounted)
        shot("\(name)-c-end", mounted.window)
    }

    // MARK: - Fixtures

    private func makeModel() throws -> Gate1AppModel {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        // A real, readable recording, so the render runs as normal and only the long-pause check fails.
        let recording = root.appending(path: "margin.caf")
        try writeTone(to: recording, seconds: 10)
        let model = Gate1AppModel(
            audioPlaybackClient: NoopAudioPlaybackClient(),
            shareMarginSilenceAnalysisHandler: { _, _ in throw CocoaError(.featureUnsupported) },
            databaseURLOverride: root.appending(path: "library.sqlite"))
        model.resetAndSeed()
        let itemID = model.selectedItem.id
        let text = "So um this is uh the part where the argument turns and um I think it is worth hearing twice."
        let words = text.split(separator: " ").map(String.init)
        var segments: [AlignedTranscriptSegment] = []
        var clock = 0
        for (index, word) in words.enumerated() {
            // Two long gaps in the word timing, the kind that become pause tokens.
            if index == 6 || index == 13 { clock += 1_400 }
            segments.append(.init(id: "w\(index)", text: word, startMs: clock, endMs: clock + 250))
            clock += 300
        }
        var margin = Interjection(
            id: "margin-look-0", itemId: itemID, sessionId: "session-look", targetType: .item, targetId: itemID,
            createdAt: Date(timeIntervalSince1970: 1), roughPercent: 20,
            anchor: Anchor(anchorType: .text, startChar: 0, endChar: 5, anchorBefore: "Before", anchorAfter: "After"),
            audioPath: recording.path, audioStatus: "saved", transcriptionStatus: "complete", transcript: text,
            cleanedTranscript: nil, displayText: nil, status: "active")
        margin.alignedTranscript = AlignedInterjectionTranscript(text: text, segments: segments)
        model.selectedItem.interjections = [margin]
        return model
    }

    private func writeTone(to url: URL, seconds: Double) throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let frames = AVAudioFrameCount(16_000 * seconds)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        let samples = try XCTUnwrap(buffer.floatChannelData?[0])
        for index in 0..<Int(frames) {
            samples[index] = 0.3 * sin(2 * .pi * 220 * Float(index) / 16_000)
        }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
    }

    // MARK: - Drawing

    private func mount(_ view: AnyView) throws -> MountedTree {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        window.frame = scene.screen.bounds
        window.rootViewController = UIHostingController(rootView: view)
        window.makeKeyAndVisible()
        return MountedTree(window: window, previousKeyWindow: previousKeyWindow)
    }

    private func settle(_ window: UIWindow) async throws {
        try await pollUntil(timeout: .seconds(10)) {
            chain(window).allSatisfy { !$0.isBeingPresented && !$0.isBeingDismissed && $0.transitionCoordinator == nil }
        }
        try await Task.sleep(for: .milliseconds(600))
        window.layoutIfNeeded()
    }

    private func shot(_ name: String, _ window: UIWindow) {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            _ = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        guard let data = image.pngData()?.base64EncodedString() else { return XCTFail("\(name): no PNG") }
        let chunk = 8000
        let count = (data.count + chunk - 1) / chunk
        var start = data.startIndex
        for index in 1...count {
            let end = data.index(start, offsetBy: chunk, limitedBy: data.endIndex) ?? data.endIndex
            print("SMSHOT \(name) \(index)/\(count) \(data[start..<end])")
            start = end
        }
    }

    private func dumpNodes(_ name: String, _ mounted: MountedTree) {
        for node in mounted.nodes() where (node.identifier ?? "").hasPrefix("build23.sender.") {
            print("SMNODE \(name) \(node.identifier ?? "") \"\(node.label ?? "")\" \(node.frame)")
        }
        // Lines with no identifier, such as the failure line, by their words.
        for node in mounted.nodes() where (node.label ?? "").contains("pause") {
            print("SMNODE \(name) [label] \"\(node.label ?? "")\" \(node.frame)")
        }
    }

    private func verticalScrollViews(in view: UIView) -> [UIScrollView] {
        var found: [UIScrollView] = []
        func walk(_ view: UIView) {
            if let scroll = view as? UIScrollView, scroll.isScrollEnabled, scroll.contentSize.height > scroll.bounds.height + 1 {
                found.append(scroll)
            }
            view.subviews.forEach(walk)
        }
        walk(view)
        return found.sorted { $0.bounds.width * $0.bounds.height > $1.bounds.width * $1.bounds.height }
    }
}

@MainActor
private func chain(_ window: UIWindow) -> [UIViewController] {
    var found: [UIViewController] = []
    var next = window.rootViewController
    while let controller = next {
        found.append(controller)
        next = controller.presentedViewController
    }
    return found
}

@MainActor
private func top(_ window: UIWindow) -> UIViewController {
    chain(window).last ?? UIViewController()
}

private struct SheetHost<Sheet: View>: View {
    @ViewBuilder let sheet: () -> Sheet
    @State private var shown = false

    var body: some View {
        VStack(spacing: 16) {
            Text("Now Playing (behind the sheet)").font(.title)
            Spacer()
        }
        .padding(.top, 80)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemGroupedBackground))
        .sheet(isPresented: $shown) { sheet() }
        .onAppear { shown = true }
    }
}
