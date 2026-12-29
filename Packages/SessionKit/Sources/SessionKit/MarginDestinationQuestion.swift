import Foundation

/// Where a listener can say their Margins should go (#4672). The raw values are stored in UserDefaults on the
/// phone and nowhere else: never in a packet, an export, Diagnostics or sync.
public enum MarginDestination: String, CaseIterable, Sendable {
    case keepHere = "keep_here"
    case notes
    case person
    case ai
    case club

    /// Whether the answer opens a step or another screen (the row draws a chevron). "In the app" finishes in one tap
    /// (#5554 Design, Screen 2), so its row has none.
    public var opensStep: Bool { self != .keepHere }
}

/// The line under the rows of the "A person" step.
public enum PersonNote: Equatable, Sendable {
    /// The Margin is on the welcome item, which can't be shared.
    case welcomeStaysHere
    /// The Settings version: how to share a Margin later.
    case shareFromMarginsTab
}

/// The one setup an answer leads to. `.none` is "nothing to open": Keep it here, or an answer that was refused.
public enum MarginDestinationSetup: Equatable, Sendable {
    case none
    case notesStep
    case personStep(sendThisMargin: Bool, findSomething: Bool, note: PersonNote?)
    /// "Your AI": the listener's own assistant, set up on the same screen as Settings › Your AI. Never a one-off export
    /// (#5610: An AI used to open Export, which set nothing up).
    case yourAIStep
    /// "A book club" (#1799): the New book club sheet, or Following when the listener is already in a club.
    case clubStep
}

/// Rows under "More to try". They record no answer.
public enum MoreToTryRow: Equatable, Sendable {
    case bringMyShows
    case findSomething
    case meetings
}

/// The question "Where should this go?" asked once after the first Margin has played back, and the Settings row
/// that reopens it. Plain logic over UserDefaults, like `OnboardingProgress`: the app builds one per sheet and
/// calls it; it shows nothing itself. A new instance is a new sheet, so a relaunch or a reopened Settings sheet
/// starts with a fresh burst guard.
public final class MarginDestinationQuestion {
    static let answerKey = "marginDestinationV1"
    static let presentedKey = "marginDestinationPresentedV1"
    static let skippedValue = "skipped"
    static let upgradeCheckedKey = "marginDestinationUpgradeCheckedV1"

    /// What the screen knows about the Margin and where the sheet was opened from.
    public struct Context: Equatable, Sendable {
        public var marginOffersShare: Bool
        public var isWelcomeItem: Bool
        public var quizAvailable: Bool
        public var fromSettings: Bool
        public var clubScreenExists: Bool

        public init(
            marginOffersShare: Bool = false,
            isWelcomeItem: Bool = false,
            quizAvailable: Bool = false,
            fromSettings: Bool = false,
            clubScreenExists: Bool = false
        ) {
            self.marginOffersShare = marginOffersShare
            self.isWelcomeItem = isWelcomeItem
            self.quizAvailable = quizAvailable
            self.fromSettings = fromSettings
            self.clubScreenExists = clubScreenExists
        }
    }

    private let defaults: UserDefaults
    private var answeredThisSheet = false
    /// The listener came back to the list from this sheet's own answer's step, so they may pick again (#5610).
    private var backFromOwnAnswer = false
    /// The answer whose step is open and not yet finished (#6339). Nothing is stored for it until the listener finishes
    /// the step (`completeStep`, or `settleStep` for My notes): looking at "A person" and backing out changes nothing.
    public private(set) var pendingAnswer: MarginDestination?
    /// The notes places that existed when My notes was tapped, so only a place added in its step counts as finishing it.
    private var notesPlacesAtAnswer: Set<String> = []

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    // MARK: When to ask

    /// True only when every condition holds. Shown counts as asked (`markPresented`), and an answer or a skip
    /// also means it was asked, so a kill mid-sheet never nags.
    ///
    /// `speechAskOutstanding` is true while the in-app Speech Recognition card (#4715, condition 6) is due and
    /// not yet answered, whether or not it is on screen right now, and it stays true across a relaunch until the
    /// listener answers: the inline card first, this sheet after. After a Yes it stays true until iOS's own prompt
    /// has been answered (`SpeechRecognitionAsk.holdsOtherAsks`). The caller derives it from the card's own stored
    /// state; this type keeps none of it.
    public func shouldPresent(
        firstMarginHeardColdInstall: Bool,
        appActive: Bool,
        somethingPresented: Bool,
        recording: Bool,
        speechAskOutstanding: Bool,
        friendShareCardShowing: Bool,
        grownNotesConnected: Bool = false
    ) -> Bool {
        firstMarginHeardColdInstall
            && appActive
            && !somethingPresented
            && !recording
            && !speechAskOutstanding
            && !friendShareCardShowing
            && !defaults.bool(forKey: Self.presentedKey)
            && (storedAnswer == nil || Self.landsOnTheNote(storedAnswer: storedAnswer, grownNotesConnected: grownNotesConnected))
    }

    /// A listener who connected a grown-notes folder in Settings › Where your Margins go › My notes before their first
    /// Margin has answered "My notes" there, yet the first-run sheet still rises once, with no question, on the note
    /// their first Margin started (#6004 Design, "Connected first"). Any other stored answer still means never asked.
    static func landsOnTheNote(storedAnswer: String?, grownNotesConnected: Bool) -> Bool {
        grownNotesConnected && storedAnswer == MarginDestination.notes.rawValue
    }

    /// Condition 1 of `shouldPresent`: "first Margin heard" is marked and this install began as a cold install.
    ///
    /// The app stores `firstRunEntryV1` as `cold_install` for every fresh install, at the launch's first Library read,
    /// before a friend's file or link can arrive, so the stored entry alone can't tell a friend's arrival apart. A
    /// friend's arrival is the item `FirstLaunchArrival` remembers on the first launch; with one remembered, the
    /// question is never asked (Design section 1: the friend gets "Follow <Show>?" instead). Nil entry is an upgrade or a
    /// returning listener, who is never asked.
    public static func firstMarginHeardOnColdInstall(
        heardFirstMargin: Bool,
        entry: FirstRunEntry?,
        friendArrivalItemRemembered: Bool
    ) -> Bool {
        heardFirstMargin && entry == .coldInstall && !friendArrivalItemRemembered
    }

    /// Run once per install at the first launch of a build that has the sheet. An install that heard its first Margin
    /// under an earlier build (#4711 shipped before the sheet) counts as asked, so an upgrade never meets the question
    /// over an old Library. A cold install of this build hasn't heard one yet at its first launch, so nothing changes.
    public func settleUpgrade(heardFirstMarginAlready: Bool) {
        guard !defaults.bool(forKey: Self.upgradeCheckedKey) else { return }
        defaults.set(true, forKey: Self.upgradeCheckedKey)
        if heardFirstMarginAlready { markPresented() }
    }

    public func markPresented() {
        defaults.set(true, forKey: Self.presentedKey)
    }

    // MARK: What to show

    /// The answers to list, in order. A person shows only when it has a setup (Send this Margin, or the quiz),
    /// or, in Settings, when it is the current answer. A class or a club shows only once it has a screen.
    public func visibleAnswers(context: Context) -> [MarginDestination] {
        MarginDestination.allCases.filter { isVisible($0, context: context) }
    }

    /// The doors under "More to try", two to a row of tiles. Meetings comes before Find something, so a third door
    /// wraps and Meetings stays in view when the sheet opens (#4678 Design, Default 4).
    public func moreToTry(quizAvailable: Bool, meetingsAvailable: Bool) -> [MoreToTryRow] {
        var rows: [MoreToTryRow] = [.bringMyShows]
        if meetingsAvailable { rows.append(.meetings) }
        if quizAvailable { rows.append(.findSomething) }
        return rows
    }

    // MARK: Answering

    /// Returns the answer's one setup. "In the app" has no step and is recorded at once; any other answer is only held
    /// (`pendingAnswer`) until its step is finished (#6339), so Back, Cancel or a swipe leaves the stored answer, the
    /// Settings value and the checkmark as they were. `notesPlaces` names the notes places set up now (folders, Readwise,
    /// Zotero), so `settleStep` can tell whether My notes added one.
    ///
    /// Returns `.none` and holds nothing for an answer that is hidden, for a second tap in the same sheet, and, outside
    /// Settings, once an answer is already stored (unless it was this sheet's own and the listener came back to the
    /// list: `backToList`).
    public func answer(
        _ destination: MarginDestination, context: Context, notesPlaces: Set<String> = []
    ) -> MarginDestinationSetup {
        guard !answeredThisSheet else { return .none }
        guard context.fromSettings || storedAnswer == nil || backFromOwnAnswer else { return .none }
        guard isVisible(destination, context: context) else { return .none }
        answeredThisSheet = true
        if destination.opensStep {
            pendingAnswer = destination
            notesPlacesAtAnswer = notesPlaces
        } else {
            record(destination)
        }
        switch destination {
        case .keepHere:
            return .none
        case .club:
            return .clubStep
        case .notes:
            return .notesStep
        case .ai:
            return .yourAIStep
        case .person:
            let note: PersonNote? = context.isWelcomeItem
                ? .welcomeStaysHere
                : (context.fromSettings ? .shareFromMarginsTab : nil)
            return .personStep(
                sendThisMargin: Self.offersSend(context),
                findSomething: context.quizAvailable,
                note: note
            )
        }
    }

    /// The listener tapped Back from an answer's step to the list. The burst is over, so the next tap is a new answer
    /// that replaces this sheet's own one, on first run too (#5610: An AI, Back, then My notes did nothing). Does nothing
    /// before an answer in this sheet.
    public func backToList() {
        guard answeredThisSheet else { return }
        pendingAnswer = nil
        answeredThisSheet = false
        backFromOwnAnswer = true
    }

    /// The listener finished the open step inside the sheet (#6339). Only now is the answer stored. Does nothing with no
    /// step open. Steps that finish after the sheet has gone (Send this Margin's share, a club started) use `record`.
    public func completeStep() {
        guard let pending = pendingAnswer else { return }
        record(pending)
    }

    /// The open step is being left: Back to the list, or the sheet closing by any route. My notes counts as finished
    /// when a notes place was added since it was tapped (`notesPlaces` now, against those `answer` was given); a place
    /// that was already there, or one picked again, does not. Every other unfinished step is dropped and records
    /// nothing (#6339). Call it before `backToList` and before `skip`.
    public func settleStep(notesPlaces: Set<String>) {
        if pendingAnswer == .notes, !notesPlaces.subtracting(notesPlacesAtAnswer).isEmpty {
            completeStep()
        }
        pendingAnswer = nil
    }

    /// Stores an answer the listener finished after the sheet handed over (#6339): the share Send this Margin opened, or
    /// a club they are in or started from the New book club sheet. Never "skipped".
    public func record(_ destination: MarginDestination) {
        defaults.set(destination.rawValue, forKey: Self.answerKey)
        pendingAnswer = nil
    }

    /// Swipe down with nothing chosen (#5554: the first run has no "Not now" button any more), or with a step left
    /// unfinished (#6339). Records "skipped", which reads as "In the app" (`settingsValue`), and never replaces an
    /// answer. In Settings, Cancel records nothing.
    public func skip(context: Context) {
        guard !context.fromSettings, storedAnswer == nil else { return }
        defaults.set(Self.skippedValue, forKey: Self.answerKey)
    }

    // MARK: A first-screen path's ending (#6008)

    /// A path's ending has shown in place of this question: it counts as asked, so it never rises afterwards. Give
    /// feedback shows nothing of its own and records no answer; Keep in touch records "A person" as its step opens, so
    /// Settings says what is true; Grow your notes records nothing until its step is finished (`completeStep`).
    public func answeredByPath(_ path: FirstRunPath) {
        markPresented()
        if path == .touch { record(.person) }
    }

    /// The Grow your notes ending opened on "Your note" with no question: hold "My notes" until a place is added.
    public func beginNotesStep(notesPlaces: Set<String>) {
        answeredThisSheet = true
        pendingAnswer = .notes
        notesPlacesAtAnswer = notesPlaces
    }

    // MARK: What was chosen

    /// Nil for skipped, never asked or a value this build doesn't know.
    public var current: MarginDestination? {
        storedAnswer.flatMap(MarginDestination.init(rawValue:))
    }

    /// The value on the Settings row, worked out from what is really set up (#5554 Design, Screen 5): a notes folder
    /// wins over any stored answer, and "skipped" (a swipe on first run) or `notes` with no folder reads "In the app",
    /// which is where those Margins stay. Never asked, or a value this build doesn't know, reads "Not chosen".
    public func settingsValue(hasNotesFolder: Bool) -> String {
        switch displayedAnswer(hasNotesFolder: hasNotesFolder) {
        case .keepHere: return Self.inTheAppValue
        case .notes: return "My notes"
        case .person: return "A person"
        case .ai: return "An AI"
        case .club: return "A book club"
        case nil: return "Not chosen"
        }
    }

    /// `settingsValue(hasNotesFolder: false)`.
    public var settingsValue: String { settingsValue(hasNotesFolder: false) }

    public static let inTheAppValue = "In the app"

    /// The answer the Settings value names, for the checkmark in the Settings form. Nil when never asked.
    public func displayedAnswer(hasNotesFolder: Bool) -> MarginDestination? {
        if hasNotesFolder { return .notes }
        guard let stored = storedAnswer else { return nil }
        if stored == Self.skippedValue { return .keepHere }
        switch MarginDestination(rawValue: stored) {
        case .notes?: return .keepHere // My notes, Back, a swipe: no folder was chosen
        case let other: return other
        }
    }

    /// Whether the first-run sheet's close says "Kept in your Margins tab." (#5554 Design, Screen 3). True only when the
    /// sheet closed with no screen handed to the root (`handedAction`: a tile, Send this Margin or a book club; "In the
    /// app" hands none for this), the stored answer leaves the Margins in the app (`keep_here`, `skipped`, or `notes` with
    /// no folder), and no notes folder exists. Settings never shows it: its row's value is the confirmation.
    public func showsKeptNews(handedAction: Bool, hasNotesFolder: Bool, fromSettings: Bool = false) -> Bool {
        guard !fromSettings, !handedAction, !hasNotesFolder else { return false }
        return displayedAnswer(hasNotesFolder: false) == .keepHere
    }

    /// The trailing value of Notes & Files' "More Places for Margins" row (#5553): nil when a notes folder takes the
    /// Margins (the folder rows above it show where notes go) or nothing was ever asked; otherwise the Settings value,
    /// so a swipe or `notes` with no folder reads "In the app" (#5554 Design, Screen 5).
    public func morePlacesValue(hasNotesFolder: Bool) -> String? {
        guard !hasNotesFolder, displayedAnswer(hasNotesFolder: false) != nil else { return nil }
        return settingsValue(hasNotesFolder: false)
    }

    /// `morePlacesValue(hasNotesFolder: false)`.
    public var morePlacesValue: String? { morePlacesValue(hasNotesFolder: false) }

    // MARK: Private

    private var storedAnswer: String? {
        defaults.string(forKey: Self.answerKey)
    }

    private static func offersSend(_ context: Context) -> Bool {
        context.marginOffersShare && !context.isWelcomeItem
    }

    private func isVisible(_ destination: MarginDestination, context: Context) -> Bool {
        switch destination {
        case .keepHere, .notes:
            return true
        case .ai:
            // #5604: "An AI" is no longer offered to new answers (Your AI is reached from Settings › Connected Apps).
            // A listener who chose it still sees it, ticked, and can still open Your AI from it.
            return current == .ai
        case .person:
            return Self.offersSend(context)
                || context.quizAvailable
                || (context.fromSettings && current == .person)
        case .club:
            // #5873: a book club is not a first-session job, so the first-run presentation doesn't offer it. Settings
            // › Where your Margins go always does, and a listener who chose it still sees it, ticked.
            return context.clubScreenExists && (context.fromSettings || current == .club)
        }
    }
}
