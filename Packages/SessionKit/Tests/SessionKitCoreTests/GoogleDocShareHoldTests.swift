import Foundation
import XCTest
@testable import SessionKit

/// #6529: the app leaves a Google Doc link the share card wrote alone while the card may still swap it for the Word file,
/// so a drain in that window (the app beside Safari on an iPad) can't add the Doc twice. Neighbouring inputs as a table.
final class GoogleDocShareHoldTests: XCTestCase {
    private let doc = "https://docs.google.com/document/d/1AbC-dEf_GhIjKlMnOpQrStUvWxYz0123456789/edit?usp=sharing"
    private let written = Date(timeIntervalSince1970: 1_800_000_000)

    func testTheHoldOutlastsTheCardsWaitForGoogle() {
        XCTAssertGreaterThan(GoogleDocShareHold.window, GoogleDocShareHold.exportCeiling + 1)
        XCTAssertLessThanOrEqual(GoogleDocShareHold.window, 30, "a Doc left for the app must not wait long")
    }

    func testAShareSheetDocLinkIsHeldUntilTheWindowEnds() {
        let end = written.addingTimeInterval(GoogleDocShareHold.window)
        for age in [0.0, 0.5, 4, 7.9, 8, 8.1, GoogleDocShareHold.window - 0.01] {
            XCTAssertEqual(hold(doc, age: age), end, "age \(age)")
        }
        for age in [GoogleDocShareHold.window, GoogleDocShareHold.window + 0.01, 60, 86_400] {
            XCTAssertNil(hold(doc, age: age), "age \(age)")
        }
    }

    func testEveryWayTheSameDocIsWrittenIsHeld() {
        let id = "1AbC-dEf_GhIjKlMnOpQrStUvWxYz0123456789"
        for link in [
            "https://docs.google.com/document/d/\(id)/edit",
            "  https://docs.google.com/document/d/\(id)/view \n",
            "HTTPS://DOCS.GOOGLE.COM/document/u/1/d/\(id)/edit",
            "https://www.google.com/url?q=https%3A%2F%2Fdocs.google.com%2Fdocument%2Fd%2F\(id)%2Fedit%3Fusp%3Dmeet",
        ] {
            XCTAssertNotNil(hold(link, age: 1), link)
        }
    }

    func testOtherLinksAndOtherSurfacesAreNeverHeld() {
        for link in [
            "https://example.com/article",
            "https://docs.google.com/spreadsheets/d/1AbC-dEf_GhIjKlMnOpQrStUvWxYz0123456789/edit",
            "https://docs.google.com/document/d/e/2PACX-1vQ/pub",
            "https://docs.google.com.example.net/document/d/1AbC-dEf_GhIjKlMnOpQrStUvWxYz0123456789/edit",
            "",
        ] {
            XCTAssertNil(hold(link, age: 1), link)
        }
        for surface in ["share_sheet_pdf", "share_sheet_pdf_file", "safari_extension", "in_app", "SHARE_SHEET", ""] {
            XCTAssertNil(GoogleDocShareHold.heldUntil(
                sourceSurface: surface, inputURL: doc, writtenAt: written, now: written.addingTimeInterval(1)), surface)
        }
    }

    func testAFileDateAheadOfTheClockCantStickAHandoff() {
        XCTAssertNotNil(hold(doc, age: -1), "a second of clock skew between processes still holds")
        XCTAssertNil(hold(doc, age: -GoogleDocShareHold.window))
        XCTAssertNil(hold(doc, age: -86_400))
    }

    private func hold(_ link: String, age: TimeInterval) -> Date? {
        GoogleDocShareHold.heldUntil(
            sourceSurface: GoogleDocShareHold.shareSheetSurface, inputURL: link, writtenAt: written,
            now: written.addingTimeInterval(age))
    }
}
