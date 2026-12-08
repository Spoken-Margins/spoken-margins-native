import XCTest
@testable import SessionKit
import SessionKitTestInputs

/// #5883: the Settings list's icon tiles draw a white glyph in both appearances, and the plain tokens (`evergreen`,
/// `plum`, `accent`, `coral`, `secondaryText`) turn pale in dark mode, which left the glyph at 1.5:1 to 2.2:1.
final class SettingsTileContrastTests: XCTestCase {
    /// The `AppColors` token each `SettingsGroupRow(…)` passes as `tint:`, in order. Whitespace is collapsed and comments
    /// dropped first, so a row split over lines is still read and a commented-out row is not.
    static func tileTints(in text: String) -> [String] {
        let collapsed = text
            .replacingOccurrences(of: #"//[^\n]*"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        let regex = try! NSRegularExpression(pattern: #"SettingsGroupRow\([^)]*?\btint:\s*([^,)]+)"#)
        return regex.matches(in: collapsed, range: NSRange(collapsed.startIndex..., in: collapsed)).compactMap { match in
            Range(match.range(at: 1), in: collapsed).map { String(collapsed[$0]).trimmingCharacters(in: .whitespaces) }
        }
    }

    /// The tint tokens no tile may use: they are not in `settingsTileTokens`, so white on them is not measured.
    static func unauditedTileTints(in text: String) -> [String] {
        let audited = Set(AppColorContrastAudit.settingsTileTokens.map { "AppColors.\($0.name)" })
        return tileTints(in: text).filter { !audited.contains($0) }
    }

    func testTheTileScanReadsEveryWayARowIsWritten() {
        let scan = Self.unauditedTileTints(in:)
        XCTAssertEqual(scan(#"SettingsGroupRow(page: .a, title: "A", symbol: "x", tint: AppColors.accent)"#), ["AppColors.accent"])
        XCTAssertEqual(scan("SettingsGroupRow(\n page: .a, title: \"A\",\n symbol: \"x\", tint: AppColors.evergreen,\n value: v)"), ["AppColors.evergreen"], "split over lines, value after")
        XCTAssertEqual(scan(#"SettingsGroupRow(page: .a, title: "A", symbol: "x", tint: AppColors.swipeSlate)"#), [])
        XCTAssertEqual(scan(#"SettingsGroupRow(page: .a, title: "A", symbol: "x", tint: AppColors.swipeSlate.opacity(0.5))"#), ["AppColors.swipeSlate.opacity(0.5"], "a modifier changes what was measured")
        XCTAssertEqual(scan(#"SettingsGroupRow(page: .a, title: "A", symbol: "x", tint: .blue)"#), [".blue"], "a system colour")
        XCTAssertEqual(scan("// SettingsGroupRow(page: .a, title: \"A\", symbol: \"x\", tint: AppColors.plum)"), [], "a comment")
        XCTAssertEqual(scan(""), [])
    }

    func testEverySettingsTileUsesATintTheAuditMeasuresUnderWhite() throws {
        let text = try TestInputs.code(.appSources, "SettingsScreen.swift")
        let rows = text.replacingOccurrences(of: #"//[^\n]*"#, with: "", options: .regularExpression)
            .components(separatedBy: "SettingsGroupRow(").count - 1
        XCTAssertGreaterThanOrEqual(rows, 6)
        XCTAssertEqual(Self.tileTints(in: text).count, rows, "the scan must read the tint of every row, or a row hides from it")
        XCTAssertEqual(Self.unauditedTileTints(in: text), [], "a Settings tile's white glyph needs a tint in AppColorContrastAudit.settingsTileTokens (#5883)")
    }

    func testTheTileGlyphReachesThreeToOneInBothAppearances() {
        XCTAssertEqual(AppColorContrastAudit.settingsTilePairs.count, AppColorContrastAudit.settingsTileTokens.count)
        XCTAssertEqual(AppColorContrastAudit.failures(for: AppColorContrastAudit.settingsTilePairs), [])
        let names = Set(AppColorContrastAudit.allPairs.map(\.name))
        for pair in AppColorContrastAudit.settingsTilePairs { XCTAssertTrue(names.contains(pair.name), pair.name) }
    }

    /// The pairs can fail: the tints the tiles used before #5883 are below 3:1 under white in dark mode (Privacy's
    /// `accent` in light mode too).
    func testTheOldTileTintsFailUnderWhite() {
        for (name, color) in [("accent", AppSemanticColorRGB.accent), ("evergreen", AppSemanticColorRGB.evergreen),
                              ("plum", AppSemanticColorRGB.plum), ("coral", AppSemanticColorRGB.coral),
                              ("secondaryText", AppSemanticColorRGB.secondaryText)] {
            let pair = AppColorContrastAudit.Pair(name: "old \(name)", foreground: AppSemanticColorRGB.white, background: color, minimumRatio: 3)
            XCTAssertTrue(AppColorContrastAudit.failures(for: [pair]).contains { $0.contains("[dark]") }, name)
        }
    }

    /// The app's tile colours come from their tokens, so the audit measures what is drawn.
    func testTheAppTileColoursComeFromTheirTokens() throws {
        let text = try TestInputs.code(.appSources, "AppColors+Tiles.swift")
        for name in ["tileGreen", "tileCoral"] {
            XCTAssertTrue(text.contains("static let \(name) = dynamicColor(AppSemanticColorRGB.\(name))"), "\(name) must come from its token")
        }
        XCTAssertEqual(text.components(separatedBy: "static let ").count - 1, 2, "no tile colour without a token and an audit pair")
    }
}
