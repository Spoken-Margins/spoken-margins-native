/// The words of Help's "Put Spoken Margins on Your Share Sheet" section (#5305).
///
/// iOS decides which apps the share sheet's row shows, so a new listener can share a page and not see Spoken
/// Margins there. Help walks them through adding it to Favorites. `acceptsLine` names what the share extension
/// takes, and `acceptedTypeIdentifiers` is that list as type identifiers: `ShareSheetHelpTests` holds it equal
/// to the extension's `NSExtensionActivationRule`, so a type added to or dropped from the extension can't leave
/// the guide promising the wrong thing.
public enum ShareSheetHelp {
    public static let title = "Put Spoken Margins on Your Share Sheet"

    public static let intro = "Share from Safari, Files, Mail or another app, then tap Spoken Margins in the row of apps. iOS decides which apps that row shows, so the first time you may need to find Spoken Margins under More. To keep it in the row:"

    /// Shown numbered, "1. …", the way Help shows `WatchReturnToAppSteps`.
    public static let steps: [String] = [
        "In any app, tap Share. For example, share a web page in Safari.",
        "Scroll the row of apps to its end and tap More.",
        "Tap Edit.",
        "Under Suggestions, find Spoken Margins and tap the plus (+) to add it to Favorites. If it has a switch, turn it on.",
        "Drag Spoken Margins to where you want it, then tap Done.",
    ]

    /// Spoken Margins is a share extension (`com.apple.share-services`), not an action extension.
    public static let rowNote = "Spoken Margins is in the row of apps, not in the list of actions below it."

    /// Softened on purpose: a file shared from Files can carry a file link (`public.url`), so Spoken Margins may
    /// appear for a file it can't read.
    public static let acceptsLine = "It appears when you share a web page or link, a PDF, a Word document (.docx), text such as a Markdown file, or a .spokenmargins file from a friend. It doesn't appear when you share a photo from Photos."

    public static let peopleNote = "The row of people at the top of the share sheet is a separate iOS setting. To hide it, open the Settings app and search for \"Show When Sharing\"."

    /// The extra sentence in Help's Safari Articles section.
    public static let safariPointer = "You can also share the page to Spoken Margins from Safari's share sheet; see Put Spoken Margins on Your Share Sheet above."

    /// The types `acceptsLine` names, in the order it names them: a web page or link, a PDF, a Word document,
    /// text, a Spoken Margins package. The extension also takes `com.apple.property-list` (Safari's page script
    /// hands it over), which a listener never shares by name, so the guide leaves it out.
    public static let acceptedTypeIdentifiers: [String] = [
        "public.url",
        "com.adobe.pdf",
        "org.openxmlformats.wordprocessingml.document",
        "public.text",
        "com.spokenmargins.package",
    ]
}
