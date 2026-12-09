import SessionKit
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// Throwaway look for #5706, never merged: draws the Margins tab and the Margins pane with a friend's Margins at
/// default size and accessibility5, and prints each as base64 JPEG chunks (`SMSHOT`) into the xcodebuild log.
@MainActor
final class MarginsCountLookTests: XCTestCase {
    private static let t0 = Date(timeIntervalSince1970: 1_777_000_000)
    private static let itemId = "item-5706-look"

    func testLookAtTheTabAndThePane() async throws {
        let ada = (id: "layer-ada", digest: String(repeating: "a", count: 64), label: "Ada", count: 4)
        let sam = (id: "layer-sam", digest: String(repeating: "5", count: 64), label: "Samantha Okonkwo-Reyes", count: 2)
        let cases: [(String, [(id: String, digest: String, label: String, count: Int)])] = [("ada", [ada]), ("two", [ada, sam])]
        for (itemName, friends) in cases {
            let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
            model.selectedItem = Self.item(friends: friends)
            let tab = MarginsTabList.friendMargins(
                MarginsControlCenter.rows(item: model.selectedItem, hiddenSenders: model.hiddenSenders.current))
            print("SMNODE \(itemName) tab=\(PlaybackMarginsTabLabel.title(receivedCount: tab.count)) "
                  + "spoken=\(PlaybackMarginsTabLabel.accessibilityLabel(friends: tab)) "
                  + "large=\(PlaybackMarginsTabLabel.largeContentTitle(friends: tab))")
            for (sizeName, size) in [("default", DynamicTypeSize.large), ("ax5", .accessibility5)] {
                for (phone, width) in [("i17", CGFloat(402)), ("se", CGFloat(320))] {
                    try await shoot("\(itemName)-pane-\(phone)-\(sizeName)", width: width, height: size.isAccessibilitySize ? 760 : 460, size: size) {
                        PlaybackMarginsView().environmentObject(model)
                    }
                    for pane in [PlaybackPane.now, .margins] {
                        try await shoot("\(itemName)-switch-\(pane.rawValue)-\(phone)-\(sizeName)", width: width - 44, height: 150, size: size) {
                            PlaybackPaneSwitchView(selection: .constant(pane), friends: tab)
                        }
                    }
                }
            }
        }
    }

    private func shoot<V: View>(
        _ name: String, width: CGFloat, height: CGFloat, size: DynamicTypeSize, @ViewBuilder _ content: () -> V
    ) async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: width, height: height)
        let root = ZStack(alignment: .top) {
            AppColors.listeningBackground.ignoresSafeArea()
            content().padding(.horizontal, width > 300 ? 0 : 0)
        }
        .environment(\.dynamicTypeSize, size)
        .environment(\.colorScheme, .dark)
        window.rootViewController = UIHostingController(rootView: root)
        window.isHidden = false
        try await Task.sleep(nanoseconds: 1_200_000_000)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            _ = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        window.isHidden = true
        let base64 = try XCTUnwrap(image.jpegData(compressionQuality: 0.85)).base64EncodedString()
        let chunks = stride(from: 0, to: base64.count, by: 8_000).map { start -> String in
            let from = base64.index(base64.startIndex, offsetBy: start)
            let to = base64.index(from, offsetBy: min(8_000, base64.count - start))
            return String(base64[from..<to])
        }
        for (index, chunk) in chunks.enumerated() {
            print("SMSHOT \(name) \(index + 1)/\(chunks.count) \(chunk)")
        }
    }

    private static func item(friends: [(id: String, digest: String, label: String, count: Int)]) -> ItemDetailState {
        var item = ItemDetailState()
        item.id = itemId
        item.title = "HPR4737: Synthetic look episode"
        item.interjections = [60, 240].enumerated().map { index, seconds in
            var anchor = Anchor(anchorType: .media, startChar: 0, endChar: 0, anchorBefore: "before own \(index)", anchorAfter: "")
            anchor.mediaTimeMs = seconds * 1_000
            return Interjection(
                id: "own-\(index)", itemId: itemId, sessionId: "session-5706-look", targetType: .item, targetId: itemId,
                createdAt: t0.addingTimeInterval(Double(seconds)), roughPercent: 1, anchor: anchor,
                audioPath: nil, audioStatus: "none", transcriptionStatus: "transcribed",
                transcript: "My written Margin \(index + 1)", cleanedTranscript: nil,
                displayText: "My written Margin \(index + 1)", status: "active", isStarredForSharing: nil, captureKind: .written)
        }
        item.importedCommentaryLayers = friends.map { friend in
            ImportedCommentaryLayer(
                id: friend.id, itemId: itemId, packageDigest: friend.digest, packageId: "package-\(friend.id)",
                itemIdentity: SharedItemIdentity(itemType: .podcast, title: "HPR4737", durationMs: 1_500_000),
                displayLabel: friend.label, importedAt: t0, sourceResolutionStatus: .resolved, isEnabled: true)
        }
        for friend in friends {
            item.importedCommentaryInterjections[friend.id] = (0..<friend.count).map { index in
                let ms = (30 + index * 150 + (friend.id == "layer-sam" ? 20 : 0)) * 1_000
                return ImportedCommentaryInterjection(
                    id: "\(friend.id)-\(index)", layerId: friend.id, packageScopedId: "\(friend.id)-\(index)",
                    createdAt: t0, anchorEvidence: PortableAnchorEvidence(anchorType: .media, prefix: "before", mediaTimeMs: ms),
                    approvedTranscript: "\(friend.label)'s Margin \(index + 1)", audioPath: nil, audioDurationMs: nil,
                    resolution: ImportedAnchorResolution(evidenceClass: .exactEdition, localMediaTimeMs: ms, confidence: 1),
                    firstHeardAt: nil, replyLinks: nil)
            }
        }
        return item
    }
}
