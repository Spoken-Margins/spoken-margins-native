#if SM_SHARE_LINK_CREATION
import SessionKit
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// Throwaway look for #5809, never merged: the three card pictures `ShareAsLinkRenderingTests` attaches (no artwork,
/// artwork, long name), printed as base64 lines `SMSHOT <name> <i>/<n> <data>` so branch-t3's xcode-tests.log carries them.
@MainActor
final class ShareLinkCardLookTests: XCTestCase {
    func testPrintTheCardPictures() {
        let noArtwork = ShareLinkCard(
            itemTitle: "Fixing the House with Proportional Representation with Lee Drutman", show: "The Ezra Klein Show",
            title: "Fixing the House with Proportional Representation with Lee Drutman · The Ezra Klein Show",
            pill: "5 Margins from Cole", hook: "Cole said:", promise: "Tap to read them and hear Cole’s voice.")
        let shortName = ShareLinkCard(
            itemTitle: "Are mushroom supplements legit?", show: "Short Wave", title: "Are mushroom supplements legit? · Short Wave",
            pill: "12 Margins from Cole", hook: "Cole said:", promise: "Tap to read what Cole wrote.")
        let longName = ShareLinkCard(
            itemTitle: "Are mushroom supplements legit?", show: "Short Wave", title: "Are mushroom supplements legit? · Short Wave",
            pill: "12 Margins from Bartholomew Wint…", hook: "Bartholomew Wint… said:", promise: "Tap to read what Bartholomew Wint… wrote.")
        let longest = ShareLinkCard(
            itemTitle: "Are mushroom supplements legit?", show: "Short Wave", title: "Are mushroom supplements legit? · Short Wave",
            pill: "12 Margins from Bartholomew Winterbott…", hook: "Bartholomew Winterbott… said:",
            promise: "Tap to read what Bartholomew Winterbott… wrote.")
        let art = UIGraphicsImageRenderer(size: CGSize(width: 300, height: 300)).image { ctx in
            UIColor.systemTeal.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 300, height: 300))
        }
        shoot("no-artwork", ShareLinkCardPicture.draw(card: noArtwork, artwork: nil))
        shoot("artwork", ShareLinkCardPicture.draw(card: shortName, artwork: art))
        shoot("long-name", ShareLinkCardPicture.draw(card: longName, artwork: art))
        shoot("longest-name", ShareLinkCardPicture.draw(card: longest, artwork: art))
    }

    private func shoot(_ name: String, _ image: UIImage) {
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
#endif
