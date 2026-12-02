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
    ///
    /// Steps 1 and 5 use the labels iOS 26 shows (#5529, Test Desk run on #5305): Safari's compact tab bar has no
    /// Share button, Share sits in its ••• menu (an iPad or a toolbar layout still shows a Share button); and the
    /// Apps list closes with checkmark buttons, not a Done button.
    public static let steps: [String] = [
        "In any app, tap Share. In Safari, tap Share, or tap ••• at the bottom of the screen and then Share.",
        "Scroll the row of apps to its end and tap More.",
        "Tap Edit.",
        "Under Suggestions, find Spoken Margins and tap the plus (+) to add it to Favorites. If it has a switch, turn it on.",
        "Drag Spoken Margins to where you want it, then tap the checkmark at the top right to save. Tap the one at the top left to close the list.",
    ]

    /// Spoken Margins is a share extension (`com.apple.share-services`), not an action extension.
    public static let rowNote = "Spoken Margins is in the row of apps, not in the list of actions below it."

    /// Softened on purpose: a file shared from Files can carry a file link (`public.url`), so Spoken Margins may
    /// appear for a file it can't read.
    public static let acceptsLine = "It appears when you share a web page or link, a PDF, a Word document (.docx), text such as a Markdown file, an audio file such as an MP3, or a .spokenmargins file from a friend. It doesn't appear when you share a photo from Photos."

    public static let peopleNote = "The row of people at the top of the share sheet is a separate iOS setting. To hide it, open the Settings app and search for \"Show When Sharing\"."

    /// The extra sentence in Help's Safari Articles section.
    public static let safariPointer = "You can also share the page to Spoken Margins from Safari's share sheet; see Put Spoken Margins on Your Share Sheet above."

    /// The types `acceptsLine` names, in the order it names them: a web page or link, a PDF, a Word document,
    /// text, audio (#5683), a Spoken Margins package. The extension also takes `com.apple.property-list` (Safari's page script
    /// hands it over), which a listener never shares by name, so the guide leaves it out.
    public static let acceptedTypeIdentifiers: [String] = [
        "public.url",
        "com.adobe.pdf",
        "org.openxmlformats.wordprocessingml.document",
        "public.text",
        "public.audio",
        "com.spokenmargins.package",
    ]
}
