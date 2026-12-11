@testable import SessionKit
@testable import SessionKitPersistence
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// Throwaway, never merged (#6146): draws a reply-box answer card's About rows and the "Report this answer" sheet for a
/// stopped box (and the sheet for an open box, to show it unchanged), at default text, dark and AX5. Each picture is
/// printed as base64 lines `SMSHOT <name> <i>/<n> <data>`, with `SMNODE` lines for labels, identifiers and traits.
@MainActor
final class ReplyBoxStoppedLookTests: XCTestCase {
    enum Look: String { case light, dark, ax5 }

    func testStoppedCardRow() async throws {
        let model = try makeModel(closed: true)
        for look in [Look.light, .dark, .ax5] {
            try await shoot("card-stopped-\(look.rawValue)", look: look, waitFor: "answersStopped") {
                CardHost(replyBoxes: model.replyBoxes)
            }
        }
    }

    func testOpenCardRow() async throws {
        let model = try makeModel(closed: false)
        try await shoot("card-open-light", look: .light, waitFor: "stopAnswers") { CardHost(replyBoxes: model.replyBoxes) }
    }

    func testStoppedSheet() async throws {
        let model = try makeModel(closed: true)
        for look in [Look.light, .dark, .ax5] {
            try await shoot("sheet-stopped-\(look.rawValue)", look: look, waitFor: "replyBox.report.answersStopped") {
                SheetHost(replyBoxes: model.replyBoxes, boxId: Self.boxId, answersStopped: true)
            }
        }
    }

    func testOpenSheet() async throws {
        let model = try makeModel(closed: false)
        try await shoot("sheet-open-light", look: .light, waitFor: "replyBox.report.alsoStop") {
            SheetHost(replyBoxes: model.replyBoxes, boxId: Self.boxId, answersStopped: false)
        }
    }

    // MARK: Helpers

    private static let when = Date(timeIntervalSince1970: 1_790_000_000)
    private static var boxId = ""

    private func makeModel(closed: Bool) throws -> Gate1AppModel {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient(), databaseURLOverride: root.appending(path: "library.sqlite"))
        model.resetAndSeed()
        let store = try XCTUnwrap(model.store)
        let record = ReplyBoxRecord(
            box: .random(), linkId: String(repeating: "b", count: 32), itemId: "look-item", sharedPackageDigest: "sha256:shared",
            createdAt: Self.when, expiresAt: Date().addingTimeInterval(30 * 86_400), cursor: 1,
            closed: closed, closedAt: closed ? Self.when : nil,
            answers: [.init(seq: 1, layerId: "layer-ana-box")])
        Self.boxId = record.boxId
        try store.saveReplyBox(record)
        return model
    }

    private func shoot<V: View>(_ name: String, look: Look, waitFor id: String, _ view: () -> V) async throws {
        let was = AccessibilityAutomation.enable()
        defer { if let was { AccessibilityAutomation.set(was) } }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        window.frame = scene.screen.bounds
        if look == .dark { window.overrideUserInterfaceStyle = .dark }
        if look == .ax5 { window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge }
        window.rootViewController = UIHostingController(rootView: view())
        window.makeKeyAndVisible()
        let mounted = MountedTree(window: window, previousKeyWindow: previousKeyWindow)
        defer { mounted.close() }
        _ = try await mounted.waitForNode(id) { ($0.identifier ?? "").hasSuffix(id) }
        try await Task.sleep(for: .milliseconds(1500))
        window.layoutIfNeeded()
        for node in mounted.nodes() where !(node.label ?? "").isEmpty || node.identifier != nil {
            let traits = [
                node.traits.contains(.button) ? "button" : nil,
                node.traits.contains(.staticText) ? "text" : nil,
                node.traits.contains(.notEnabled) ? "dimmed" : nil,
            ].compactMap { $0 }.joined(separator: ",")
            print("SMNODE \(name) \(node.identifier ?? "-") \"\(node.label ?? "")\" [\(traits)] \(node.frame)")
        }
        shot(name, window)
        fflush(stdout)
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
}

/// The About rows as the card draws them: inside the friend card's plum surface.
private struct CardHost: View {
    let replyBoxes: ReplyBoxCoordinator

    var body: some View {
        ScrollView {
            ExperienceSurface(tint: AppColors.plum.opacity(0.08)) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("About").font(.headline)
                    ReplyBoxCardActions(replyBoxes: replyBoxes, layerID: "layer-ana-box", senderLabel: "Ana")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding()
        }
        .background(AppColors.background)
    }
}

private struct SheetHost: View {
    let replyBoxes: ReplyBoxCoordinator
    let boxId: String
    let answersStopped: Bool

    var body: some View {
        Color.clear.sheet(isPresented: .constant(true)) {
            ReplyReportSheet(replyBoxes: replyBoxes, boxId: boxId, seq: 1, answersStopped: answersStopped, layerID: "layer-ana-box")
        }
    }
}
