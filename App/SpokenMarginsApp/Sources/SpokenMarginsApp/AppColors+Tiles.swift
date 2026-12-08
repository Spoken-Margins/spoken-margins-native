import SwiftUI
import SessionKit

/// The two Settings tile tints that are not swipe tints (#5883). A tile draws its glyph in white in both appearances, so
/// these stay dark in dark mode; the audit measures white on each (`AppColorContrastAudit.settingsTilePairs`).
extension AppColors {
    static let tileGreen = dynamicColor(AppSemanticColorRGB.tileGreen)
    static let tileCoral = dynamicColor(AppSemanticColorRGB.tileCoral)
}
