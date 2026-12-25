import SessionKit
import SessionKitPersistence
import SwiftUI

/// Live session (#1989, #2481, prototype): Margins on a clock while a meeting, an audiobook in another app or
/// a paper book goes on outside Spoken Margins. Nothing is recorded. Afterwards a meeting lines up with its
/// transcript (and recording, if the listener has it); anything else is saved as session notes.
///
/// The running state is the playback screen's layout (#3491): a Margins pane and a Session pane, and a dock with
/// the pane switch, the clock with End, and Add a Margin with the pencil. Add a Margin opens the normal recording
/// screen and the pencil the normal writing sheet; neither is a control that changes shape on this screen.
///
/// It does not watch `Gate1AppModel` (#4091). Watching it reran this whole screen on every model publish while an item
/// was loaded in the mini player, the same whole-screen redraw that once closed this screen's menus and sheets (#2831).
/// That is the likely cause, read from the code and not yet reproduced on a device, of a listener on an ended session
/// seeing the screen flash and being unable to tap Discard Session. It reads what it shows from the model through a
/// `ScreenInputsFeed`, and presenters show it with `.equatable()`, so a presenter that redraws on every publish (the
/// Library, the root) stops here too.
struct LiveSessionView: View, Equatable {
    let model: Gate1AppModel
    private let sessionId: String?
    /// Opened by a Live Activity link (the root's cover with no session id): it closes when it finds no running session
    /// rather than offer a new one (#5465).
    private let openedByLink: Bool
    /// Opened by the meetings door on "Where should this go?" (#4678): setup offers Try It for 30 Seconds.
    private let offersPractice: Bool
    /// Opened by a book's Start Session (the book page or its Library row, #1989): the Pick up sheet for that book opens.
    private let pickUpBookId: String?
    /// Opened from a calendar meeting (#6059: the Library card, or a reminder): starts that meeting's session once the
    /// store has loaded, unless one already runs, which then shows as it would.
    private let meeting: CalendarMeeting?
    /// The presentation's dismiss, held rather than read from the environment: SwiftUI hands the screen a new one when its
    /// presenter redraws, which ran this whole body on each model publish (#5918). `keepsDismiss` below keeps it current.
    @State private var dismiss = PresentationDismiss()
    @StateObject private var controller: LiveSessionController
    @StateObject private var feed: ScreenInputsFeed<ModelInputs>
    @ObservedObject private var links = LiveSessionLinkRouter.shared
    @ObservedObject private var capture = LiveSessionSpokenCapture.shared
    /// The clipboard facts that decide whether Paste shows (#6389).
    @ObservedObject private var pasteboard = LiveSessionPasteboardWatch.shared
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var shelf = OutsideBookShelf.shared

    /// `sessionId` opens that session (from the Library's Live row); nil opens the running one, or the setup card.
    init(
        model: Gate1AppModel, sessionId: String? = nil, openedByLink: Bool = false, offersPractice: Bool = false,
        pickUpBookId: String? = nil, meeting: CalendarMeeting? = nil
    ) {
        self.model = model
        self.sessionId = sessionId
        self.openedByLink = openedByLink
        self.offersPractice = offersPractice
        self.pickUpBookId = pickUpBookId
        self.meeting = meeting
        _controller = StateObject(wrappedValue: LiveSessionController(sessionId: sessionId))
        _feed = StateObject(wrappedValue: ScreenInputsFeed(model: model, read: ModelInputs.init))
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        #if DEBUG
        ScreenRedrawProbe.recordEqualityCheck("liveSession")
        #endif
        return lhs.model === rhs.model && lhs.sessionId == rhs.sessionId && lhs.openedByLink == rhs.openedByLink
            && lhs.offersPractice == rhs.offersPractice && lhs.pickUpBookId == rhs.pickUpBookId
            && lhs.meeting == rhs.meeting
    }

    /// Everything this screen's body shows from the model. Buttons still read the model when they run.
    struct ModelInputs: Equatable {
        var showsMiniPlayer: Bool
        var recordingNavigationIsLocked: Bool

        @MainActor init(_ model: Gate1AppModel) {
            showsMiniPlayer = model.shouldShowMiniPlayer
            recordingNavigationIsLocked = model.recordingNavigationIsLocked
        }
    }

    /// The full-screen screens this screen opens. One cover, so two can never stack.
    private enum Cover: String, Identifiable {
        case liveRecording, liveWriting, camera
        var id: String { rawValue }
    }

    private struct MarginTarget: Identifiable { let id: String }
    /// The start screen's sheets (#1989): a new book, picking a book up, or today's setup for a meeting or something else.
    /// Not private, with `startSheetView`: an app test draws a tile's sheet on a screen whose own kind is another (#6974).
    enum StartSheet: Identifiable, Equatable {
        case book(LiveSessionStartSheet.Mode)
        case other(ElsewhereKind)
        var id: String {
            switch self {
            case let .book(.new(kind)): "new-\(kind.rawValue)"
            case let .book(.pickUp(entry)): "pickUp-\(entry.itemId)"
            case let .other(kind): "other-\(kind.rawValue)"
            }
        }
    }
    /// Move to an Item for these Margins, or every Margin that can move when `marginIds` is nil (#4233).
    private struct MoveRequest: Identifiable {
        let id = UUID()
        let marginIds: Set<String>?
    }

    // Setup
    /// The kind picked on `setupScreen`. A start screen tile's sheet carries its own kind instead.
    @State private var kind: ElsewhereKind = .meeting
    @State private var title = ""
    @State private var startPosition = ""
    @State private var startWhere = ""
    /// "Joined late? Set the meeting clock" was tapped: the meeting clock field shows (#4678).
    @State private var showsMeetingClock = false
    @FocusState private var meetingClockFocused: Bool
    /// The session on screen is the door's 30-second practice (#4678 Design, section 3). In memory only: a practice left
    /// by a kill opens later as a normal session titled "Practice".
    @State private var isPractice = false
    /// Spoken Margins this practice finished recording. A finished one is filed in the background and reaches the session a
    /// moment later, so the practice waits for it before it ends, or Practice done would say "No Margin this time".
    @State private var practiceSpokenFinished = 0
    // Running
    @State private var pane: LiveSessionPane = .margins
    @State private var cover: Cover?
    /// When the pencil was tapped: the Margin is placed at that moment, not at the moment Save is tapped.
    @State private var writingStartedAt = Date()
    @State private var openMargin: MarginTarget?
    @State private var moveRequest: MoveRequest?
    /// Set by a Live Activity tap once the screen has presented; the change handler opens the writing sheet.
    @State private var wantsWrite = false
    /// Set by a Live Activity Photo tap once the screen has presented; the change handler opens the camera (#2708).
    @State private var wantsPhoto = false
    // Photo Margins (#2708)
    /// Photo was tapped and the camera, or the fitting of its picture, is not done yet: a second tap does nothing.
    @State private var isTakingPhoto = false
    /// The moment Photo was tapped. The Margin's place is fixed here, not when the picture is confirmed.
    @State private var photoTappedAt = Date()
    /// A photo waiting for the written Margin it belongs to (Write instead, or a microphone that couldn't start).
    @State private var writingPhoto: LiveSessionPhotoStore.Staged?
    /// Save was refused (the session was saved or discarded while the listener wrote): the sheet keeps its draft and says why (#3847).
    @State private var writingRefused = false
    /// A line above the photo on the writing sheet.
    @State private var writingNotice: String?
    @State private var showsCameraOff = false
    /// The writing sheet for a photo waits for an alert that is up to be answered.
    @State private var wantsWriteAfterAlert = false
    /// Set once the recording screen has gone; the change handler opens the writing sheet (or waits for an alert).
    @State private var wantsWritePhoto = false
    // Outside books (#1989)
    @State private var startSheet: StartSheet?
    /// A book's Start Session while another session runs: "The Tide Clock is still running."
    @State private var pickUpOverRunning: OutsideBookIndex.Entry?
    /// End It and Start: the book to pick up once the running session has ended.
    @State private var pendingPickUp: OutsideBookIndex.Entry?
    @State private var askedPickUp = false
    @State private var startedMeeting = false
    @State private var asksFileNewBook = false
    @State private var fileNewBookTitle = ""
    // Ending
    @State private var showsEndCard = false
    @State private var showsLineUp = false
    @State private var confirmsDiscard = false
    @State private var isRegisteredRunning = false
    /// Saving or discarding closes the screen without the setup card, and a saved session's item opens once it has
    /// gone (#4168).
    @StateObject private var finish = LiveSessionFinish()

    private var isRunningScreen: Bool { controller.session != nil || !finish.showsSetup }

    private var linkLanding: LiveSessionLinkLanding {
        // A meeting's screen (#6059) waits like a link's until the store has loaded, so the start screen never flashes
        // before the meeting's session starts.
        if meeting != nil, !controller.didLoad, controller.session == nil { return .waiting }
        return LiveSessionLinkLanding.landing(openedByLink: openedByLink, didLoad: controller.didLoad, hasSession: controller.session != nil)
    }

    /// The screen and its own sheets, split from `body` so the compiler type-checks each chain in reasonable time.
    private var screenCore: some View {
        NavigationStack {
            Group {
                if let session = controller.session {
                    LiveSessionStage(pane: paneContent(session), pill: pill, dock: stageDock(session))
                } else if finish.showsSetup && linkLanding == .show {
                    if offersPractice { setupScreen } else { startScreen }
                } else {
                    Color.clear
                }
            }
            .background(isRunningScreen ? AppColors.listeningBackground : AppColors.bone)
            // This screen is a full-screen cover over the root, so the root's pill padding doesn't apply here; the
            // screen's own pill sits in the stage above the dock.
            .miniPlayerKeepOut()
            .navigationTitle("Live session")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(isRunningScreen ? AppColors.listeningBackground : AppColors.bone, for: .navigationBar)
            // As on the player (#4607): the dark scheme reaches the status bar only while the bar's background is shown.
            .toolbarBackground(isRunningScreen ? .visible : .automatic, for: .navigationBar)
            .toolbarColorScheme(isRunningScreen ? .dark : nil, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(action: leave) {
                        Image(systemName: "chevron.left").font(.body.weight(.semibold)).minimumTapTarget()
                    }
                    // Lime on the dark plate, evergreen on the bone setup screen (#3733). Set on the button, not the stack, so a sheet it presents stays evergreen.
                    .tint(isRunningScreen ? AppColors.listeningAccent : AppColors.evergreen)
                    .accessibilityLabel("Back")
                    .accessibilityHint(isPractice && controller.session != nil
                                       ? "Ends the practice. It isn't saved."
                                       : "Leaves this screen. The session keeps running.")
                    .accessibilityIdentifier("liveSession.back.button")
                }
                .onDarkPlate(isRunningScreen)
                // Return is a new line in a field, so Done closes the keyboard whichever field has it: the setup and
                // session fields are not tied to one focus state, so it resigns the first responder directly (#3547).
                ToolbarItemGroup(placement: .keyboard) {
                    Button("Done") { dismissKeyboard() }
                        .accessibilityIdentifier("liveSession.keyboard.done")
                    Spacer()
                }
            }
        }
        .environment(\.miniPlayerClearance, 0)
        .screenshotChecksSheet(on: .liveSession, isFree: screenshotChecksMayShow)
        // A copy made in another app posts no notification here: look again when the app comes forward (#6389).
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { pasteboard.refresh() }
        }
        .onChange(of: controller.session?.id) { _, id in
            if let id { pasteboard.noteBaseline(forSession: id) }
        }
        .onAppear {
            pasteboard.refresh()
            if let id = controller.session?.id { pasteboard.noteBaseline(forSession: id) }
            // In front of the root's sheets: the screenshot check is asked from here while this screen is up (#5838).
            ScreenshotChecksController.shared.host = .liveSession
            ScreenshotChecksController.shared.openSession = controller
            finish.screenAppeared()
            if openedByLink || meeting != nil { links.linkScreenAppeared() }
            // Coming back from under a cover (the writing screen, the camera) must not re-read the store: with no
            // requested id that reads only the running session, which an ended one is not (#3847).
            if controller.didLoad {
                controller.resumeWatching()
                applyLink()
            } else {
                controller.load()
            }
        }
        .onDisappear {
            unregisterRunningScreen()
            // The disk observer is how a Watch End reaches this screen, so it stays while this screen is only under
            // one of its own covers. Every path that dismisses the whole screen runs with `cover == nil`.
            if cover == nil {
                controller.stopPolling()
                ScreenshotChecksController.shared.host = .root // the screen itself is gone, not under its own cover
                if ScreenshotChecksController.shared.openSession === controller {
                    ScreenshotChecksController.shared.openSession = nil
                }
            }
            finish.screenGone(announce: announceSaved)
        }
        .onChange(of: links.pendingAction) { _, _ in applyLink() }
        .onChange(of: controller.didLoad) { _, _ in
            applyLink()
            closeIfTheLinkFoundNoSession()
            askPickUpIfAsked()
            startMeetingIfAsked()
        }
        .onChange(of: controller.session?.id) { _, _ in
            showsEndCard = false
            // A session started on this screen after a practice ended opens on Margins, as any new session does (#4678).
            if controller.isRunning { pane = .margins }
            closeIfTheLinkFoundNoSession()
        }
        // Any cover opening or closing clears a refusal, so the next writing screen starts clean.
        .onChange(of: cover) { _, _ in writingRefused = false }
        // An ended session shows what to do with it, which is on the Session pane.
        .onChange(of: controller.hasEnded, initial: true) { _, ended in if ended { pane = .session } }
        // The mini player's mic starts the item's recording on the root, which sits under this screen. This screen
        // closes so that recording shows (the mini player acts on the root and can't be told otherwise).
        .onChange(of: feed.inputs.recordingNavigationIsLocked) { _, locked in
            if locked && cover == nil { leave() }
        }
        .onChange(of: wantsWrite) { _, wanted in
            guard wanted else { return }
            wantsWrite = false
            beginWriting()
        }
        .onChange(of: wantsPhoto) { _, wanted in
            guard wanted else { return }
            wantsPhoto = false
            beginPhoto()
        }
        .onChange(of: wantsWritePhoto) { _, wanted in
            guard wanted else { return }
            wantsWritePhoto = false
            if controller.errorMessage != nil {
                wantsWriteAfterAlert = true
            } else {
                beginWriting(startedAt: writingStartedAt)
            }
        }
        // An alert over the screen can't be closed by a link: once it is answered, a recording still going gets its screen.
        .onChange(of: controller.errorMessage) { _, message in
            if message == nil && controller.isRecordingSpoken && cover == nil { showRecordingAfterPresenting() }
            if message == nil && wantsWriteAfterAlert {
                wantsWriteAfterAlert = false
                // The alert is still going away: a cover set now would be dropped and leave the photo waiting with no
                // sheet. `present` waits for the alert to be gone and gives the photo up if the sheet can't open.
                present(.liveWriting)
            }
        }
        // The microphone couldn't start while a photo waited: the picture is kept and the Margin is written instead.
        .onChange(of: capture.returnedPhoto) { _, returned in
            guard let returned else { return }
            capture.returnedPhoto = nil
            writingPhoto = returned.staged
            writingNotice = LiveSessionPhotoMargin.writeInsteadLine
            writingStartedAt = returned.startedAt
            writeAfterAlert()
        }
        .onChange(of: controller.isRecordingSpoken) { _, recording in
            if !recording && cover == .liveRecording { cover = nil }
            if !recording && isPractice { practiceSpokenFinished += 1 }
        }
        .task(id: practiceWatchId) { await watchPractice() }
        .trackedFullScreenCover(item: $cover) { cover in
            switch cover {
            case .liveRecording: recordingScreen
            case .liveWriting: writingScreen
            case .camera: cameraScreen
            }
        }
        // The camera is off for Spoken Margins: say so, and offer the two ways on (never a dead tap).
        .confirmationDialog(LiveSessionPhotoMargin.cameraOffLine, isPresented: $showsCameraOff, titleVisibility: .visible) {
            Button(LiveSessionPhotoMargin.openSettingsTitle) { LiveSessionCamera.openSettings() }
            Button(LiveSessionPhotoMargin.withoutPhotoTitle) { beginRecording() }
            Button("Cancel", role: .cancel) {}
        }
        .trackedSheet(isPresented: $showsLineUp) {
            if let session = controller.session {
                LiveSessionLineUpView(session: session) { saved in
                    showsLineUp = false
                    finish.saved(saved, dismiss: { dismiss() }, announce: announceSaved)
                }
                .environmentObject(model)
            }
        }
        // Ending asks "when did it end?" in a sheet on this stable root, which nothing redraws: the sheet once closed
        // by itself before the listener could answer (#2831). Only its own End and Cancel close it.
        .trackedSheet(isPresented: $showsEndCard) { endSheet }
    }

    var body: some View {
        #if DEBUG
        let _ = ScreenRedrawProbe.record("liveSession")
        let _ = ScreenRedrawProbe.printsChanges.contains("liveSession") ? Self._printChanges() : ()
        #endif
        screenCore
        .keepsDismiss(dismiss)
        // Outside books (#1989): the Pick up list, a book's start sheet, and a book picked up while another session runs.
        .onChange(of: shelf.index) { _, _ in askPickUpIfAsked() }
        .task { model.loadOutsideBookShelf() }

        .trackedSheet(item: $startSheet) { sheet in startSheetView(sheet) }
        .confirmationDialog(
            stillRunningTitle,
            isPresented: asksPickUpOverRunning,
            titleVisibility: .visible,
            presenting: pickUpOverRunning
        ) { entry in
            Button("End It and Start") {
                pendingPickUp = entry
                showsEndCard = true
            }
            Button("Go to It") {}
        }
        .trackedSheet(item: $openMargin) { target in marginScreen(target) }
        .trackedSheet(item: $moveRequest) { request in
            if let session = controller.session {
                LiveMarginMoveSheetHost(make: { makeMoveSheet(session, marginIds: request.marginIds) }, isRoot: true, moved: marginsMoved)
                    .environmentObject(model)
            }
        }
        .alert("Live session", isPresented: Binding(get: { controller.errorMessage != nil }, set: { if !$0 { controller.errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(controller.errorMessage ?? "")
        }
        .confirmationDialog("Discard this session and its Margins?", isPresented: $confirmsDiscard, titleVisibility: .visible) {
            Button("Discard Session", role: .destructive) {
                controller.discard()
                finish.discarded()
                dismiss()
            }
        }
        // This screen is a full-screen cover, so the root's banner is behind it: a move's "Moved 3 Margins" and its Undo
        // show here (#4233 Design 2.7).
        .modifier(SheetFeedbackPresentation())
        // Outermost, so the mini player and every sheet and cover this screen opens have the model to watch themselves.
        .environmentObject(model)
        #if DEBUG
        // What redraws this screen, by source, for `LiveSessionRedrawTests` (#4379).
        .recordsPublishes(screen: "liveSession", of: [
            "controller": controller.objectWillChange, "feed": feed.objectWillChange, "finish": finish.objectWillChange,
            "links": links.objectWillChange, "capture": capture.objectWillChange,
        ])
        #endif
    }

    /// Back to where the listener came from. The session keeps running; a spoken Margin still recording is saved, not
    /// dropped (#3489).
    private func leave() {
        dismissKeyboard() // a field the listener was still typing in is kept first
        // Back from a practice discards it: it was never kept (#4678 Design, section 3).
        if isPractice && controller.session != nil { return closePractice() }
        controller.stopSpokenMargin()
        dismiss()
    }

    /// The screen has gone: let go of the saved session and say it was saved, on the tab the listener came from, with
    /// Open for the item it became (#5465). Nothing replaces the root's screen while its sheets and covers close.
    private func announceSaved(_ saved: Gate1AppModel.SavedLiveSession) {
        controller.close()
        model.announceSavedLiveSession(saved)
    }

    /// A tap on the Live Activity's Write a Margin, Speak a Margin or Photo (#2833, #2708): the writing sheet opens, the
    /// spoken Margin is already recording, or the camera opens. Needs a running session; otherwise the screen just opens.
    private func applyLink() {
        guard controller.didLoad else { return }
        // Only a screen showing the running session takes a link; one open on an ended session leaves it waiting.
        guard controller.isRunning else { return unregisterRunningScreen() }
        if !isRegisteredRunning {
            isRegisteredRunning = true
            links.runningScreenAppeared()
        }
        // A spoken Margin outlives this screen (#3489): one still recording when the screen comes back shows its
        // recording screen again, so Finish and Cancel are in reach.
        if controller.isRecordingSpoken && cover == nil { showRecordingAfterPresenting() }
        guard let action = links.takeAction() else { return }
        switch action {
        case .open: break
        case .write:
            Task {
                try? await Task.sleep(for: .milliseconds(400)) // after the screen has finished presenting
                wantsWrite = true
            }
        case .speak:
            startRecordingIfIdle()
            showRecordingAfterPresenting()
        case .photo:
            // The camera can't open while this screen is still presenting. Photo's own guard ignores the link when a
            // Margin is recording, the camera is already open, or this session doesn't take Photo Margins (#2708).
            Task {
                try? await Task.sleep(for: .milliseconds(400))
                wantsPhoto = true
            }
        }
    }

    private func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private func unregisterRunningScreen() {
        guard isRegisteredRunning else { return }
        isRegisteredRunning = false
        links.runningScreenDisappeared()
    }

    // MARK: Start (#1989)

    private var stillRunningTitle: String {
        let title = controller.session?.title ?? ""
        return "\(title.isEmpty ? "A session" : title) is still running."
    }

    private var asksPickUpOverRunning: Binding<Bool> {
        Binding(get: { pickUpOverRunning != nil }, set: { if !$0 { pickUpOverRunning = nil } })
    }

    /// The meeting this screen was opened for (#6059), started once the store has loaded and nothing runs.
    private func startMeetingIfAsked() {
        guard let meeting, !startedMeeting, controller.didLoad else { return }
        startedMeeting = true
        guard links.claimMeeting(meeting) else { return }
        isPractice = false
        controller.start(meeting: meeting)
    }

    private var startScreen: some View {
        LiveSessionCalendarStartScreen(
            pickUp: shelf.pickUp,
            onMeeting: { chosen in
                isPractice = false
                controller.start(meeting: chosen)
            },
            onPickUp: { startSheet = .book(.pickUp($0)) },
            onNew: { chosen in
                if OutsideBook.isBookKind(chosen) {
                    startSheet = .book(.new(chosen))
                } else {
                    startSheet = .other(chosen)
                }
            }
        )
    }

    @ViewBuilder
    func startSheetView(_ sheet: StartSheet) -> some View {
        switch sheet {
        case let .book(mode):
            LiveSessionStartSheet(mode: mode) { bookTitle, author, read in
                startSheet = nil
                startBook(mode: mode, title: bookTitle, author: author, read: read)
            } onClose: {
                startSheet = nil
            }
        case let .other(chosen):
            // Today's setup for a meeting or something else, minus the paragraph and the picker: the tile chose the kind.
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        Text(chosen == .meeting ? "New meeting" : "New session")
                            .font(.system(.title2, design: .serif).weight(.bold))
                            .accessibilityAddTraits(.isHeader)
                        setupCard(for: chosen, fromTile: true)
                        Text("Only your Margins are kept. Nothing else is recorded.")
                            .font(.footnote)
                            .foregroundStyle(AppColors.secondaryText)
                    }
                    .padding(20)
                }
                .scrollDismissesKeyboard(.interactively)
                .background(AppColors.bone)
                .miniPlayerKeepOut() // a sheet, which the pill never covers; the scan reads every stack root
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    startButton(for: chosen).padding(.horizontal, 20).padding(.vertical, 10).background(AppColors.bone)
                }
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { startSheet = nil } label: { Image(systemName: "xmark").font(.body.weight(.semibold)).minimumTapTarget() }
                            .tint(AppColors.evergreen)
                            .accessibilityLabel("Close")
                    }
                    // A sheet is its own navigation stack, so the screen's keyboard Done never reaches it: the setup
                    // form moved into this sheet with #1989 and lost the Done that #3547 gave it.
                    ToolbarItemGroup(placement: .keyboard) {
                        Button("Done") { dismissKeyboard() }
                            .accessibilityIdentifier("liveSession.keyboard.done")
                        Spacer()
                    }
                }
            }
            .presentationDetents([.large])
        }
    }

    /// Starts a session on a book: a book on Pick up, or a new one that End creates (so a discarded first session
    /// leaves no empty book behind).
    private func startBook(mode: LiveSessionStartSheet.Mode, title bookTitle: String, author: String?, read: LiveSessionWhere) {
        isPractice = false
        let bookKind: ElsewhereKind
        let bookItemId: String
        switch mode {
        case let .new(chosen):
            bookKind = chosen
            bookItemId = "item-book-\(UUID().uuidString.lowercased())"
        case let .pickUp(entry):
            bookKind = entry.kind
            bookItemId = entry.itemId
        }
        controller.start(
            kind: bookKind, title: bookTitle,
            startPositionMs: read.positionMs, startWhere: read.text, startPlace: read.place,
            bookItemId: bookItemId, bookAuthor: author
        )
    }

    /// The book page's or Library row's Start Session: the Pick up sheet, or, with another session running, the choice
    /// between ending it and going to it. Asked once the session and the books index are loaded.
    private func askPickUpIfAsked() {
        guard let pickUpBookId, !askedPickUp, controller.didLoad, let entry = shelf.entry(itemId: pickUpBookId) else { return }
        askedPickUp = true
        if let running = controller.session, running.endedAt == nil {
            if running.bookItemId != pickUpBookId { pickUpOverRunning = entry }
        } else if controller.session == nil {
            startSheet = .book(.pickUp(entry))
        }
    }

    // MARK: Setup

    private var setupScreen: some View {
        ScrollView {
            setupCard(for: kind, fromTile: false)
                .padding(20)
                .frame(maxWidth: 720)
                .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        // Start Session sits above the keyboard, so one tap reaches it with the keyboard up (#3547).
        .safeAreaInset(edge: .bottom, spacing: 0) {
            startButton(for: kind)
                .padding(.horizontal, 20)
                .padding(.vertical, 10)
                .frame(maxWidth: 720)
                .frame(maxWidth: .infinity)
                .background(AppColors.bone)
        }
    }

    /// `fromTile`: opened from a start screen tile (#1989), which already chose the kind, so the picture, its paragraph
    /// and the kind picker are left out.
    /// `shown` is the kind whose fields to draw. A tile's sheet passes the sheet item's kind: its content can run
    /// against a copy of this view taken before the tap, so state set by that tap still reads as `.meeting` (#6974).
    private func setupCard(for shown: ElsewhereKind, fromTile: Bool) -> some View {
        let fields = LiveSessionSetupFields.setup(for: shown)
        // On bone with no panel of its own: the picture is the only card, so there is no card in a card (#4678 Design).
        return VStack(alignment: .leading, spacing: 14) {
            if !fromTile {
                VStack(alignment: .leading, spacing: 10) {
                    LiveSessionSetupPicture()
                    Text("Only your Margins are kept. Nothing around you is recorded.")
                        .font(.footnote)
                        .foregroundStyle(AppColors.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                LiveSessionKindMenu(kind: $kind, identifier: "liveSession.setup.kind")
            }
            AppTextField(shown == .meeting ? "Meeting name" : "Title", text: $title)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("liveSession.setup.title")
            switch fields.clock {
            case .shown:
                VStack(alignment: .leading, spacing: 4) {
                    Text("Where are you now?").font(.headline) // a field label, not a section title
                    AppTextField("Time in the book, like 0:00", text: $startPosition)
                        .textFieldStyle(.roundedBorder)
                        .keyboardType(.numbersAndPunctuation)
                    Text("The time your audiobook app shows.")
                        .font(.caption).foregroundStyle(AppColors.secondaryText)
                }
            case .behindTap:
                meetingClock
            case .hidden:
                EmptyView()
            }
            if fields.place == .shown {
                LiveSessionPlaceField(
                    prompt: shown == .paper ? "Page, chapter or percent" : "Page, chapter or percent (optional)",
                    defaultUnit: LiveSessionPlace.defaultUnit(for: shown), text: $startWhere
                )
            }
        }
    }

    /// A meeting's clock behind "Joined late? Set the meeting clock" (#4678 Design, Default 11). Blank still means unknown
    /// (#3241). Once shown it stays, and it shows by itself when a clock was already typed.
    @ViewBuilder
    private var meetingClock: some View {
        if showsMeetingClock || !startPosition.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text("Meeting clock").font(.subheadline.weight(.semibold))
                AppTextField("Meeting clock, like 2:00", text: $startPosition)
                    .textFieldStyle(.roundedBorder)
                    .keyboardType(.numbersAndPunctuation)
                    .focused($meetingClockFocused)
                    .accessibilityIdentifier("liveSession.setup.meetingClock")
            }
        } else {
            Button {
                showsMeetingClock = true
                Task {
                    try? await Task.sleep(for: .milliseconds(100)) // after the field is in the hierarchy
                    meetingClockFocused = true
                }
            } label: {
                Label("Joined late? Set the meeting clock", systemImage: "clock")
                    .font(.callout.weight(.medium))
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .tint(AppColors.evergreen)
            .accessibilityIdentifier("liveSession.setup.joinedLate")
        }
    }

    /// Pinned under the setup card, above the keyboard (#3547). From the meetings door, Try It for 30 Seconds sits above
    /// Start Session (#4678).
    private func startButton(for shown: ElsewhereKind) -> some View {
        VStack(spacing: 8) {
            if offersPractice {
                Button(action: startPractice) {
                    Label("Try It for 30 Seconds", systemImage: "timer").frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.roundedRectangle(radius: 12))
                .tint(AppColors.evergreen)
                .background(AppColors.softGreen, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .accessibilityIdentifier("liveSession.tryPractice")
            }
            Button {
                // A meeting has no page field, so a page typed under another kind is not sent with it.
                let whereText = LiveSessionSetupFields.setup(for: shown).place == .shown ? startWhere : ""
                let read = LiveSessionWhere.interpret(clockText: startPosition, whereText: whereText, kind: shown)
                isPractice = false
                controller.start(
                    kind: shown, title: title,
                    startPositionMs: read.positionMs, // blank stays unknown, never a guessed 0:00 (#3241)
                    startWhere: read.text, startPlace: read.place
                )
                // Started from a tile's sheet (#1989): the sheet closes onto the running session.
                startSheet = nil
            } label: {
                Label("Start Session", systemImage: "record.circle").frame(maxWidth: .infinity, minHeight: 44)
            }
            .filledActionButton()
            .accessibilityIdentifier("liveSession.start")
        }
    }

    // MARK: Practice (#4678)

    /// Changes whenever a practice starts or ends, so its watch restarts with it.
    private var practiceWatchId: String {
        "\(isPractice)-\(controller.session?.id ?? "none")-\(controller.isRunning)"
    }

    private func startPractice() {
        dismissKeyboard()
        guard controller.session == nil else { return } // a double tap starts one practice
        isPractice = true
        practiceSpokenFinished = 0
        controller.start(kind: .meeting, title: LiveSessionPractice.title, startPositionMs: nil, startWhere: nil)
    }

    /// Ends the practice with no End Session sheet: "Remind me in 15 minutes" means nothing for one.
    private func endPractice() {
        guard isPractice, controller.isRunning else { return }
        _ = controller.end(when: .now, endPositionMs: nil, endWhere: nil)
    }

    /// Deletes the practice and shows setup again.
    private func discardPracticeForSetup() {
        controller.discard()
        isPractice = false
    }

    /// Deletes the practice and closes the screen. "Not saved" said so, so nothing asks to confirm.
    private func closePractice() {
        controller.discard()
        isPractice = false
        finish.discarded()
        dismiss()
    }

    private func practiceAgain() {
        controller.discard()
        isPractice = true
        practiceSpokenFinished = 0
        controller.start(kind: .meeting, title: LiveSessionPractice.title, startPositionMs: nil, startWhere: nil)
    }

    private var showsPracticeDone: Bool { isPractice && controller.hasEnded }

    /// The practice's ending, in place of the ended session's choices: the listener's own Margin on a transcript line,
    /// then on to a real session or done. While it shows, the dock is hidden, so nothing acts on a session about to go.
    private func practiceDoneCard(_ session: LiveSession) -> some View {
        let chip = LiveSessionLineUpPreview.chip(for: session.margins)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Practice done")
                    .font(.system(.title3, design: .serif).weight(.bold))
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                Text("Not saved").font(.subheadline).foregroundStyle(AppColors.watchSecondary)
            }
            if let chip {
                LiveSessionLineUpPicture(chip: chip, isPractice: true)
                Text("After a real meeting, add its transcript, and each Margin lands on what was said.")
                    .font(.footnote).foregroundStyle(AppColors.watchSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button(action: discardPracticeForSetup) {
                    Label("Start a Real Session", systemImage: "record.circle").frame(maxWidth: .infinity, minHeight: 44)
                }
                .filledActionButton()
                .accessibilityIdentifier("liveSession.practice.startReal")
            } else {
                Text("No Margin this time. Tap Add a Margin and say anything, and it lands on the clock.")
                    .font(.footnote).foregroundStyle(AppColors.watchSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button(action: practiceAgain) {
                    Label("Try Again", systemImage: "arrow.counterclockwise").frame(maxWidth: .infinity, minHeight: 44)
                }
                .filledActionButton()
                .accessibilityIdentifier("liveSession.practice.again")
            }
            Button(action: closePractice) {
                Text("Done").frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.bordered)
            .tint(.white)
            .accessibilityIdentifier("liveSession.practice.done")
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppColors.watchControl, in: RoundedRectangle(cornerRadius: 14))
    }

    // MARK: Running

    @ViewBuilder
    private func paneContent(_ session: LiveSession) -> some View {
        if showsPracticeDone {
            // The card alone: nothing else on the screen acts on a practice about to be deleted (#4678).
            ScrollView {
                practiceDoneCard(session)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 10)
                    .frame(maxWidth: 620)
                    .frame(maxWidth: .infinity)
            }
        } else {
            sessionPaneContent(session)
        }
    }

    @ViewBuilder
    private func sessionPaneContent(_ session: LiveSession) -> some View {
        switch pane {
        case .margins:
            LiveSessionMarginsPane(
                session: session, select: { openMargin = MarginTarget(id: $0.id) }, pauseOtherAudio: pauseSource,
                move: { moveRequest = MoveRequest(marginIds: $0) })
        case .session:
            LiveSessionSessionPane(
                session: session, isRunning: controller.isRunning,
                setKind: controller.setKind, setTitle: controller.setTitle, setDescription: controller.setDescription,
                setStartWhere: controller.setStartWhere, setStatedStart: { controller.setStatedStart($0) },
                setSourceClock: { controller.setSourceClock(positionMs: $0) },
                showError: { controller.errorMessage = $0 },
                header: { if controller.hasEnded { finishCard(session) } })
        }
    }

    /// The dock, or nothing once a practice is done: its card's two buttons are the only way on.
    @ViewBuilder
    private func stageDock(_ session: LiveSession) -> some View {
        if !showsPracticeDone { dock(session) }
    }

    private func dock(_ session: LiveSession) -> LiveSessionDock {
        // Each piece is typed on its own line: one big call expression made the compiler give up (CI, #4179).
        let photoAction: (() -> Void)? = LiveSessionPhotoMargin.offers(session.kind) ? { beginPhoto() } : nil
        let photoIsWaiting: Bool = writingPhoto != nil || capture.photo != nil
        // While a photo waits for its words, Add Margin and Write wait too: the photo belongs to the next one.
        let addIsDisabled: Bool = feed.inputs.recordingNavigationIsLocked || writingPhoto != nil || isTakingPhoto
        let photoIsDisabled: Bool = !LiveSessionPhotoMargin.isEnabled(
            isRunning: controller.isRunning, isRecording: controller.isRecordingSpoken,
            isCapturingPhoto: isTakingPhoto, hasPhotoWaiting: photoIsWaiting)
        return LiveSessionDock(
            pane: $pane, marginCount: session.margins.count, isRunning: controller.isRunning,
            resumeUntil: controller.resumeUntil,
            clock: { dockClock($0, session: session) },
            end: {
                dismissKeyboard()
                // A practice ends with no End Session sheet (#4678).
                if isPractice { endPractice() } else { showsEndCard = true }
            },
            resume: { controller.resume() },
            record: beginRecording, write: { beginWriting() },
            photo: photoAction,
            addIsDisabled: addIsDisabled,
            photoIsDisabled: photoIsDisabled,
            paste: dockPaste(in: session, addIsDisabled: addIsDisabled))
    }

    /// "Keep these screenshots?" (#5838) waits while a Margin is being made here. Out of `body`, which the compiler
    /// type-checks as one expression.
    private var screenshotChecksMayShow: Bool {
        cover == nil && !controller.isRecordingSpoken && !isTakingPhoto
    }

    // MARK: Pasted pictures (#6389)

    /// The dock's Paste key (#6389), or nil when it isn't offered. Kept out of `body`, whose one expression the compiler
    /// must type-check whole.
    private func dockPaste(in session: LiveSession?, addIsDisabled: Bool) -> (([NSItemProvider]) -> Void)? {
        guard !addIsDisabled, pasteOffered(at: .dock, in: session) else { return nil }
        return { pasteIntoNewMargin($0) }
    }

    /// The open recorder's or write sheet's Paste slot (#6389), or nil when it isn't offered.
    private var openMarginPaste: (([NSItemProvider]) -> Void)? {
        guard pasteOffered(at: .openMargin, in: controller.session) else { return nil }
        return { pasteIntoOpenMargin($0) }
    }

    /// The practice ends itself at 30 seconds, or as soon as a Margin still being spoken or written then is filed. Out
    /// of `body` so its one expression stays small enough to type-check (Xcode 27 timed out on it, branch-t3 3c1040c).
    private func watchPractice() async {
        guard isPractice else { return }
        var dueSince: Date?
        while !Task.isCancelled, isPractice, controller.isRunning {
            if LiveSessionPractice.shouldEnd(
                elapsedMs: controller.elapsedMs(at: Date()),
                isRecording: controller.isRecordingSpoken || cover == .liveWriting
            ) {
                // A spoken Margin just finished may still be on its way in: wait for it, at most 3 seconds (a
                // cancelled one never arrives).
                let due = dueSince ?? Date()
                dueSince = due
                let margins: [LiveSessionMargin] = controller.session?.margins ?? []
                let spokenIn: Int = margins.filter { $0.isSpoken }.count
                if spokenIn >= practiceSpokenFinished || Date().timeIntervalSince(due) >= 3 {
                    endPractice()
                    return
                }
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
    }

    /// Whether Paste shows at `place` now: SessionKit's rule over the clipboard's facts and this screen's state.
    private func pasteOffered(at place: LiveSessionPastedPicture.Place, in session: LiveSession?) -> Bool {
        guard let session else { return false }
        let hasPhoto: Bool = switch place {
        case .dock: writingPhoto != nil || capture.photo != nil
        case .openMargin: cover == .liveWriting ? writingPhoto != nil : capture.photo != nil
        }
        let facts = pasteboard.facts(
            session: session, isRunning: controller.isRunning, isRecording: controller.isRecordingSpoken,
            isCapturingPhoto: isTakingPhoto, hasPhotoWaiting: hasPhoto)
        return LiveSessionPastedPicture.offers(at: place, facts)
    }

    /// Paste from the dock: the same as a camera photo once the picture is in hand. The place is fixed at this tap, the
    /// picture is read and fitted off the main actor, and the recorder opens with it above (or the writing sheet, when
    /// the microphone can't start or the session ended meanwhile).
    private func pasteIntoNewMargin(_ providers: [NSItemProvider]) {
        guard !feed.inputs.recordingNavigationIsLocked, pasteOffered(at: .dock, in: controller.session) else { return }
        photoTappedAt = Date() // the place is fixed at this tap
        isTakingPhoto = true
        pasteboard.didPaste()
        dismissKeyboard()
        pauseSource()
        Task {
            guard let staged = await stagePasted(providers) else {
                isTakingPhoto = false
                pasteboard.pastedMarginWasCancelled()
                controller.errorMessage = LiveSessionPastedPicture.couldNotUseLine
                return
            }
            openRecorder(with: staged)
        }
    }

    /// Paste beside the empty picture slot of a Margin already being recorded or written: the picture joins it, and the
    /// Margin keeps the place it began at.
    private func pasteIntoOpenMargin(_ providers: [NSItemProvider]) {
        guard pasteOffered(at: .openMargin, in: controller.session), let sessionId = controller.session?.id else { return }
        let writing = cover == .liveWriting
        // The Margin the picture is for: a sheet cancelled and opened again while the picture is read is another one.
        let writingBegan = writingStartedAt
        pasteboard.didPaste()
        Task {
            guard let staged = await stagePasted(providers) else {
                // Said on the open Margin itself: an alert under its screen would be lost.
                pasteboard.pastedMarginWasCancelled()
                if writing { writingNotice = LiveSessionPastedPicture.couldNotUseLine } else { capture.notice = LiveSessionPastedPicture.couldNotUseLine }
                return
            }
            if writing, cover == .liveWriting, writingStartedAt == writingBegan, writingPhoto == nil {
                writingPhoto = staged
            } else if !writing, capture.attachPhoto(staged, to: sessionId) {
                // The recording took it.
            } else {
                // The Margin closed, or took a picture another way, while this one was read: it isn't kept.
                controller.discardPhoto(staged)
                pasteboard.pastedMarginWasCancelled()
            }
        }
    }

    private func stagePasted(_ providers: [NSItemProvider]) async -> LiveSessionPhotoStore.Staged? {
        guard let data = await LiveSessionPasteboardWatch.pictureData(from: providers),
              let store = LiveSessionPhotoIntake.store else { return nil }
        return await LiveSessionPhotoIntake.stage(data, in: store)
    }



    /// The existing mini player above the dock while an item is playing. Its mic files on the item (this screen closes
    /// so the item's recording shows); Add a Margin files on the session.
    @ViewBuilder
    private var pill: some View {
        if feed.inputs.showsMiniPlayer {
            MiniPlayerBar(openNowPlaying: {
                // Leaving a practice deletes it, as Back does: its countdown lives only on this screen (#4678).
                if isPractice && controller.session != nil {
                    closePractice()
                } else {
                    controller.stopSpokenMargin()
                    dismiss()
                }
                model.openPlayback()
            })
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity)
            .background(AppColors.listeningBackground)
        }
    }

    /// While it runs, the big clock is the source's own (the meeting's elapsed time) and the session counter is the
    /// small line beside it (#2834). Without a clock, or once it has ended, the session counter is the big one.
    private func dockClock(_ date: Date, session: LiveSession) -> LiveSessionDockClock {
        // A practice counts down from 0:30 with a filling ring (#4678).
        if isPractice && controller.isRunning {
            let elapsed = controller.elapsedMs(at: date)
            return LiveSessionDockClock(
                main: LiveSessionPractice.clock(elapsedMs: elapsed), caption: "left in practice",
                accessibility: LiveSessionPractice.accessibility(elapsedMs: elapsed),
                progress: LiveSessionPractice.progress(elapsedMs: elapsed))
        }
        let sessionTime = LiveSessionPositionMap.clock(controller.elapsedMs(at: date))
        let position = controller.predictedPosition(at: date)
        if controller.isRunning, let title = LiveSessionClock.title(for: session.kind), let position {
            let main = LiveSessionPositionMap.clock(position.ms)
            return LiveSessionDockClock(
                main: main, caption: "\(title) · session \(sessionTime)",
                accessibility: "\(title) \(main), session time \(sessionTime)")
        }
        var caption: String?
        if let position { caption = "Source: \(position.label)" }
        if session.kind == .meeting, session.startPositionMs == nil, controller.isRunning {
            caption = "Set the meeting clock in Session"
        }
        // The finish card's title already says it ended, so the clock says what it shows (#5628 Design, Default 15).
        if controller.hasEnded { caption = caption.map { "Session time · \($0)" } ?? "Session time" }
        return LiveSessionDockClock(main: sessionTime, caption: caption, accessibility: "Session time \(sessionTime)")
    }

    // MARK: Adding Margins

    private var anchorTitle: String {
        guard let session = controller.session else { return "Live session" }
        return session.title.isEmpty ? session.kind.sessionTitle : session.title
    }

    /// "about 1:23:10" or "Chapter 3", else how long the session has run.
    private func anchorSubtitle(at date: Date) -> String {
        controller.predictedPosition(at: date)?.label ?? "Session time \(LiveSessionPositionMap.clock(controller.elapsedMs(at: date)))"
    }

    /// An item playing in the app is paused first, the same as a Margin on the item does.
    private func pauseSource() {
        if model.activePlaybackIsPlaying { model.pause() }
    }

    private func beginRecording() {
        startRecordingIfIdle()
        if controller.isRecordingSpoken { cover = .liveRecording }
    }

    private func startRecordingIfIdle() {
        pasteboard.anotherMarginBegan()
        // A Margin being written is not interrupted by a Lock Screen link: its screen can't give way to a recording.
        // A camera that is open, or a photo waiting for its words, keeps its screen: a link can't swap it away (#2708).
        guard controller.isRunning, !controller.isRecordingSpoken, cover != .liveWriting, cover != .camera,
              writingPhoto == nil else { return }
        dismissKeyboard()
        pauseSource()
        controller.startSpokenMargin()
    }

    /// Closes the sheets this screen can have open (a Margin's screen, the End sheet). A full-screen cover can't
    /// present over a sheet, so a link that needs one closes them first. Returns whether any was open.
    private func closeSheets() -> Bool {
        let hadSheet = openMargin != nil || showsEndCard
        openMargin = nil
        showsEndCard = false
        return hadSheet
    }

    /// Whether anything is up over this screen that a full-screen cover can't present over.
    private var hasSheetOrAlertUp: Bool { openMargin != nil || showsEndCard || controller.errorMessage != nil }

    /// The one way a link, or a return to the screen, gets a full-screen cover shown (#3491). A cover asked for while
    /// this screen is itself still being presented, or while a sheet or the error alert is up, is dropped and leaves
    /// `cover` set to a screen nobody sees, so a recording would run with no Finish or Cancel. So it waits for the
    /// screen to finish presenting, closes the sheets, and sets `cover` only when nothing is left over the screen. A
    /// link can't close the error alert: that case leaves `cover` unset, and answering the alert shows a recording
    /// that is still going (a Write link under the alert is dropped; the pencil is still there). The microphone
    /// doesn't wait for any of this.
    private func present(_ wanted: Cover) {
        func stillWanted() -> Bool {
            switch wanted {
            case .liveRecording: controller.isRecordingSpoken
            case .camera: isTakingPhoto && controller.isRunning && !controller.isRecordingSpoken
            case .liveWriting: !controller.isRecordingSpoken && (controller.isRunning || keepsBegunPhoto())
            }
        }
        Task {
            try? await Task.sleep(for: .milliseconds(400))
            // A camera that never opens leaves Photo live again, not waiting for a picture that isn't coming.
            func gaveUp() {
                switch wanted {
                case .camera: isTakingPhoto = false
                case .liveWriting: dropWaitingPhoto() // a photo with no sheet to take it would lock Add Margin and Write
                case .liveRecording: break
                }
            }
            guard stillWanted(), cover == nil else { return gaveUp() }
            if closeSheets() { try? await Task.sleep(for: .milliseconds(400)) } // after the sheet has gone
            guard stillWanted(), cover == nil, controller.errorMessage == nil else { return gaveUp() }
            cover = wanted
        }
    }

    private func showRecordingAfterPresenting() { present(.liveRecording) }

    /// A link's screen that found no running session closes rather than show the setup card (#5465). After the same
    /// wait as `present`, so a store read that answers at once doesn't dismiss the screen while it is still sliding up.
    private func closeIfTheLinkFoundNoSession() {
        guard linkLanding == .close, finish.showsSetup else { return }
        Task {
            try? await Task.sleep(for: .milliseconds(400))
            if linkLanding == .close && finish.showsSetup { dismiss() }
        }
    }

    // MARK: Photo Margins (#2708)

    /// Photo, from the dock. Never a dead tap: with no camera or a camera that is off the listener is told, and told what
    /// to do instead. The first use goes straight to iOS's own camera question; nothing of ours comes before it.
    private func beginPhoto() {
        pasteboard.anotherMarginBegan()
        guard let session = controller.session, LiveSessionPhotoMargin.offers(session.kind),
              LiveSessionPhotoMargin.isEnabled(
                isRunning: controller.isRunning, isRecording: controller.isRecordingSpoken,
                isCapturingPhoto: isTakingPhoto || cover != nil, hasPhotoWaiting: writingPhoto != nil || capture.photo != nil)
        else { return }
        photoTappedAt = Date() // the place is fixed at this tap
        #if DEBUG
        // A simulator has no camera: a test launched with -LiveSessionFixturePhoto takes a generated picture instead.
        if let fixture = LiveSessionCamera.fixturePhoto {
            isTakingPhoto = true
            pauseSource()
            Task { await takePicture(fixture) }
            return
        }
        #endif
        switch LiveSessionCamera.tap {
        case .noCamera:
            controller.errorMessage = LiveSessionPhotoMargin.noCameraLine
        case .cameraOff:
            showsCameraOff = true
        case .openCamera:
            dismissKeyboard()
            pauseSource()
            isTakingPhoto = true
            if hasSheetOrAlertUp { present(.camera) } else { cover = .camera }
        }
    }

    private var cameraScreen: some View {
        LiveSessionCameraPicker(
            onPicture: { image in Task { await takePicture(image) } },
            onCancel: {
                isTakingPhoto = false
                cover = nil
            }
        )
        .ignoresSafeArea()
    }

    /// Fits the picture to what a Margin may keep, off the main actor, then opens the recorder with it above. When the
    /// picture can't be used nothing is saved, and the listener can try again or add a Margin without a photo.
    private func takePicture(_ picture: UIImage) async {
        guard let store = LiveSessionPhotoIntake.store else { return pictureFailed() }
        guard let staged = await LiveSessionPhotoIntake.stage(picture, in: store) else { return pictureFailed() }
        openRecorder(with: staged)
    }

    /// The fixture a test supplies where the camera would return a picture (DEBUG builds only).
    private func takePicture(_ data: Data) async {
        guard let store = LiveSessionPhotoIntake.store else { return pictureFailed() }
        guard let staged = await LiveSessionPhotoIntake.stage(data, in: store) else { return pictureFailed() }
        openRecorder(with: staged)
    }

    /// Nothing was saved: the camera closes, and once it has the listener is told and can try again. An alert raised while a
    /// cover is still going away is dropped, so it waits for the cover to be gone.
    private func pictureFailed() {
        isTakingPhoto = false
        cover = nil
        Task {
            try? await Task.sleep(for: .milliseconds(500))
            controller.errorMessage = LiveSessionPhotoMargin.couldNotUseLine
        }
    }

    private func openRecorder(with staged: LiveSessionPhotoStore.Staged) {
        isTakingPhoto = false
        // The session may have ended or started a recording while the camera was open. A photo taken as it ended is
        // kept: the microphone must not start past the End, so the Margin is written, in the ended session (#3847).
        switch LiveSessionBegunMargin.afterPhoto(
            isRunning: controller.isRunning, isRecordingSpoken: controller.isRecordingSpoken,
            photoAt: photoTappedAt, in: controller.session
        ) {
        case .record:
            controller.startSpokenMargin(photo: staged, placedAt: photoTappedAt)
            cover = .liveRecording
        case .write:
            // A direct swap from the camera cover, as the recording branch does. `present` would give up with the
            // camera cover still set and drop the photo.
            writingPhoto = staged
            writingNotice = nil
            writingStartedAt = photoTappedAt
            cover = .liveWriting
        case .discard:
            controller.discardPhoto(staged)
            pasteboard.pastedMarginWasCancelled() // a pasted picture with no Margin to join is offered again
            cover = nil
        }
    }

    /// Whether a photo is waiting for words and the session still takes a Margin begun at `writingStartedAt`: it has
    /// ended, but is not saved to the Library (#3847).
    private func keepsBegunPhoto() -> Bool {
        writingPhoto != nil && controller.checkBegunMargin(markedAt: writingStartedAt) != .refused
    }

    /// Throws away a photo that was waiting for a written Margin that can no longer be opened.
    private func dropWaitingPhoto() {
        guard let photo = writingPhoto, cover != .liveWriting else { return }
        controller.discardPhoto(photo)
        writingPhoto = nil
        writingNotice = nil
    }

    /// Opens the writing sheet for a photo whose recorder couldn't start, after any alert has been answered.
    private func writeAfterAlert() {
        Task {
            try? await Task.sleep(for: .milliseconds(500)) // the recording screen goes, the alert shows
            wantsWritePhoto = true
        }
    }

    /// `startedAt` is when the listener began, when they began by recording: writing instead keeps that place.
    private func beginWriting(startedAt: Date? = nil) {
        // A spoken Margin still recording keeps its screen; a Write link can't swap it for the writing sheet and
        // leave the microphone on.
        guard controller.isRunning || keepsBegunPhoto(), !controller.isRecordingSpoken, cover != .camera else {
            dropWaitingPhoto() // nothing will take it now, so it is not left to the next launch's sweep
            return
        }
        // A Margin already being written keeps its words and the moment it was begun: a second Write link must not
        // re-date it.
        guard cover != .liveWriting else { return }
        dismissKeyboard()
        pauseSource()
        if writingPhoto == nil { pasteboard.anotherMarginBegan() } // a fresh Margin, not a picture's
        writingStartedAt = startedAt ?? Date()
        if hasSheetOrAlertUp {
            present(.liveWriting)
        } else {
            cover = .liveWriting
        }
    }

    private var recordingScreen: some View {
        LiveSessionRecordingView(
            capture: capture, sessionId: controller.session?.id ?? "", anchorTitle: anchorTitle,
            anchorSubtitle: { anchorSubtitle(at: Date()) },
            onWriteInstead: { began in
                // The recording is already discarded, so nothing is recording and the writing screen can replace it.
                writingStartedAt = began ?? Date()
                cover = .liveWriting
            },
            onKeepPhoto: { photo in
                // Write instead keeps the picture: the written Margin takes it.
                writingPhoto = photo
                writingNotice = nil
            },
            kind: controller.session?.kind ?? .meeting,
            onCancelled: { pasteboard.pastedMarginWasCancelled() },
            paste: openMarginPaste
        )
        .environmentObject(model)
    }

    private var writingScreen: some View {
        LiveSessionWriteSheet(
            kind: controller.session?.kind ?? .meeting, anchorTitle: anchorTitle,
            anchorLabel: anchorSubtitle(at: writingStartedAt),
            predictedPosition: { controller.predictedPosition(at: $0, adjustmentMs: $1) },
            onSave: { text, whereNote, adjustmentMs in
                // A Margin begun while the session ran is kept after the End; only a session saved to the Library, or
                // gone, refuses it, and then the draft stays on screen with the reason (#3847).
                if controller.checkBegunMargin(markedAt: writingStartedAt) == .refused {
                    writingRefused = true
                    return
                }
                if let photo = writingPhoto {
                    // The picture's file goes into place before the Margin that names it is saved.
                    let placedAt = writingStartedAt
                    Task { await controller.addMargin(text: text, whereNote: whereNote, adjustmentMs: adjustmentMs, markedAt: placedAt, photo: photo) }
                    writingPhoto = nil
                    writingNotice = nil
                } else {
                    controller.addMargin(text: text, whereNote: whereNote, adjustmentMs: adjustmentMs, markedAt: writingStartedAt)
                }
                cover = nil
            },
            onCancel: {
                // Cancel means "I don't want this": the picture is deleted with it.
                if let photo = writingPhoto { controller.discardPhoto(photo) }
                writingPhoto = nil
                writingNotice = nil
                pasteboard.pastedMarginWasCancelled()
                cover = nil
            },
            photo: writingPhoto,
            notice: writingNotice,
            endedLine: controller.endedLine,
            refused: writingRefused,
            paste: openMarginPaste
        )
        .environmentObject(model)
    }

    @ViewBuilder
    private func marginScreen(_ target: MarginTarget) -> some View {
        if let session = controller.session, let margin = session.margins.first(where: { $0.id == target.id }) {
            LiveSessionMarginDetailView(
                margin: margin, sessionTitle: session.title,
                position: LiveSessionMarginsList.positionLabel(for: margin, in: session),
                photoPage: session.photoPageOffer(forMarginId: margin.id),
                keepHeardPlace: { controller.keepHeardPlace(id: margin.id) },
                declineHeardPlace: { controller.declineHeardPlace(id: margin.id) },
                saveText: { controller.updateText(id: margin.id, text: $0) },
                delete: { controller.removeMargin(id: margin.id) },
                pauseOtherAudio: pauseSource,
                makeMove: LiveMarginMove.movability(margin: margin, in: session) == nil
                    ? { makeMoveSheet(session, marginIds: [margin.id]) } : nil,
                moveUnavailableReason: LiveMarginMove.movability(margin: margin, in: session)?.reason,
                moved: marginsMoved)
            .environmentObject(model)
        }
    }

    // MARK: Moving Margins to an item (#4233)

    private func makeMoveSheet(_ session: LiveSession, marginIds: Set<String>?) -> LiveMarginMoveSheetModel {
        LiveMarginMoveSheetModel(
            session: session, marginIds: marginIds,
            loadChoices: { [model] in
                let store = try model.requireStore()
                return try await StoreReader(store).shortcutItemChoices(startedOnly: true)
            },
            makePlan: { [model] margins, itemId in
                try await LiveMarginMoving.plan(margins: margins, sessionId: session.id, itemId: itemId, model: model)
            })
    }

    /// The Margins are on the item: this screen's copy lets them go. A Quick session the move emptied is gone, so the screen
    /// closes and the banner shows on the Library; any other stays open with the banner over it.
    private func marginsMoved(_ moved: LiveMarginMoving.Moved) {
        openMargin = nil
        controller.takeOutMoved(ids: moved.plan.liveMarginIds, removedSession: moved.removedSession)
        if moved.removedSession { dismiss() }
    }

    // MARK: Ending

    @ViewBuilder
    private var endSheet: some View {
        if let session = controller.session, OutsideBook.isBookKind(session.kind) {
            bookEndSheet(session)
        } else {
            ScrollView {
                if let session = controller.session { endCard(session).padding(16) }
            }
            .background(AppColors.bone)
            .presentationDetents([.medium])
            .interactiveDismissDisabled()
        }
    }

    /// An audiobook's or paper book's End (#1989): one question, then the session is appended to its book and the book's
    /// page opens. A session filed as "Not a book" ends as today, on the finish card.
    private func bookEndSheet(_ session: LiveSession) -> some View {
        LiveSessionBookEndSheet(session: session, pickUp: shelf.pickUp) { when, read, isEstimate, book in
            let target: (id: String, title: String?)?
            switch book {
            case .keep: target = session.bookItemId.map { ($0, nil) }
            case let .existing(entry): target = (entry.itemId, entry.title)
            case let .new(newTitle): target = ("item-book-\(UUID().uuidString.lowercased())", newTitle)
            case .notABook: target = nil
            }
            guard controller.end(
                when: when, endPositionMs: read.positionMs, endWhere: read.text, endPlace: read.place,
                endIsEstimate: isEstimate, bookItemId: target?.id, bookTitle: target?.title,
                notABook: { if case .notABook = book { return true } else { return false } }()
            ) else { return }
            showsEndCard = false
            if let target { saveIntoBook(bookItemId: target.id) } else { startPendingPickUpAfterEnd() }
        } onStillGoing: {
            showsEndCard = false
            pendingPickUp = nil
            Task { await controller.remindStillGoing() }
        } onClose: {
            showsEndCard = false
            pendingPickUp = nil
        }
        .interactiveDismissDisabled(false)
    }

    /// Appends the ended session to its book, then opens the book's page once this screen has gone. With End It and
    /// Start, the screen stays and the next book's Pick up sheet opens instead.
    private func saveIntoBook(bookItemId: String) {
        guard let ended = controller.session, finish.beginSaving() else { return }
        Task {
            do {
                let saved = try await model.saveLiveSession(ended, intoBook: bookItemId)
                if let next = pendingPickUp {
                    pendingPickUp = nil
                    finish.reopen()
                    controller.close()
                    model.announceSavedLiveSession(saved)
                    startSheet = .book(.pickUp(shelf.entry(itemId: next.itemId) ?? next))
                    return
                }
                finish.saved(saved, dismiss: { dismiss() }, announce: openBook)
            } catch {
                controller.errorMessage = ListenerErrorText.line(prefix: "Couldn't save:", error: error)
                finish.saveFailed()
            }
        }
    }

    /// End It and Start (#1989 Design, screen 5) for a session that isn't saved into a book: it waits, ended and unsaved,
    /// on the Library's Live row, and the picked-up book's sheet opens once the End sheet has gone.
    private func startPendingPickUpAfterEnd() {
        guard let next = pendingPickUp else { return }
        pendingPickUp = nil
        finish.reopen()
        controller.close()
        Task {
            try? await Task.sleep(for: .milliseconds(450)) // after the End sheet has finished closing
            startSheet = .book(.pickUp(shelf.entry(itemId: next.itemId) ?? next))
        }
    }

    private func fileUnderBook(id: String, title: String?) {
        controller.fileUnderBook(id: id, title: title)
        saveIntoBook(bookItemId: id)
    }

    /// After End, the book's own page (#1989 Design, flow 6), not a banner.
    private func openBook(_ saved: Gate1AppModel.SavedLiveSession) {
        controller.releaseKeepingEndedCard()
        model.openSavedLiveSession(saved)
    }

    private func endCard(_ session: LiveSession) -> some View {
        LiveSessionEndCard(
            kind: session.kind, startedAt: session.startedAt,
            placeUnit: session.startPlace?.unit ?? LiveSessionPlace.defaultUnit(for: session.kind)
        ) { when, read in
            if controller.end(when: when, endPositionMs: read.positionMs, endWhere: read.text, endPlace: read.place) {
                showsEndCard = false
                startPendingPickUpAfterEnd()
            }
        } onCancel: {
            showsEndCard = false
        } onStillGoing: {
            showsEndCard = false
            Task { await controller.remindStillGoing() }
        }
    }

    /// The ended session's choices, at the top of the Session pane. Resume is in the dock, where End was. It sits straight
    /// on the screen with no panel of its own, so the last Margin of a session that ended itself is the only card; the
    /// dock's Margins count already gives the count (#5628 Design, Default 14).
    private func finishCard(_ session: LiveSession) -> some View {
        let endedItself = LiveSessionAutoEnd.endedAutomatically(session)
        return VStack(alignment: .leading, spacing: 8) {
            Text(session.isQuick == true ? "Quick session" : (endedItself ? LiveSessionAutoEnd.words : "Session ended"))
                .font(.system(.title3, design: .serif).weight(.bold))
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("liveSession.finish.title")
            if endedItself, let last = LiveSessionAutoEndWords.lastMargin(of: session) {
                endedHere(last, session: session)
            }
            ForEach(Array(LiveSessionPlaceMap.conflicts(in: session).enumerated()), id: \.offset) { _, conflict in
                Text(conflict.description()).font(.caption).foregroundStyle(AppColors.watchSecondary)
            }
            if let check = LiveSessionPlaceMap.clockCheck(for: session) {
                Text(check.note).font(.caption).foregroundStyle(AppColors.watchSecondary)
                Button { controller.useImpliedStart() } label: { Text("Use the start the clock shows").frame(minHeight: 44).contentShape(Rectangle()) }
                    .buttonStyle(.bordered)
                    .tint(.white)
            }
            // The afterwards step, introduced when the meeting ends (#4678): the listener's own Margin settling onto a line.
            if session.kind == .meeting, let chip = LiveSessionLineUpPreview.chip(for: session.margins) {
                VStack(alignment: .leading, spacing: 8) {
                    LiveSessionLineUpPicture(chip: chip, isPractice: false)
                    Text("Zoom, Teams, Meet and Webex transcripts work.")
                        .font(.footnote).foregroundStyle(AppColors.watchSecondary)
                }
            }
            // A book session ended with no End sheet (from the Watch or the Lock Screen card) files into its own book
            // first (#1989 Design); the menu below can still choose another.
            if OutsideBook.isBookKind(session.kind), let bookItemId = session.bookItemId, session.savedItemId == nil {
                Button { fileUnderBook(id: bookItemId, title: nil) } label: {
                    Label("Save to \(session.title.isEmpty ? "the Book" : session.title)", systemImage: "books.vertical")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .filledActionButton()
                .disabled(finish.isSaving)
                .accessibilityIdentifier("liveSession.finish.saveToBook")
            }
            // An audiobook or paper session with no book (ended on the Watch, or "Not a book") can still join one (#1989).
            if OutsideBook.isBookKind(session.kind), session.savedItemId == nil {
                Menu {
                    ForEach(shelf.pickUp) { entry in
                        Button(entry.title) { fileUnderBook(id: entry.itemId, title: entry.title) }
                    }
                    Button("New Book…") {
                        fileNewBookTitle = session.title
                        asksFileNewBook = true
                    }
                } label: {
                    Label(session.bookItemId == nil ? "File Under a Book…" : "File Under Another Book…", systemImage: "books.vertical")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .filledActionButton()
                .disabled(finish.isSaving)
                .accessibilityIdentifier("liveSession.finish.fileUnderBook")
                .alert("New book", isPresented: $asksFileNewBook) {
                    TextField("Title", text: $fileNewBookTitle)
                    Button("Add") {
                        let trimmed = fileNewBookTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else { return }
                        fileUnderBook(id: "item-book-\(UUID().uuidString.lowercased())", title: trimmed)
                    }
                    Button("Cancel", role: .cancel) {}
                }
            }
            // A session with no Margins offers only Discard: Line Up and Save would make an empty notes item, so they are
            // hidden rather than greyed out (#5628 Design, Default 5).
            if !session.margins.isEmpty {
                Button { showsLineUp = true } label: {
                    Label("Line Up with a Transcript", systemImage: "text.alignleft").frame(maxWidth: .infinity, minHeight: 44)
                }
                .filledActionButton()
            }
            // A session on a book saves into that book, never as a second item with the book's name (#1989).
            if !session.margins.isEmpty, !(OutsideBook.isBookKind(session.kind) && session.bookItemId != nil) {
                Button {
                    guard finish.beginSaving() else { return }
                    Task {
                        do {
                            // The session as it is when saved, not as this card was drawn: words typed a moment ago are in it.
                            let saved = try await model.saveLiveSession(controller.session ?? session, transcript: nil, placed: [], recordingURL: nil)
                            model.hangTelemetry.labels.scoped("liveSessionSavedAsNotes") {
                                finish.saved(saved, dismiss: { dismiss() }, announce: announceSaved)
                            }
                        } catch {
                            controller.errorMessage = ListenerErrorText.line(prefix: "Couldn't save:", error: error)
                            finish.saveFailed()
                        }
                    }
                } label: {
                    Label(finish.isSaving ? "Saving…" : "Save as Notes", systemImage: "tray.and.arrow.down").frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.bordered)
                .tint(.white)
                .disabled(finish.isSaving)
            }
            if session.savedItemId == nil, LiveMarginMove.offersMove(in: session) {
                Button { moveRequest = MoveRequest(marginIds: nil) } label: {
                    Label("Move Margins to an Item…", systemImage: "folder").frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.bordered)
                .tint(.white)
                .accessibilityIdentifier("liveSession.finish.move.button")
            }
            // The destructive role alone is the system red, which is dim on this dark card (#4443). The icon keeps it a
            // button for a listener who can't tell the red from the card.
            Button(role: .destructive) { confirmsDiscard = true } label: {
                Label("Discard Session", systemImage: "trash").frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.bordered)
            .tint(AppColors.watchDanger)
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The last Margin of a session that ended itself, drawn as the Margins pane draws it, its time label replaced by
    /// "Ended here · 11:48 AM": the end is shown, not described (#5628 Design, screen 2). A tap opens it, as there.
    private func endedHere(_ margin: LiveSessionMargin, session: LiveSession) -> some View {
        PlaybackMarginRowView(
            title: margin.isSpoken ? (margin.spokenTranscript ?? "Spoken Margin, not transcribed yet") : margin.savedText,
            detail: LiveSessionAutoEndWords.endedHere(margin, now: Date()),
            isShared: false, identifier: "liveSession.finish.endedHere",
            canPlay: false,
            playHint: "Open it in Margins to hear or edit it.",
            thumbnail: margin.validPhoto.map { AnyView(LiveSessionPhotoThumbnail(source: .kept($0))) },
            showDetails: { openMargin = MarginTarget(id: margin.id) },
            play: { openMargin = MarginTarget(id: margin.id) }
        )
    }
}

/// The predicted position with fine (±5 s) and coarse (±1 min) slides. Never required.
struct PositionNudgeRow: View {
    let label: String
    @Binding var adjustmentMs: Int

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// Unchanged at ordinary sizes. At accessibility sizes the buttons go under the label, two by two, so none is
    /// squeezed or broken into letters beside it (#3721).
    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 6) {
                Text(label).font(.subheadline.monospacedDigit())
                Grid(horizontalSpacing: 6, verticalSpacing: 6) {
                    GridRow {
                        nudge("−1m", -60_000, "One minute earlier")
                        nudge("−5s", -5_000, "Five seconds earlier")
                    }
                    GridRow {
                        nudge("+5s", 5_000, "Five seconds later")
                        nudge("+1m", 60_000, "One minute later")
                    }
                }
            }
        } else {
            HStack(spacing: 6) {
                Text(label).font(.subheadline.monospacedDigit()).frame(maxWidth: .infinity, alignment: .leading)
                nudge("−1m", -60_000, "One minute earlier")
                nudge("−5s", -5_000, "Five seconds earlier")
                nudge("+5s", 5_000, "Five seconds later")
                nudge("+1m", 60_000, "One minute later")
            }
        }
    }

    private func nudge(_ title: String, _ delta: Int, _ accessibility: String) -> some View {
        Button { adjustmentMs += delta } label: { Text(title).minimumTapTarget() }
            .buttonStyle(.bordered)
            .font(.caption.monospacedDigit())
            .accessibilityLabel(accessibility)
    }
}

/// Asks when the session stopped and where the listener is, on the session screen. Skippable; nudged for audiobooks,
/// where it sets the pace. It stays until the listener taps End or Cancel.
private struct LiveSessionEndCard: View {
    let kind: ElsewhereKind
    let startedAt: Date
    /// What a bare number means in the place field: the unit the session started in.
    let placeUnit: LiveSessionPlace.Unit
    let onEnd: (LiveSessionEnd.When, LiveSessionWhere) -> Void
    let onCancel: () -> Void
    /// "It's still going": keep the session running and remind the listener later (#2709).
    let onStillGoing: () -> Void
    @State private var endPosition = ""
    @State private var endWhere = ""
    /// Index into the quick choices; one past the last is "At a time".
    @State private var whenIndex = 0
    @State private var clockTime = Date()
    /// Fixed when the card opens, so the offered choices don't shift while it is up.
    @State private var openedAt = Date()

    private var choices: [LiveSessionEnd.When] { LiveSessionEnd.quickChoices(startedAt: startedAt, tappedAt: openedAt) }

    private var when: LiveSessionEnd.When {
        guard whenIndex < choices.count else {
            let parts = Calendar.current.dateComponents([.hour, .minute], from: clockTime)
            return .clockTime(hour: parts.hour ?? 0, minute: parts.minute ?? 0)
        }
        return choices[whenIndex]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("End Session").font(.headline).accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 4) {
                Picker("When did it end?", selection: $whenIndex) {
                    ForEach(Array(choices.enumerated()), id: \.offset) { index, choice in
                        Text(choice.label).tag(index)
                    }
                    Text("At a time…").tag(choices.count)
                }
                .pickerStyle(.menu)
                if whenIndex >= choices.count {
                    DatePicker("Time", selection: $clockTime, displayedComponents: .hourAndMinute)
                }
                Text("If you stopped a while ago, say so: it keeps your Margins' places close.")
                    .font(.caption).foregroundStyle(AppColors.secondaryText)
            }
            if LiveSessionSetupFields.end(for: kind).clock != .hidden {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Where are you now?").font(.subheadline.weight(.semibold))
                    AppTextField(kind == .meeting ? "Meeting clock, like 47:30" : "Time in the book, like 1:23:10", text: $endPosition)
                        .textFieldStyle(.roundedBorder)
                        .keyboardType(.numbersAndPunctuation)
                    Text(kind == .audiobook
                         ? "Worth filling in: it tells Spoken Margins your listening speed and pauses, so each Margin's place is closer."
                         : "Optional.")
                        .font(.caption).foregroundStyle(AppColors.secondaryText)
                }
            }
            // A meeting has no page (#4678).
            if LiveSessionSetupFields.end(for: kind).place == .shown {
                LiveSessionPlaceField(prompt: "Where did you stop? Page, chapter or percent (optional)", defaultUnit: placeUnit, text: $endWhere)
            }
            Button {
                onEnd(when, LiveSessionWhere.interpret(clockText: endPosition, whereText: endWhere, kind: kind, defaultUnit: placeUnit))
            } label: {
                Label("End Session", systemImage: "stop.circle.fill").frame(maxWidth: .infinity, minHeight: 44)
            }
            .filledActionButton()
            .accessibilityIdentifier("liveSession.confirmEnd")
            Button(action: onStillGoing) {
                Text("It's still going. Remind me in 15 minutes").frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
            }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("liveSession.stillGoing")
            Button(action: onCancel) { Text("Cancel").frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle()) }
                .accessibilityIdentifier("liveSession.cancelEnd")
        }
        .padding(16)
        .background(AppColors.panel, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

/// A field for "where are you?" as a page, chapter or percent (#2707). It says how it reads what was typed, so the
/// listener sees the unit before they keep it; a bare number means `defaultUnit`.
struct LiveSessionPlaceField: View {
    let prompt: String
    let defaultUnit: LiveSessionPlace.Unit
    @Binding var text: String

    private var read: LiveSessionPlace? {
        LiveSessionPlace.parseWhole(text, defaultUnit: defaultUnit, allowsTime: false)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            AppTextField(prompt, text: $text)
                .textFieldStyle(.roundedBorder)
            if let read {
                Text("Reads as \(read.label)").font(.caption).foregroundStyle(AppColors.secondaryText)
            } else if text.isEmpty {
                Text("Like \u{201C}page 118\u{201D}, \u{201C}ch 7\u{201D} or \u{201C}40%\u{201D}. A bare number is a \(defaultUnit.noun).")
                    .font(.caption).foregroundStyle(AppColors.secondaryText)
            }
        }
    }
}
