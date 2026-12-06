import Foundation

/// The colours the Google Doc copy steps are drawn in (#2998), for the app's Add sheet and the share extension's card.
///
/// The share extension compiles this file by path and can't read `AppSemanticColorRGB` (`ExperienceColorContrast.swift`
/// needs the Timeline's types), so the values are copied here as light and dark RGB triples; `GoogleDocStepsPaletteTests`
/// keeps every one equal to the app's token of the same name.
public enum GoogleDocStepsPalette {
    public struct Pair: Equatable, Sendable {
        public let light: (red: Double, green: Double, blue: Double)
        public let dark: (red: Double, green: Double, blue: Double)

        public static func == (lhs: Pair, rhs: Pair) -> Bool {
            lhs.light == rhs.light && lhs.dark == rhs.dark
        }
    }

    public static let bone = Pair(light: (0.97, 0.95, 0.89), dark: (0.08, 0.10, 0.09))
    public static let panel = Pair(light: (1, 1, 1), dark: (0.13, 0.16, 0.14))
    public static let text = Pair(light: (0.09, 0.13, 0.11), dark: (0.92, 0.95, 0.91))
    public static let secondaryText = Pair(light: (0.37, 0.43, 0.40), dark: (0.66, 0.72, 0.68))
    public static let evergreen = Pair(light: (0.08, 0.30, 0.21), dark: (0.48, 0.84, 0.62))
    public static let onEvergreen = Pair(light: (1, 1, 1), dark: (0.07, 0.09, 0.08))
    public static let border = Pair(light: (0.84, 0.87, 0.81), dark: (0.28, 0.34, 0.30))
}
