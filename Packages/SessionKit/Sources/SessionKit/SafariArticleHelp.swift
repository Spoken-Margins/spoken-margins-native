/// The words of Help's "Safari Articles" section (#5527).
///
/// Help gives one answer for getting a Safari page in: tap Share, then Spoken Margins. The share extension runs the
/// same readable-page extractor as the Safari extension, so the "Add Article to Spoken Margins" Shortcut left Help; the
/// Shortcut action stays in the Shortcuts app for automations. `SafariArticleHelpTests` holds these words and the
/// section's place in Help, directly before the share-sheet guide (`ShareSheetHelp`) it leans on.
public enum SafariArticleHelp {
    public static let title = "Safari Articles"

    /// The three steps the picture shows, in order.
    public static let steps: [String] = ["Share", "Spoken Margins", "In your Library"]

    /// Under "Share" on iPhone only: iOS 26 Safari's compact tab bar keeps Share in its ••• menu (#5529).
    public static let phoneShareHint = "or under •••"

    /// The picture is one VoiceOver element; this is what it reads.
    public static let pictureAccessibilityLabel = "In Safari, tap Share, then Spoken Margins. On iPhone, Share may be under the More button. The page goes into your Library."

    /// Heads the second row: the Safari extension is another way in, not a fourth step.
    public static let extensionHeading = "Or use the Safari extension"

    /// Kept word for word from the section before #5527 (the issue's must-not-break).
    public static let extensionSentence = "In Safari, open Manage Extensions and enable Spoken Margins Text. Tap the extension once to send the readable page to Spoken Margins."
}
