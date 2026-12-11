import Foundation

/// "Save pages from Safari" (#5837): a coach that shows the share-sheet steps beside a moving picture and opens the
/// real iOS share sheet on a sample page, so a new listener adds Spoken Margins to their share sheet once, with the
/// steps on screen. The words, the sample page and the coach's states live here so they are host-tested; the app's
/// `SaveFromSafariSheet` draws them.
///
/// The steps are #5305's `ShareSheetHelp.steps`, shortened to four (Edit, the plus and the checkmark are one step),
/// plus the tap that actually saves. They keep iOS 26's labels: Share sits in Safari's ••• menu, and the Apps list
/// closes with a checkmark (✓), not Done. Help keeps all five of #5305's steps.
public enum SaveFromSafariCoach {
    /// One name for the button, the coach and the Getting started row (Design, Default 5).
    public static let title = "Save pages from Safari"
    public static let skip = "Skip"
    public static let tryIt = "Try it on a sample page"
    public static let tryAgain = "Try again"
    public static let saving = "Saving…"
    public static let savedTitle = "Saved to your Library"
    public static let playIt = "Play it"
    public static let done = "Done"
    public static let notSavedYet = "Not saved yet"
    public static let extensionFailed = "Spoken Margins couldn't save that page."
    public static let fetching = "Getting the article…"
    public static let offline = "Waiting for internet"
    public static let later = "It'll be in your Library when it's ready"

    /// The page the practice shares: on-theme, stable, and no new public page of ours (Design, Default 2).
    public static let samplePageURL = URL(string: "https://en.wikipedia.org/wiki/Marginalia")!
    public static let sampleTitle = "Marginalia"
    public static let sampleHost = "Wikipedia"

    /// The four steps, in order. `iPadFirstStep` replaces the first on an iPad, whose Safari shows a Share button.
    public static let steps: [String] = [
        "Tap ••• then Share",
        "Swipe the apps to More",
        "Tap Edit, add Spoken Margins, tap ✓",
        "Tap Spoken Margins",
    ]
    public static let iPadFirstStep = "Tap Share"

    /// The steps for VoiceOver, which reads "•••" and "✓" badly.
    public static let spokenSteps: [String] = [
        "Step 1 of 4. Tap the More button, three dots, then Share.",
        "Step 2 of 4. Swipe the row of apps to More.",
        "Step 3 of 4. Tap Edit, add Spoken Margins with the plus, then tap the checkmark.",
        "Step 4 of 4. Tap Spoken Margins in the row of apps.",
    ]
    public static let iPadSpokenFirstStep = "Step 1 of 4. Tap Share."
    public static let stepHint = "Shows this step in the picture"
    public static let pictureLabel = "Animation: in Safari, the More button then Share; the row of apps swiped to More; Spoken Margins added with the plus."

    /// The steps for this device.
    public static func steps(isPad: Bool) -> [String] {
        isPad ? [iPadFirstStep] + steps.dropFirst() : steps
    }

    public static func spokenSteps(isPad: Bool) -> [String] {
        isPad ? [iPadSpokenFirstStep] + spokenSteps.dropFirst() : spokenSteps
    }

    /// The share extension's bundle identifier, which iOS reports as the activity type when the listener picks it in
    /// the share sheet (`project.yml`, the share extension target).
    public static let shareExtensionActivityType = "com.spokenmargins.native.share"

    /// How long each scene of the picture shows, and how long a tapped step holds its scene.
    public static let sceneSeconds: Double = 3
    public static let heldSceneSeconds: Double = 6

    /// The one rule for which step the picture shows and the rows light (#5837 audit: two places chose it and
    /// disagreed). In order: a step the listener tapped since the last Try it; Not saved's step 2; under Reduce Motion
    /// step 1 standing still (nil at AX sizes, where there is no picture to follow); otherwise the loop.
    /// Try it clears the tapped step, so Not saved always opens on step 2.
    public static func litStep(tapped: Int?, notSaved: Bool, reduceMotion: Bool, loop: Int?) -> Int? {
        if let tapped { return tapped }
        if notSaved { return 1 }
        if reduceMotion { return loop == nil ? nil : 0 }
        return loop
    }

    /// The scene (0 to 3) the looping picture shows `elapsed` seconds after it started. After Try it the loop runs
    /// only scenes 2 and 3 (indexes 1 and 2), the ones the share sheet is on.
    public static func scene(elapsed: Double, afterTryIt: Bool) -> Int {
        let tick = max(0, Int(elapsed / sceneSeconds))
        return afterTryIt ? 1 + tick % 2 : tick % 4
    }
}

/// What reached the app through a share: a page's text (the share extension's Safari route, or the Add Article
/// Shortcut, which runs from the same share sheet), or a link with the surface that sent it.
public enum ShareArrival: Equatable, Sendable {
    case browserText
    case sourceLink(surface: String)
}

/// When "Save pages from Safari" counts as done (#5837 Done when 3 and 4): any share-extension save. It fires when the
/// drain reads the payload, before the import, so a link that waits for internet or a page that later fails still
/// counts: the listener's setup worked.
public enum ShareSetupRule {
    /// The source-link surfaces the share extension and the Safari extension write. In-app paste, the Add sheet,
    /// first-run Paste, link lists and feeds use other surfaces and never count.
    public static let shareSurfaces: Set<String> = ["share_sheet", "share_sheet_pdf", "share_sheet_pdf_file", "safari_extension_pdf"]

    public static func counts(_ arrival: ShareArrival) -> Bool {
        switch arrival {
        case .browserText: return true
        case .sourceLink(let surface): return shareSurfaces.contains(surface)
        }
    }
}

/// The share payloads an open coach has heard of, by id. A link left waiting for the network is read again by every
/// drain, so only an id not seen before is a new share (#5837 audit): a re-read must never turn a coach to Saved.
public struct ShareArrivalLedger: Equatable, Sendable {
    public private(set) var seen: Set<String> = []
    /// How many different payloads have been seen.
    public var count: Int { seen.count }

    public init() {}

    /// Records `payloadID`; true when it is new.
    @discardableResult
    public mutating func note(_ payloadID: String) -> Bool { seen.insert(payloadID).inserted }
}

/// The coach's states after Try it (Design, Screens 3 to 6), as a pure reducer so a host test covers each.
public enum SaveFromSafariCoachState: Equatable, Sendable {
    /// The steps and Try it; nothing shared yet.
    case coaching
    /// The listener picked Spoken Margins; waiting for the app to read what it saved.
    case saving
    case saved(SavedFootnote)
    case notSaved(NotSavedReason)

    public enum SavedFootnote: Equatable, Sendable {
        /// The item is in the Library: Play it is enabled.
        case ready
        /// Online, still getting the page.
        case fetching
        case offline
        /// No item after `SaveFromSafariCoachState.itemCeilingSeconds`.
        case later
    }

    public enum NotSavedReason: Equatable, Sendable {
        /// Cancelled, or sent to another app.
        case notSent
        /// Spoken Margins was picked but nothing reached the app within `arrivalCeilingSeconds`.
        case extensionFailed
    }

    /// How the share sheet closed.
    public enum SheetResult: Equatable, Sendable {
        case cancelled
        case otherApp
        case ours
    }

    /// Ceilings only: the coach changes on the arrival itself, and these are the longest it waits.
    public static let arrivalCeilingSeconds: Double = 15
    public static let itemCeilingSeconds: Double = 20

    /// - Parameters:
    ///   - sheetResult: how the coach's share sheet closed, or nil when it hasn't been opened (or is still up).
    ///   - arrivalSeen: a share-extension save reached the app since the coach opened (from the coach's sheet, or from
    ///     real Safari while the coach was open).
    ///   - itemFound: the saved page is in the Library.
    ///   - online: the device is online (unknown counts as online).
    ///   - elapsed: seconds since the share sheet closed on Spoken Margins, or since the arrival when it came from Safari.
    public static func reduce(
        sheetResult: SheetResult?,
        arrivalSeen: Bool,
        itemFound: Bool,
        online: Bool,
        elapsed: Double
    ) -> SaveFromSafariCoachState {
        if arrivalSeen {
            if itemFound { return .saved(.ready) }
            if !online { return .saved(.offline) }
            return elapsed >= itemCeilingSeconds ? .saved(.later) : .saved(.fetching)
        }
        switch sheetResult {
        case nil: return .coaching
        case .cancelled, .otherApp: return .notSaved(.notSent)
        case .ours: return elapsed >= arrivalCeilingSeconds ? .notSaved(.extensionFailed) : .saving
        }
    }

    /// Play it shows only with the item in the Library; Done always shows once saved.
    public var canPlay: Bool { self == .saved(.ready) }
}
