import Foundation

/// The Text Navigation choices for Back and Forward on text items (articles, PDFs, books), and the
/// unit a listener gets before choosing one. Recorded audio skips by time instead (`MediaSkipRule`).
public enum TextSkipRule {
    /// The values the Settings picker writes under the `skipUnit` key and the engine reads.
    public static let supportedUnits = ["sentence", "paragraph", "section"]

    /// Sentence, so a listener can replay a short passage without changing a setting first (#5535).
    /// It was paragraph before; a listener who picked paragraph keeps it, because their choice is stored.
    public static let defaultUnit = "sentence"

    /// The listener's stored choice when it is one of `supportedUnits`, else `defaultUnit`. Nil means
    /// nothing was ever stored (a fresh install, or a listener who never touched the picker).
    public static func resolved(stored: String?) -> String {
        guard let stored, supportedUnits.contains(stored) else { return defaultUnit }
        return stored
    }
}
