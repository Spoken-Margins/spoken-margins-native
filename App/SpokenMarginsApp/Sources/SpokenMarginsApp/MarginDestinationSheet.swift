import SwiftUI
import SessionKit
import UniformTypeIdentifiers

// "Where should your Margins go?" (#4672, Design comment of 2026-11-22; #5554 renamed it and removed "Not now"). Asked once, after a new listener's first Margin has
// been heard on a cold install; each answer sets up only that. The rules are `MarginDestinationQuestion` in SessionKit,
// host-tested there; this file is the sheet, its two steps and the two places that present it (the root, Settings).

// MARK: - The root's presenter

/// The root's half: owes the sheet after the first Margin is heard, and raises it once the screen has been calm for
/// 2 seconds (Design section 3). Its own object, not state on `Gate1AppModel`.
@MainActor
final class MarginDestinationPresenter: ObservableObject {
    @Published var isPresented = false
    /// The question for the sheet that is up: a new one per sheet, so its burst guard is per sheet.
    private(set) var question: MarginDestinationQuestion
    private(set) var context = MarginDestinationQuestion.Context()
    /// What the sheet asked the root to open once it has gone.
    var pendingAction: MarginDestinationAction?
    private var calmSince: Date?
    /// The scene's phase and the keyboard, as the view last saw them. The once-a-second loop runs in a task that keeps the
    /// view value it started with, so it must not read `scenePhase` or `keyboardShowing` off that copy: they would stay
    /// at their values from when the sheet became owed, and an alert that made the app inactive would be missed.
    var appActive = true
    var keyboardShowing = false
    private let defaults: UserDefaults
    private let isSuppressed: () -> Bool
    private let uiKitPresentation: () -> Bool

    static let calmDelay: TimeInterval = 2

    /// Tests pass their own defaults and switch the suppression off; the app uses the real ones, and unit-test and
    /// scripted UI runs never see the sheet.
    init(
        defaults: UserDefaults = .standard,
        isSuppressed: @escaping () -> Bool = { Gate1AppModel.isRunningUnitTests || UITestingHooks.suppressesFirstRun },
        uiKitPresentation: @escaping () -> Bool = { ShareFilePresenter.rootHasPresentation() }
    ) {
        self.defaults = defaults
        self.isSuppressed = isSuppressed
        self.uiKitPresentation = uiKitPresentation
        question = MarginDestinationQuestion(defaults: defaults)
    }

    /// Once per install, at launch: an install that heard its first Margin under an earlier build is never asked.
    func settleUpgrade(model: Gate1AppModel) {
        MarginDestinationQuestion(defaults: defaults)
            .settleUpgrade(heardFirstMarginAlready: model.isOnboardingStepComplete(.heardFirstMargin))
    }

    /// A grown-notes folder connected in Settings before the first Margin: the sheet still rises once, on the note (#6004).
    /// A project doesn't count: it takes only filed Margins, so the first Margin is not in it (#6061, audit on 6b28604).
    private static func grownNotesConnected(_ model: Gate1AppModel) -> Bool {
        model.marginOutput.everyMarginFolders.contains { $0.isEnabled }
    }

    /// Whether the sheet is still owed at all. Cheap: a few UserDefaults reads and the model's stored progress.
    func isOwed(model: Gate1AppModel) -> Bool {
        guard !isSuppressed() else { return false }
        return model.marginDestinationOwedByFirstRun
            && MarginDestinationQuestion(defaults: defaults).shouldPresent(
                firstMarginHeardColdInstall: true, appActive: true, somethingPresented: false,
                recording: false, speechAskOutstanding: false, friendShareCardShowing: false,
                grownNotesConnected: Self.grownNotesConnected(model))
    }

    /// One check. Presents only after every condition has held for `calmDelay`; any break starts the wait again.
    func check(model: Gate1AppModel, appActive: Bool, drawerShowing: Bool, liveCoverShowing: Bool, keyboardShowing: Bool,
               now: Date = Date()) {
        guard !isPresented, isOwed(model: model) else { calmSince = nil; return }
        let calm = MarginDestinationQuestion(defaults: defaults).shouldPresent(
            firstMarginHeardColdInstall: true,
            appActive: appActive,
            somethingPresented: model.marginDestinationScreenIsBusy(
                drawerShowing: drawerShowing, liveCoverShowing: liveCoverShowing, keyboardShowing: keyboardShowing,
                uiKitPresentation: uiKitPresentation()),
            recording: model.marginDestinationRecording,
            speechAskOutstanding: SpeechAskController.shared.holdsOtherAsks,
            friendShareCardShowing: model.friendAnswerSavedCard != nil,
            grownNotesConnected: Self.grownNotesConnected(model)
        )
        guard calm else { calmSince = nil; return }
        guard let since = calmSince else { calmSince = now; return }
        guard now.timeIntervalSince(since) >= Self.calmDelay else { return }
        calmSince = nil
        question = MarginDestinationQuestion(defaults: defaults)
        context = model.marginDestinationContext(fromSettings: false)
        pendingAction = nil
        question.markPresented() // shown counts as asked (Default taken 4)
        isPresented = true
    }

    /// Swipe-down records "skipped"; after an answer `skip` changes nothing. With nothing handed to the root but In the
    /// app, and the Margins left in the app, the card (or a banner) says where they are kept (#5554 Design, Screen 3).
    func dismissed(model: Gate1AppModel, drawer: CatalogDrawerModel, offer: (NewMarginsOfferRequest) -> Void) {
        question.skip(context: context)
        let handed = pendingAction.map { $0 != .keepHere } ?? false
        if question.showsKeptNews(handedAction: handed, hasNotesFolder: model.marginOutput.hasNotesFolder) {
            model.showKeptInApp()
        }
        if let action = pendingAction { model.runMarginDestinationAction(action, drawer: drawer, offer: offer) }
        pendingAction = nil
    }
}

struct MarginDestinationQuestionPresentation: ViewModifier {
    @ObservedObject var model: Gate1AppModel
    let keyboardShowing: Bool
    @EnvironmentObject private var catalogDrawer: CatalogDrawerModel
    @ObservedObject private var liveLinks = LiveSessionLinkRouter.shared
    @StateObject private var presenter = MarginDestinationPresenter()
    /// "Change" on the kept card or banner opens the sheet's Settings form over Now Playing (#5554).
    @StateObject private var changeSheet = MarginDestinationSettingsSheet()
    @ObservedObject private var reopen = MarginDestinationReopen.shared
    @Environment(\.scenePhase) private var scenePhase
    /// A friend's new Margins in a collection Your AI's Play All handed over, asked about here once the sheet has gone.
    @State private var pendingNewMarginsOffer: NewMarginsOfferRequest?

    /// Read from published state, so the loop below starts when the first Margin is heard and stops once asked.
    private var owed: Bool { presenter.isOwed(model: model) && !presenter.isPresented }

    func body(content: Content) -> some View {
        content
            // Before the loop: the root's `onAppear` has read the Library, so the progress is loaded.
            .task { presenter.settleUpgrade(model: model) }
            // A tab's own sheet closing, UIKit's presentations and the friend card's 45-second window aren't
            // published to the root, so the loop asks again each second while the sheet is owed.
            .task(id: owed) {
                guard owed else { return }
                while !Task.isCancelled {
                    check()
                    do { try await Task.sleep(for: .seconds(1)) } catch { return }
                }
            }
            .onChange(of: scenePhase, initial: true) { _, phase in
                presenter.appActive = phase == .active
                check()
            }
            .onChange(of: keyboardShowing, initial: true) { _, showing in
                presenter.keyboardShowing = showing
                check()
            }
            .trackedSheet(isPresented: $presenter.isPresented, onDismiss: {
                presenter.dismissed(model: model, drawer: catalogDrawer) { pendingNewMarginsOffer = $0 }
            }) {
                MarginDestinationSheet(
                    question: presenter.question,
                    context: presenter.context,
                    model: model,
                    marginOutput: model.marginOutput,
                    open: { presenter.pendingAction = $0 }
                )
            }
            .newMarginsOffer($pendingNewMarginsOffer)
            .modifier(MarginDestinationSettingsPresentation(model: model, sheet: changeSheet, followsGrowNotesRequests: false))
            .onChange(of: reopen.request) { _, _ in
                guard !presenter.isPresented, !changeSheet.isPresented else { return }
                changeSheet.open(model: model)
            }
    }

    private func check() {
        presenter.check(model: model, appActive: presenter.appActive,
                        drawerShowing: catalogDrawer.isPresented, liveCoverShowing: liveLinks.cover != nil,
                        keyboardShowing: presenter.keyboardShowing)
    }
}

extension View {
    /// "Where should this go?" after the first Margin (#4672).
    func marginDestinationQuestion(_ model: Gate1AppModel, keyboardShowing: Bool) -> some View {
        modifier(MarginDestinationQuestionPresentation(model: model, keyboardShowing: keyboardShowing))
    }
}

// MARK: - Settings row (Design 2c)

/// Settings' "Where your Margins go" sheet: what it shows and what it hands Settings once it has gone (#5610).
///
/// The sheet is presented from Settings' navigation stack, outside the Form, never from the row. A presentation on a
/// List or Form row goes with the row whenever the list re-hosts it and comes back as a new screen: on Build 39 this
/// sheet closed and reopened itself 30 times in a minute on the owner's phone and took no taps (`screenRebuilds`
/// MarginDestinationSheet:180x30), the same class as the Live row's cover in #4091. Held in Settings' `@State`, not
/// observed there, so opening it redraws only the row and the presenter.
@MainActor
final class MarginDestinationSettingsSheet: ObservableObject {
    @Published var isPresented = false
    /// The "More Places for Margins" row's value, read again when the sheet closes; nil for a notes folder or no
    /// answer (#5553).
    @Published private(set) var value: String?
    private(set) var question: MarginDestinationQuestion
    private(set) var context = MarginDestinationQuestion.Context(fromSettings: true)
    /// `.note` when Settings' Choose Notes Folder / Add Destination opened it (#6004).
    private(set) var startAt = MarginDestinationSheet.StartAt.question
    /// What the sheet asked Settings to open once it has gone.
    var pendingAction: MarginDestinationAction?
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let question = MarginDestinationQuestion(defaults: defaults)
        self.question = question
        value = question.morePlacesValue
    }

    /// The row came on screen, or a folder came or went: the first-run sheet may have stored an answer since, and a
    /// folder takes the Margins over the stored answer (#5554 Design, Screen 5).
    func refresh(hasNotesFolder: Bool) {
        let now = MarginDestinationQuestion(defaults: defaults).morePlacesValue(hasNotesFolder: hasNotesFolder)
        if now != value { value = now }
    }

    /// The row's tap: a new question per sheet, so its one-answer guard is per sheet.
    func open(model: Gate1AppModel, startAt: MarginDestinationSheet.StartAt = .question) {
        question = MarginDestinationQuestion(defaults: defaults)
        context = model.marginDestinationContext(fromSettings: true)
        self.startAt = startAt
        pendingAction = nil
        isPresented = true
    }

    /// The sheet went: the row shows the stored answer, and an answer's root-level screen opens.
    func dismissed(model: Gate1AppModel, drawer: CatalogDrawerModel, offer: (NewMarginsOfferRequest) -> Void) {
        value = MarginDestinationQuestion(defaults: defaults).morePlacesValue(hasNotesFolder: model.marginOutput.hasNotesFolder)
        // In the app from Settings shows nothing: the row's value is the confirmation (`runMarginDestinationAction`).
        if let action = pendingAction { model.runMarginDestinationAction(action, drawer: drawer, offer: offer) }
        pendingAction = nil
    }
}

/// "More Places for Margins", last of Notes & Files' actions (#5553; was the "Where your Margins go" value row, which
/// read like a folder row). It reopens the sheet in its Settings state for everyone, and shows the sheet's answer only
/// when it isn't a notes folder. The row only asks: Settings presents the sheet (`marginDestinationSettingsSheet`).
struct MarginDestinationSettingsRow: View {
    let model: Gate1AppModel
    @ObservedObject var sheet: MarginDestinationSettingsSheet

    var body: some View {
        Button {
            sheet.open(model: model)
        } label: {
            LabeledContent {
                if let value = sheet.value { Text(value).foregroundStyle(AppColors.secondaryText) }
            } label: {
                Label("More Places for Margins", systemImage: "arrow.triangle.branch")
                    .foregroundStyle(AppColors.evergreen)
            }
            .contentShape(Rectangle())
        }
        .accessibilityIdentifier("settings.marginDestination.row")
        .onAppear { sheet.refresh(hasNotesFolder: model.marginOutput.hasNotesFolder) }
        .onReceive(model.marginOutput.$destinations.combineLatest(model.marginOutput.$grownDestinations).dropFirst()) { _ in
            sheet.refresh(hasNotesFolder: model.marginOutput.hasNotesFolder)
        }
    }
}

private struct MarginDestinationSettingsPresentation: ViewModifier {
    let model: Gate1AppModel
    @ObservedObject var sheet: MarginDestinationSettingsSheet
    /// Settings' copy opens on Choose Notes Folder; the root's copy, for the kept card's Change (#5554), never does.
    var followsGrowNotesRequests = true
    @EnvironmentObject private var catalogDrawer: CatalogDrawerModel
    /// A friend's new Margins in a collection Your AI's Play All handed over, asked about here once the sheet has gone.
    @State private var pendingNewMarginsOffer: NewMarginsOfferRequest?

    func body(content: Content) -> some View {
        content
            .trackedSheet(isPresented: $sheet.isPresented, onDismiss: {
                sheet.dismissed(model: model, drawer: catalogDrawer) { pendingNewMarginsOffer = $0 }
            }) {
                MarginDestinationSheet(
                    question: sheet.question,
                    context: sheet.context,
                    model: model,
                    marginOutput: model.marginOutput,
                    startAt: sheet.startAt,
                    open: { sheet.pendingAction = $0 }
                )
            }
            .newMarginsOffer($pendingNewMarginsOffer)
            // Settings' Choose Notes Folder / Add Destination open the "Grow your notes" screens (#6004).
            .onReceive(model.marginOutput.$growNotesRequest.dropFirst()) { _ in
                guard followsGrowNotesRequests, !sheet.isPresented else { return }
                sheet.open(model: model, startAt: .note)
            }
    }
}

extension View {
    /// Settings' "Where your Margins go" sheet (#4672, #5610). Apply it outside any List or Form.
    func marginDestinationSettingsSheet(_ sheet: MarginDestinationSettingsSheet, model: Gate1AppModel) -> some View {
        modifier(MarginDestinationSettingsPresentation(model: model, sheet: sheet))
    }
}

// MARK: - The sheet (Design 2a)

struct MarginDestinationSheet: View {
    let question: MarginDestinationQuestion
    let context: MarginDestinationQuestion.Context
    let model: Gate1AppModel
    @ObservedObject var marginOutput: MarginOutputCoordinator
    /// Hands the root a screen to open after the sheet has gone.
    let open: (MarginDestinationAction) -> Void
    /// `.note` opens on "Your note" (#6004): #6008's Grow your notes and Settings' notes folder buttons, never asking.
    enum StartAt { case question, note }
    private let opensOnNotes: Bool

    init(question: MarginDestinationQuestion, context: MarginDestinationQuestion.Context, model: Gate1AppModel,
         marginOutput: MarginOutputCoordinator, startAt: StartAt = .question, open: @escaping (MarginDestinationAction) -> Void) {
        self.question = question
        self.context = context
        self.model = model
        self.marginOutput = marginOutput
        self.open = open
        // Connected first, then the first Margin heard: the sheet rises once with no question (#6004).
        let landed = !context.fromSettings && marginOutput.everyMarginFolders.contains { $0.isEnabled }
        opensOnNotes = startAt == .note || landed
        _path = State(initialValue: opensOnNotes ? [.notes] : [])
        _detent = State(initialValue: opensOnNotes ? .large : .fraction(0.62))
    }

    private enum Step: Hashable {
        case notes
        case yourAI
        case person(sendThisMargin: Bool, findSomething: Bool, note: PersonNote?)
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var path: [Step]
    @State private var answered = false
    @State private var detent: PresentationDetent

    /// A standing choice for every Margin, not just this one (#5554 Design, Default 5).
    static let title = "Where should your Margins go?"
    static let settingsBody = "Pick where your Margins go. Each choice sets up only that."

    var body: some View {
        NavigationStack(path: $path) {
            List {
                // First run shows no paragraph: the card behind the sheet already says "Your Margin is saved" (#4678
                // Design, Default 3). Settings keeps its line.
                if context.fromSettings {
                    Section {
                        Text(Self.settingsBody)
                            .font(.subheadline)
                            .foregroundStyle(AppColors.secondaryText)
                            .listRowBackground(Color.clear)
                    }
                }
                Section {
                    ForEach(question.visibleAnswers(context: context), id: \.self) { answer in
                        if let words = Self.words(for: answer) {
                            row(symbol: words.symbol, title: words.title, detail: words.detail,
                                isCurrent: context.fromSettings
                                    && question.displayedAnswer(hasNotesFolder: marginOutput.hasNotesFolder) == answer,
                                opensStep: answer.opensStep, hint: words.hint,
                                identifier: "marginDestination.answer.\(answer.rawValue)") { choose(answer) }
                        }
                    }
                }
                Section("More to try") {
                    MarginDestinationMoreToTry(
                        rows: question.moreToTry(quizAvailable: context.quizAvailable, meetingsAvailable: true),
                        hand: hand)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }
            }
            .navigationTitle(Self.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // First run has no button: In the app, or a swipe, is the one way out, and both say where the Margins
                // are kept (#5554 Design, Screen 2). Settings keeps Cancel.
                if context.fromSettings {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Cancel") { dismiss() }
                            .accessibilityIdentifier("marginDestination.cancel")
                    }
                }
            }
            // Back from a step to the list: the listener may pick again (#5610), so a tap on the list isn't swallowed.
            .onChange(of: path) { _, now in
                if now.contains(.notes) { detent = .large } // "Your note" on is `.large` (#6004)
                guard now.isEmpty, answered else { return }
                answered = false
                question.backToList()
            }
            .navigationDestination(for: Step.self) { step in
                switch step {
                case .notes:
                    GrowNotesFlow(model: model, marginOutput: marginOutput, fromSettings: context.fromSettings,
                                  hidesBack: opensOnNotes, done: { dismiss() })
                case .yourAI:
                    // The same screen as Settings › Your AI, so the answer sets the listener's AI up (#5610). A job's
                    // Play All closes this sheet too and plays once it has gone (#6361).
                    YourAISettingsScreen(model: model, playsAfterHostCloses: { hand(.playCollection($0)) })
                case .person(let send, let findSomething, let note):
                    MarginDestinationPersonStep(
                        sendThisMargin: send, findSomething: findSomething, note: note,
                        send: { if let margin = model.marginDestinationMargin { hand(.sendMargin(margin)) } }
                    )
                }
            }
        }
        // 0.62, not medium: both More to try tiles are in view when it opens, and the saved card still shows above it.
        .presentationDetents(dynamicTypeSize.isAccessibilitySize || opensOnNotes ? [.large] : [.fraction(0.62), .large], selection: $detent)
        .presentationDragIndicator(.visible)
        .onAppear { if dynamicTypeSize.isAccessibilitySize { detent = .large } }
        // A rules reply pasted on Your AI here opens Rules on the tab under this sheet; close it, so the listener lands
        // there instead of on a paste row that says nothing (#4050 audit).
        .onReceive(CollectionLinkRouter.shared.$pending.dropFirst()) { target in
            if target == .rules { dismiss() }
        }
        .accessibilityIdentifier("marginDestination.sheet")
    }

    private func choose(_ answer: MarginDestination) {
        // One answer per sheet: a double tap opens one setup (Design section 5, burst). The question refuses a
        // second answer too; this keeps Keep it here, whose setup is `.none`, from closing twice.
        guard !answered else { return }
        let setup = question.answer(answer, context: context)
        guard setup != .none || answer == .keepHere else { return }
        answered = true
        switch setup {
        case .none:
            hand(.keepHere)
        case .notesStep:
            path.append(.notes)
        case .personStep(let send, let findSomething, let note):
            path.append(.person(sendThisMargin: send, findSomething: findSomething, note: note))
        case .yourAIStep:
            path.append(.yourAI)
        case .clubStep:
            hand(.club)
        }
    }

    private func hand(_ action: MarginDestinationAction) {
        open(action)
        dismiss()
    }

    private struct Words {
        let symbol: String
        let title: String
        let detail: String
        var hint: String? = nil
    }

    private static func words(for answer: MarginDestination) -> Words? {
        switch answer {
        // A noun like My notes and An AI, and the same name as the Settings value (#5554 Design, Default 2).
        case .keepHere: Words(symbol: "tray.full", title: MarginDestinationQuestion.inTheAppValue,
                              detail: "They stay in your Margins tab.", hint: "Closes this and keeps your Margins in the app.")
        case .notes: Words(symbol: "note.text", title: "My notes", detail: "Send them to the app you keep notes in.")
        case .person: Words(symbol: "person.2", title: "A person", detail: "Send it to someone who'll answer.")
        case .ai: Words(symbol: "text.bubble", title: "An AI", detail: "Hand it to your own assistant.")
        case .club: Words(symbol: "person.3", title: ClubWords.destinationTitle, detail: ClubWords.followRowFootnote)
        }
    }

    private func row(symbol: String, title: String, detail: String, isCurrent: Bool, opensStep: Bool, hint: String?,
                     identifier: String, action: @escaping () -> Void) -> some View {
        MarginDestinationRow(symbol: symbol, title: title, detail: detail, isCurrent: isCurrent, opensStep: opensStep,
                             hint: hint, identifier: identifier, action: action)
    }
}

/// One row: one button whose label is the title, then the detail.
struct MarginDestinationRow: View {
    let symbol: String
    let title: String
    let detail: String
    var isCurrent = false
    /// A chevron only on an answer that opens a step; In the app finishes in one tap (#5554).
    var opensStep = true
    var hint: String? = nil
    let identifier: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Image(systemName: symbol)
                    .foregroundStyle(AppColors.accent)
                    .frame(minWidth: 28)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(.primary)
                    Text(detail).font(.footnote).foregroundStyle(AppColors.secondaryText)
                }
                Spacer(minLength: 8)
                if isCurrent {
                    Image(systemName: "checkmark").foregroundStyle(AppColors.accent).accessibilityHidden(true)
                }
                if opensStep {
                    Image(systemName: "chevron.forward")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(AppColors.secondaryText)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title), \(detail)")
        .accessibilityValue(isCurrent ? "Current choice" : "")
        .accessibilityHint(hint ?? "")
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier(identifier)
    }
}

// MARK: - My notes (Design 2b)

/// "Where are your notes?": a folder (an Obsidian vault or any folder), Readwise or Zotero (#4342). Readwise and Zotero
/// also have their own pages in Settings; from here each shows only its connect step.
struct MarginDestinationNotesStep: View {
    let model: Gate1AppModel
    @ObservedObject var marginOutput: MarginOutputCoordinator
    let fromSettings: Bool
    let done: () -> Void

    @State private var choosingFolder = false
    @State private var folderPick = MarginDestinationFolderPick()
    @State private var failure: String?

    static let folderDetail = "Each Margin becomes a Markdown note, in an Obsidian vault or any folder."

    var body: some View {
        List {
            Section {
                MarginDestinationRow(symbol: "folder", title: "A folder", detail: Self.folderDetail,
                                     identifier: "marginDestination.notes.folder") {
                    failure = nil
                    choosingFolder = true
                }
                if let pickedLine = folderPick.pickedLine(fromSettings: fromSettings) {
                    Text(pickedLine)
                        .accessibilityIdentifier("marginDestination.notes.folderPicked")
                    Button("Done") {
                        folderPick.confirm(marginOutput, fromSettings: fromSettings)
                        done()
                    }
                    .accessibilityIdentifier("marginDestination.notes.done")
                }
                if let failure { FailureMessageLabel(failure).font(.footnote) }
            }
            Section {
                NavigationLink {
                    ReadwiseConnectStep(sync: model.readwiseHighlightSync, done: done)
                } label: {
                    linkLabel(symbol: "book.closed", title: "Readwise", detail: "Send Margins to your Readwise Reader account.")
                }
                .accessibilityIdentifier("marginDestination.notes.readwise")
                // #4342: Zotero's page in destination mode: connect, or its "Margins go out" section, then Done.
                NavigationLink {
                    ZoteroSettingsScreen(destinationDone: done)
                } label: {
                    linkLabel(symbol: "text.book.closed", title: "Zotero", detail: "Each Margin becomes a note on its paper.")
                }
                .accessibilityIdentifier("marginDestination.notes.zotero")
            }
        }
        .navigationTitle("Where are your notes?")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
            switch result {
            case .success(let url):
                if !folderPick.pick(url, in: marginOutput) {
                    failure = marginOutput.notice?.message ?? "Couldn't use that folder."
                }
            case .failure(let error):
                marginOutput.reportFolderPickFailure(error)
                failure = marginOutput.notice?.message
            }
        }
    }
}

extension MarginDestinationNotesStep {
    /// Readwise's and Zotero's rows, lined up with the folder row's glyph (`MarginDestinationRow`); the link adds the
    /// chevron.
    func linkLabel(symbol: String, title: String, detail: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: symbol)
                .foregroundStyle(AppColors.accent)
                .frame(minWidth: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.footnote).foregroundStyle(AppColors.secondaryText)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// The notes step's folder: what a pick and Done do (#5550), apart from the view so a test drives the same calls.
///
/// A pick adds the folder the way Settings' Notes Folder does, paused, so it writes nothing. On first run the listener
/// chose "My notes, a folder" to have their Margins written there, so Done starts delivery (Default taken on #4672,
/// moved from the pick to Done by #5550: the Test Desk saw the note land before Done). From Settings it stays paused as
/// Notes Folder does: "All Margins" would write a whole Library at one tap. Leaving the sheet without Done leaves the
/// folder paused in Settings › Notes Folder, where Start Delivery starts it.
///
/// A folder that already is a notes destination adds nothing (#5641): the pick names that destination, and Done leaves it
/// as it was, delivering or paused, since the listener set it up before (Default taken on #5641).
@MainActor
struct MarginDestinationFolderPick {
    /// The destination the latest pick added, paused until Done. Nil when the pick found an existing destination.
    private(set) var destinationID: String?
    private(set) var folderName: String?
    /// The folder already was a destination's: true when it delivers now, false when it is paused. Nil for a new pick.
    private(set) var existingDelivers: Bool?

    /// Adds the picked folder, replacing an earlier pick in this sheet that hasn't started. False when it couldn't be added.
    mutating func pick(_ url: URL, in marginOutput: MarginOutputCoordinator) -> Bool {
        guard let outcome = marginOutput.pickFolder(url, replacingUnstarted: destinationID) else {
            // An earlier pick may have been replaced already: offer no Done for a folder that isn't set up.
            destinationID = nil
            folderName = nil
            existingDelivers = nil
            return false
        }
        switch outcome {
        case .added(let destination):
            destinationID = destination.id
            folderName = url.lastPathComponent
            existingDelivers = nil
        case .existing(let use):
            destinationID = nil
            switch use {
            case .old(let destination):
                folderName = destination.name
                existingDelivers = destination.isEnabled
            case .grown(let destination):
                folderName = destination.name
                existingDelivers = destination.isEnabled
            }
        }
        return true
    }

    /// The line under the pick.
    func pickedLine(fromSettings: Bool) -> String? {
        guard let folderName else { return nil }
        switch existingDelivers {
        case true?: return "Margins already go to \(folderName)."
        case false?: return "\(folderName) is already in Notes Folder, paused. Start delivery there to have Margins written."
        case nil:
            return fromSettings
                ? "\(folderName) is added. Send a test note from Notes Folder, then start delivery."
                : "Margins will go to \(folderName)."
        }
    }

    /// Done: on first run, the listener confirming the folder this sheet added, so delivery starts now.
    func confirm(_ marginOutput: MarginOutputCoordinator, fromSettings: Bool) {
        guard !fromSettings, let destinationID else { return }
        marginOutput.setEnabled(destinationID, true)
    }
}

/// Readwise's token field and Connect only, never Read Later's article list. A connect turns on "Send Margins to
/// Readwise".
struct ReadwiseConnectStep: View {
    @ObservedObject var sync: ReadwiseHighlightSync
    let done: () -> Void
    @StateObject private var connection = ReadLaterModel()
    @State private var tappedConnect = false

    private var connectedNow: Bool {
        tappedConnect && connection.connected && !connection.isLoading && !connection.statusIsFailure
    }

    var body: some View {
        Form {
            Section {
                // An empty field with a token already stored is not a connect: `connect()` only asks for a token.
                ReadLaterTokenRows(connection: connection) {
                    tappedConnect = !connection.token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                }
                if connectedNow {
                    Text("Connected. Your Margins will go to Readwise.")
                        .accessibilityIdentifier("marginDestination.readwise.connected")
                    Button("Done", action: done)
                } else if connection.statusIsFailure {
                    FailureMessageLabel(connection.status).font(.footnote)
                }
                if !SpeechRecognitionAccess.isAuthorized {
                    // Readwise takes a Margin only once it has words; a notes folder writes spoken ones without them.
                    Text("Spoken Margins reach Readwise as text. Turn on Speech Recognition in Settings to send them too.")
                        .font(.footnote).foregroundStyle(AppColors.secondaryText)
                }
            }
        }
        .navigationTitle("Readwise")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if connection.service != .reader {
                connection.service = .reader
                connection.selectService()
            }
        }
        .onChange(of: connectedNow) { _, now in
            guard now, !sync.enabled else { return }
            sync.enabled = true
            sync.enabledChanged()
        }
    }
}

// MARK: - A person (Design 2b)

struct MarginDestinationPersonStep: View {
    let sendThisMargin: Bool
    let findSomething: Bool
    let note: PersonNote?
    let send: () -> Void

    var body: some View {
        List {
            Section {
                if sendThisMargin {
                    MarginDestinationRow(symbol: "square.and.arrow.up", title: "Send this Margin",
                                         detail: "Choose who gets it next.",
                                         identifier: "marginDestination.person.send", action: send)
                }
                // "Find something for a friend" arrives with the quiz (#4709 PR 1); `findSomething` is false until then.
            } footer: {
                if let note { Text(Self.words(for: note)) }
            }
        }
        .navigationTitle("Send it to someone")
        .navigationBarTitleDisplayMode(.inline)
    }

    static func words(for note: PersonNote) -> String {
        switch note {
        case .welcomeStaysHere:
            "Margins on the welcome piece stay with you. Add a Margin to any show or article, then tap Share to send it."
        case .shareFromMarginsTab:
            "To share a Margin later, tap it on the Margins tab, then Share this Margin."
        }
    }
}
