import SessionKit
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// Throwaway look for #5707 (do not merge): draws the pinned Margin card's run-up, voice and far-off stages at the default
/// and xxxLarge text sizes, at the iPhone 17's 402 pt and the iPhone SE's 375 pt, and prints each picture as base64
/// `SMSHOT` lines, plus one `SMNODE` line per button with its frame.
@MainActor
final class PinnedCardLookTests: XCTestCase {
    private static func cards() -> [(String, PinnedMarginCard, Bool)] {
        func card(_ name: String, _ stage: PinnedMarginCard.Stage, _ run: PinnedMarginCard.Run, _ press: NextMarginPress, early: Bool) -> PinnedMarginCard {
            PinnedMarginCard(subject: .friend(name), stage: stage, position: "1 of 3", voiceTime: "0:04 of 0:42", noun: .episode,
                             nextPress: press, run: run, canStartEarlier: early)
        }
        let near = PinnedMarginCard.Stage.comingUp(msRemaining: 18_000)
        return [
            ("runup", card("Sam", near, .review, .playMarginNow, early: true), true),
            ("voice", card("Sam", .speaking, .review, .skipVoice, early: true), true),
            ("faroff", card("Sam", .comingUp(msRemaining: 100_000), .review, .seekToLeadIn(mediaTimeMs: 60_000), early: false), true),
            ("runup-synthetic", card("Ada (synthetic test)", near, .review, .playMarginNow, early: true), true),
            ("runup-longname", card("Alexandria Okonkwo", near, .moment, .unavailable, early: true), false),
        ]
    }

    func testShootTheCard() async throws {
        let automation = AccessibilityAutomation.enable()
        defer { if let automation { AccessibilityAutomation.set(automation) } }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        for width in [CGFloat(402), 375] {
            for (size, label) in [(DynamicTypeSize.large, "large"), (.xxxLarge, "xxxl")] {
                let content = VStack(spacing: 16) {
                    ForEach(Self.cards(), id: \.0) { name, card, isReview in
                        PinnedMarginCardBody(card: card, detail: card.detail, isReview: isReview, navigationLocked: false, perform: { _ in })
                    }
                }
                .padding(.vertical, 12)
                .background(AppColors.listeningBackground)
                .environment(\.dynamicTypeSize, size)
                let host = UIHostingController(rootView: AnyView(content.frame(maxHeight: .infinity, alignment: .top)))
                host.safeAreaRegions = []
                let height = UIHostingController(rootView: content).sizeThatFits(in: CGSize(width: width, height: 6_000)).height
                let window = UIWindow(windowScene: scene)
                window.frame = CGRect(x: 0, y: 0, width: width, height: height)
                window.rootViewController = host
                window.makeKeyAndVisible()
                try await Task.sleep(for: .milliseconds(800))
                window.layoutIfNeeded()
                let tree = MountedTree(window: window, previousKeyWindow: nil)
                for node in tree.nodes() where node.traits.contains(.button) || node.traits.contains(.header) {
                    print("SMNODE \(Int(width))-\(label) \(node.traits.contains(.button) ? "button" : "header") \"\(node.label ?? "")\" \(node.frame)")
                }
                let format = UIGraphicsImageRendererFormat()
                format.scale = 2
                let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
                    window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                }
                let base64 = try XCTUnwrap(image.jpegData(compressionQuality: 0.85)).base64EncodedString()
                let chunks = stride(from: 0, to: base64.count, by: 8_000).map { start -> String in
                    let from = base64.index(base64.startIndex, offsetBy: start)
                    let to = base64.index(from, offsetBy: 8_000, limitedBy: base64.endIndex) ?? base64.endIndex
                    return String(base64[from..<to])
                }
                for (index, chunk) in chunks.enumerated() {
                    print("SMSHOT card-\(Int(width))-\(label) \(index + 1)/\(chunks.count) \(chunk)")
                }
                window.isHidden = true
                window.rootViewController = nil
            }
        }
    }
}
