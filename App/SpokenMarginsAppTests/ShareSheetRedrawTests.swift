@testable import SessionKit
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// #5600: on Build 39 the owner tapped Share on the playback screen and the Share Margins sheet "flickers up and down",
/// drew its content under a blank band, and on another item hid its heading above a list that would not scroll back up.
/// The coordinator redraws the sheet only for a sharing input or for this item starting or stopping (#3839), but the sheet
/// and its host also watched the whole model, so every model publish while audio played ran the sheet's body again and
/// laid its list out again under the listener's eyes: the class #5610 hit in Settings (239 rebuilds while playing).
///
/// The real host is presented over a plain screen, as the app presents it, left to settle, then given model publishes
/// that change nothing the sheet shows, 25 ms apart. At most 3 body runs are allowed; with the model watched it ran once
/// per publish. A change the sheet does show must still redraw it, so a coordinator that went deaf cannot pass.
@MainActor
final class ShareSheetRedrawTests: XCTestCase {
    private static let publishes = 20
    /// A stray draw from the sheet's own late first-appearance work is not a publish redrawing it.
    private static let allowedRuns = 3
    private static let probe = "shareSheet"

    func testTheShareSheetIsNotRedrawnByModelPublishesThatLeaveItAsItWas() async throws {
        let (model, library) = try makeModel()
        defer { try? FileManager.default.removeItem(at: library) }
        let coordinator = Build23SharingCoordinator(model: model)
        let mounted = try mount(AnyView(RedrawSheetHost {
            Build23SenderSharingHost(coordinator: coordinator)
                .environmentObject(model)
        }))
        defer { mounted.close() }

        let start = ScreenRedrawProbe.count(Self.probe)
        try await pollUntil { ScreenRedrawProbe.count(Self.probe) > start }
        XCTAssertGreaterThan(ScreenRedrawProbe.count(Self.probe), start, "the sheet never drew, so the count proves nothing")
        try await waitUntilQuiet()

        let before = ScreenRedrawProbe.count(Self.probe)
        for index in 0..<Self.publishes {
            publish(index: index, on: model)
            try await Task.sleep(for: .milliseconds(25))
        }
        try await waitUntilQuiet()
        let afterPublishes = ScreenRedrawProbe.count(Self.probe)
        XCTAssertLessThanOrEqual(afterPublishes - before, Self.allowedRuns,
                                 "\(Self.publishes) model publishes that change nothing on Share Margins ran its body "
                                     + "\(afterPublishes - before) times")

        // A change the sheet shows: one Margin left out changes the count on the bar.
        let first = try XCTUnwrap(coordinator.snapshot.margins.first, "no Margin on the sheet")
        coordinator.send(.setIncluded(id: first.id, included: !first.isIncluded))
        try await pollUntil { ScreenRedrawProbe.count(Self.probe) > afterPublishes }
        XCTAssertGreaterThan(ScreenRedrawProbe.count(Self.probe), afterPublishes,
                             "leaving a Margin out did not redraw the sheet, so it no longer follows the coordinator")
    }

    /// What playback and the rest of the app publish while the sheet is up, none of it a sharing input.
    private func publish(index: Int, on model: Gate1AppModel) {
        switch index % 4 {
        case 0:
            model.objectWillChange.send()
        case 1:
            model.updateOnDeviceSpeechGenerationProgress(RenderedSpeechGenerationProgress(completedChunks: 100 + index, totalChunks: 959))
        case 2:
            model.preparedTextAudioStatus = index.isMultiple(of: 2) ? "preparing" : "ready"
        default:
            model.libraryItems = model.libraryItems.map { row in
                var row = row
                row.continuationProgressPercent = 10 + index
                return row
            }
        }
    }

    /// The body-run count once it has not moved for 10 polls (0.4 s): the sheet's own first-appearance work is over.
    private func waitUntilQuiet() async throws {
        var last = ScreenRedrawProbe.count(Self.probe)
        var quiet = 0
        try await pollUntil(timeout: .seconds(30), pollEvery: .milliseconds(40)) {
            let now = ScreenRedrawProbe.count(Self.probe)
            quiet = now == last ? quiet + 1 : 0
            last = now
            return quiet >= 10
        }
        XCTAssertGreaterThanOrEqual(quiet, 10, "Share Margins kept redrawing with nothing changing (\(last) body runs)")
    }

    // MARK: - Fixtures

    private func makeModel() throws -> (Gate1AppModel, URL) {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient(), databaseURLOverride: root.appending(path: "library.sqlite"))
        model.resetAndSeed()
        let itemID = model.selectedItem.id
        model.selectedItem.interjections = (0..<7).map { index in
            Interjection(
                id: "margin-redraw-\(index)", itemId: itemID, sessionId: "session-redraw", targetType: .item, targetId: itemID,
                createdAt: Date(timeIntervalSince1970: TimeInterval(index + 1)), roughPercent: (index + 1) * 12,
                anchor: Anchor(anchorType: .text, startChar: index * 5, endChar: index * 5 + 5,
                               anchorBefore: "Before \(index)", anchorAfter: "After \(index)"),
                audioPath: nil, audioStatus: "none", transcriptionStatus: "transcribed",
                transcript: "\(index + 1). Um, this is the part where the argument turns, so I would hear it twice.",
                cleanedTranscript: nil, displayText: nil, status: "active")
        }
        return (model, root)
    }

    private func mount(_ view: AnyView) throws -> MountedTree {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        window.frame = scene.screen.bounds
        window.rootViewController = UIHostingController(rootView: view)
        window.makeKeyAndVisible()
        return MountedTree(window: window, previousKeyWindow: previousKeyWindow)
    }
}

/// A plain screen behind, with Share Margins presented over it once it appears, as the app presents it.
private struct RedrawSheetHost<Sheet: View>: View {
    @ViewBuilder let sheet: () -> Sheet
    @State private var shown = false

    var body: some View {
        Color(uiColor: .systemGroupedBackground)
            .ignoresSafeArea()
            .sheet(isPresented: $shown) { sheet() }
            .onAppear { shown = true }
    }
}
