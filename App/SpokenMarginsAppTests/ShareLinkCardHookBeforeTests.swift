#if SM_SHARE_LINK_CREATION
import SessionKit
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// Throwaway mutation proof for #5809, never merged: the pixel half of
/// `ShareAsLinkRenderingTests.testTheHookRunsOffTheCardsRightEdge`, on main's drawing. Expected to FAIL there.
@MainActor
final class ShareLinkCardHookBeforeTests: XCTestCase {
    func testTheHookRunsOffTheCardsRightEdge() throws {
        let short = ShareLinkCard(
            itemTitle: "Fixing the House with Proportional Representation with Lee Drutman", show: "The Ezra Klein Show",
            title: "Fixing the House · The Ezra Klein Show", pill: "5 Margins from Cole", hook: "Cole said:",
            promise: "Tap to read them and hear Cole’s voice.")
        let long = ShareLinkCard(
            itemTitle: "Are mushroom supplements legit?", show: "Short Wave", title: "Are mushroom supplements legit? · Short Wave",
            pill: "12 Margins from Bartholomew Winterbott…", hook: "Bartholomew Winterbott… said:",
            promise: "Tap to read what Bartholomew Winterbott… wrote.")
        let art = UIGraphicsImageRenderer(size: CGSize(width: 300, height: 300)).image { ctx in
            UIColor.systemTeal.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 300, height: 300))
        }
        let side = ShareLinkCardPicture.side
        let pillTop = side - 44 - 60
        for (name, card, artwork) in [("short", short, nil), ("short-artwork", short, art), ("long-artwork", long, art)] as [(String, ShareLinkCard, UIImage?)] {
            let image = ShareLinkCardPicture.draw(card: card, artwork: artwork)
            let rows = try Self.inkRows(in: image, columns: (side - 40)...(side - 1))
            XCTAssertFalse(rows.isEmpty, "\(name): nothing drawn between the right margin and the card's edge")
            XCTAssertTrue(rows.allSatisfy { $0 > side / 2 && $0 < pillTop }, "\(name): the ink past the margin is not the hook's row: \(rows)")
        }
    }

    private static func inkRows(in image: UIImage, columns: ClosedRange<CGFloat>) throws -> [CGFloat] {
        let cgImage = try XCTUnwrap(image.cgImage)
        let width = cgImage.width, height = cgImage.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        XCTAssertTrue(drawn)
        let scale = CGFloat(width) / image.size.width
        let paper: [Int] = [0xF5, 0xF0, 0xE6]
        var rows: Set<Int> = []
        for y in 0..<height {
            for x in Int(columns.lowerBound * scale)...min(Int(columns.upperBound * scale), width - 1) {
                let i = (y * width + x) * 4
                if (0..<3).contains(where: { abs(Int(pixels[i + $0]) - paper[$0]) > 12 }) {
                    rows.insert(Int(CGFloat(y) / scale))
                    break
                }
            }
        }
        return rows.sorted().map { CGFloat($0) }
    }
}
#endif
