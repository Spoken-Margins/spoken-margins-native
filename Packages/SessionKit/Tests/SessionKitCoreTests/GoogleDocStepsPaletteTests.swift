import XCTest
@testable import SessionKit

/// The copy steps' colours are the app's tokens (#2998): the share extension can't read those, so they are copied.
final class GoogleDocStepsPaletteTests: XCTestCase {
    private func same(_ pair: GoogleDocStepsPalette.Pair, _ token: AppDynamicRGB, _ name: String) {
        XCTAssertEqual(pair.light.red, token.light.red, name)
        XCTAssertEqual(pair.light.green, token.light.green, name)
        XCTAssertEqual(pair.light.blue, token.light.blue, name)
        XCTAssertEqual(pair.dark.red, token.dark.red, name)
        XCTAssertEqual(pair.dark.green, token.dark.green, name)
        XCTAssertEqual(pair.dark.blue, token.dark.blue, name)
    }

    func testEveryColourIsTheAppsTokenOfTheSameName() {
        same(GoogleDocStepsPalette.bone, AppSemanticColorRGB.bone, "bone")
        same(GoogleDocStepsPalette.panel, AppSemanticColorRGB.panel, "panel")
        same(GoogleDocStepsPalette.text, AppSemanticColorRGB.text, "text")
        same(GoogleDocStepsPalette.secondaryText, AppSemanticColorRGB.secondaryText, "secondaryText")
        same(GoogleDocStepsPalette.evergreen, AppSemanticColorRGB.evergreen, "evergreen")
        same(GoogleDocStepsPalette.onEvergreen, AppSemanticColorRGB.onEvergreen, "onEvergreen")
        same(GoogleDocStepsPalette.border, AppSemanticColorRGB.border, "border")
    }
}
