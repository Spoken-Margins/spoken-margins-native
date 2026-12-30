import SessionKit
import SessionKitAudio
import SessionKitPersistence
import SessionKitSharing
import SwiftUI
import UserNotifications
#if canImport(UIKit)
import UIKit

final class SpokenMarginsAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        UNUserNotificationCenter.current().delegate = ListeningReadyNotifications.shared
        DevicePowerSource.app.startMonitoring() // charging lengthens the render-ahead window (#2703)
        #if canImport(BackgroundTasks)
        AudioPreparationBackgroundController.shared.register()
        FollowedSourceBackgroundRefreshController.shared.register()
        ContinuedAudioPreparationController.shared.register()
        #endif
        WatchMarginReceiver.shared.activate() // Watch Margins (#2487), including a transfer that woke the app
        // A live session photo no Margin names (a crash between its move and the Margin's save) is removed once per launch,
        // before any live-session screen opens (#2708). It runs on the file worker, so it is off the main thread and
        // serialized with every filing; a screen can't open in the milliseconds before it. Unit tests have no launch to clean up after.
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
            Task.detached(priority: .utility) { await LiveSessionFileWorker.shared.sweepPhotos() }
            Task.detached(priority: .utility) { PauseComparisonFiles.sweep() } // a practice recording a killed app left (#7152)
            // Saved live-session photos, keyed by saved Margin id, for the item's screens (#4180). The records are
            // read off the main thread; app tests drive the lookup themselves.
            Task { @MainActor in SavedMarginPhotoIndex.shared.load(from: Gate1AppModel.liveSessionDirectory) }
        }
        return true
    }

    func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        if identifier == BackgroundVoiceModelTransport.sessionIdentifier {
            BackgroundVoiceModelTransport.shared.handleBackgroundEvents(completion: completionHandler)
            return
        }
        guard identifier == PodcastDownloadCoordinator.backgroundSessionIdentifier else {
            completionHandler()
            return
        }
        PodcastBackgroundSessionEvents.store(completionHandler)
    }
}
#endif

@main
@MainActor
struct SpokenMarginsApp: App {
    #if canImport(UIKit)
    @UIApplicationDelegateAdaptor(SpokenMarginsAppDelegate.self) private var appDelegate
    #endif
    @StateObject private var model: Gate1AppModel
    @StateObject private var sharingCoordinator: Build23SharingCoordinator
    @StateObject private var catalogDrawer: CatalogDrawerModel
    @StateObject private var firstRunGuide: FirstRunGuideModel
    @StateObject private var firstRunArrival: FirstRunArrivalFeed
    @StateObject private var playbackStartCue: PlaybackStartCue
    @StateObject private var bridge: BridgeService
    @Environment(\.scenePhase) private var scenePhase
    private let memoryFootprint: MemoryFootprintRecorder
    private let systemConditions: SystemConditionRecorder
    #if canImport(MetricKit)
    private let memoryExits: MemoryExitMetricsSubscriber
    private let previousRunExit: PreviousRunExitRecorder
    #endif

    init() {
        #if targetEnvironment(simulator)
        // A simulator's main thread has 8 MB of stack and an iPhone's has 1 MB, so the player that crashed Build 39 on
        // the phone passed every test (#5993). First, before any screen is built: every simulator run, app-hosted tests,
        // UI tests, journeys and the Test Desk, now faults past the iPhone's limit (#5995). Device builds never compile it.
        IPhoneStackLimit.installOnMainThreadIfSimulator()
        #endif
        // How long each launch takes to reach a usable screen, kept across launches (#3752). First, so the
        // time before the model exists counts. Unit tests have no launch to time.
        let runningTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        if !runningTests {
            LaunchRecorder.shared = LaunchRecorder()
        }
        // iOS's Speech Recognition prompt waits for the listener's Yes (#5016). Scripted journeys have no card (it is hidden
        // under the first-run suppression) and tap Allow on iOS's prompt, so they keep the gate open as before.
        // Unit tests close it for good (#5398): nothing in an app-hosted test answers iOS's prompt, so the first spoken save's
        // transcription raised it, the host app went inactive and stayed so, and every later test that needs the app active
        // (hear it land, the footnote chime) failed. Closed, an undecided answer throws `speech_recognition_not_yet_asked`.
        if runningTests {
            SpeechAuthorizationAsk.setMayAskSystem { false }
        } else if !UITestingHooks.suppressesFirstRun {
            SpeechAskController.installGate()
        }
        let model = Gate1AppModel.makeApplicationModel()
        DefaultsCache.primeModelPreferences() // read off the main thread before any screen draws (#5741)
        // Memory use and memory kills, in Diagnostics (#122). Unit tests keep nothing on disk.
        let pinnedDiagnostics = PinnedDiagnostics(diagnostics: model.runtimeDiagnostics)
        LaunchRecorder.shared?.attach { key, value in pinnedDiagnostics.set(key, value) }
        // The hang probe starts when the root view appears, not only when the app turns active, so a slow cold
        // launch's stall is reported (#3752). `startHangTelemetry` can run again at any time.
        LaunchRecorder.shared?.onRootAppeared = { [weak model] in model?.startHangTelemetry() }
        let memoryFootprint = MemoryFootprintRecorder(diagnostics: pinnedDiagnostics,
                                                      fileURL: runningTests ? nil : MemoryFootprintRecorder.defaultFileURL)
        memoryFootprint.start(observing: model)
        self.memoryFootprint = memoryFootprint
        #if canImport(MetricKit)
        let memoryExits = MemoryExitMetricsSubscriber()
        memoryExits.start { line in pinnedDiagnostics.set(MemoryExitMetricsSubscriber.diagnosticsKey, line) }
        self.memoryExits = memoryExits
        #endif
        // Why iOS ended the last run, and the heat and memory warnings of this one, in Diagnostics (#1682).
        // Unit tests have no MetricKit history to read.
        let systemConditions = SystemConditionRecorder { [weak model] kind, fields in
            model?.recordDeveloperDiagnostic(kind, fields)
        }
        systemConditions.start()
        self.systemConditions = systemConditions
        #if canImport(MetricKit)
        let previousRunExit = PreviousRunExitRecorder()
        if !runningTests {
            previousRunExit.start { [weak model] kind, fields in
                model?.recordDeveloperDiagnostic(kind, fields)
                LaunchRecorder.shared?.noteExit(fields: fields) // the event log's 300 can push it out (#3752)
            }
        }
        self.previousRunExit = previousRunExit
        #endif
        #if !SPOKEN_MARGINS_LEGACY
        ListeningEditionShortcutBridge.model = model
        #endif
        OutsideBookBridge.model = model // Resume takes a book session back off its book (#1989)
        // Before the app delegate files a Watch transfer that woke the app, so an "On this episode" Margin reaches its item (#6522).
        PlayerRunController.attach(model)
        #if SM_LOCKED_MARGIN_SPIKE
        model.installLockedMarginIntentBridge() // phone builds only (#3086)
        #endif
        #if canImport(BackgroundTasks) && canImport(UIKit)
        // The same refresh as in the foreground, with the same six-hour staleness (#170).
        FollowedSourceBackgroundRefreshController.shared.install { [weak model] in await model?.performFollowedSourceRefresh(force: false, trigger: .background) }
        #endif
        // A voice download iOS finished or woke the app for in the background carries on (#1819).
        BackgroundVoiceModelTransport.shared.onBackgroundEvents = { [weak model] in
            Task { @MainActor in await model?.requireVoiceDownloads().resumePending() }
        }
        // Which notes this phone's voices can read, so the count of new Margins follows them (#3402).
        WrittenMarginVoiceCoverage.shared.install { [weak model] in
            Task { @MainActor in model?.hangTelemetry.labels.scoped("writtenMarginVoicesChanged") { model?.writtenMarginVoicesChanged() } }
        }
        _model = StateObject(wrappedValue: model)
        _playbackStartCue = StateObject(wrappedValue: PlaybackStartCue(model: model, pinned: pinnedDiagnostics))
        _bridge = StateObject(wrappedValue: BridgeService(store: BridgeService.makeStore()))
        _sharingCoordinator = StateObject(
            wrappedValue: Build23SharingCoordinator(model: model)
        )
        let guide = FirstRunGuideModel()
        _firstRunGuide = StateObject(wrappedValue: guide)
        // Started before the share drain runs, so a page shared before the first launch is the pick's to offer (#5626).
        let arrival = FirstRunArrivalFeed(
            pickSeen: guide.pickSeen || UITestingHooks.suppressesFirstRun || SpokenMarginsTerms.acceptedVersion(in: .standard) != nil
                || UserDefaults.standard.bool(forKey: CatalogDrawerModel.seenKey)
                || (UserDefaults.standard.stringArray(forKey: Gate1AppModel.onboardingStepsKey) ?? []).contains(OnboardingStep.heardFirstMargin.rawValue),
            probe: FirstRunArrivalFeed.handoffFolders()) // so the pick's first frame knows what was shared (#6147)
        _firstRunArrival = StateObject(wrappedValue: arrival)
        guide.arrival = arrival
        model.firstRunArrivalSink = arrival
        HearItLandState.shared.onFirstMarginLeftUnheard = { [weak guide] in guide?.promptDismissed() }
        let drawer = CatalogDrawerModel(
            store: CatalogDrawerModel.makeStore(),
            subscriptions: { [weak model] in model?.feedSubscriptions ?? [] },
            follow: { [weak model] feedURL in
                guard let model else { throw CancellationError() }
                return try await model.followCatalogFeed(feedURL)
            },
            // One factory for every follow preview, so the drawer's and Your AI's New shows sheet behave alike (#5474).
            makeOPMLImport: { [weak model] in
                model?.makeOPMLImport() ?? OPMLImportModel(subscriptions: { [] }, follow: { _ in throw CancellationError() })
            },
            searcher: CatalogDrawerModel.makeSearcher(),
            startFirstListen: { [weak model] sourceIds, allowsWelcome in
                await model?.startFirstListen(pickedSourceIds: sourceIds, allowsWelcomeSample: allowsWelcome)
            },
            libraryHoldsFriendPacket: { [weak model] in await model?.libraryHoldsFriendPacket() ?? true },
            openFriendLink: { [weak model] url in model?.openShareLink(url) },
            packetOpenFailures: model.packetOpenFailures,
            packs: CatalogDrawerPackActions(
                // Follow all (#4285): the first source fetches its episodes at once, the rest wait for one refresh.
                followQuietly: { [weak model] feedURL in
                    guard let model else { throw CancellationError() }
                    return try await model.followCatalogFeed(feedURL, refreshAfter: false)
                },
                refreshAfterBatch: { [weak model] in
                    _ = await model?.performFollowedSourceRefresh(force: false, trigger: .afterFollow)
                },
                notForMe: { [weak model] in
                    await model?.loadNotForMe()
                    return model?.notForMeSnapshot ?? .empty
                },
                currentNotForMe: { [weak model] in model?.notForMeSnapshot ?? .empty },
                hiddenSources: { [weak model] in await model?.notForMeHiddenSources() ?? [] },
                hide: { [weak model] entry, sourceId in
                    await model?.hideNotForMeSource(feedURL: entry.feedURL, title: entry.title, artworkURL: entry.artworkURL, sourceId: sourceId)
                },
                showAgain: { [weak model] feedURL in await model?.showNotForMeSourceAgain(feedURL: feedURL) },
                unfollow: { [weak model] feedURL, sourceId in await model?.unfollowCatalogFeed(feedURL, sourceId: sourceId) ?? false }
            ),
            episodes: .live(model),
            guide: guide,
            guidedListen: { [weak model] sourceId in await model?.startGuidedListen(sourceId: sourceId) ?? false },
            // Listen without following, and the pack tasters (#6005).
            taste: .live(model)
        )
        model.notForMe.catalog = { [weak drawer] in drawer?.catalog }
        // A closed "Suggested by your AI" preview drops what it settled: what it followed, and what it couldn't offer.
        // A banner's Review opens a waiting collection from the listener's AI in this drawer (#5474).
        model.aiFollowListsModel.drawer = drawer
        drawer.importClosed = { [weak model] importer in
            guard importer.origin == .assistant else { return }
            model?.aiFollowSuggestionsModel.remove(urls: importer.settledFeedLinks())
        }
        _catalogDrawer = StateObject(wrappedValue: drawer)
        // Where the presenter is wired to the drawer, before any failure can exist (#4834): the one place the drawer is told.
        model.packetOpenFailures.onCloseNotice = { [weak model, weak drawer] in
            guard let model, let drawer else { return }
            drawer.friendFileFailed(at: drawer.isPresented ? .elsewhere : FirstLaunchWelcomeOrder.Place(model))
        }
        #if !SPOKEN_MARGINS_LEGACY
        FollowPodcastsShortcutBridge.catalogDrawer = drawer
        FollowPodcastsShortcutBridge.prepare = { [weak model] in
            // The root view's own bootstrap, which then does nothing when it appears.
            MainThreadOperationLabels.shared.scoped("shortcut.followPodcasts.bootstrap") { model?.bootstrapLibraryIfNeeded() }
            await model?.publishFeedSubscriptionsAfterChange()
        }
        FollowPodcastsShortcutBridge.sheetIsOpen = { [weak model] in
            guard let model else { return false }
            return model.isTermsOfUsePresented || model.isHelpPresented || model.isSharingInterjectionsPresented
        }
        #endif
    }

    private func open(_ url: URL) {
        // First, before any router can swallow it: the export then tells a Live Activity tap that reached the app from
        // one that never did. Kind, host word and command only, never a path, query or key (#4031).
        model.recordDeveloperDiagnostic("url.received", IncomingURLDiagnostic.fields(
            for: url, appScheme: Gate2CompactCommandURL.scheme, compactHost: Gate2CompactCommandURL.host))
        let url = UITestingHooks.handedOffShareLink(url) ?? url
        if LiveSessionLinkRouter.shared.handle(url) { return }
        // A list of shows opened from Files or Mail (#4046 PR 5): its import preview, never the Library.
        if OPMLOpenRouter.opens(url), catalogDrawer.openFileImport(url) { return }
        // A friend's file comes before the first-run drawer (#3291). A taster link is on the same hosts but is no
        // friend's file: it never reports opening or failing to the drawer, so it must not hold the first run back (#6514).
        if (ShareLinkURL.isOnShareHost(url) && TasterLink(url) == nil)
            || (url.isFileURL && url.pathExtension.lowercased() == SpokenMarginsPackageArchive.fileExtension) {
            catalogDrawer.friendFileArrived()
        }
        model.handleIncomingURL(url)
    }

    var body: some Scene {
        WindowGroup {
            Gate1RootView()
                // The app's one tint (#3733): toggles follow SwiftUI's tint, not the asset catalog's accent, so both read the same token.
                // Set here rather than in Gate1RootView, a hot file at its line ceiling; the effect is the same, this is the root.
                .tint(AppColors.evergreen)
                .presentationSceneToken()
                .environmentObject(model)
                .environmentObject(sharingCoordinator)
                .environmentObject(catalogDrawer)
                .environment(\.catalogDrawerIfPresent, catalogDrawer)
                .environmentObject(firstRunGuide)
                .environment(\.firstRunGuide, firstRunGuide)
                .environmentObject(bridge)
                // Nil outside a UI test that names an appearance: the app follows the device (#4017).
                .preferredColorScheme(UITestingHooks.appearanceRequest.flatMap { $0 == "dark" ? ColorScheme.dark : ($0 == "light" ? .light : nil) })
                .onReceive(NotificationCenter.default.publisher(for: ListeningReadyNotifications.opened)) { _ in model.openReadyListeningEdition() }
                .onOpenURL(perform: open)
                .screenshotChecksSheet(on: .root)
                .onCompatibleChange(of: scenePhase) { phase in
                    if phase == .active {
                        MainThreadOperationLabels.shared.scoped("scene.active") { model.handleAppBecameActive() }
                        // Opening the app takes the mark's choices off the Lock Screen card (#6854).
                        if MarkLockScreenCard.mark != nil { model.showOnMarkCard(nil) }
                        // #4342: Margins to Zotero, a singleton beside the model (never an environment object). It reads
                        // its kept key off the main thread. PaperSourcesState isn't touched here: the quiet check of a key
                        // kept from before #4342 runs when the Zotero page opens, the only place sending can be turned on.
                        MainThreadOperationLabels.shared.scoped("scene.active.zoteroNotes") {
                            ZoteroNoteSync.shared.start(store: { [weak model] in model?.store })
                        }
                        // A decision made in iOS Settings, or Margins that waited through a relaunch, are settled wherever the listener is (#4715).
                        SpeechAskController.shared.reconcile(model: model)
                        // Pictures a screenshot shortcut asked to have checked are asked about once (#5838).
                        ScreenshotChecksController.shared.look()
                    } else if phase == .inactive || phase == .background {
                        MainThreadOperationLabels.shared.scoped("scene.inactiveOrBackground") { model.handleAppBecameInactiveOrBackground(entersBackground: phase == .background) }
                        MainThreadOperationLabels.shared.scoped("scene.inactiveOrBackground.zoteroNotes") { ZoteroNoteSync.shared.stop() }
                        #if canImport(BackgroundTasks) && canImport(UIKit)
                        if phase == .background {
                            // Read off main (#2508): the published list can predate the launch refresh.
                            Task { await model.publishFeedSubscriptionsAfterChange(); FollowedSourceBackgroundRefreshController.shared.schedule(enabled: !model.feedSubscriptions.isEmpty) }
                        }
                        #endif
                    }
                }
                #if canImport(UIKit)
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
                    model.handleMemoryWarning()
                }
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.willTerminateNotification)) { _ in
                    model.handleApplicationWillTerminate()
                }
                #endif
                .task {
                    MainThreadOperationLabels.shared.scoped("launch.sourceLinkHandoffs") { model.importPendingSourceLinkHandoffs() }
                    // A share sent while the app stays in front, beside Safari on an iPad, arrives without leaving it (#6529).
                    ExtensionHandoffWatch.shared.start { [weak model] in
                        MainThreadOperationLabels.shared.scoped("extensionHandoff.signal") { model?.importPendingSourceLinkHandoffs() }
                    }
                    SpeechAskController.shared.reconcile(model: model)
                    #if DEBUG
                    // The screen tour's packets (#3237) open the way a listener's tap does.
                    if let packet = UITestingHooks.packetToOpen() { open(packet) }
                    #endif
                }
                #if DEBUG
                .overlay {
                    // The screen tour's Live Activity card (#1940); only a UI-test launch names a text size.
                    if let name = UITestingHooks.liveActivityPreviewTextSize,
                       let preview = LiveActivityTourPreview(textSizeName: name) {
                        preview
                    }
                }
                #endif
        }
    }
}
