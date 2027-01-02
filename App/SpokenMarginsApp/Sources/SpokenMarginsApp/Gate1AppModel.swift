import Combine
import Foundation
import Security
import SessionKit
import SessionKitAI
import SessionKitAudio
import SessionKitSharing
import SessionKitSupertonic
import SessionKitPersistence
import SessionKitFeeds
#if canImport(UIKit)
import UIKit
#endif
#if canImport(AVFoundation)
import AVFoundation
#endif
#if canImport(PDFKit)
import PDFKit
#endif

struct ObsidianImportRequest: Sendable {
    let url: URL
    let itemId: String
}

@MainActor
final class Gate1AppModel: ObservableObject {
    static let welcomeSampleItemId = "item-spoken-margins-overview"
    static let guidedOnboardingItemId = "guided-onboarding"
    static let welcomeSampleSeedVersion = 2
    static let welcomeSampleSeedVersionKey = "welcomeSampleSeedVersion"
    static let onboardingStepsKey = "onboardingCompletedStepsV1"
    static let guidedOnboardingStageKey = "guidedOnboardingStageV1"
    static let guidedOnboardingSeedVersionKey = "guidedOnboardingSeedVersion"
    static let guidedOnboardingTombstoneKey = "guidedOnboardingTombstone"
    static let onboardingCardDismissedKey = "onboardingCardDismissedV1"
    private static let supertonicTTSMigrationKey = "supertonicTTSMigrationV1"
    static let supertonicVoicePendingTermsKey = "supertonicVoicePendingTermsV1"
    static let showsMixWithOtherAudioOptionKey = MusicMixPreferences.keepsMusicPlayingKey
    static let mixedPlaybackVolumeKey = MusicMixPreferences.voiceLevelKey
    static let suppressedAudioPreparationItemIdsKey = AudioPreparationQueueProjection.suppressedItemIdsDefaultsKey
    static let mixedPlaybackVolumeMaximum = 1.0
    static let exportPreviewCharacterLimit = 24_000
    nonisolated static let supportedPlaybackRates: [Double] = SpeechRateRule.supportedMultipliers
    static let privateSharingNoteCharacterLimit = 500
    static var isRunningUnitTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || NSClassFromString("XCTestCase") != nil
    }
    static var supportsSpeechVoiceEnumeration: Bool {
        #if targetEnvironment(simulator)
        false
        #else
        true
        #endif
    }

    @Published private var presentedScreen: Gate1Screen = .home
    @Published var requestedExperienceRoot: AppRoot?
    @Published var marginCollectionQuery = MarginCollectionQuery()
    @Published var sharedMarginRows: [SharedMarginRow] = [] { didSet { updateSkimAvailability(refreshResources: false) } } // Skim's stops are these Margins (#4447)
    @Published var justHeardPeek = JustHeardPeekState() // a podcast's "Just heard" words, transcribed after the tap (#2966)
    var screen: Gate1Screen {
        get { presentedScreen }
        set {
            guard !recordingNavigationIsLocked || newValue == .playback else {
                diagnostics["recordingNavigationGuard"] = "blocked_\(String(describing: newValue))"
                return
            }
            presentedScreen = newValue
            // Back in the Library or an item's screen: the next playback screen is an open, not a rebuild (#5680 audit).
            if newValue == .home || newValue == .item { playbackOpening.leftPlayback() }
        }
    }
    /// Publishes to every screen except when only the playback position moved (`publishSnapshotChange`, #2074).
    var snapshot = SessionSnapshot() {
        willSet { publishSnapshotChange(to: newValue) }
        didSet {
            // Every status change runs this chain, from a tap or from an audio callback alike. Named, a hang in one of
            // the callbacks reads `snapshotChanged` instead of `none` (#2967).
            hangTelemetry.labels.scoped("snapshotChanged") { snapshotDidChange(from: oldValue) }
        }
    }

    @Published var narrationVoiceNotice = NarrationVoiceNotice() // written by updateNarrationVoiceNotice() only
    var gate2CompactSnapshot: CompactControlSnapshot?
    let runtimeDiagnostics = RuntimeDiagnostics()
    let playbackClock = PlaybackClock() // the playhead, for the views that follow it (#2074)
    let selectedItemStreamFlag = CachedItemFlag() // whether the open item is a remote stream, read from the store once (#2074)
    var diagnostics: [String: String] {
        get { runtimeDiagnostics.values }
        set { if runtimeDiagnostics.values != newValue { runtimeDiagnostics.values = newValue } }
    }
    @Published var developerDiagnosticRecordingEnabled = false {
        didSet { configureDeveloperDiagnosticRecording() }
    }
    let developerDiagnosticBuild = DeveloperDiagnosticRecording.buildIdentity
    private var developerDiagnosticTask: Task<Void, Never>?
    private let developerRecording = DeveloperDiagnosticRecording(fileURL:
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("DeveloperDiagnostics/latest.json"))
    let playbackEventRecording = DeveloperDiagnosticRecording(
        limit: 300,
        fileURL: Gate1AppModel.isRunningUnitTests ? nil : FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("DeveloperDiagnostics/playback-events.json"),
        automatic: true
    )
    let hangTelemetry = HangTelemetry(); let markCenter = MarkCenter() // #2099; silent marks (#6854)
    var lastPlaybackEventCheckpoint: TimeInterval = 0
    var speechInterruptionResumeWatch = SpeechInterruptionResumeWatch()

    func recordDeveloperDiagnostic(_ kind: String, _ fields: [String: String] = [:]) {
        developerRecording.record(kind, fields)
        // High-frequency samples and rendering events must not erase transport history.
        if kind != "sample", !kind.hasPrefix("preparation."),
           !kind.hasPrefix("scrub."), !kind.hasPrefix("voicepace."), kind != "main.delayed" {
            playbackEventRecording.record(kind, fields)
        }
    }

    private func configureDeveloperDiagnosticRecording() {
        developerDiagnosticTask?.cancel()
        guard developerDiagnosticRecordingEnabled else {
            developerRecording.stop()
            return
        }
        developerRecording.start()
        developerDiagnosticTask = Task { @MainActor [weak self] in
            var previous = ProcessInfo.processInfo.systemUptime
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
                guard let self else { return }
                let now = ProcessInfo.processInfo.systemUptime
                self.recordDeveloperSample(intervalMs: Int((now - previous) * 1000))
                previous = now
            }
        }
    }

    private func recordDeveloperSample(intervalMs: Int) {
        let row = libraryItems.first { $0.id == selectedItem.id }
        let fields: [String: String] = [
            "item": DeveloperDiagnosticRecording.token(snapshot.itemId),
            "selected": DeveloperDiagnosticRecording.token(selectedItem.id),
            "target": DeveloperDiagnosticRecording.token(snapshot.targetId),
            "screen": String(describing: screen),
            "status": snapshot.status.rawValue,
            "textOffset": String(snapshot.currentTextStart ?? 0),
            "generation": onDeviceSpeechGenerationStatus,
            "generatedChunks": String(onDeviceSpeechGenerationProgress.completedChunks),
            "totalChunks": String(onDeviceSpeechGenerationProgress.totalChunks),
            "openingState": String(describing: row?.startupAudioState),
            "openingChunks": String(row?.startupAudioCompletedChunkCount ?? 0),
            "openingTarget": String(row?.startupAudioTargetChunkCount ?? 0),
            "workerActive": String(libraryAudioLoop.isRunning),
            "canPrepare": String(canPrepareLibraryAudio),
            "queueCount": String(audioPreparationQueue.count),
            "lowPower": String(ProcessInfo.processInfo.isLowPowerModeEnabled),
            "thermal": String(ProcessInfo.processInfo.thermalState.rawValue),
            "intervalMs": String(intervalMs)
        ]
        recordDeveloperDiagnostic("sample", fields)
        #if canImport(UIKit)
        if intervalMs > 1000, UIApplication.shared.applicationState == .active {
            recordDeveloperDiagnostic("main.delayed", ["intervalMs": String(intervalMs)])
        }
        #endif
    }

    @Published var statusMessage = "Ready."
    @Published var lastError: String?
    @Published var feedbackEvent: UserFeedbackEvent?
    @Published var itemFailures = ItemFailureLog()
    @Published var exportPreview = ""
    @Published var exportFileURL: URL?
    @Published var exportShareCandidates: [Interjection] = []
    @Published var exportSessionId: String?
    /// Export was opened from the player, so its leading button returns there (#5601).
    @Published var exportReturnsToPlayback = false
    @Published var exportFormat = UserDefaults.standard.string(forKey: "exportFormat") ?? "markdown"
    @Published var exportScope = UserDefaults.standard.string(forKey: "exportScope") ?? "full_session"
    @Published var exportIncludesSourceText = UserDefaults.standard.object(forKey: "exportIncludesSourceText") as? Bool ?? false
    @Published var exportIncludesSpokenNoteText = UserDefaults.standard.object(forKey: "exportIncludesSpokenNoteText") as? Bool ?? true
    @Published var exportSpokenNoteFootnote: String?
    @Published var exportIncludesReference = UserDefaults.standard.object(forKey: "exportIncludesReference") as? Bool ?? true
    @Published var exportIncludesListeningMap = UserDefaults.standard.object(forKey: "exportIncludesListeningMap") as? Bool ?? true
    @Published var exportIncludesInterjections = UserDefaults.standard.object(forKey: "exportIncludesInterjections") as? Bool ?? true
    @Published var exportIncludesTurns = UserDefaults.standard.object(forKey: "exportIncludesTurns") as? Bool ?? true
    @Published var batchExportRows: [BatchSessionExportRow] = []
    var batchExportLoadTask: Task<Void, Never>?
    @Published var batchExportFilter: BatchSessionExportFilter = .withInterjections
    @Published var selectedBatchExportSessionIds: Set<String> = []
    @Published var batchExportFolderName = SavedFolderSetting.sessionExport.name() ?? "No folder selected"
    @Published var batchExportResult: BatchSessionExportResult?
    @Published var batchExportShare: SessionShareFiles?
    /// True while the batch export's files are built off main (#2510); the Export button waits.
    @Published var isPreparingBatchShare = false
    var batchExportPrepare: (id: UUID, task: Task<Void, Never>)?
    @Published var retryingInterjectionTranscriptionIds: Set<String> = []
    var libraryPresentationRevision = 0
    var navigationRefreshTask: Task<Void, Never>?
    var navigationLibraryRead: @Sendable (SQLiteSessionStore, HiddenSenders) async throws -> LibraryReadSnapshot = { store, hidden in
        try await Task.detached(priority: .utility) { try LibraryReadSnapshot.read(store: store, hiddenSenders: hidden) }.value
    }
    /// Awaited by the item reload's read (`refreshSelectedItemInBackground`) after it has read, off the main thread, so
    /// a test can hold that read open past a newer open and show the older read is dropped (#3714). Nil in the app.
    var itemReloadReadHold: (@Sendable () async -> Void)?
    /// The newest microphone answer's handling (`requestMicrophoneThenRecord`), so a test can wait for a late grant
    /// to have been handled before it checks that nothing started (#3714). Production code never waits on it.
    var microphoneAnswerHandling: Task<Void, Never>?
    var activePlaybackDetail: ItemDetailState?
    let backgroundRefresh = BackgroundRefreshGate() // #2102
    let summaryRecordsCache = SummaryRecordsCache() // #2508
    @Published var libraryItems: [LibraryItemRow] = [] {
        didSet { quickAccess.invalidateCandidates(); libraryPresentationRevision += 1 }
    }
    @Published var audioPreparationQueue: [AudioPreparationQueueRow] = []
    @Published var recentlyPreparedAudio: [RecentlyPreparedAudioRow] = []
    @Published var libraryQuery = LibraryQuery(
        contentType: LibraryContentTypeFilter(rawValue: UserDefaults.standard.string(forKey: "libraryContentTypeFilter") ?? "") ?? .all,
        listeningState: Gate1AppModel.loadLibraryListeningFilter(defaults: .standard),
        offlineState: LibraryOfflineStateFilter(rawValue: UserDefaults.standard.string(forKey: "libraryOfflineStateFilter") ?? "") ?? .all,
        sort: LibrarySort(rawValue: UserDefaults.standard.string(forKey: "librarySort") ?? "") ?? .recentlyAdded
    )
    @Published var sleepTimerState: SleepTimerState = .inactive // set by Gate1AppModel+SleepTimer.swift
    @Published var sleepTimerRemainingSeconds: Int?
    /// The senders this listener has hidden on this phone (#2846). Read by the loaders below; changed through
    /// `hideSender` and `showSender` in `Gate1AppModel+HiddenSenders.swift`.
    let hiddenSenders = HiddenSendersController(directory: HiddenSendersController.defaultDirectory())
    @Published var libraryAccessError: String?
    @Published var recentlyDeletedItems: [LibraryItemRow] = [] { didSet { libraryPresentationRevision += 1 } } // a row leaving this list stales a read begun before it (#2505)
    @Published var trashUndo: TrashUndoState?
    @Published var selectedItem = ItemDetailState() {
        didSet {
            if selectedItem.id == snapshot.itemId { activePlaybackDetail = selectedItem }
            else if oldValue.id == snapshot.itemId { activePlaybackDetail = oldValue }
            if oldValue.id != selectedItem.id { selectedListeningEdition = try? ListeningEditionStore.application().load(itemID: selectedItem.id) }
            backgroundRefresh.selectionWasAssigned()
            skimBridge.itemDetailChanged(from: SkimResourceKey(oldValue), to: SkimResourceKey(selectedItem)); selectedItemStreamFlag.invalidate(); if [oldValue.id, selectedItem.id].contains(snapshot.itemId ?? activeItemId), selectedItem.skimStopInputsDiffer(from: oldValue) { updateSkimAvailability(refreshResources: false) } // Skim's stops are read from the loaded item's page, so only its changes count (#4447, #7093)
            prepareLeveledMargins(from: oldValue)
            writeOutFriendMarginWords(in: selectedItem) // a friend's voice Margin with no words gets this phone's (#6155)
            if oldValue.id != selectedItem.id || oldValue.externalReference != selectedItem.externalReference {
                storedSourceFollowSuggestionCandidates = []
                sourceFollowSuggestionItemId = nil
            }
            // Every way to an item lines up its untimed transcript, not only an open from its row (#6800 desk: Continue).
            if oldValue.id != selectedItem.id || oldValue.transcriptKind != selectedItem.transcriptKind {
                lineUpUntimedTranscriptIfNeeded(itemId: selectedItem.id, kind: selectedItem.transcriptKind)
            }
            // Every way to an item (Library, Safari import, Continue listening) looks for its feed (#280).
            if oldValue.id != selectedItem.id, let store {
                discoverFollowOfferIfEligible(itemId: selectedItem.id, store: store)
            }
        }
    }
    @Published var marginRows: [MarginRow] = [] { didSet { updateSkimAvailability(refreshResources: false) } } // Skim's stops are these Margins (#4447)
    @Published private(set) var offlineStorageSnapshot = OfflineStorageSnapshot()
    @Published var recordingCaptureHealth: MarginCaptureSupervisor.Health = .capturing // written by Gate1AppModel+MarginCapture only
    var captureWatcher = MarginCaptureWatcher(); var compactBeginContext = CompactBeginContext() // the latter: what came just before a Lock Screen or headset Margin start (#4414); one line, the hot-file ratchet
    /// The capture state (#993): its values reach views under their old names (`Gate1AppModel+MarginCapture.swift`), and its changes are forwarded here before they happen.
    private var marginCaptureObservation: AnyCancellable?
    private(set) lazy var marginCapture: MarginCaptureCoordinator = {
        let capture = MarginCaptureCoordinator()
        self.marginCaptureObservation = capture.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        return capture
    }()
    @Published var isDismissingMiniPlayer = false
    @Published var requestedTimelineFocusMarginID: String?
    @Published var pastedAssistantResponse = ""
    @Published var sharingState = InterjectionSharingState()
    @Published var isSharingInterjectionsPresented = false
    @Published var sharedSpokenMarginsPackageURL: URL?
    @Published var isSharedSpokenMarginsPackagePresented = false
    /// The views' copy of the import state, which `packageImport` owns (T5, #963). A write here reaches it through `didSet`.
    @Published var spokenMarginsPackageImportReview: SpokenMarginsPackageImportReview? { didSet { packageImport.adoptReviewFromViews(spokenMarginsPackageImportReview) } }
    @Published var isImportingSpokenMarginsPackage = false { didSet { packageImport.adoptIsImportingFromViews(isImportingSpokenMarginsPackage) } }
    @Published var spokenMarginsPackageImportError: String? { didSet { packageImport.adoptErrorFromViews(spokenMarginsPackageImportError) } }
    private(set) lazy var packageImport = SpokenMarginsPackageImportCoordinator(environment: .live(model: self)); private(set) lazy var replyBoxes = ReplyBoxCoordinator(model: self) // answers through share links (#4675)
    private(set) lazy var clubs = ClubCoordinator(model: self) // book clubs (#1799)
    @Published var pendingImportedCommentary: ImportedCommentaryPrompt? {
        didSet {
            if oldValue?.id != pendingImportedCommentary?.id {
                updateGate2CompactState()
            }
        }
    }
    /// The Margin voice transport (#993). Its published state reaches views as this model's own names
    /// (`playingImportedCommentary` and the rest, in `Gate1AppModel+MarginVoicePlayback.swift`), and its changes are
    /// forwarded here synchronously, before the value changes, as the model's own `@Published` copies were.
    private var marginVoiceObservation: AnyCancellable?
    private(set) lazy var marginVoicePlayer: MarginVoicePlayer = {
        let voice = MarginVoicePlayer(host: self)
        self.marginVoiceObservation = voice.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        return voice
    }()
    /// "Play this moment" (#159). The sequence is published for the playback screen; the conductor runs it.
    @Published private(set) var marginMoment: MarginMomentSequence?
    /// How many times "Go to this moment in the source" has succeeded (#3961). The playback screen switches to Now each time
    /// this changes, so a written Margin lands on the source as a spoken one does. It holds no state beyond the count.
    /// Settable from other files so the go-to in `Gate1AppModel+SilentMarginJump.swift` can ask for Now (#4934).
    @Published var showNowRequests = 0
    /// The same go-tos ask the playback screen to open on Now rather than the Margins tab: the screen is rebuilt after they
    /// ask, so a count it never saw change can't tell it (#4934, #5680 audit).
    var playbackOpening = PlaybackOpeningPane()
    @Published var silentMarginLanding: SilentMarginLanding? // a friend's silent Margin the listener went to; the pinned card shows it (#4934)
    @Published var catchUp: ActiveCatchUp? // a catch-up run on a finished item and its caught-up card (#4785, `Gate1AppModel+CatchUp.swift`)
    @Published var draftChanges: ActiveDraftChanges? // a "Hear what changed" run and its Now card (#6006, `Gate1AppModel+DraftChanges.swift`)
    @Published private(set) var marginMomentVoiceIsPaused = false
    /// Whose Margin the moment is for ("Your Margin", "Cole's Margin"), and whether its position is only a guess.
    @Published private(set) var marginMomentTitle = "Your Margin"
    @Published private(set) var marginMomentPositionIsApproximate = false
    private(set) var marginMomentConductor: MarginMomentConductor?
    /// The Margin voice Add a Margin paused and kept (`Gate1AppModel+MarginVoiceHold.swift`, #1672).
    var marginVoiceHeldForRecording: HeldMarginVoice?
    private(set) var marginMomentClock = MarginMomentClock.media // media time, or narration time for text read aloud (#1577)
    /// Heard audio around streamed Margins, in temporary files only while a Margin can use it (#156, #652). Keyed by margin identity.
    var heardSourceWindows = HeardSourceWindowFiles(rootDirectory: HeardSourceWindowFiles.defaultRootDirectory)

    var activePlaybackIsPlaying: Bool {
        if playingImportedCommentary != nil { return importedCommentaryPhase.showsPause }
        if marginMomentConductor?.isPlayingVoice == true { return !marginMomentVoiceIsPaused }
        if ownMarginVoiceHasTransport { return !ownMarginVoiceIsPaused }
        return snapshot.skimBridgeState?.status == .playing || snapshot.status.isPlaybackActive
    }
    let quickAccess = QuickAccessFolderState() // the Quick Folder; its changes are relayed in init (#981)
    let libraryCollections = LibraryCollectionModel() // the Library's collection chips; relayed in init (#4343)
    let linkListArrival = LinkListArrivalState() // Paste & go's wait on a pasted link list and the Quick Folder's retries (#4683)
    let aiFollowSuggestionsModel = AIFollowSuggestionsModel() // shows the listener's AI suggested following (#4683)
    let goodParts = GoodPartsModel() // the "Find the good parts" sheet, observed by the sheet alone (#5475)
    let quoteLink = QuoteLinkArrival() // a quote link's card on the player, observed by the card alone (#6376)
    let aiFollowListsModel = AIFollowListsModel() // named collections the listener's AI made, waiting on Following (#5474)
    let notForMe = NotForMeHolder() // what the listener said Not for me to, kept on the phone (#4285)
    lazy var spokenNoteClean: SpokenNoteCleanCoordinator = { let made = SpokenNoteCleanCoordinator(); made.attach(self); return made }() // Shorter pauses for spoken notes (#4779)
    @Published var sourceImportProgressMessage: String?
    @Published var importInbox: [ImportInboxEntry] = []
    @Published var sourceLinksWaitingForNetwork = 0 // shared links left pending while offline (#1546)
    var safariOpenedShares = SafariOpenedShares() // Import Inbox rows waiting for Safari's share (#6533)
    @Published var requestedSettingsPage: SettingsPage? // "See why" asks Settings to show the Import Inbox (#4781)
    @Published var selectedProfileId = "phone-tablet-online"
    @Published var importTitle = ""
    @Published var importText = ""
    @Published var sourceLinkURL = ""
    @Published var followedSourceURL = ""
    @Published var followedSourceCandidates: [SourceCandidateEvidence] = []
    @Published var storedSourceFollowSuggestionCandidates: [SourceCandidateEvidence] = []
    var sourceFollowSuggestionItemId: String?
    var sourceFollowSuggestionCandidates: [SourceCandidateEvidence] {
        guard sourceFollowSuggestionItemId == selectedItem.id else { return [] }
        let row = libraryItems.first(where: { $0.id == selectedItem.id })
        guard !FollowedSourceMatching.isSourceAlreadyFollowed(
            sourceURL: row?.sourceURL, sourceTitle: row?.sourceTitle, sourceReference: row?.sourceReference,
            subscriptions: feedSubscriptions
        ) else { return [] }
        return FollowedSourceMatching.uniqueUnfollowedCandidates(storedSourceFollowSuggestionCandidates, subscriptions: feedSubscriptions)
    }
    @Published var followedSourceEntries: [FeedEntry] = [] { didSet { quickAccess.invalidateCandidates() } }
    @Published var feedSubscriptions: [FeedSubscription] = [] { didSet { quickAccess.invalidateCandidates(); listeningSignals.endListening() } }
    @Published var isRefreshingFollowedSources = false
    @Published var followingShows = FollowingShowsState() // Following's rows, entries and looked times (#1865)
    @Published var followedEntryImports = FollowedEntryImports() // Following fetches, and which ones a ▶ tap waits on (#5328)
    /// The latest Play now or Add and open from Following; any later open or start makes it stale (#2124).
    var followedPlayIntent = CurrentRequest(); var itemPlayIntent = ItemPlayIntent() // the second: a row's ▶ waiting for the page's Play (#5704)
    @Published var isFollowingSelectedSource = false
    @Published var sourceLinkGate = SourceLinkImportGate() // #2135: counts overlapping imports
    @Published var sourceLinkCandidateReview: SourceLinkCandidateReviewState?
    /// A private Google Doc the Add sheet shows the copy steps for, in place of its content (#2998).
    @Published var googleDocSteps: URL?
    /// The same steps as a sheet on the root view, from the later banner's Show how (#2998).
    @Published var googleDocStepsSheet: URL?
    /// Whether the Add sheet is up, so a private Doc found after it closed gets the banner instead of a page (#2998).
    var isAddSourceSheetShowing = false
    @Published var sourceLinkImportState = "idle"
    @Published var sourceLinkImportMessage: String?
    @Published var sourceLinkSafariOffer: OpenInSafariOffer? // #145, set in Gate1AppModel+PasteAndGo.swift
    @Published var selectedListeningEdition: ListeningEdition?
    @Published private(set) var isImportingReadLater = false
    let readwiseHighlightSync = ReadwiseHighlightSync()
    /// Margin Output (#492): every notes destination, its settings and its delivery loop.
    private(set) lazy var marginOutput = MarginOutputCoordinator(
        store: { [weak self] in self?.store },
        isRecording: { [weak self] in self?.snapshot.isRecording == true },
        recordGather: { [weak self] in self?.recordAutomaticMarginGather(ms: $0, sessions: $1, notes: $2) },
        databaseURLOverride: databaseURLOverride
    )
    @Published var listeningMapJSON = ""
    @Published var isGeneratingListeningMap = false
    @Published private(set) var localFoundationModelAvailability: LocalFoundationModelAvailability = .unavailable("Checking availability")
    @Published var skipUnit = TextSkipRule.resolved(stored: UserDefaults.standard.string(forKey: "skipUnit"))
    @Published var mediaSkipBackSeconds = Gate1AppModel.storedMediaSkipSeconds(forKey: "mediaSkipBackSeconds")
    @Published var mediaSkipForwardSeconds = Gate1AppModel.storedMediaSkipSeconds(forKey: "mediaSkipForwardSeconds")
    @Published var speechRate: Double = {
        let stored = UserDefaults.standard.double(forKey: "speechRate")
        let rawRate = stored == 0 ? 0.5 : stored
        return SpeechRateRule.quarterStepMultiplier(rawRate / 0.5) * 0.5
    }()
    @Published var mediaPlaybackRate: Double = {
        let stored = UserDefaults.standard.double(forKey: "mediaPlaybackRate")
        let rawRate = stored == 0 ? 1.0 : stored
        return SpeechRateRule.quarterStepMultiplier(rawRate)
    }()
    /// Settings' "Show “Mix with Other Audio”" (#6326): arms the player's per-item Mix toggle. Off by default.
    @Published var showsMixWithOtherAudioOption = MusicMixPreferences.keepsMusicPlaying(.standard)
    @Published var mixesWithOtherAudio = false
    /// The item the listener tapped Mix for (#6326); `applyMusicMixDecision` applies it when that item starts.
    @Published var mixChoice = PerItemMixChoice()
    @Published var lowersBackgroundAudio = false
    @Published var mixedPlaybackVolume = MusicMixPreferences.voiceLevel(.standard, maximum: Gate1AppModel.mixedPlaybackVolumeMaximum)
    @Published var podcastCacheLimitGB = PodcastCacheLimitGB(
        rawValue: UserDefaults.standard.integer(forKey: "podcastCacheLimitGB")
    )?.rawValue ?? PodcastCacheLimitGB.defaultValue.rawValue
    @Published var renderedSpeechCacheLimitMB = Gate1AppModel.storedRenderedSpeechCacheLimitMB()
    @Published var offlineStorageLimitGB = OfflineStorageBudget.allowedGigabytes.contains(
        UserDefaults.standard.integer(forKey: "offlineStorageLimitGB")
    ) ? UserDefaults.standard.integer(forKey: "offlineStorageLimitGB") : 5
    @Published private(set) var offlineStorageUsageDescription = "Calculating…"
    @Published var automaticAudioPreparationPolicy = AutomaticAudioPreparationPolicy(
        rawValue: UserDefaults.standard.string(forKey: "automaticAudioPreparationPolicy") ?? ""
    ) ?? .off
    @Published var automaticEpisodeMapPreparationPolicy = AutomaticEpisodeMapPreparationPolicy(
        rawValue: UserDefaults.standard.string(forKey: "automaticEpisodeMapPreparationPolicy") ?? ""
    ) ?? .off
    @Published var podcastDownloadRecords: [String: PodcastDownloadRecord] = [:]
    @Published var preparedTextAudioStatus = "Not started"
    @Published var onDeviceSpeechGenerationStatus = RenderedSpeechGenerationState.inactive.rawValue
    @Published var onDeviceSpeechGenerationStopReason: String?
    /// Why narration is in the iOS voice instead of the chosen one (I14); nil when it isn't.
    @Published var speechFallbackReason: SpeechFallbackReason?
    @Published var onDeviceSpeechGenerationProgress = RenderedSpeechGenerationProgress(
        completedChunks: 0,
        totalChunks: 0
    )
    @Published var isOnDeviceSpeechGenerationDelayed = false
    @Published var sourceTranscriptStatus = "Not started"
    @Published var speechVoiceOptions: [SpeechVoiceChoice] = []
    @Published var speechVoiceIdentifier = UserDefaults.standard.string(forKey: "speechVoiceIdentifier") ?? ""
    @Published var ttsVoiceSelection = AppTTSVoiceSelection(
        rawValue: UserDefaults.standard.string(forKey: "ttsVoiceSelection") ?? ""
    ) ?? .james
    @Published var ttsMode = UserDefaults.standard.string(forKey: "ttsMode") ?? "supertonic"
    @Published var isRenderingSupertonicPreview = false
    /// The Supertonic preview still rendering; playback, a Margin or a voice change makes it stale (#2125).
    var supertonicPreviewRequest = VoicePreviewRequest<SupertonicVoiceID>()
    @Published var providerProbeStatus = "Not checked"
    @Published private(set) var hasAcceptedCurrentTerms = SpokenMarginsTerms.hasAcceptedCurrentVersion()
        && SpokenMarginsTerms.hasBundledText()
    @Published private(set) var acceptedTermsVersion = SpokenMarginsTerms.acceptedVersion()
    @Published var isTermsOfUsePresented = false
    @Published var isHelpPresented = false
    /// Read from UserDefaults here, in the declaration, so a model built after a test writes the keys sees them.
    @Published var onboardingProgress = OnboardingProgress(
        storedSteps: UserDefaults.standard.stringArray(forKey: Gate1AppModel.onboardingStepsKey),
        storedStage: UserDefaults.standard.string(forKey: Gate1AppModel.guidedOnboardingStageKey),
        isCardDismissed: UserDefaults.standard.bool(forKey: Gate1AppModel.onboardingCardDismissedKey)
    )
    @Published var knownIssues = [
        "Physical-device product validation remains pending.",
        "Now Playing lock-screen controls require signed real-device validation.",
        "Source link, public podcast, and share-extension intake are experimental until they have their own human validation record."
    ]

    var engine: SessionEngine?
    var store: SQLiteSessionStore?
    /// The UI-test seed this launch still has to write; nil once written and for a normal launch. Written even when
    /// something opened the store before the root view bootstrapped the Library, else the last run's Library shows (#1175).
    var pendingUITestingSeed: UITestingLaunchSeed? = UITestingHooks.seed.runsAtLibraryBootstrap ? UITestingHooks.seed : nil
    lazy var listeningSignals = ListeningSignalsCoordinator(repository: { [weak self] in self?.store })
    var databaseURLOverride: URL?
    let gate2CompactControls: Gate2CompactControlController
    let localFoundationModelClient: any LocalFoundationModelClient
    let marginTidyProposer: MarginTidyProposer // #4339: one per app run, so a model rewrite is asked for once
    let streamingSpeechQueue = StreamingSpeechQueue(speech: SystemSpeechPlaybackClient())
    var speechPlaybackClient: AudioPlaybackClient?
    var sessionAudioPlaybackClient: AudioPlaybackClient?
    let supertonicModel = SupertonicModelFollower<SupertonicNarrationRenderer>(locate: { SupertonicAssetResolver.location() }, retire: { old in Task { await old.unload(removingGeneratedAudio: false) } }) // a download (#1820)
    var kittenRenderer: KittenNarrationRenderer? // bundled fallback voice, built on first use (#849)
    var preparedAudioCoordinator: PreparedAudioCoordinator?
    var currentSupertonicRenderSignature: TTSRenderSignature? { // older prepared chunks go first when space is needed (#281)
        didSet { if let digest = currentSupertonicRenderSignature?.digest, digest != oldValue?.digest { Task { [ledger = offlineStorageLedger] in _ = try? await ledger?.markSupersededPreparedChunks(currentSignatureDigest: digest) } } }
    }
    var renderedSpeechDiskCache: RenderedSpeechDiskCache?
    let sourceLinkResolver: LinkResolutionClient?
    let sourceLinkHandoffStore: SourceLinkHandoffStore?
    let browserTextHandoffStore: Gate5BrowserTextHandoffStore?
    let audioPlaybackClientOverride: AudioPlaybackClient?
    var mediaPlaybackClient: AVPlayerStreamPlaybackClient?
    var podcastDownloadCoordinator: PodcastDownloadCoordinator?
    /// Shared by the podcast downloader and the pre-play offline check (#779).
    let connectivity = ConnectivityMonitor()
    var requestedPodcastTransportReplacements: Set<String> = []
    var offlineStorageLedger: OfflineStorageLedger?
    /// Settings › Voices (#1819); created on first use by `requireVoiceDownloads()`.
    var voiceDownloadsModel: VoiceDownloadsModel?
    private var localSourceImporter: LocalSourceImporter?
    var followedSourceCoordinator: FollowedSourceCoordinator?
    /// A fresh install: the Library was empty before the welcome sample was added (B1 drawer).
    var libraryWasEmptyAtLaunch = false
    let launchLibraryRead = LaunchLibraryRead() // a cold launch reads the Library off the main thread (#3752)
    var readablePageExtractor: any ReadablePageExtracting = AppOwnedReadablePageExtractor() // tests replace it (#223)
    let sharedLinkVoiceover = SharedLinkVoiceover() // tests replace its page fetch (#810)
    var followDiscovery = FollowDiscoveryState() // suggestion checks, shared discoveries and their cooldown (#2653)
    @Published var followOffers: [String: FollowOffer] = [:]
    var guidedOnboardingCoordinator: GuidedOnboardingCoordinator?
    private let recordingClientOverride: RecordingClient?
    let microphoneAccess: MarginMicrophoneAccess
    let sourceTranscriptionClient: SourceTranscriptionClient
    let publisherTranscriptHold = PublisherTranscriptHold()
    let interjectionTranscriptionHandler: InterjectionTranscriptionHandler
    let alignedInterjectionTranscriptionHandler: AlignedInterjectionTranscriptionHandler?
    let preparedTextAudioPrewarmHandler: PreparedTextAudioPrewarmHandler?
    let shareMarginSilenceAnalysisHandler: ShareMarginSilenceAnalysisHandler
    let shareMarginAudioCleanupHandler: ShareMarginAudioCleanupHandler
    let trashUndoDismissDelay: Duration
    var activeItemId = "item-pill"
    private var playbackProgressTask: Task<Void, Never>?
    let sleepTimerFade = SleepTimerFadeController() // the timer's ticker, fade and cue; its functions are in Gate1AppModel+SleepTimer.swift (#1979)
    let footnoteMediaChime = FootnoteMediaChimeController() // a prepared file's footnotes; Gate1AppModel+FootnoteMediaChime.swift (#3777)
    var onDeviceSpeechGenerationDelayTask: Task<Void, Never>?
    var trashUndoDismissTask: Task<Void, Never>?
    /// Background time while on-device narration starts, on every path into "starting" (#854).
    private lazy var narrationStartupProtection = NarrationStartupProtection(
        begin: NarrationStartupBackgroundTime.begin,
        record: { [weak self] kind, fields in self?.recordDeveloperDiagnostic(kind, fields) },
        outcomeChanged: { [weak self] in self?.diagnostics["textAudioBackgroundStartup"] = $0.rawValue }
    )
    /// Background time over each seam between two chunks of on-device narration (#540).
    lazy var handOverBackgroundHold = HandOverBackgroundHold(
        begin: NarrationStartupBackgroundTime.begin,
        record: { [weak self] kind, fields in self?.recordDeveloperDiagnostic(kind, fields) }
    )
    #if canImport(AVFoundation)
    var preparingLocalAudioMapItems: [String: Bool] = [:] // a summary pass in flight → another was asked for meanwhile (#2255)
    #endif
    var sharedMarginOffers = SharedMarginOfferQueue()
    var reviewPlaces = ReviewReturnPlaces() // the place a "Review new Margins" owes the listener, kept across launches (#474)
    var sharedMarginReturn = SharedMarginReturnClaim() // who owes the source back after a shared Margin (#997)
    var importedCommentaryAutoPlayTask: Task<Void, Never>?
    let bulkSharePreparation = BulkPreparationRun() // the "Prepare All Included" run and its stale-work rule (#969)
    var shouldForceFirstSharedSourceMissForUITesting = UITestingHooks.forcesFirstSharedSourceMiss
    private var textAudioPrewarmTasks: [String: Task<Void, Never>] = [:]
    let libraryAudioLoop = LibraryAudioPreparationLoop() // the foreground loop, its render gate and turns (#281, #534, #995)
    var libraryAudioPreparingItemId: String? { get { libraryAudioLoop.turns.preparingItemId } set { libraryAudioLoop.turns.preparingItemId = newValue } }
    lazy var episodeMapPreparer = EpisodeMapPreparer(host: self) // private episode map preparation: task, status, pending request (#957)
    lazy var textSceneMapPreparer = TextSceneMapPreparer(host: self) // on-device scene summaries for an article or PDF (#3450)
    var backgroundPreparationPlanner = BackgroundPreparationPlanner()
    var sourceImportTask: Task<Void, Never>?
    var offlineServicesStartupTasks: [Task<Void, Never>] = [] // `startOfflineServices`; cancelled with the model (#2195)
    var liveSpeechFallbackItemIds: Set<String> = []
    var suppressedAutomaticAudioPreparationItemIds = Set(UserDefaults.standard.stringArray(forKey: Gate1AppModel.suppressedAudioPreparationItemIdsKey) ?? [])
    var startupAudioPreparation = StartupAudioPreparationState() // pending, failed and cooling-down items (#2653)
    var pendingHandoffDrainGate = RunAgainGate(), followedSourceRefreshGate = RunAgainGate() // a request during a pass makes it go round again (#2136)
    let followedSourcePassEnd = PassEndWaiters() // a pull refused by a running pass waits for its end (#4955)
    /// Browser-text payloads one path is importing now; the link open and the drain both suspend, so each skips what the other holds (#2510).
    var browserTextPayloadsInFlight = Set<String>()
    weak var firstRunArrivalSink: (any FirstRunArrivalSink)? // the first-run pick's claim on what arrives at a first launch (#5626)
    let pendingHandoffNetworkRetry = PendingHandoffNetworkRetry()
    /// Connection failures per pending link while online; the third fails the link instead of waiting (#5640).
    let pendingHandoffOnlineFailures = PendingHandoffOnlineFailures()
    private var pendingAutoPlayQueue = Gate1PlaybackAutoplayQueue()
    var completedStreamingTurnIds: Set<String> = []
    @Published var pendingSourceContextInterjectionIds: Set<String> = []
    let sourceWindowJobQueue = SourceWindowJobQueue()
    lazy var importedPodcastPlacement = makeImportedPodcastPlacementCoordinator() // placing shared podcast Margins and the transcript slot (#1015)
    var deferredPodcastPlacementURLs: [String: URL] = [:] // see Gate1AppModel+PodcastPlacementDeferral (#914)
    lazy var friendMarginWords = FriendMarginWords() // friends' voice Margins written out on this phone (#6155)
    lazy var streamedPodcastLandmarks = makeStreamedPodcastLandmarks() // friends' Margins placed in a streamed copy (#6017)
    var importedPodcastRecipientLocalURLs: [String: URL] = [:]
    var pendingTermsVoiceSelection: AppTTSVoiceSelection?
    var pendingPlaybackAfterTerms: PendingPlaybackAfterTerms? { didSet { termsHeldStart = nil } } // a new or answered sheet drops an older held tap (#6762)
    var termsHeldStart: TermsHeldStart?
    private let preparedTextAudioStarterDurationMs = 30_000
    static let startupAudioChunkCount = LibraryRowBuilder.startupAudioChunkCount
    var preparationSeams = PreparationPassSeams()
    var isWaitingOutPreparationHeat = false // the foreground loop sleeps until the phone cools (#905)
    static let lastPreparedAudioNoticeDateKey = AudioPreparationQueueProjection.lastNoticeDateDefaultsKey
    let sourceWindowContextBeforeMs = SourceAnchorContextResolver.windowBeforeMs
    let sourceWindowContextAfterMs = SourceAnchorContextResolver.windowAfterMs
    #if canImport(AVFoundation)
    let speechPreviewVoice = SpeechPreviewVoice()
    var supertonicPreviewPlayer: AVAudioPlayer?
    var supertonicPreviewURL: URL?
    #endif
    let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()

    static func availableSpeechVoiceOptions() -> [SpeechVoiceChoice] {
        #if canImport(AVFoundation)
        // `AVSpeechSynthesisVoice.speechVoices()` can crash inside the iOS
        // Simulator's AXSpeech process while XCTest is attaching. The system
        // default voice still works there, so do not cross that unstable
        // framework boundary on Simulator. Real devices retain the complete
        // installed-voice picker.
        guard supportsSpeechVoiceEnumeration else { return [] }
        return AVSpeechSynthesisVoice.speechVoices()
            .sorted { lhs, rhs in
                if lhs.language == rhs.language {
                    return lhs.name < rhs.name
                }
                return lhs.language < rhs.language
            }
            .map { voice in
                SpeechVoiceChoice(
                    id: voice.identifier,
                    name: voice.name,
                    language: voice.language,
                    quality: voiceQualityName(voice)
                )
            }
        #else
        return []
        #endif
    }

    init(
        sourceLinkResolver: LinkResolutionClient? = nil,
        sourceLinkHandoffStore: SourceLinkHandoffStore? = nil,
        browserTextHandoffStore: Gate5BrowserTextHandoffStore? = nil,
        audioPlaybackClient: AudioPlaybackClient? = nil,
        recordingClient: RecordingClient? = nil,
        microphonePermissionRequest: (() async -> Bool)? = nil,
        microphonePermissionStatus: (() -> PermissionPromptStatus)? = nil,
        sourceTranscriptionClient: SourceTranscriptionClient = SystemSourceTranscriptionClient(),
        interjectionTranscriptionHandler: InterjectionTranscriptionHandler? = nil,
        alignedInterjectionTranscriptionHandler: AlignedInterjectionTranscriptionHandler? = nil,
        preparedTextAudioPrewarmHandler: PreparedTextAudioPrewarmHandler? = nil,
        shareMarginSilenceAnalysisHandler: ShareMarginSilenceAnalysisHandler? = nil,
        shareMarginAudioCleanupHandler: ShareMarginAudioCleanupHandler? = nil,
        gate2CompactControls: Gate2CompactControlController = Gate2CompactControlController(),
        localFoundationModelClient: any LocalFoundationModelClient = AppleFoundationModelClient(),
        databaseURLOverride: URL? = nil,
        trashUndoDismissDelay: Duration = .seconds(5)
    ) {
        self.sourceLinkResolver = sourceLinkResolver ?? UITestingHooks.ambiguousSourceLinkResolver
        self.sourceLinkHandoffStore = sourceLinkHandoffStore
        self.browserTextHandoffStore = browserTextHandoffStore
        self.audioPlaybackClientOverride = audioPlaybackClient
        self.recordingClientOverride = recordingClient
        self.microphoneAccess = MarginMicrophoneAccess(recorderInjected: recordingClient != nil, request: microphonePermissionRequest, status: microphonePermissionStatus)
        self.sourceTranscriptionClient = sourceTranscriptionClient
        self.gate2CompactControls = gate2CompactControls
        self.localFoundationModelClient = UITestingHooks.localFoundationModelClient ?? localFoundationModelClient
        self.marginTidyProposer = .forApp(client: UITestingHooks.localFoundationModelClient ?? localFoundationModelClient)
        self.databaseURLOverride = databaseURLOverride
        self.trashUndoDismissDelay = trashUndoDismissDelay
        if let interjectionTranscriptionHandler {
            self.interjectionTranscriptionHandler = interjectionTranscriptionHandler
            self.alignedInterjectionTranscriptionHandler = alignedInterjectionTranscriptionHandler
        } else {
            let transcriptionClient = SystemSpeechTranscriptionClient()
            self.interjectionTranscriptionHandler = { audioPath in
                try await transcriptionClient.transcribe(audioPath: audioPath, for: .playerMargin)
            }
            self.alignedInterjectionTranscriptionHandler = alignedInterjectionTranscriptionHandler ?? UITestingHooks.heardWords { audioPath in
                try await transcriptionClient.transcribeAligned(audioPath: audioPath, for: .playerMargin)
            }
        }
        self.preparedTextAudioPrewarmHandler = preparedTextAudioPrewarmHandler
        self.shareMarginSilenceAnalysisHandler = shareMarginSilenceAnalysisHandler ?? UITestingHooks.pauseAnalysis { sourceURL, aligned in
            try InterjectionSilenceDetector.proposePauseEdits(
                sourceURL: sourceURL,
                alignedTranscript: aligned
            )
        }
        self.shareMarginAudioCleanupHandler = shareMarginAudioCleanupHandler ?? { sourceURL, destinationURL, decisions in
            try await InterjectionAudioCleanupRenderer.render(
                sourceURL: sourceURL,
                destinationURL: destinationURL,
                decisions: decisions
            )
        }
        localFoundationModelAvailability = localFoundationModelClient.availability()
        migrateTTSSettingsIfNeeded()
        if UITestingHooks.suppressesFirstRun {
            speechVoiceIdentifier = ""
            UserDefaults.standard.removeObject(forKey: "speechVoiceIdentifier")
            if let testRate = UITestingHooks.speechRate {
                speechRate = testRate
                UserDefaults.standard.set(testRate, forKey: "speechRate")
            }
            if UITestingHooks.usesSupertonic {
                SpokenMarginsTerms.recordAcceptance()
                ttsVoiceSelection = .james
                UserDefaults.standard.set(ttsVoiceSelection.rawValue, forKey: "ttsVoiceSelection")
            } else {
                // UI routes share a simulator preferences domain. Keep a route
                // that explicitly exercises Supertonic from changing the voice
                // used by later system-speech routes.
                ttsVoiceSelection = .system
                UserDefaults.standard.set(ttsVoiceSelection.rawValue, forKey: "ttsVoiceSelection")
                // The route explicitly chooses system speech, including on a
                // fresh simulator whose migration queued a Supertonic choice.
                UserDefaults.standard.removeObject(forKey: Self.supertonicVoicePendingTermsKey)
            }
        }
        enforceTermsGateForStoredVoice()
        UserDefaults.standard.removeObject(forKey: "aiExecutionMode")
        // The system voice catalog is loaded when Settings appears. Eager
        // enumeration here can block app launch while TextToSpeech services
        // are still starting, and the catalog is not needed on other screens.
        sanitizeTTSMode()
        settingsValueChanged()
        wireQuickAccessFolder()
        wireLibraryCollections()
        refreshQuickAccessFolder()
        streamingSpeechQueue.onTurnDrained = { [weak self] turnId in
            self?.finishStreamingTurnIfReady(turnId)
        }
        streamingSpeechQueue.onPlaybackObservation = { [weak self] observation in
            self?.applyStreamingSpeechObservation(observation)
        }
        #if canImport(BackgroundTasks) && canImport(UIKit)
        AudioPreparationBackgroundController.shared.install { [weak self] in
            await self?.performBackgroundPreparationPass() ?? .finished
        } drainEnded: { [weak self] in self?.libraryAudioBackgroundDrainEnded() }
        #endif
    }

    private func migrateTTSSettingsIfNeeded() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: Self.supertonicTTSMigrationKey) else {
            synchronizeTTSModeFromSelection()
            return
        }

        // This is intentionally a one-way pre-1.0 migration. Legacy experimental
        // and system-only modes all move to the default voice (James; Phonon on a fresh install, #2858);
        // the prior Apple voice identifier remains available for fallback.
        ttsVoiceSelection = AppTTSVoiceSelection(choice: chooseFirstRunVoice(defaults: defaults))
        ttsMode = "supertonic"
        defaults.set(ttsVoiceSelection.rawValue, forKey: "ttsVoiceSelection")
        defaults.set(ttsMode, forKey: "ttsMode")
        defaults.set(true, forKey: Self.supertonicTTSMigrationKey)
    }

    private func synchronizeTTSModeFromSelection() {
        ttsMode = ttsVoiceSelection == .system ? "systemImmediate" : "supertonic"
    }

    private func enforceTermsGateForStoredVoice() {
        let defaults = UserDefaults.standard
        hasAcceptedCurrentTerms = SpokenMarginsTerms.hasAcceptedCurrentVersion()
            && SpokenMarginsTerms.hasBundledText()
        acceptedTermsVersion = SpokenMarginsTerms.acceptedVersion()
        if hasAcceptedCurrentTerms {
            defaults.removeObject(forKey: Self.supertonicVoicePendingTermsKey)
            return
        }
        if ttsVoiceSelection.isOnDeviceVoice {
            pendingTermsVoiceSelection = ttsVoiceSelection
            defaults.set(ttsVoiceSelection.rawValue, forKey: Self.supertonicVoicePendingTermsKey)
        } else if let rawValue = defaults.string(forKey: Self.supertonicVoicePendingTermsKey),
                  let pendingVoice = AppTTSVoiceSelection(rawValue: rawValue),
                  pendingVoice.isOnDeviceVoice {
            pendingTermsVoiceSelection = pendingVoice
        }
        guard pendingTermsVoiceSelection != nil else { return }
        ttsVoiceSelection = .system
        synchronizeTTSModeFromSelection()
        defaults.set(ttsVoiceSelection.rawValue, forKey: "ttsVoiceSelection")
        defaults.set(ttsMode, forKey: "ttsMode")
    }

    var termsAcceptanceDescription: String {
        if hasAcceptedCurrentTerms {
            return "Accepted version \(SpokenMarginsTerms.currentVersion)"
        }
        if let acceptedTermsVersion {
            return "Version \(acceptedTermsVersion) expired"
        }
        return "Not accepted · iOS voice only"
    }

    func acceptCurrentTermsAndEnableOnDeviceVoice() {
        guard SpokenMarginsTerms.hasBundledText() else {
            pendingTermsVoiceSelection = nil; pendingPlaybackAfterTerms = nil // a stale play would hold Done's first listen back (#5547)
            isTermsOfUsePresented = false
            ttsVoiceSelection = .system
            saveSpeechSettings()
            reportFailure(SpokenMarginsTermsError.bundledTermsUnavailable, context: "Terms acceptance failed")
            return
        }
        let pendingPlayback = takePendingPlaybackAfterTerms()
        SpokenMarginsTerms.recordAcceptance()
        hasAcceptedCurrentTerms = true
        acceptedTermsVersion = SpokenMarginsTerms.currentVersion
        isTermsOfUsePresented = false
        ttsVoiceSelection = pendingTermsVoiceSelection ?? .james
        pendingTermsVoiceSelection = nil
        UserDefaults.standard.removeObject(forKey: Self.supertonicVoicePendingTermsKey)
        saveSpeechSettings()
        if let engine {
            snapshot = (try? engine.stopPlayback()) ?? snapshot
            refreshSelectedItemInBackground() // only chapter lists are read below, and a stop doesn't change them
        }
        _ = rebuildEngineForCurrentSettings()
        diagnostics["termsAcceptedVersion"] = SpokenMarginsTerms.currentVersion
        confirmTermsAccepted()
        continuePlaybackAfterTerms(pendingPlayback)
    }

    func declineCurrentTerms() {
        let pendingPlayback = takePendingPlaybackAfterTerms()
        pendingTermsVoiceSelection = nil
        UserDefaults.standard.removeObject(forKey: Self.supertonicVoicePendingTermsKey)
        isTermsOfUsePresented = false
        ttsVoiceSelection = .system
        saveSpeechSettings()
        reportSuccess("The iOS system voice remains enabled.")
        continuePlaybackAfterTerms(pendingPlayback)
    }

    var aiSummaryExperienceAvailable: Bool {
        localFoundationModelAvailable
    }

    var canGenerateListeningMap: Bool {
        guard selectedItem.chapters.isEmpty,
              selectedItem.mediaChapters.isEmpty,
              selectedItem.listeningMapScenes.isEmpty else { return false }
        guard let item = try? store?.loadItemSummary(id: activeItemId) else { return false } // a summary: SwiftUI asks this often, and only `media` is needed (#2508)
        return item.media?.sourceType == .nativeMediaFile
            || item.media?.sourceType == .remoteStream
            || item.media == nil
    }

    var listeningMapGenerationAvailabilityDescription: String {
        // An episode with publisher chapters gets its summaries from the Chapters card (#2060): Advanced says nothing.
        if selectedItem.isNativeAudio, !selectedItem.publisherMediaChapters.isEmpty { return "" }
        if !selectedItem.listeningMapScenes.isEmpty {
            return selectedItem.listeningMapAvailabilityDescription
        }
        if !selectedItem.mediaChapters.isEmpty {
            return "This podcast already includes publisher chapters. A generated Listening Map is unnecessary."
        }
        if !selectedItem.chapters.isEmpty {
            return "This \(selectedItem.sourceNoun.inSentence) already has a Listening Map."
        }
        guard let item = try? store?.loadItemSummary(id: activeItemId) else {
            return "Listening Map generation is unavailable."
        }
        if item.media != nil {
            return "Prepare a private episode fingerprint map. Supported iOS 26 devices also generate on-device scene summaries."
        }
        return "Listening Map generation is unavailable."
    }

    static let supportedMediaSkipSeconds = MediaSkipRule.supportedSeconds
    static let supportedPodcastCacheLimitsGB = PodcastCacheLimitGB.allCases.map(\.rawValue)
    static let supportedRenderedSpeechCacheLimitsMB = [128, 256, 512, 1_024]

    private static func storedMediaSkipSeconds(forKey key: String) -> Int {
        MediaSkipRule.validated(UserDefaults.standard.integer(forKey: key))
    }

    private static func storedRenderedSpeechCacheLimitMB() -> Int {
        let value = UserDefaults.standard.integer(forKey: "renderedSpeechCacheLimitMB")
        return supportedRenderedSpeechCacheLimitsMB.contains(value) ? value : 256
    }

    deinit {
        navigationRefreshTask?.cancel()
        playbackProgressTask?.cancel()
        onDeviceSpeechGenerationDelayTask?.cancel()
        trashUndoDismissTask?.cancel()
        textAudioPrewarmTasks.values.forEach { $0.cancel() }
        libraryAudioLoop.cancelOnly()
        sourceImportTask?.cancel()
        importedCommentaryAutoPlayTask?.cancel()
        bulkSharePreparation.cancelOnly()
        offlineServicesStartupTasks.forEach { $0.cancel() }
    }

    func reconcilePlaybackProgressTicker() {
        if snapshot.status.isPlaybackActive {
            startPlaybackProgressTicker()
        } else {
            stopPlaybackProgressTicker()
        }
    }

    private func startPlaybackProgressTicker() {
        guard playbackProgressTask == nil else { return }
        playbackProgressTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 500_000_000)
                await MainActor.run { self?.hangTelemetry.labels.scoped("playbackTick") { self?.tickPlaybackProgress() } } // a stuck tick holds play at starting (#2255)
            }
        }
    }

    /// One progress tick. The start cue (#357) also calls it to check the player before its chime.
    func tickPlaybackProgress() {
        guard snapshot.status.isPlaybackActive else { stopPlaybackProgressTicker(); return }
        guard let engine = self.engine else { return }
        do {
            self.synchronizeStreamingSpeechAnchorIfNeeded()
            let previousSnapshot = self.snapshot
            let previousStatus = self.snapshot.status
            let previousTargetId = self.snapshot.targetId
            let previousEngagementProgress = self.snapshot.currentPlaybackProgressPercent
            let updated = self.snapshotReflectingTextAudioPrewarmStatus(
                try engine.syncPlaybackProgress(coalescingWrites: true),
                itemId: self.activeItemId
            )
            self.recordMediaSeekEvidence(from: engine)
            let completedCurrentAudio = previousStatus.isPlaybackActive &&
                updated.status == .paused &&
                previousTargetId == updated.targetId &&
                updated.currentPlaybackProgressPercent >= ItemFinishedRule.atEndPercent
            if updated != self.snapshot {
                self.snapshot = updated
            }
            self.listeningSignals.playbackProgress(itemId: updated.itemId, status: updated.status, transport: engine.currentPlaybackTransportState())
            self.updateNarrationVoiceNotice()
            if SourceFollowSuggestionPolicy.crossedEngagementThreshold(
                previous: previousEngagementProgress, current: updated.currentPlaybackProgressPercent
            ),
               let itemId = updated.itemId,
               let store = self.store {
                self.offerFollowSuggestionIfEligible(itemId: itemId, store: store)
            }
            self.reconcileImportedCommentary(previous: previousSnapshot, current: updated); self.observeLinkNoteCrossing(previous: previousSnapshot, current: updated) // a quote link's note reached: its silent card (#6505)
            self.endQuietListenIfReachedEnd(updated) // after the gate above, so nothing sounds as it ends (#5689)
            self.observeMarginMoment(updated); self.observeFootnoteMediaChime(updated); self.observeDraftChanges(updated) // footnote chime (#3777); a changes run's hop (#6006)
            let playedPendingTurn = self.playPendingTurnIfReady(completedCurrentAudio: completedCurrentAudio)
            if completedCurrentAudio && !playedPendingTurn {
                self.closeCompletedSessionIfReady()
            }
        } catch {
            self.diagnostics["playbackProgressSyncError"] = SafeErrorText.describe(error)
        }
    }

    private func stopPlaybackProgressTicker() {
        playbackProgressTask?.cancel()
        playbackProgressTask = nil
        listeningSignals.endListening()
    }

    func syncPlaybackProgressForLifecycle(refreshingItem: Bool = true) {
        do { try engine?.saveHeldPlace() } catch { diagnostics["playbackLifecycleSyncError"] = SafeErrorText.describe(error) } // #7198
        guard snapshot.status.isPlaybackActive, let engine else { return }
        do {
            synchronizeStreamingSpeechAnchorIfNeeded()
            let previousStatus = snapshot.status
            let previousTargetId = snapshot.targetId
            let updated = snapshotReflectingTextAudioPrewarmStatus(
                try hangTelemetry.labels.scoped("lifecycleSync") { try engine.syncPlaybackProgress() },
                itemId: activeItemId
            )
            recordMediaSeekEvidence(from: engine)
            let completedCurrentAudio = previousStatus.isPlaybackActive &&
                updated.status == .paused &&
                previousTargetId == updated.targetId &&
                updated.currentPlaybackProgressPercent >= ItemFinishedRule.atEndPercent
            if updated != snapshot {
                snapshot = updated
            }
            endQuietListenIfReachedEnd(updated) // the ticker may stop on this sync, so the end clears off here too (#5689)
            let playedPendingTurn = playPendingTurnIfReady(completedCurrentAudio: completedCurrentAudio)
            if completedCurrentAudio && !playedPendingTurn {
                closeCompletedSessionIfReady()
            }
            if completedCurrentAudio { refreshSelectedItem() } else if refreshingItem { refreshSelectedItemInBackground() } // a finished session is read by the next tap (#2505)
            diagnostics["playbackLifecycleSync"] = "saved"
        } catch {
            diagnostics["playbackLifecycleSyncError"] = SafeErrorText.describe(error)
        }
    }

    func refreshLockScreenSurfacesForLifecycle() {
        gate2CompactControls.reconcileLiveActivities()
        diagnostics["lockScreenLifecycleRefresh"] = snapshot.targetType ?? "none"
    }

    func handleAppBecameInactiveOrBackground(entersBackground: Bool = false) {
        if entersBackground { compactBeginContext.appEnteredBackground(at: Date()); narrationStartupProtection.appEnteredBackground(); hangTelemetry.setForeground(false) }; reconcileNarrationOwnership(trigger: entersBackground ? "background" : "inactive")
        marginOutput.finishBeforeBackground(); readwiseHighlightSync.stop()
        OnDeviceVoiceGovernor.app.setAppBackgrounded(true) // every on-device voice is paced while away (#1679)
        syncPlaybackProgressForLifecycle(refreshingItem: false) // saves the position; re-reading the item decoded a mapped transcript on main as iOS waited, unseen (#2184)
        refreshLockScreenSurfacesForLifecycle()
        scheduleAutomaticAudioPreparationIfNeeded(); if entersBackground { replyBoxes.appLeftFront(); clubs.appLeftFront() } // a reply-box check never runs away from the front (#4675)
    }

    private func reflectTextAudioPrewarmStatusIfActive(itemId: String) {
        let updated = snapshotReflectingTextAudioPrewarmStatus(snapshot, itemId: itemId)
        guard updated != snapshot else { return }
        snapshot = updated
    }

    private func snapshotReflectingTextAudioPrewarmStatus(_ snapshot: SessionSnapshot, itemId: String) -> SessionSnapshot {
        guard textAudioPrewarmTasks[itemId] != nil else { return snapshot }
        guard snapshot.preparedTextAudioStatus == nil || snapshot.preparedTextAudioStatus == "live_fallback" else { return snapshot }
        var updated = snapshot
        updated.preparedTextAudioStatus = "rendering"
        return updated
    }

    func handleAppBecameActive() {
        startHangTelemetry(); narrationStartupProtection.appEnteredForeground(); reconcileNarrationOwnership(trigger: "foreground")
        openReadyListeningEdition()
        marginOutput.start(); readwiseHighlightSync.start { [weak self] in self?.store }
        OnDeviceVoiceGovernor.app.setAppBackgrounded(false)
        let refreshedAvailability = localFoundationModelClient.availability() // the model is optional: a change in it never stops listening or recording (#6384)
        if refreshedAvailability != localFoundationModelAvailability, let applyChange = onDeviceModelAvailabilityChange(to: refreshedAvailability) {
            localFoundationModelAvailability = refreshedAvailability
            diagnostics["localFoundationModelAvailability"] = refreshedAvailability.description
            applyChange()
        }
        syncPlaybackProgressForLifecycle()
        gate2CompactControls.reconcileLiveActivities()
        linkListArrival.releaseHeldHandoffFiles() // a saved link list that failed online earlier gets its next try now
        importPendingSourceLinkHandoffs()
        backgroundRefresh.requestAnnouncement() // the reload that publishes also announces audio that finished while away and schedules audio and episode-map preparation (they walk the fresh rows)
        refreshLibraryRowsInBackground(mustPublish: true)
        if canPrepareLibraryAudio { startForegroundAudioPreparationIfNeeded() } // a background task may have ended while the app was away (#534)
        refreshQuickAddFeed(force: false, trigger: .foreground); replyBoxes.appBecameActive(); clubs.appBecameActive() // answers through share links and club posts, at most every 2 minutes (#4675, #1799)
    }

    func clearReproducibleOfflineAudio() {
        guard let ledger = offlineStorageLedger else { return }
        Task { [weak self, renderedSpeechDiskCache = self.renderedSpeechDiskCache] in
            do {
                let bytes = try await ledger.clearReproducibleAudio(renderedSpeechCache: renderedSpeechDiskCache)
                await MainActor.run {
                    self?.reportConfirmation("Cleared \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)) of reproducible offline audio.")
                    self?.tryRefreshOfflineStorageUsage()
                }
            } catch {
                await MainActor.run { self?.reportFailure(error, context: "Offline audio clear failed") }
            }
        }
    }

    var marginScopeItems: [LibraryItemRow] {
        let ids = Set(marginRows.map { $0.interjection.itemId } + sharedMarginRows.compactMap { $0.layer.itemId } + [selectedItem.id])
        return libraryItems.filter { ids.contains($0.id) }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    var visiblePrivateMarginRows: [MarginRow] {
        marginRows.filter { row in
            let matchesFilter: Bool
            switch marginCollectionQuery.filter {
            case .all: matchesFilter = true
            case .starred: matchesFilter = row.interjection.isStarredForSharing == true
            case .attention: matchesFilter = row.needsAttention
            case .shared: matchesFilter = false
            }
            return matchesFilter && marginCollectionQuery.includes(itemID: row.interjection.itemId) && marginCollectionQuery.matches([row.fullText, row.itemTitle])
        }
    }

    var visibleSharedMarginRows: [SharedMarginRow] {
        guard marginCollectionQuery.filter == .shared else { return [] }
        return sharedMarginRows.filter {
            marginCollectionQuery.includes(itemID: $0.layer.itemId) && marginCollectionQuery.matches([$0.interjection.shownTranscript, $0.itemTitle, $0.collectionLabel])
        }
    }

    /// Opens the Margin a notes-folder link names (#171).
    func openMargin(_ link: MarginDeepLink) {
        bootstrapLibraryIfNeeded() // A cold launch from the link can arrive before the root view loads the Library.
        let matches = { (row: MarginRow) in row.interjection.sessionId == link.sessionId && row.interjection.id == link.marginId }
        if !marginRows.contains(where: matches) { refreshMarginRows() }
        guard let row = marginRows.first(where: matches) else { return reportFailure("This Margin is no longer in your Library.") }
        openMarginInTimeline(row)
    }

    func openMarginInTimeline(_ row: MarginRow) {
        guard !rejectNavigationOrSessionMutationWhileRecording("open_margin_timeline") else { return }
        let opening = MarginTimelineOpening.decide(
            loadedSessionID: snapshot.sessionId, marginSessionID: row.interjection.sessionId, loadedSessionIsPlaying: activePlaybackIsPlaying)
        if opening == .keepNowPlaying {
            reportWarning("This Margin belongs to another session. Now Playing was left unchanged.")
            diagnostics["marginTimelineNavigation"] = "blocked_active_session_replacement"
            return
        }
        do {
            let store = try requireStore()
            if opening == .openMarginSession {
                guard let session = try store.loadSession(id: row.interjection.sessionId) else { throw SessionKitError.persistenceFailed("margin_session_missing") }
                openSession(session) // A paused session (#638) is saved and stopped there, never played.
                guard snapshot.sessionId == session.id else { return } // openSession reported why.
            }
            requestedTimelineFocusMarginID = row.id
            screen = .timeline
        } catch {
            reportFailure(error, context: "Open Margin failed")
        }
    }

    @discardableResult
    func playMarginMoment(_ row: MarginRow, loaded: MarginMomentLoad? = nil) -> Bool {
        guard !rejectNavigationOrSessionMutationWhileRecording("play_margin_moment") else { return false }
        let previousItemID = snapshot.itemId
        do {
            let store = try requireStore()
            // A tap passes what it read off the main thread (MarginMomentTap); other callers read here (#2505).
            let load = try loaded ?? MarginMomentLoad.read(row: row, store: store) { try loadItemDetail(id: $0, store: store) }
            let (session, interjection, detail) = (load.target.session, load.target.interjection, load.detail)
            if engine == nil { installEngine(try makeEngine(store: store)) }
            guard let engine else { return false }
            if blockOfflineEpisodeStart(itemId: session.itemId) { return false }
            // URL registration is separate from selection; the engine owns exact
            // target validation and the reversible playback transaction.
            try prepareSourceMediaPlayback(itemId: session.itemId)
            endMarginMoment()
            if previousItemID != session.itemId { applyMusicMixDecision(at: "margin_moment", itemId: session.itemId) } // before the audio plays (#4677)
            snapshot = try playAnchorAtShownRate(interjection, engine: engine)
            streamingSpeechQueue.relinquishToCanonicalPlayback()
            stopInterjectionAudioPlayback()
            activeItemId = session.itemId
            selectedItem = detail
            startMarginMomentIfSpoken(interjection, store: store)
            screen = .playback
            playbackOpening.requestNow(itemId: session.itemId)
            showNowRequests += 1
            lastError = nil
            return true
        } catch {
            if let engine { snapshot = engine.snapshot }
            if let previousItemID { podcastDownloadCoordinator?.configureActiveItem(previousItemID) }
            reportFailure(error, context: "Could not play this Margin's position")
            return false
        }
    }

    /// Runs `sequence` through the conductor: a Margin moment (#159) or a review of new Margins (#474). `listening`
    /// starts it already listening (#1538): no lead-in, no seek, only Margins after the current position play.
    func startMarginMoment(
        sequence: MarginMomentSequence,
        voiceURLs: [String: URL],
        title: String,
        isApproximate: Bool,
        listening: Bool = false,
        clock: MarginMomentClock = .media
    ) {
        marginMomentClock = clock; endDraftChanges("margin_moment") // a moment ends a "Hear what changed" run (#6006)
        silentMarginLanding = nil // a moment takes the silent Margin's card (#4934)
        let conductor = MarginMomentConductor(
            sequence: sequence,
            source: .init(
                pause: { [weak self] in self?.pause() },
                resume: { [weak self] in self?.resumePlayback(returningFromMargin: true) }, // the moment's voice ended, or a review is done (#4110)
                seek: { [weak self] in self?.seekMarginMomentSource(toPosition: $0) }
            ),
            voiceURL: leveledVoiceURL(voiceURLs, itemId: sequence.itemId, margins: [sequence.target] + sequence.unplayed)
        )
        conductor.voiceRate = Float(recordMarginVoiceRate("moment"))
        configureMarginMomentCallbacks(conductor, itemId: sequence.itemId)
        conductor.onChange = { [weak self, weak conductor] in
            guard let self, let conductor, self.marginMomentConductor === conductor else { return }
            self.marginMoment = conductor.sequence
            self.marginMomentVoiceIsPaused = conductor.isVoicePaused
            if !conductor.isPlayingVoice { self.recordMarginMomentVoiceEnded() }
            // Nothing left to play inline: the card goes away and the item simply continues.
            if conductor.sequence.phase == .listening, conductor.sequence.unplayed.isEmpty {
                self.catchUpRunReachedItsEnd(conductor) // before the moment ends, so the caught-up card takes the slot (#4785)
                self.endMarginMoment()
            }
        }
        marginMomentConductor = conductor
        marginMomentTitle = title
        marginMomentPositionIsApproximate = isApproximate
        startMarginMomentLeadIn(conductor, target: sequence.target, itemId: sequence.itemId, resuming: listening)
        diagnostics["marginMoment.chime"] = nil
        if listening {
            diagnostics["marginMoment"] = "started:listening;later=\(sequence.unplayed.count)"
            return
        }
        diagnostics["marginMoment"] = "started:lead_in_ms=\(sequence.target.mediaTimeMs - sequence.startMediaTimeMs);others=\(sequence.unplayed.count - 1);approximate=\(isApproximate);clock=\(clock.isNarratedText ? "narrated_text" : "media")"
    }

    /// Stops playing Margins inline. The item keeps its current play state.
    func endMarginMoment() { closeMarginMoment(keepingSourcePlace: false) }

    /// The same end, with the item left where it is now, even mid-review (Margins off for this listen, #5689). Its own
    /// name, so `endMarginMoment` stays one function that passes as a `() -> Void` (`endSession(stoppingInlinePlayback:)`).
    func endMarginMomentKeepingSourcePlace() { closeMarginMoment(keepingSourcePlace: true) }

    private func closeMarginMoment(keepingSourcePlace: Bool) {
        giveBackUnfinishedReview(keepingSourcePlace: keepingSourcePlace)
        recordMarginMomentEnded()
        marginMomentConductor?.cancel()
        marginMomentConductor = nil
        marginMoment = nil
        marginMomentVoiceIsPaused = false
    }

    private func observeMarginMoment(_ current: SessionSnapshot) {
        guard let conductor = marginMomentConductor else { return }
        guard current.itemId == conductor.sequence.itemId else { return endMarginMoment() }
        conductor.observe(mediaTimeMs: marginMomentPositionMs(in: current))
    }

    func tryRefreshOfflineStorageUsage() {
        guard let ledger = offlineStorageLedger else { return }
        Task { [weak self] in
            guard let snapshot = try? await ledger.presentationSnapshot() else { return }
            await MainActor.run {
                self?.offlineStorageSnapshot = snapshot
                let base = "\(ByteCountFormatter.string(fromByteCount: snapshot.usedBytes, countStyle: .decimal)) of \(ByteCountFormatter.string(fromByteCount: snapshot.budgetBytes, countStyle: .decimal)) used · \(ByteCountFormatter.string(fromByteCount: snapshot.protectedBytes, countStyle: .decimal)) protected"
                self?.offlineStorageUsageDescription = snapshot.currentOverageBytes > 0
                    ? "\(base) · \(ByteCountFormatter.string(fromByteCount: snapshot.currentOverageBytes, countStyle: .decimal)) over budget"
                    : base
            }
        }
    }

    func handleApplicationWillTerminate() {
        stopImportedCommentaryPlayback(resumeSource: false)
        cancelSkimBridge(restoringOrigin: true, resumeSource: false)
        syncPlaybackProgressForLifecycle(refreshingItem: false) // the item isn't shown again; iOS gives this a deadline (#2184)
        narrationStartupProtection.stop()
        gate2CompactControls.endLiveActivities()
    }

    func handleMemoryWarning() {
        Self.preparationPlanCache.removeAll()
        activePlaybackDetail = nil
        SupertonicResourcePolicy.memoryBackoff.recordWarning()
        // Cancel demand before unloading: otherwise the next chunk can reload
        // the same sessions immediately after the warning.
        libraryAudioLoop.cancelOnly()
        if let client = speechPlaybackClient as? SupertonicSpeechPlaybackClient {
            do {
                if try stopOnDeviceRenderingRecordingFallback(client, returnsAutomatically: true, code: "memory_warning_stop", reason: .memoryWarning) {
                    speechFallbackReason = .memoryWarning
                    let message = SpeechFallbackReason.memoryWarning.listenerExplanation
                    statusMessage = message
                    presentFeedback(UserFeedbackEvent(kind: .warning, message: message))
                }
            } catch {
                reportFailure(error, context: "Memory-pressure voice recovery failed")
            }
        }
        diagnostics["supertonicMemoryPressure"] = "sessions_unloaded"
        unloadNarrationRenderers(removingGeneratedAudio: false)
    }

    @discardableResult func importBrowserTextInBackground(_ handoff: BrowserTextHandoff, structuredDocument: StructuredDocument? = nil, listenerAdded: Bool = true) throws -> String { // listenerAdded: SessionEngine's (#4178)
        let item = try browserTextImportEngine().importBrowserTextInBackground(Self.sanitizedBrowserTextHandoff(handoff), structuredDocument: structuredDocument, listenerAdded: listenerAdded)
        return try finishBackgroundBrowserTextImport(item, handoff: handoff)
    }

    func browserTextImportEngine() throws -> SessionEngine {
        let store = try requireStore()
        if engine == nil {
            installEngine(try makeEngine(store: store))
        }
        guard let engine else {
            throw SessionKitError.persistenceFailed("Browser text importer is unavailable.")
        }
        return engine
    }

    @discardableResult
    func importBrowserText(_ handoff: BrowserTextHandoff) -> Bool {
        importBrowserTextItem(handoff) != nil
    }

    /// `importBrowserText`, returning the new item's id, or nil when the import failed.
    /// `opensItem: false` (the Link field, Paste & go) adds an article in the background with the shared add confirmation (#828).
    func importBrowserTextItem(_ handoff: BrowserTextHandoff, opensItem: Bool = true) -> String? {
        do {
            if hasActiveSession || (!opensItem && !handoff.requestedContinuation.startSession) {
                let (itemId, outcome) = try importBrowserTextInBackgroundWithOutcome(handoff) // .alreadyHere is said (#5876)
                PageOnlyPaperAdds.note(itemId, text: handoff.text) // #7201
                if opensItem { openItem(id: itemId) } // #1437: a share shows its item whatever is in Now Playing; playback is untouched
                reportAddedToLibrary(title: handoff.source.title, itemId: itemId, alreadyHere: outcome == .alreadyHere)
                return itemId
            }
            let store = try requireStore()
            let engine = try makeEngine(store: store)
            installEngine(engine)
            let shouldStart = handoff.requestedContinuation.startSession
            var importOnlyHandoff = Self.sanitizedBrowserTextHandoff(handoff)
            importOnlyHandoff.requestedContinuation.startSession = false
            snapshot = try engine.importBrowserText(importOnlyHandoff)
            guard let importedItemId = snapshot.itemId ?? handoff.itemId else {
                throw SessionKitError.persistenceFailed("browser_text_item_id")
            }
            activeItemId = importedItemId
            libraryItems = try loadLibraryRows(store: store)
            selectedItem = try loadItemDetail(id: importedItemId, store: store)
            scheduleTextAudioPrewarmIfNeeded(itemId: importedItemId)
            diagnostics["lastBrowserTextImport"] = importedItemId
            diagnostics["lastBrowserTextSource"] = handoff.source.url
            markOnboardingSteps(onboardingSteps(for: handoff))
            if shouldStart {
                startItem(id: importedItemId)
            } else {
                screen = .item
                if PaperPagePDF.isPageOnly(handoff.text) { // #7201
                    reportConfirmation(PaperPagePDF.addedMessage)
                } else {
                    reportConfirmation("Imported browser text from \(handoff.source.title).", naming: handoff.source.title)
                }
            }
            return importedItemId
        } catch {
            reportFailure(error, context: "Browser text import failed")
            return nil
        }
    }

    func start() {
        guard !blockOfflineEpisodeStart(itemId: activeItemId) else { return }
        guard !requireTermsDecisionBeforePlayback(.startItem(activeItemId)) else { return }
        hangTelemetry.labels.scoped("start.clearTheWay") {
            if !hasActiveSession { applyMusicMixDecision(at: "start", itemId: activeItemId) }
            stopSpeechPreviews()
            streamingSpeechQueue.stopAndClear()
            let playsRecording = prewarmTextAudioForPlayStart(itemId: activeItemId)
            narrationStartupProtection.protectUpcomingStart(eligible: narrationRendersOnDevice(itemId: activeItemId, playsRecording: playsRecording))
        }
        run { engine in
            try hangTelemetry.labels.scoped("start.prepareSource") { try prepareSourceMediaPlayback(itemId: activeItemId) }
            let started = try engine.startSession(itemId: activeItemId, atMediaTimeMs: spokenNoteClean.takePendingStartMs(itemId: activeItemId))
            snapshot = try hangTelemetry.labels.scoped("start.playbackRate") { try applyPreferredPlaybackRate(to: started, engine: engine) }
            if let store, let sessionId = snapshot.sessionId {
                try seedUITestingSummaryInterjectionIfNeeded(sessionId: sessionId, engine: engine, store: store)
                try seedUITestingShareBatchIfNeeded(sessionId: sessionId, engine: engine, store: store)
                try seedUITestingGeneratedTimelineIfNeeded(sessionId: sessionId, engine: engine, store: store)
            }
            if let store {
                selectedItem = try hangTelemetry.labels.scoped("start.itemDetail") { try loadItemDetail(id: activeItemId, store: store) }
                refreshLibraryRowsInBackground(mustPublish: true) // #2505
            }
            reflectTextAudioPrewarmStatusIfActive(itemId: activeItemId)
            screen = .playback
            reportSuccess("Started \(snapshot.title ?? "session").")
        }
        reconcileNarrationStartupProtection()
    }

    func reconcileNarrationStartupProtection() {
        let itemId = snapshot.itemId
        narrationStartupProtection.statusChanged(to: snapshot.status, itemId: itemId) {
            itemId.map { narrationRendersOnDevice(itemId: $0) } ?? false
        }
    }

    /// Supertonic renders the narration on the phone, so its start has no audio keeping a backgrounded app alive. A play start passes `playsRecording`: the engine has no session for the item yet.
    private func narrationRendersOnDevice(itemId: String, playsRecording: Bool? = nil) -> Bool {
        ttsVoiceSelection.isOnDeviceVoice && !(playsRecording ?? (engine?.playsPublisherAudio(itemId: itemId) == true))
            && (try? store?.loadItemSummary(id: itemId))?.hasListenableText == true // a summary: this runs on every status change (#2506)
    }

    func playPause() {
        if marginVoiceIsHeldForRecording { return } // a Margin is recording over the voice; nothing plays until it ends
        if playPauseMarginVoice() { return } // a friend's Margin, a moment or review, or your own Margin's voice
        if snapshot.phase == .finished, let itemID = snapshot.itemId {
            startNewSession(id: itemID)
            return
        }
        if let bridge = snapshot.skimBridgeState {
            setSkimBridgePaused(bridge.status == .playing)
            return
        }
        if snapshot.status.isPlaybackActive {
            pause()
        } else if hasActiveSession {
            resumePlayback()
        } else {
            start()
        }
    }

    func pause() {
        if marginVoiceIsHeldForRecording { return }
        if playingImportedCommentary != nil {
            setImportedCommentaryPaused(true)
            return
        }
        if let conductor = marginMomentConductor, conductor.isPlayingVoice, !conductor.isVoicePaused {
            conductor.setVoicePaused(true)
            return
        }
        if ownMarginVoiceHasTransport, !ownMarginVoiceIsPaused {
            setOwnMarginPaused(true)
            return
        }
        if snapshot.skimBridgeState != nil {
            setSkimBridgePaused(true)
            return
        }
        synchronizeStreamingSpeechAnchorIfNeeded()
        run { engine in
            snapshot = try engine.pause()
            streamingSpeechQueue.relinquishToCanonicalPlayback()
            refreshSelectedItemInBackground()
            reportSuccess("Paused.")
        }
    }

    func stopOnDeviceSpeechGeneration() {
        guard let client = speechPlaybackClient as? SupertonicSpeechPlaybackClient else {
            reportFailure("On-device voice generation is not active for this playback.")
            return
        }
        do {
            if snapshot.status.isPlaybackActive, let engine {
                snapshot = snapshotReflectingTextAudioPrewarmStatus(
                    try engine.syncPlaybackProgress(),
                    itemId: activeItemId
                )
            }
            guard try stopOnDeviceRenderingRecordingFallback(client, code: "listener_stop", reason: .listenerStoppedGeneration) else {
                reportFailure("There is no active Supertonic generation to stop.")
                return
            }
            speechFallbackReason = .listenerStoppedGeneration
            suppressAudioPreparation(itemId: activeItemId)
            if let coordinator = preparedAudioCoordinator,
               let signature = currentSupertonicRenderSignature {
                let itemId = activeItemId
                Task {
                    try? await coordinator.stop(itemId: itemId, signature: signature)
                }
            }
            if let engine {
                snapshot = snapshotReflectingTextAudioPrewarmStatus(
                    try engine.syncPlaybackProgress(),
                    itemId: activeItemId
                )
                refreshSelectedItemInBackground() // nothing below reads the item
            }
            onDeviceSpeechGenerationStatus = RenderedSpeechGenerationState.stopped.rawValue
            onDeviceSpeechGenerationDelayTask?.cancel()
            onDeviceSpeechGenerationDelayTask = nil
            isOnDeviceSpeechGenerationDelayed = false
            diagnostics["onDeviceSpeechGeneration"] = "stopped_by_user"
            reportConfirmation("Stopped on-device voice generation. Playback is continuing with the iOS system voice.")
        } catch {
            reportFailure(error, context: "Stop on-device voice generation failed")
        }
    }

    /// `returningFromMargin`: a Margin's voice ended and the source is owed back; a refused start is retried (#4110).
    func resumePlayback(returningFromMargin: Bool = false) {
        if marginVoiceIsHeldForRecording { return }
        if resumePausedVoiceOrSummary() { return }
        guard let sessionId = snapshot.sessionId else {
            reportFailure("There is no listening session to resume.")
            return
        }
        if let itemId = snapshot.itemId, blockOfflineEpisodeStart(itemId: itemId) { return }
        guard !requireTermsDecisionBeforePlayback(.resumeSession(sessionId)) else { return }
        stopSpeechPreviews()
        streamingSpeechQueue.relinquishToCanonicalPlayback()
        if !returningFromMargin { applyMusicMixDecision(at: "play", newItem: false, itemId: snapshot.itemId) } // a Margin's return keeps the item's mode (#4677)
        startSourceAgain(returningFromMargin: returningFromMargin)
    }

    /// Why a friend's shared map couldn't be placed on this item's copy, as stored on its packets (#481).
    /// Read from the open item's detail, worked out when it loaded; the Item screen asks on every render (#2506).
    /// Nil for an item that isn't the open one.
    func sharedListeningMapRefusal(itemId: String) -> String? {
        selectedItem.id == itemId ? selectedItem.sharedMapRefusalReason : nil
    }

    /// The listener's own map or the publisher's chapters, which a friend's map never replaces.
    static func listenerHasListeningMap(itemId: String, store: SQLiteSessionStore) throws -> Bool {
        SharedListeningMapPlacement.listenerHasMap(proposalIds: try store.portableListeningMapProposalIds(itemId: itemId), // ids only (#2506)
                                                   hasTimelineChapters: try store.loadTranscriptTimelineChapters(itemId: itemId).isEmpty == false)
    }

    lazy var skimBridge = SkimBridgeController(host: self) // the Skim bridge's player, poll, resources and destinations (#954)

    func applyListeningMapJSON() {
        do {
            let store = try requireStore()
            var item = try store.loadItem(id: activeItemId)
            let map = try ManualListeningMapParser.parse(listeningMapJSON, item: item)
            if let engine {
                snapshot = try engine.attachListeningMap(map)
            } else {
                try store.saveListeningMap(map)
            }
            item.status = "ready"
            try store.saveItem(item)
            refreshLibraryRowsInBackground(mustPublish: true) // #2505
            refreshSelectedItemInBackground()
            diagnostics["lastAppliedMap"] = map.id
            diagnostics["lastAppliedMapChapters"] = "\(map.chapters.count)"
            schedulePrewarmAfterPreparedTextChange(itemId: activeItemId)
            reportSuccess("Applied Listening Map.")
        } catch {
            reportFailure(error, context: "Listening Map validation failed")
        }
    }

    static func loadLibraryListeningFilter(defaults: UserDefaults) -> LibraryListeningStateFilter {
        LibraryQueryEngine.loadLibraryListeningFilter(defaults: defaults)
    }

    var libraryHidesCompleted: Bool {
        LibraryQueryEngine.libraryHidesCompleted(query: libraryQuery)
    }

    func showCompletedLibraryItems() {
        libraryQuery.listeningState = .completed
        libraryQueryChanged()
    }

    func resetLibraryFilters() {
        // Preserve the search and sort while restoring the everyday view.
        libraryQuery.resetFilters()
        libraryQueryChanged()
    }

    func libraryQueryChanged() {
        let persisted = libraryQuery.persistedSelection
        UserDefaults.standard.set(persisted.contentType.rawValue, forKey: "libraryContentTypeFilter")
        UserDefaults.standard.set(persisted.listeningState.rawValue, forKey: "libraryListeningStateFilter")
        UserDefaults.standard.set(persisted.offlineState.rawValue, forKey: "libraryOfflineStateFilter")
        UserDefaults.standard.set(persisted.sort.rawValue, forKey: "librarySort")
    }

    var libraryFilterDescription: String {
        LibraryQueryEngine.libraryFilterDescription(query: libraryQuery)
    }

    var librarySortDescription: String {
        LibraryQueryEngine.librarySortDescription(query: libraryQuery)
    }

    /// `catchUp` (#4785) starts by `PlayRule.catchUpStart`, which never moves a finished or 99% session. Returns what it
    /// tried, nil when nothing was tried (a spoken note routed to its chosen version starts later, #4779).
    @discardableResult
    func startItem(id: String, catchUp: Bool = false, trigger: VoiceoverLookupDecision.Trigger = .play) -> PlayRule.StartAction? {
        guard prepareToStartItem(id: id, trigger: trigger) else { return nil }
        guard !startSpokenNoteThroughChosenVersion(itemId: id) else { return nil } // #4779
        silentMarginLanding = nil
        do {
            let store = try requireStore()
            let sessions = try store.loadSessions(itemId: id)
            let action = catchUp
                ? PlayRule.catchUpStart(sessions: sessions, addedAgainAt: addedAgainAt(forItem: id))
                : PlayRule.startAction(sessions: sessions, addedAgainAt: addedAgainAt(forItem: id))
            switch action {
            case .resume(let continuation): resumeSession(continuation)
            case .startNew: startNewSession(id: id)
            }
            applyHeldQuoteLinkCue(itemId: id) // #6376: a quote link that came in during a recording
            return action
        } catch {
            reportFailure(error, context: "Continue listening failed")
            return nil
        }
    }

    func startNewSession(id: String) {
        guard !rejectNavigationOrSessionMutationWhileRecording("start_new_session") else { return }
        // Before ending what's playing: a blocked start must not stop a downloaded episode.
        guard !blockOfflineEpisodeStart(itemId: id) else { return }
        endUnfinishedReview()
        noteCatchUp(.otherItemOpened) // any new start puts the caught-up card away (#4785)
        followedPlayIntent.cancel() // the listener moved on: a pending Play now must not take over (#2124)
        applyMusicMixDecision(at: "start_new", itemId: id)
        cancelSkimBridge(restoringOrigin: true, resumeSource: false)
        cancelSleepTimerUnlessCarried(into: id) // a minutes timer the queue carried into this item keeps running (#5736)
        sharedMarginOffers.removeAll()
        pendingImportedCommentary = nil
        stopSpeechPreviews()
        streamingSpeechQueue.stopAndClear()
        if hasActiveSession, let engine {
            _ = try? endEngineSession(engine, reason: .startNewSession)
            snapshot = engine.snapshot
        }
        activeItemId = id
        start()
    }

    func openSession(_ session: Session) {
        guard !rejectNavigationOrSessionMutationWhileRecording("open_session") else { return }
        endUnfinishedReview()
        noteCatchUp(.otherItemOpened)
        followedPlayIntent.cancel() // the listener moved on: a pending Play now must not take over (#2124)
        applyMusicMixDecision(at: "open_session", newItem: !isTheOpenSession(session), itemId: session.itemId) // the open session keeps its Mix choice (#6326)
        sharedMarginOffers.removeAll()
        pendingImportedCommentary = nil
        stopSpeechPreviews()
        do {
            let store = try requireStore()
            activeItemId = session.itemId
            if engine == nil {
                installEngine(try makeEngine(store: store))
            }
            guard let engine else { return }
            if hasActiveSession {
                _ = try? engine.stopPlayback()
            }
            let inspected = try engine.inspectSession(sessionId: session.id)
            try prepareSourceMediaPlayback(itemId: session.itemId)
            snapshot = try applyPreferredPlaybackRate(to: inspected, engine: engine)
            selectedItem = try loadItemDetail(id: session.itemId, store: store)
            refreshLibraryRowsInBackground(mustPublish: true) // #2505
            screen = .playback
            reportSuccess("Opened session at \(session.completionPercent)% complete.")
        } catch {
            reportFailure(error, context: "Open session failed")
        }
    }

    func resumeSession(_ session: Session) {
        guard !rejectNavigationOrSessionMutationWhileRecording("resume_session") else { return }
        guard !blockOfflineEpisodeStart(itemId: session.itemId) else { return }
        endUnfinishedReview()
        noteCatchUp(.otherItemOpened)
        followedPlayIntent.cancel() // the listener moved on: a pending Play now must not take over (#2124)
        applyMusicMixDecision(at: "resume_session", newItem: !isTheOpenSession(session), itemId: session.itemId) // Play on the open session is not a new start (#6326)
        cancelSleepTimerUnlessCarried(into: session.itemId) // #5736, as in `startNewSession`
        sharedMarginOffers.removeAll()
        pendingImportedCommentary = nil
        guard !requireTermsDecisionBeforePlayback(.resumeSession(session.id)) else { return }
        stopSpeechPreviews()
        do {
            let store = try requireStore()
            activeItemId = session.itemId
            if engine == nil {
                installEngine(try makeEngine(store: store))
            }
            guard let engine else { return }
            if hasActiveSession {
                _ = try? engine.stopPlayback()
            }
            _ = try engine.inspectSession(sessionId: session.id)
            try prepareSourceMediaPlayback(itemId: session.itemId)
            let completion = (try? store.loadSession(id: session.id))?.completionPercent ?? session.completionPercent // the row on screen can lag a skip (#2102)
            do {
                if completion >= ItemFinishedRule.atEndPercent {
                    let inspected = try engine.inspectSession(sessionId: session.id)
                    snapshot = try applyPreferredPlaybackRate(to: inspected, engine: engine)
                } else {
                    let resumed = try engine.resumePlayback()
                    snapshot = try applyPreferredPlaybackRate(to: resumed, engine: engine)
                }
            } catch SessionKitError.invalidCommandForState("playback_text_empty") {
                snapshot = try engine.playSourceFromBeginning()
            }
            selectedItem = try loadItemDetail(id: session.itemId, store: store)
            refreshLibraryRowsInBackground(mustPublish: true) // #2505
            screen = .playback
            reportSuccess(completion >= ItemFinishedRule.atEndPercent
                ? "Opened completed session. Use Play from Beginning to restart."
                : "Resumed session at \(completion)% complete.")
        } catch {
            reportFailure(error, context: "Resume session failed")
        }
    }

    func prioritizeOfflinePreparation(id: String) {
        do {
            let store = try requireStore()
            guard let item = try store.loadItemSummary(id: id) else { throw SessionKitError.missingFixture("item:\(id)") }
            if libraryItems.first(where: { $0.id == id })?.offlineState == .readyOffline {
                reportConfirmation("\(item.title) is already available offline.", naming: item.title)
                return
            }

            switch item.media?.sourceType {
            case .some(.nativeMediaFile):
                reportConfirmation("\(item.title) is already available offline.", naming: item.title)
            case .some(.remoteStream):
                guard let rawURL = item.media?.url, let remoteURL = URL(string: rawURL) else {
                    reportFailure("This audio does not have a downloadable source.")
                    return
                }
                if podcastDownloadCoordinator?.downloadNow(itemId: id) != true {
                    podcastDownloadCoordinator?.register(itemId: id, remoteURL: remoteURL, userInitiated: true)
                }
                reportConfirmation("Prioritized \(item.title) for download.", naming: item.title)
            case .some(.browserOwnedMedia):
                reportFailure("Browser-owned audio cannot be downloaded by Spoken Margins.")
            case .none, .some(.generatedTTSRealtime), .some(.generatedTTSPrerendered):
                guard item.hasListenableText else {
                    reportFailure("This source does not have text that can be prepared for offline listening.")
                    return
                }
                guard hasAcceptedCurrentTerms, PreparationVoice.current(for: ttsVoiceSelection, model: self) != nil else {
                    reportWarning("Offline preparation needs James, Lily, Phonon or Kokoro, with the Terms accepted.")
                    return
                }
                Task { [weak self] in // the preparation needs the article text, so the whole item is read here, off the main actor (#2506)
                    if let whole = try? await StoreReader(store).read({ try $0.loadItem(id: id) }) { await self?.enqueueExplicitAudioPreparation(item: whole) }
                }
            }
        } catch {
            reportFailure(error, context: "Offline preparation failed", itemId: id)
        }
    }

    func dismissFeedback(id: UUID? = nil) {
        guard id == nil || feedbackEvent?.id == id else { return }
        feedbackEvent = nil
    }

    func clearLastFailure(itemId: String) { itemFailures.clear(itemId: itemId) }

    /// Trying an action again answers its Retry banner, so a stale one can't linger over the result.
    func withdrawRetryOffer(_ key: String) { if feedbackEvent?.retry?.key == key { feedbackEvent = nil } }

    func redownloadSelectedPodcast() {
        guard let coordinator = podcastDownloadCoordinator else { return }
        let alreadyDownloading = coordinator.recordsByItemId[selectedItem.id]?.state == .downloading
        requestedPodcastTransportReplacements.insert(selectedItem.id)
        if coordinator.recordsByItemId[selectedItem.id] == nil {
            prioritizeOfflinePreparation(id: selectedItem.id)
        } else { coordinator.redownload(itemId: selectedItem.id) }
        reportConfirmation(alreadyDownloading ? "Already downloading. Progress shows on this screen." : "Downloading a fresh copy of the podcast.")
    }

    func downloadSelectedPodcastNow() {
        guard !selectedItem.id.isEmpty, podcastDownloadCoordinator != nil else {
            reportFailure("Podcast download is unavailable.")
            return
        }
        if podcastDownloadCoordinator?.downloadNow(itemId: selectedItem.id) == true {
            reportSuccess("Starting podcast download. Available storage will be checked first.")
        } else {
            reportWarning("The download could not start yet. Check the connection and try again.")
        }
    }

    func playTurn(_ turn: ConversationTurn, fromTimeline: Bool = false) {
        stopSpeechPreviews()
        run { engine in
            try playTurn(turn.id, engine: engine)
            if fromTimeline {
                recordTimelineReviewCompleted()
            }
            reportSuccess("Playing \(turnTitleText(turn)).")
        }
    }

    func jumpToTurnChapter(turn: ConversationTurn, chapter: Chapter, fromTimeline: Bool = false) {
        stopSpeechPreviews()
        clearPendingAutoPlayTurns()
        run { engine in
            snapshot = try engine.jumpToTurnChapter(turnId: turn.id, chapterId: chapter.id)
            refreshSelectedItemInBackground()
            screen = .playback
            if fromTimeline {
                recordTimelineReviewCompleted()
            }
            reportSuccess("Jumped to \(chapter.title).")
        }
    }

    private func playTurn(_ turnId: String, engine: SessionEngine) throws {
        try playTurn(turnId, engine: engine, clearsPendingQueue: true)
    }

    private func playTurn(_ turnId: String, engine: SessionEngine, clearsPendingQueue: Bool) throws {
        stopSpeechPreviews()
        streamingSpeechQueue.stopAndClear()
        if clearsPendingQueue {
            clearPendingAutoPlayTurns()
        }
        snapshot = try engine.playTurn(turnId: turnId)
        refreshSelectedItemInBackground()
        screen = .playback
    }

    func autoPlayCompletedTurn(
        kind: String,
        turnId: String,
        engine: SessionEngine,
        completedCurrentAudio: Bool = false
    ) throws {
        guard kind == "interjection_summary" || kind == "assistant_response" else { return }
        if shouldDeferGeneratedTurnPlayback(turnId: turnId, completedCurrentAudio: completedCurrentAudio) {
            enqueuePendingAutoPlayTurn(turnId)
            return
        }
        try playTurn(turnId, engine: engine)
    }

    @discardableResult
    private func playPendingTurnIfReady(completedCurrentAudio: Bool = false) -> Bool {
        guard let engine,
              let turnId = pendingAutoPlayQueue.popReadyTurn(snapshot: snapshot, completedCurrentAudio: completedCurrentAudio) else {
            return false
        }
        do {
            updatePendingAutoPlayDiagnostics(reason: "draining_queue")
            try playTurn(turnId, engine: engine, clearsPendingQueue: false)
            reportSuccess("Playing generated response.")
            return true
        } catch {
            reportFailure(error, context: "Auto-play generated response failed")
            return false
        }
    }

    private func closeCompletedSessionIfReady() {
        guard snapshot.sourceProgressPercent >= ItemFinishedRule.atEndPercent,
              snapshot.currentPlaybackProgressPercent >= ItemFinishedRule.atEndPercent,
              pendingAutoPlayQueue.count == 0,
              !selectedItem.turns.contains(where: { $0.status == "pending" || $0.status == "streaming" }) else {
            return
        }
        guard snapshot.phase == .finished else { return }
        refreshLibraryRowsInBackground()
        refreshMarginRowsInBackground(forItem: snapshot.itemId)
        diagnostics["completedSessionPresentation"] = "retained_finished_session"
        reportConfirmation("Session complete and saved.")
    }

    func shouldDeferGeneratedTurnPlayback(turnId: String, completedCurrentAudio: Bool = false) -> Bool {
        pendingAutoPlayQueue.shouldDeferGeneratedTurnPlayback(
            snapshot: snapshot,
            turnId: turnId,
            completedCurrentAudio: completedCurrentAudio
        )
    }

    private func enqueuePendingAutoPlayTurn(_ turnId: String) {
        pendingAutoPlayQueue.enqueue(turnId)
        updatePendingAutoPlayDiagnostics(reason: "waiting_for_current_audio")
    }

    func clearPendingAutoPlayTurns() {
        pendingAutoPlayQueue.clear()
        diagnostics["pendingAutoPlayTurnId"] = nil
        diagnostics["pendingAutoPlayQueue"] = "0"
        diagnostics["pendingAutoPlayReason"] = nil
    }

    private func updatePendingAutoPlayDiagnostics(reason: String) {
        diagnostics["pendingAutoPlayTurnId"] = pendingAutoPlayQueue.first
        diagnostics["pendingAutoPlayQueue"] = "\(pendingAutoPlayQueue.count)"
        diagnostics["pendingAutoPlayReason"] = reason
    }

    nonisolated static func isPlayableImportedCommentaryResolution(_ resolution: ImportedAnchorResolution) -> Bool {
        SharedMarginPrompts.isPlayable(resolution)
    }

    func refreshDiagnostics() {
        run { engine in
            diagnostics = try engine.diagnostics()
            diagnostics["providerProbe"] = providerProbeStatus
            diagnostics.merge(gate2CompactControls.diagnostics(), uniquingKeysWith: { _, new in new })
            settingsValueChanged()
            diagnostics["streamingSpeechPending"] = "\(streamingSpeechQueue.pendingCount)"
            if let structure = selectedItem.documentStructure {
                recordPDFExtractionDiagnostics(structure)
            }
            refreshImportInbox()
            reportSuccess("Diagnostics refreshed.")
        }
    }

    /// What the diagnostics export reads from the running app, copied here on the main actor (#1191).
    func diagnosticsExportInputs() -> DiagnosticsExportInputs {
        DiagnosticsExportInputs(
            live: diagnostics,
            store: store,
            fixed: DiagnosticsExport.Fixed(
                developerBuild: developerDiagnosticBuild,
                developerRecording: developerRecording.exportJSON(),
                playbackEvents: playbackEventRecording.exportJSON(),
                exportedAt: Date(),
                playbackStatus: snapshot.status.rawValue,
                sessionPhase: snapshot.phase.rawValue,
                targetType: snapshot.targetType,
                pendingAIJobs: snapshot.pendingAiJobCount
            )
        )
    }

    func normalizedSharingURL(_ value: String?) -> String? {
        SharedItemIdentityBuilder.normalizedSharingURL(value)
    }

    func handleIncomingURL(_ url: URL) {
        // A link that arrives while a cold launch reads the Library off the main thread finishes the launch first, so
        // it sees the restored session and the Library as it did before that read moved (#3752).
        if launchLibraryRead.isReading { bootstrapLibraryIfNeeded() }
        if let marginLink = MarginDeepLink(url: url) { openMargin(marginLink); return }
        if QuoteLink.isQuoteLinkAddress(url) { openQuoteLink(url); return } // `/q`, before clubs and share links: same hosts (#6376)
        if let tasterLink = TasterLink(url) { openTasterLink(tasterLink); return } // `/t/#pack=`, a friend's web taster (#6514): same hosts
        if clubs.open(url) { return } // a book club invite, before share links: `/c/` is on the share hosts too (#1799)
        if ShareLinkURL.isOnShareHost(url) { openShareLink(url); return }
        if handleOpenedMarginsBackup(url) { return } // the web's "Back up all Margins" .zip: every packet in one step (#4719)
        if handleOpenedFile(url) { return } // a Listening Edition `.json`, or a transcript or text file opened from Files or AirDrop (#2997)
        if url.scheme == "spokenmargins", url.host == "listening-edition" {
            do {
                let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "id" })?.value ?? ""
                importListeningEditionFile(try ListeningEditionStore.stagedFile(id: id))
            } catch { reportFailure(error, context: "Listening edition handoff failed") }
            return
        }
        if url.isFileURL, url.pathExtension.lowercased() == SpokenMarginsPackageArchive.fileExtension { stageSpokenMarginsPackageImportInBackground(from: url); return }
        if url.scheme == Gate5BrowserTextHandoffURL.scheme, url.host == "open" {
            screen = hasActiveSession ? .playback : .home
            return
        }
        if SourceLinkHandoffURL.isSourceLinkURL(url) {
            if let payloadID = SourceLinkHandoffURL.payloadID(from: url) {
                queueSourceLinkPayload(url: url, payloadID: payloadID)
            } else if let handoff = SourceLinkHandoffURL.handoff(from: url) {
                if let quoteLink = URL(string: handoff.inputURL).flatMap(PasteIntake.quoteLinkURL) {
                    openQuoteLink(quoteLink) // never a web page (#6922)
                } else if sourceLinkResolver == nil {
                    Task { @MainActor in
                        await importSourceLinkAsync(handoff)
                    }
                } else {
                    importSourceLink(handoff)
                }
            } else {
                reportFailure("Unsupported source link URL.")
            }
            return
        }
        guard !Gate5BrowserTextHandoffURL.isBrowserTextURL(url) else {
            if let payloadID = Gate5BrowserTextHandoffURL.payloadID(from: url) {
                importBrowserTextPayload(payloadID: payloadID)
            } else if let handoff = Gate5BrowserTextHandoffURL.handoff(from: url) {
                importClippedPage(handoff)
            } else {
                reportFailure("Unsupported browser text URL.")
            }
            return
        }
        handleGate2CompactURL(url)
    }

    var hasActiveSession: Bool {
        snapshot.sessionId != nil
    }

    /// True when `session` is the one the engine already has open (a Library row or the item screen pressing Play on a
    /// paused session): that is a resume, never a new start, so its Mix choice stays (#6326).
    func isTheOpenSession(_ session: Session) -> Bool {
        snapshot.sessionId == session.id
    }

    static func isResumableSession(_ session: Session) -> Bool {
        SessionContinuation.isResumableSession(session)
    }

    static func preferredContinuationSession(in sessions: [Session]) -> Session? {
        SessionContinuation.preferredContinuationSession(in: sessions)
    }

    var selectedItemPreferredContinuationSession: Session? {
        Self.preferredContinuationSession(in: selectedItemContinuationSessions)
    }

    var selectedItemStartupAudioState: NativeTextStartupAudioState {
        libraryItems.first(where: { $0.id == selectedItem.id })?.startupAudioState ?? .notRequired
    }

    var selectedItemStartupAudioProgressDescription: String {
        guard let row = libraryItems.first(where: { $0.id == selectedItem.id }), row.startupAudioState != .waiting,
              row.startupAudioTargetChunkCount > 0 else {
            return selectedItemStartupAudioState == .waiting ? "Waiting to prepare audio" : "Preparing audio"
        }
        return "Preparing audio · \(row.startupAudioCompletedChunkCount) of \(row.startupAudioTargetChunkCount)"
    }

    var shouldShowMiniPlayer: Bool {
        miniPlayerVisibility.visible
    }

    /// Starter audio represents only a bounded prefix of a text source. Exposing
    /// a full-range scrubber in that state would imply that every destination is
    /// already prepared, so the player falls back to truthful progress until the
    /// complete render is available.
    var canShowFullPlaybackScrubber: Bool {
        guard snapshot.targetType == TargetType.itemTextTTS.rawValue else { return true }
        return snapshot.preparedTextAudioStatus != "starter_ready"
    }

    var displayPlaybackProgressPercent: Int {
        switch snapshot.targetType {
        case TargetType.itemTextTTS.rawValue,
            TargetType.transcriptBackedMedia.rawValue,
            TargetType.browserOwnedMedia.rawValue:
            return snapshot.sourceProgressPercent
        default:
            return snapshot.currentPlaybackProgressPercent
        }
    }

    var canSummarizeInterjections: Bool {
        aiSummaryExperienceAvailable && hasActiveSession && !unsummarizedInterjectionsForCurrentTarget().isEmpty
    }

    var isSummarizingInterjections: Bool { latestPendingJob(kind: "interjection_summary") != nil }

    var summaryActionTitle: String {
        if isSummarizingInterjections { return "Summarizing" }
        return canRetryLocalSummary ? "Retry Summary" : "Summarize Notes"
    }

    private var playbackChapterContext: PlaybackChapterContext {
        let session = engine?.currentSession
        return PlaybackChapterContext(
            snapshot: snapshot,
            id: selectedItem.id,
            title: selectedItem.title,
            chapters: selectedItem.chapters,
            mediaChapters: playingMediaChapters,
            listeningMapScenes: selectedItem.listeningMapScenes,
            turns: selectedItem.turns,
            sessionItemId: session?.itemId,
            sessionChapterId: session?.position.chapterId
        )
    }

    var playbackHeaderTitle: String {
        PlaybackChapterLocator.playbackHeaderTitle(playbackChapterContext)
    }

    var playbackItemHeaderTitle: String {
        // The mini player appears on every screen, so it names what is playing, not whichever item page is open.
        if let playingId = snapshot.itemId, playingId != selectedItem.id {
            let title = (libraryItems.first { $0.id == playingId }?.title ?? snapshot.title ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !title.isEmpty { return title }
        }
        return selectedItem.title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func openCurrentPlaybackItem() {
        guard let itemId = snapshot.itemId ?? (selectedItem.id.isEmpty ? nil : selectedItem.id) else { return }
        openItem(id: itemId)
    }

    func isCurrentTimelineChapter(_ chapter: Chapter, turnId: String? = nil) -> Bool {
        PlaybackChapterLocator.isCurrentTimelineChapter(chapter, turnId: turnId, context: playbackChapterContext)
    }

    func isCurrentTimelineMediaChapter(_ chapter: MediaTimelineChapter) -> Bool {
        PlaybackChapterLocator.isCurrentTimelineMediaChapter(chapter, context: playbackChapterContext)
    }

    func isCurrentTimelineListeningMapScene(_ scene: MediaTimelineChapter) -> Bool {
        PlaybackChapterLocator.isCurrentTimelineListeningMapScene(scene, context: playbackChapterContext)
    }

    static func supportsOnDeviceSpeechGenerationStatus(targetType: String?) -> Bool {
        PlaybackStatusWording.supportsOnDeviceSpeechGenerationStatus(targetType: targetType)
    }

    var currentChapter: Chapter? {
        PlaybackChapterLocator.currentChapter(playbackChapterContext)
    }

    func performGate2CompactCommand(
        _ command: CompactControlCommand,
        chapterId: String? = nil,
        mediaTimeMs: Int? = nil,
        playbackRate: Double? = nil,
        origin: String = "app_ui"
    ) {
        recordDeveloperDiagnostic("transport.request", [
            "command": command.rawValue, "origin": origin,
            "mediaTimeMs": String(snapshot.currentMediaTimeMs ?? -1),
            "requestedMediaTimeMs": String(mediaTimeMs ?? -1)
        ])
        noteTransportCommand(command) // before any return below (#1656, #4785)
        if command == .beginInterjection { gate2CompactControls.recordingWillTakeAudioSession() } // #2967
        if command == .beginInterjection, !snapshot.isRecording, snapshot.skimBridgeState == nil,
           !handOffPlayingMarginToRecording() { return }
        if snapshot.isRecording, heldMarginVoice != nil, command == .finishInterjection || command == .cancelInterjection { // the model plays the held voice on (#1672)
            if command == .finishInterjection { finishInterjection() } else { cancelInterjection() }
            return
        }
        if !snapshot.isRecording, marginMomentConductor?.isPlayingVoice == true || ownMarginVoiceHasTransport { // Play and Pause reach the voice, not the source behind it (#1672)
            switch command {
            case .play: resumePlayback(); return
            case .pause: pause(); return
            case .togglePlayPause: playPause(); return
            default: break
            }
        }
        if playingImportedCommentary != nil, !(command == .beginInterjection && marginVoiceHeldForRecording != nil) {
            switch command {
            case .play: resumePlayback()
            case .pause: pause()
            case .togglePlayPause: playPause()
            default:
                reportWarning("Return to Source before using source controls.")
            }
            return
        }
        if command == .skimForward {
            skimForward()
            diagnostics["gate2LastCommand"] = command.rawValue
            return
        }
        if command == .skimBackward {
            skimBackward()
            diagnostics["gate2LastCommand"] = command.rawValue
            return
        }
        if handlesLiveActivityNextChapter(command, chapterId: chapterId) {
            diagnostics["gate2LastCommand"] = command.rawValue
            return
        }
        if snapshot.skimBridgeState != nil {
            switch command {
            case .play:
                setSkimBridgePaused(false)
                return
            case .pause:
                setSkimBridgePaused(true)
                return
            case .togglePlayPause:
                playPause()
                return
            case .skipBack, .skipForward, .seekToMediaTime, .jumpToChapter:
                restoreSkimOriginBeforeCanonicalTransport()
            case .beginInterjection:
                reportWarning("Margins are unavailable while a scene summary is playing.")
                return
            case .setPlaybackRate:
                if let playbackRate { setMediaPlaybackRate(playbackRate) }
                return
            case .finishInterjection, .cancelInterjection,
                 .generateInterjectionSummary, .submitFollowup, .skimBackward, .skimForward:
                break
            }
        }
        if (snapshot.isRecording && command != .finishInterjection && command != .cancelInterjection)
            || (isRequestingRecordingPermission && command != .beginInterjection) {
            diagnostics["recordingNavigationGuard"] = "blocked_compact_\(command.rawValue)"
            return
        }
        let canonicalTransportCommands: Set<CompactControlCommand> = [
            .play, .pause, .togglePlayPause, .skipBack, .skipForward, .jumpToChapter
        ]
        let normalizedPlaybackRate = command == .setPlaybackRate
            ? playbackRate.map { SpeechRateRule.quarterStepMultiplier($0) }
            : playbackRate
        synchronizeSpeechAnchorForCompactCommand(command, canonicalTransport: canonicalTransportCommands.contains(command))
        if command == .beginInterjection { streamingSpeechQueue.pauseForInterjection() }
        settleCatchUpPlaceBeforeCompactDispatch(command) // a compact Play gives back a catch-up run's kept place (#5238)
        guard let captureVerdict = verdictForCompactCommand(command) else { return }
        do {
            let result = try gate2CompactControls.dispatch(
                command,
                chapterId: chapterId,
                unit: compactSkipUnit(for: command),
                mediaTimeMs: mediaTimeMs,
                playbackRate: normalizedPlaybackRate,
                origin: origin
            )
            if result.isAlreadyInRequestedState { return noteCompactCommandNoOp(command, origin: origin, result: result) }
            if let engine {
                snapshot = engine.snapshot
            } else {
                updateGate2CompactState()
            }
            if command == .beginInterjection, snapshot.isRecording { compactRecordingBegan() }
            if command == .setPlaybackRate,
               let playbackRate = normalizedPlaybackRate {
                if isMediaPlaybackSnapshot {
                    mediaPlaybackRate = playbackRate
                    UserDefaults.standard.set(mediaPlaybackRate, forKey: "mediaPlaybackRate")
                    diagnostics["mediaPlaybackRate"] = String(format: "%.2f", mediaPlaybackRate)
                } else {
                    speechRate = playbackRate * 0.5
                    UserDefaults.standard.set(speechRate, forKey: "speechRate")
                }
            }
            if command == .finishInterjection { refreshSelectedItemInBackground() } else { refreshSelectedItemAfterTransport() } // a saved Margin shows a moment later, when the reload lands
            if command == .finishInterjection {
                // A finish from the Lock Screen or headphones earns a tip too (#6809); read before this save marks it.
                MarginWayTipController.shared.marginSaved(
                    hadSavedBefore: isOnboardingStepComplete(.firstInterjection) && !snapshot.isRecording)
                recordSavedInterjectionForOnboarding()
            }
            if command == .finishInterjection, result.delegatedToCanonicalRuntime { transcribeAndRecordSavedSpokenMargin() }
            if command == .finishInterjection || command == .cancelInterjection {
                streamingSpeechQueue.resumeAfterInterjection()
                if !snapshot.isRecording {
                    clearRecordingPresentation()
                    refreshMarginRowsInBackground(forItem: snapshot.itemId)
                }
            }
            if canonicalTransportCommands.contains(command) {
                streamingSpeechQueue.relinquishToCanonicalPlayback()
            }
            reportSuccess("Compact control \(command.rawValue) \(result.delegatedToCanonicalRuntime ? "delegated" : "handled").")
            reportCompactCaptureClose(command, verdict: captureVerdict)
        } catch {
            if command == .finishInterjection { recordSpokenMarginSavedBeforeFailure(engine?.lastStoredMargin) }
            if command == .beginInterjection || command == .finishInterjection || command == .cancelInterjection {
                streamingSpeechQueue.resumeAfterInterjection()
            }
            if command == .beginInterjection, !snapshot.isRecording { resumeHeldMarginVoice(heldMarginVoice); noteCompactBeginFailure(error, origin: origin) } // no recording came of it (#1672, #3085)
            reportFailure(error, context: "Compact control failed")
        }
    }

    func synchronizeStreamingSpeechAnchorIfNeeded() {
        guard let engine,
              let turnId = streamingSpeechQueue.currentTurnId,
              let presentationOffset = streamingSpeechQueue.currentPresentationOffset else {
            return
        }
        do {
            let next = try engine.updateStreamingTurnPosition(turnId: turnId, charOffset: presentationOffset); if next != snapshot { snapshot = next } // an equal write publishes to every screen
            diagnostics["streamingInterjectionTurnId"] = turnId
            diagnostics["streamingPresentationOffset"] = "\(presentationOffset)"
            diagnostics["streamingRecoveryOffset"] = "\(streamingSpeechQueue.currentRecoveryOffset ?? presentationOffset)"
        } catch {
            diagnostics["streamingAnchorSyncError"] = SafeErrorText.describe(error)
        }
    }

    private func applyStreamingSpeechObservation(_ observation: StreamingSpeechQueue.PlaybackObservation) {
        guard let engine, snapshot.targetId == observation.turnId else { return }
        do {
            switch observation.event {
            case .started:
                snapshot = try engine.streamingTurnPlaybackStarted(
                    turnId: observation.turnId,
                    charOffset: observation.charOffset
                )
            case .progressed:
                let next = try engine.updateStreamingTurnPosition(turnId: observation.turnId, charOffset: observation.charOffset)
                if next != snapshot { snapshot = next } // an equal write publishes to every screen
            case .failed:
                diagnostics["streamingSpeechFailure:\(observation.turnId)"] = "offset:\(observation.charOffset)"
            }
        } catch {
            diagnostics["streamingSpeechObservationError"] = SafeErrorText.describe(error)
        }
    }

    @Published private(set) var renderedSourceFraction: Double?
    var frontierSignatures: [String: TTSRenderSignature] = [:]
    private var frontierPublicationKey: String?
    var renderedFractionForPlayback: Double? {
        guard frontierPublicationKey == renderFrontierKey else { return nil }
        if ttsVoiceSelection.isOnDeviceVoice,
           snapshot.targetType == TargetType.itemTextTTS.rawValue,
           onDeviceSpeechGenerationProgress.totalChunks > 0 {
            return Double(onDeviceSpeechGenerationProgress.percent) / 100
        }
        return renderedSourceFraction
    }
    var renderFrontierKey: String { "\(snapshot.itemId ?? "")|\(snapshot.targetType ?? "")|\(ttsVoiceSelection.rawValue)" }

    /// Runs only while the playback surface is present; publication never reads disk in body.
    func observeRenderedFrontier() async {
        let key = renderFrontierKey
        renderedSourceFraction = nil
        frontierPublicationKey = key
        guard let itemID = snapshot.itemId, let voice = ttsVoiceSelection.supertonicVoice,
              [TargetType.itemTextTTS.rawValue, TargetType.transcriptBackedMedia.rawValue].contains(snapshot.targetType ?? ""),
              let store else { return }
        do {
            let signature = try await renderFrontierSignature(for: voice)
            let root = try applicationSupportDirectory().appendingPathComponent("PreparedAudio")
            guard let (text, canonical) = try await renderFrontierTexts(store: store, itemID: itemID) else { return }
            // Quiet once complete; wakes when a manifest is written or invalidated (#2652).
            var poll = RenderFrontierPollPolicy()
            while !Task.isCancelled, renderFrontierKey == key {
                let generation = PreparedAudioChangeSignal.shared.generation
                if poll.shouldRead(generation: generation) {
                    let fraction = try await readRenderFrontier(store: store, itemID: itemID, signature: signature, text: text, canonical: canonical, root: root)
                    guard !Task.isCancelled, renderFrontierKey == key else { return }
                    if renderedSourceFraction != fraction { renderedSourceFraction = fraction }
                    poll.record(fraction: fraction, generation: generation)
                }
                try await Task.sleep(for: .seconds(2))
            }
        } catch {
            if renderFrontierKey == key, !Task.isCancelled { renderedSourceFraction = nil }
        }
    }

    func activateListeningEditionAudio(itemId: String, timeline: TranscriptTimeline) {
        Task { [weak self] in // the map is written off main (#2509)
            guard let self, let edition = await self.saveListeningEditionAudioMap(itemId: itemId, timeline: timeline) else { return }
            self.hangTelemetry.labels.scoped("listeningEdition.activateAudio") { self.finishListeningEditionAudio(itemId: itemId, edition: edition) }
        }
    }

    // MARK: Portable listening editions and personal knowledge output
    func importReadLaterDocument(_ document: ReadLaterDocument) {
        guard !isImportingReadLater else { return }
        isImportingReadLater = true
        Task {
            defer { isImportingReadLater = false }
            do {
                if let html = document.html, !html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let handoff = Self.sanitizedBrowserTextHandoff(BrowserTextHandoff(
                        captureMode: .readablePage,
                        source: BrowserTextSource(url: document.url, title: document.title), text: html,
                        contentFormat: .plainText
                    ))
                    let store = try requireStore()
                    let id = "read-later-" + ListeningEdition.digest(document.url + "\n" + handoff.text)
                    if let found = try? store.loadItemSummary(id: id), found.deletedAt == nil {
                        reportConfirmation("This article is already in your Library.")
                        return
                    }
                    var stable = handoff; stable.itemId = id
                    try await importBrowserTextInBackgroundReloadingOffMain(stable)
                    reportConfirmation("Added article. Your reading service has not been changed.")
                } else {
                    // URL-only services use the existing local readable-page importer,
                    // including its visible unsupported/paywall failure behavior.
                    guard let url = URL(string: document.url) else { throw EditionError.invalid("Invalid article URL.") }
                    var handoff = try await listenerReadablePageExtractor.extract(url: url)
                    let id = "read-later-" + ListeningEdition.digest(document.url + "\n" + handoff.text)
                    let store = try requireStore()
                    if let found = try? store.loadItemSummary(id: id), found.deletedAt == nil {
                        reportConfirmation("This article is already in your Library."); return
                    }
                    switch await paperInstead(of: handoff) { // #7201
                    case .paper:
                        reportConfirmation("Added the paper from its original website.")
                        return
                    case .page(let page):
                        handoff = page
                    }
                    handoff.itemId = id
                    try await importBrowserTextInBackgroundReloadingOffMain(handoff)
                    reportConfirmation(PaperPagePDF.isPageOnly(handoff.text) // #7201
                        ? PaperPagePDF.addedMessage : "Added article from its original website.")
                }
            } catch { reportFailure(error, context: "Article import failed") }
        }
    }

    private var automaticMarginGatherMaxMs = 0

    private func recordAutomaticMarginGather(ms: Int, sessions: Int, notes: Int) {
        automaticMarginGatherMaxMs = max(automaticMarginGatherMaxMs, ms)
        diagnostics["automaticMarginGather"] = "background;lastMs=\(ms);maxMs=\(automaticMarginGatherMaxMs);sessions=\(sessions);notes=\(notes)"
        // The always-on log keeps 300 events; only slow passes are worth one. The work is off the main actor now,
        // so a slow pass no longer freezes the UI; the event stays to show the cost.
        if ms >= 500 {
            recordDeveloperDiagnostic("marginOutput.gather", ["ms": String(ms), "sessions": String(sessions), "notes": String(notes)])
        }
    }

    /// `caller` names the function that asked, so a hang inside the engine reads `engine.run:finishInterjection` and
    /// not a bare `engine.run` shared by about 200 call sites (#2967).
    @discardableResult
    func run(caller: StaticString = #function, fileID: String = #fileID, line: Int = #line, _ operation: (SessionEngine) throws -> Void) -> Bool {
        if engine == nil {
            do {
                let store = try requireStore()
                installEngine(try makeEngine(store: store))
            } catch {
                reportFailure(error, context: "Playback setup failed", fileID: fileID, line: line)
            }
        }
        guard let engine else { return false }
        do {
            try hangTelemetry.labels.scoped(Self.engineRunLabel(caller: caller)) { try operation(engine) }
            if let unsaved = engine.takeSilencedSaveFailure() { // the command worked; only its save didn't (#7198)
                reportFailure(unsaved, context: "Your place was not saved", fileID: fileID, line: line)
            }
            return true
        } catch {
            reportFailure(error, fileID: fileID, line: line)
            return false
        }
    }

    func previewSpeech(label: String, mode: AppSpeechPreviewMode) {
        #if canImport(AVFoundation)
        do {
            speechPreviewVoice.stop()
            #if os(iOS)
            try PlaybackAudioSessionPolicy.ensurePlaybackCategory(options: [.duckOthers])
            try AVAudioSession.sharedInstance().setActive(true)
            #endif
            let utterance = AVSpeechUtterance(string: "Spoken Margins preview. This is the \(label) path.")
            switch mode {
            case .spokenContent:
                utterance.rate = SpeechRateRule.systemSpeechRate(forMultiplier: speechPlaybackRateMultiplier)
            case .appVoice(let voiceIdentifier, let rate):
                utterance.rate = SpeechRateRule.systemSpeechRate(
                    forMultiplier: SpeechRateRule.multiplier(forStoredRate: rate)
                )
                if let voiceIdentifier,
                   let configuredVoice = AVSpeechSynthesisVoice(identifier: voiceIdentifier) {
                    utterance.voice = configuredVoice
                }
            case .assistiveTechnology:
                utterance.rate = Float(speechRate)
                utterance.prefersAssistiveTechnologySettings = true
            }
            speechPreviewVoice.speak(utterance)
            diagnostics["lastSpeechPreview"] = label
            reportSuccess("Previewing \(label).")
        } catch {
            reportFailure(error, context: "Speech preview failed")
        }
        #else
        reportFailure("Speech preview unavailable on this platform.")
        #endif
    }

    func summaryScopeForCurrentTarget() -> SummaryScope {
        switch currentPlaybackTargetType {
        case TargetType.summaryTurnTTS.rawValue, TargetType.assistantTurnTTS.rawValue:
            return SummaryScope(targetType: "turn", turnId: currentPlaybackTargetId)
        default:
            return SummaryScope(targetType: "item")
        }
    }

    func latestPendingSummaryTurnId() -> String? {
        guard let sessionId = snapshot.sessionId else { return nil }
        return try? store?.latestPendingSummaryTurnId(sessionId: sessionId)
    }

    private func unsummarizedInterjectionsForCurrentTarget() -> [Interjection] {
        Gate1SummaryEligibility.unsummarizedInterjections(
            turns: selectedItem.turns,
            interjections: selectedItem.interjections,
            currentTargetType: currentPlaybackTargetType,
            currentTargetId: currentPlaybackTargetId
        )
    }

    private var currentPlaybackTargetType: String {
        (engine?.currentSession?.currentTargetType).map(\.rawValue) ?? snapshot.targetType ?? TargetType.itemTextTTS.rawValue
    }

    private var currentPlaybackTargetId: String? {
        engine?.currentSession?.currentTargetId ?? snapshot.itemId
    }

    func rebuildEngineForCurrentSettings() -> Bool {
        guard let store else { return true }
        do {
            libraryAudioLoop.stopAndInvalidate()
            startupAudioPreparation.pending.removeAll().forEach { $0.cancel() }
            let replacement = try makeEngine(store: store)
            let sessionId = engine?.currentSession?.id ?? snapshot.sessionId
            if engine?.currentSession != nil {
                snapshot = try engine?.stopPlayback() ?? snapshot
            }
            let restoredSnapshot = try sessionId.map { try replacement.inspectSession(sessionId: $0) }
            installEngine(replacement)
            refreshLibraryRowsInBackground(mustPublish: true) // nothing below reads the rows
            if let restoredSnapshot {
                snapshot = restoredSnapshot
                activeItemId = restoredSnapshot.itemId ?? activeItemId
                try prepareSourceMediaPlayback(itemId: activeItemId)
                refreshSelectedItemInBackground() // nothing below reads the item
                diagnostics["sessionRestoredAfterRuntimeRebuild"] = sessionId
            }
            return true
        } catch {
            reportFailure(error, context: "Runtime profile update failed")
            return false
        }
    }

    func makeEngine(store: SQLiteSessionStore) throws -> SessionEngine {
        let loadedProfile = try loadProfile(id: selectedProfileId)
        let profile = loadedProfile.limitedToOnDeviceAI(foundationModelAvailable: localFoundationModelAvailable)
        let provider: AIProviderClient = AppleFoundationAIProvider()
        return withSpokenNoteLoader(PublicSourceChecks.attached(to: SessionEngine(
            profile: profile,
            repository: store,
            audio: try makeAudioPlaybackClient(),
            recorder: reportingMarginInterruptions(recordingClientOverride ?? SystemRecordingClient()),
            aiProvider: provider,
            linkResolver: sourceLinkResolver ?? PublicPodcastLinkResolver(),
            textAudio: try makeTextAudioPreparationClient()
        )))
    }

    private func makeTextAudioPreparationClient() throws -> TextAudioPreparationClient? {
        guard audioPlaybackClientOverride == nil else { return nil }
        guard ttsVoiceSelection == .system else { return nil }
        guard ttsMode != "piper" else { return nil }
        #if canImport(AVFoundation)
        diagnostics["sessionTextAudio"] = "System generated audio"
        return SystemTextAudioPreparationClient(
            outputDirectory: try generatedTextAudioDirectory(),
            voiceIdentifier: speechVoiceIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : speechVoiceIdentifier,
            speechRate: Float(speechRate),
            allowsSynchronousRendering: false
        )
        #else
        return nil
        #endif
    }

    func prewarmTextAudioForOnDeviceVoice(itemId: String) {
        if ttsVoiceSelection.supertonicVoice != nil {
            scheduleStartupAudioPreparationIfNeeded(itemId: itemId)
            return
        }
        // AVSpeechSynthesizer serializes or competes with live utterances on real
        // devices. Only an explicitly injected preparation job may pre-render in
        // the background; production playback must stay on the immediate path.
        guard ttsVoiceSelection == .system else { return }
        guard let prewarmHandler = preparedTextAudioPrewarmHandler else { return }
        guard ttsMode != "piper" else { return }
        guard textAudioPrewarmTasks[itemId] == nil else { return }
        do {
            let store = try requireStore()
            let item = try store.loadItem(id: itemId)
            let shouldSkipPreparation = PreparationChunkGate.itemAlreadyListened(
                ItemFinishedRule.countedSessions(item, sessions: try store.loadSessions(itemId: itemId))
            )
            guard !shouldSkipPreparation else {
                diagnostics["textAudioPrewarm:\(itemId)"] = "skipped_existing_progress"
                return
            }
            guard LibraryRowBuilder.shouldPrewarmTextAudio(for: item), let text = item.text, PreparedSpeechHooks.preparedText(of: item, in: store) == text else { return }
            let outputDirectory = try generatedTextAudioDirectory()
            let voiceIdentifier = speechVoiceIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : speechVoiceIdentifier
            let rate = Float(speechRate)
            diagnostics["textAudioPrewarm:\(itemId)"] = "scheduled"
            preparedTextAudioStatus = "rendering"
            snapshot.preparedTextAudioStatus = preparedTextAudioStatus
            textAudioPrewarmTasks[itemId] = Task { [weak self, itemId, title = item.title, text, outputDirectory, voiceIdentifier, rate] in
                guard let self else { return }
                self.diagnostics["textAudioPrewarm:\(itemId)"] = "rendering_full"
                let fullResult = await prewarmHandler(itemId, title, text, outputDirectory, voiceIdentifier, rate)
                guard !Task.isCancelled else { return }
                self.textAudioPrewarmTasks[itemId] = nil
                switch fullResult {
                case .success(let prepared):
                    guard let prepared else {
                        self.finishTextAudioPrewarm(itemId: itemId, status: "failed", diagnostic: "full_unavailable")
                        return
                    }
                    await self.attachPreparedTextAudioOffMain(prepared, itemId: itemId, preparedStatus: "ready", diagnosticStatus: "ready") // #2509
                case .failure(let error):
                    self.finishTextAudioPrewarm(itemId: itemId, status: "failed", diagnostic: "full_failed:\(SafeErrorText.describe(error))")
                }
            }
        } catch {
            diagnostics["textAudioPrewarm:\(itemId)"] = "failed:\(SafeErrorText.describe(error))"
            preparedTextAudioStatus = "failed"
            snapshot.preparedTextAudioStatus = "failed"
        }
    }

    static func startupPreparationCandidates(_ rows: [LibraryItemRow]) -> [String] {
        LibraryRowBuilder.startupPreparationCandidates(rows)
    }

    private func finishTextAudioPrewarm(itemId: String, status: String, diagnostic: String) {
        textAudioPrewarmTasks[itemId] = nil
        diagnostics["textAudioPrewarm:\(itemId)"] = diagnostic
        preparedTextAudioStatus = status
        snapshot.preparedTextAudioStatus = status
    }

    func cancelTextAudioPrewarmTasks() {
        textAudioPrewarmTasks.values.forEach { $0.cancel() }
        textAudioPrewarmTasks.removeAll()
    }

    private func generatedTextAudioDirectory() throws -> URL {
        let cachesDirectory = try FileManager.default.url(
            for: .cachesDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        return cachesDirectory.appending(path: "GeneratedTextAudio", directoryHint: .isDirectory)
    }

    func removeEpisodeMapArtifacts(itemId: String) {
        if snapshot.itemId == itemId, snapshot.skimBridgeState != nil {
            cancelSkimBridge(restoringOrigin: true, resumeSource: false)
        }
        episodeMapPreparer.cancel(itemId: itemId)
        textSceneMapPreparer.cancel(itemId: itemId)
        // The map folder holds the transient folder, so one removal covers both; the files go off the main thread (#2510).
        Self.removeEpisodeTranscriptionFilesInBackground(itemId: itemId, directories: [try? episodeMapDirectory(itemId: itemId)].compactMap { $0 })
        try? deleteTransientTranscriptAssets(itemId: itemId)
        deleteEpisodeMapPreparationJobsInBackground(itemId: itemId) // #2509
    }

    @discardableResult
    func sanitizeTTSMode() -> Bool {
        let priorMode = ttsMode
        if ttsVoiceSelection.isOnDeviceVoice, !hasAcceptedCurrentTerms {
            ttsVoiceSelection = .system
        }
        synchronizeTTSModeFromSelection()
        UserDefaults.standard.set(ttsMode, forKey: "ttsMode")
        UserDefaults.standard.set(ttsVoiceSelection.rawValue, forKey: "ttsVoiceSelection")
        return priorMode != ttsMode
    }

    /// What the Library row builder needs to know about the app right now.
    var startupAudioContext: StartupAudioContext {
        StartupAudioContext(
            hasAcceptedCurrentTerms: hasAcceptedCurrentTerms,
            hasSupertonicVoice: ttsVoiceSelection.supertonicVoice != nil,
            suppressedItemIds: suppressedAutomaticAudioPreparationItemIds,
            liveSpeechFallbackItemIds: liveSpeechFallbackItemIds,
            failedItemIds: failedStartupAudioPreparationItemIds,
            preparingItemId: libraryAudioPreparingItemId,
            playingItemId: snapshot.status.isPlaybackActive ? activePlaybackItemId : nil, // a paused session isn't prepared
            renderSignature: currentSupertonicRenderSignature,
            allowsRendering: SupertonicResourcePolicy.allowsRendering(),
            startupChunkCount: Self.startupAudioChunkCount)
    }

    /// The web link in pasted text. The shared rule (`PasteIntake.webLink`, also the share extension's) comes first, so
    /// "Title" then the link is that link; the detector only finds a link inside longer text (#4809).
    static func firstURL(in text: String) -> URL? {
        if let link = PasteIntake.webLink(in: text) { return link }
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else {
            return URL(string: text)
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return detector.matches(in: text, options: [], range: range).compactMap(\.url)
            .first { ["http", "https"].contains($0.scheme?.lowercased() ?? "") }
    }

    func scheduleSourceTranscriptImportIfAvailable(_ links: [SourceTranscriptLink], itemId: String) {
        guard !links.isEmpty else {
            diagnostics["sourceTranscriptDiscovery:\(itemId)"] = "no_links"
            return
        }
        guard let store,
              let item = try? store.loadItemSummary(id: itemId), // the transcript id and duration are all it reads (#2506)
              item.transcriptId == nil else { return }
        let sortedLinks = SourceTranscriptParsing.prioritizedTranscriptLinks(links)
        diagnostics["sourceTranscriptDiscovery:\(itemId)"] = "scheduled:\(sortedLinks.count)"
        diagnostics["sourceTranscriptionStatus"] = "downloading"
        if activeItemId == itemId {
            sourceTranscriptStatus = "downloading"
            snapshot.sourceTranscriptStatus = "downloading"
        }
        publisherTranscriptHold.begin(itemId) // no listening for its words while the file is on its way (#6883)
        Task { [weak self, itemId, sortedLinks, durationMs = item.media?.durationMs, hold = publisherTranscriptHold] in
            defer { hold.end(itemId) } // after the transcript is saved, or the download failed
            guard let self else { return }
            var lastFailure = ""
            for link in sortedLinks {
                do {
                    let data = try await Self.fetchTranscriptLink(link)
                    // Parsing a transcript file can be large; it runs off the main thread, like the fetch.
                    let parsed = try await Task.detached(priority: .userInitiated) {
                        try SourceTranscriptParsing.transcriptTimeline(from: data, link: link, itemId: itemId, durationMs: durationMs)
                    }.value
                    if let timeline = parsed, !timeline.segments.isEmpty {
                        await self.finishDiscoveredSourceTranscript(timeline, itemId: itemId, linkType: link.type)
                        return
                    }
                    lastFailure = "empty:\(DiagnosticsExport.mediaType(link.type))"
                } catch {
                    lastFailure = "\(DiagnosticsExport.mediaType(link.type)):\(SafeErrorText.describe(error))"
                }
            }
            await MainActor.run {
                self.markSourceTranscriptUnavailable(itemId: itemId, lastFailure: lastFailure)
            }
        }
    }

    nonisolated static func fetchTranscriptLink(_ link: SourceTranscriptLink) async throws -> Data {
        guard let url = URL(string: link.url),
              ["http", "https", "file"].contains(url.scheme?.lowercased() ?? "") else {
            throw SessionKitError.persistenceFailed("source_transcript_url_unsupported")
        }
        if url.isFileURL {
            return try Data(contentsOf: url)
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        request.setValue("SpokenMargins/0.1", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 200
        guard (200..<300).contains(status) else {
            throw URLError(.badServerResponse)
        }
        return data
    }

    func setImportedCommentaryLayerEnabled(_ layerID: String, enabled: Bool) {
        updateImportedCommentaryLayer(layerID) { $0.isEnabled = enabled }
    }

    func setImportedCommentaryLayerMuted(_ layerID: String, muted: Bool) {
        updateImportedCommentaryLayer(layerID) { $0.isMuted = muted }
    }

    func setImportedCommentaryRevealMode(_ layerID: String, mode: ImportedCommentaryRevealMode) {
        updateImportedCommentaryLayer(layerID) { $0.revealMode = mode }
    }

    var hasEnabledImportedCommentary: Bool {
        selectedItem.importedCommentaryLayers.contains { layer in
            Self.isImportedCommentaryLayerPlaybackEligible(
                layer,
                records: selectedItem.importedCommentaryInterjections[layer.id] ?? []
            )
        }
    }

    /// The Autoplay menu's on or off: a stop set counts as well as a friend's layer, or a choice made on an item with
    /// only stops read back as Off at once (owner, 2026-12-18).
    var importedCommentaryAutoPlayEnabled: Bool {
        StopCues.autoplayIsOn(
            layers: selectedItem.importedCommentaryLayers, recordsByLayerID: selectedItem.importedCommentaryInterjections)
    }

    nonisolated static func isImportedCommentaryLayerPlaybackEligible(
        _ layer: ImportedCommentaryLayer,
        records: [ImportedCommentaryInterjection]
    ) -> Bool {
        SharedMarginPrompts.isLayerPlaybackEligible(layer, records: records)
    }

    func setImportedCommentaryAutoPlayEnabled(_ enabled: Bool) {
        do {
            let store = try requireStore()
            let layerIDs = selectedItem.importedCommentaryLayers.compactMap { layer in
                layer.deletedAt == nil && layer.isEnabled ? layer.id : nil
            }
            for layerID in layerIDs {
                try ImportedLayerChange.apply(toLayerWithId: layerID, on: store) { $0.revealMode = enabled ? .guided : .companion }
            }
            refreshSelectedItemInBackground() // #2505
            reportConfirmation(enabled
                ? "Shared Margins will play automatically after their cue."
                : "A tone will mark each shared Margin and the episode will play on. Tap Listen to hear it.")
        } catch {
            reportFailure(error, context: "Shared Margin auto-play setting could not be saved")
        }
    }

    private func updateImportedCommentaryLayer(
        _ layerID: String,
        mutation: (inout ImportedCommentaryLayer) -> Void
    ) {
        do {
            let store = try requireStore()
            // Load and save as one transaction (#3601), so a repair landing meanwhile is not saved over.
            guard try ImportedLayerChange.apply(toLayerWithId: layerID, on: store, mutation) else { return }
            refreshSelectedItemInBackground() // #2505
        } catch {
            reportFailure(error, context: "Shared Margin settings could not be saved")
        }
    }

    func recordAnchorCaptureDiagnostics(for interjection: Interjection) {
        diagnostics[Self.marginDiagnosticKey("interjectionAnchorAtCapture", interjection)] = [
            "type=\(interjection.anchor.anchorType.rawValue)",
            "media_time=\(interjection.anchor.mediaTimeMs == nil ? "missing" : "present")",
            "segment=\(interjection.anchor.transcriptSegmentId == nil ? "missing" : "present")",
            "before=\(interjection.anchor.anchorBefore.isEmpty ? "missing" : "present")",
            "after=\(interjection.anchor.anchorAfter.isEmpty ? "missing" : "present")",
            "context=\(interjection.anchorContextStatus?.rawValue ?? "legacy")"
        ].joined(separator: ";")
    }

    func localSummaryContexts(interjections: [Interjection]) -> [String] {
        let records: [[String: String]] = interjections.map { interjection in
            [
                "id": interjection.id,
                "anchorBefore": LocalInterjectionSummaryPolicy.boundedAnchorBefore(interjection.anchor.anchorBefore),
                "anchorAfter": LocalInterjectionSummaryPolicy.boundedAnchorAfter(interjection.anchor.anchorAfter),
                "note": String(LocalInterjectionSummaryPolicy.cleanSpokenNote(
                    interjection.cleanedTranscript ?? interjection.transcript ?? interjection.displayText ?? ""
                ).prefix(2_000))
            ]
        }
        var batches: [[[String: String]]] = []
        var current: [[String: String]] = []
        for record in records {
            let candidate = current + [record]
            if !current.isEmpty, encodedLocalSummaryContext(candidate).count > 6_500 {
                batches.append(current)
                current = [record]
            } else {
                current = candidate
            }
        }
        if !current.isEmpty { batches.append(current) }
        return batches.map(encodedLocalSummaryContext)
    }

    private func encodedLocalSummaryContext(_ records: [[String: String]]) -> String {
        let payload: [String: Any] = [
            "schemaVersion": "local-interjection-summary.v1",
            "itemTitle": selectedItem.title,
            "interjections": records
        ]
        guard JSONSerialization.isValidJSONObject(payload),
              let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
              let json = String(data: data, encoding: .utf8) else {
            return records.enumerated().map { index, record in
                "\(index + 1). \(record["note"] ?? "")"
            }.joined(separator: "\n")
        }
        return json
    }

    private func turnTitleText(_ turn: ConversationTurn) -> String {
        switch turn.turnType {
        case "interjection_summary":
            return "summary"
        case "assistant_response":
            return "AI response"
        default:
            return "turn"
        }
    }

    func resolvedFolderURL(_ setting: SavedFolderSetting) -> URL? {
        do {
            return try setting.resolvedURL()
        } catch {
            diagnostics["\(setting.bookmarkKey)Error"] = SafeErrorText.describe(error)
            return nil
        }
    }

    func requireStore() throws -> SQLiteSessionStore {
        if let store { return store }
        let url = try databaseURL()
        let store = try SQLiteSessionStore(path: url.path)
        self.store = store
        try configurePodcastDownloads(store: store)
        return store
    }

    func configureOfflineServices(store: SQLiteSessionStore) throws {
        let support = try applicationSupportDirectory()
        let ledger = OfflineStorageLedger(repository: store, rootDirectory: support)
        offlineStorageLedger = ledger
        localSourceImporter = LocalSourceImporter(
            repository: store,
            ledger: ledger,
            applicationSupportDirectory: support
        )
        followedSourceCoordinator = FollowedSourceCoordinator(repository: store, artworkFile: support.appending(path: FollowingArtworkCache.fileName), itemArtworkFile: support.appending(path: ItemArtworkStore.fileName), setAside: FollowingRuleInputs.setAside(store: store), signals: .app, suppressedEntry: notForMeSuppressedEntry)
        Task { [weak self] in await self?.loadNotForMe() } // read early; a refresh round still awaits it (#4285)
        guidedOnboardingCoordinator = GuidedOnboardingCoordinator(
            directory: support.appending(path: "GuidedOnboarding", directoryHint: .isDirectory),
            ledger: ledger
        )
        startOfflineServices(store: store, ledger: ledger)
    }

    var followCandidateDiscoveryHandler: ((LibraryItemSummary, URL) async throws -> [SourceCandidateEvidence])?

    func requireLocalSourceImporter() throws -> LocalSourceImporter {
        if let localSourceImporter { return localSourceImporter }
        let store = try requireStore()
        try configureOfflineServices(store: store)
        guard let localSourceImporter else {
            throw SessionKitError.persistenceFailed("local_source_importer_unavailable")
        }
        return localSourceImporter
    }

    func databaseURL() throws -> URL {
        if let databaseURLOverride {
            return databaseURLOverride
        }
        let directory = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        return directory.appending(path: "SpokenMarginsGate1.sqlite")
    }

    func loadFixtureItem(name: String) throws -> Item {
        guard let url = Bundle.main.url(forResource: name, withExtension: "json", subdirectory: "items") else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try ContractFixtureLoader.item(at: url)
    }

    func loadFixtureMap(name: String) throws -> ListeningMap {
        guard let url = Bundle.main.url(forResource: name, withExtension: "json", subdirectory: "maps") else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try ContractFixtureLoader.listeningMap(at: url)
    }

    func loadProfile(id: String) throws -> RuntimeCapabilityProfile {
        guard let url = Bundle.main.url(forResource: id, withExtension: "json", subdirectory: "capabilities") else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try ContractFixtureLoader.profile(at: url)
    }
}

#if canImport(AVFoundation)
private func voiceQualityName(_ voice: AVSpeechSynthesisVoice) -> String {
    if #available(iOS 16.0, macOS 13.0, watchOS 9.0, *) {
        switch voice.quality {
        case .default: return "Default"
        case .enhanced: return "Enhanced"
        case .premium: return "Premium"
        @unknown default: return "Unknown"
        }
    }
    return "Default"
}
#endif
