import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// A presented screen does not inherit its presenter's text colour (#6900). The friend's arrival preview draws its list
/// with `.foregroundStyle(.white)`, and the Shared Margin sheet a row opens drew white on its light background. Every
/// sheet and cover's content goes through `presentedScreenStyle()` (TrackedPresentation.swift); this draws text through
/// it under a white foreground style on a white ground, in light appearance, and reads the pixels, so it checks the
/// colour SwiftUI resolves, not the source text. The first fix (`.primary`, the hierarchical style) passes a source scan
/// and fails here.
@MainActor
final class PresentedScreenStyleTests: XCTestCase {
    func testTextUnderAWhitePresenterIsDrawnDarkInLightAppearance() throws {
        let darkest = try darkestLuminance(of: probe(resetsStyle: true))
        XCTAssertLessThan(darkest, 0.3, "text in a presented screen must not take the presenter's white (#6900)")
    }

    /// The control: without the reset the same text is white on white, so the test can tell the two apart.
    func testWithoutTheResetTheTextIsWhite() throws {
        let darkest = try darkestLuminance(of: probe(resetsStyle: false))
        XCTAssertGreaterThan(darkest, 0.9, "the probe no longer reproduces the inherited white; the test above proves nothing")
    }

    private func probe(resetsStyle: Bool) -> some View {
        ZStack {
            Color.white
            Group {
                if resetsStyle {
                    Text("Shared Margin").font(.system(size: 40, weight: .black)).presentedScreenStyle()
                } else {
                    Text("Shared Margin").font(.system(size: 40, weight: .black))
                }
            }
        }
        .frame(width: 400, height: 80)
        .foregroundStyle(.white)
        .environment(\.colorScheme, .light)
    }

    private func darkestLuminance(of view: some View) throws -> Double {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        let image = try XCTUnwrap(renderer.cgImage, "ImageRenderer drew nothing")
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.setFillColor(UIColor.white.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        XCTAssertTrue(drawn)
        var darkest = 1.0
        for index in stride(from: 0, to: pixels.count, by: 4) {
            let luminance = (0.2126 * Double(pixels[index]) + 0.7152 * Double(pixels[index + 1]) + 0.0722 * Double(pixels[index + 2])) / 255
            darkest = min(darkest, luminance)
        }
        return darkest
    }
}
