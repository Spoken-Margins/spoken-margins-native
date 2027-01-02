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

/// Library bootstrap and launch seeding (#1020).
extension Gate1AppModel {
    /// Try again on the "this version can't open your Library" note (#1969). A half-finished open can leave a store
    /// behind that the bootstrap guard would trust, so this forgets it and opens again. Nothing is reset or deleted.
    func retryLibraryOpen() {
        guard libraryAccessError != nil else { return }
        store = nil
        bootstrapLibraryIfNeeded()
    }

    /// Opens the Library on the calling (main) thread. A cold launch uses `bootstrapLibraryAtLaunch()` instead, which reads
    /// the Library off the main thread; a caller that can't wait, such as a link that arrives while that read runs, finishes
    /// the launch here, and the launch's own read is then thrown away (#3752).
    func bootstrapLibraryIfNeeded() {
        if let pending = launchLibraryRead.takePending() {
            finishLibraryBootstrap(pending, read: nil)
            launchLibraryRead.runAfterTakeOver()
            objectWillChange.send() // the Library tab's loading line goes (#3752)
            return
        }
        guard let start = startLibraryBootstrap() else { return }
        finishLibraryBootstrap(start, read: nil)
    }

    /// The main-thread half before the Library read: opens the store, settles what a quit left behind, seeds the welcome
    /// items. Nil when there is nothing to open, a UI-test seed finished the launch, or the store could not be opened.
    func startLibraryBootstrap() -> LibraryBootstrapStart? {
        guard pendingUITestingSeed != nil || (libraryItems.isEmpty && store == nil) else { return nil }
        SessionShareFiles.removeLeftovers() // files of a multi-session share whose sheet died with the app (#1528)
        removeInterruptedPDFOriginalWrites() // temporary files of an original PDF a quit cut short (#4338)
        do {
            let store = try requireStore()
            libraryAccessError = nil
            purgeExpiredEpisodeMapPreparationJobs(store: store)
            finishInterruptedPermanentDeletes(store: store)
            let seed = pendingUITestingSeed ?? UITestingLaunchSeed.none; pendingUITestingSeed = nil
            switch seed {
            case .none: break
            case .keepLibrary:
                try UITestingLaunchSeedWriter.importCoopLayerIfRequested(into: store)
                try UITestingLaunchSeedWriter.markListenerMarginSharedIfRequested(into: store)
                try UITestingLaunchSeedWriter.seedFollowedShowIfRequested(into: store)
            case .firstRun: try store.reset() // then the launch goes on as a new install's does
            case .fixture: resetAndSeed(); return nil
            case .importedPDF: resetAndSeed(); try importObsidianMarkdownFiles(urls: [UITestingLaunchSeedWriter.writePDF()]); return nil
            case .text, .offlinePodcast, .publisherVoiceArticle:
                let seeded = try UITestingLaunchSeedWriter.write(seed, into: store)
                try UITestingLaunchSeedWriter.seedFollowedShowIfRequested(into: store)
                try seedUITesting(store: store, item: seeded); return nil
            }
            // Only whether the Library is empty: the full Library read waits for `finishLibraryBootstrap`, which a cold
            // launch runs after reading it off the main thread (#3752). The items alone are what the rows are made from.
            let libraryIsEmpty = try store.listItemSummaries().isEmpty
            libraryWasEmptyAtLaunch = libraryIsEmpty
            if !UITestingHooks.suppressesFirstRun { runHeardFirstMarginMigration(libraryWasEmptyAtLaunch: libraryIsEmpty) }
            let storedWelcomeSampleVersion = UserDefaults.standard.integer(
                forKey: Self.welcomeSampleSeedVersionKey
            )
            if Self.shouldSeedWelcomeSample(
                libraryIsEmpty: libraryIsEmpty,
                storedVersion: storedWelcomeSampleVersion,
                isUITesting: UITestingHooks.suppressesFirstRun
            ) {
                let (item, map) = try makeAppOverviewSample()
                try store.saveItem(item)
                try store.saveListeningMap(map)
                diagnostics["welcomeSample"] = "seeded:v\(Self.welcomeSampleSeedVersion)"
            }
            // A new install never gets the tour item (#5873): its one way to learn the app is the welcome.
            if !UITestingHooks.suppressesFirstRun,
               !isFirstSessionEligible,
               !UserDefaults.standard.bool(forKey: Self.guidedOnboardingTombstoneKey),
               UserDefaults.standard.integer(forKey: Self.guidedOnboardingSeedVersionKey) < 1,
               !(try store.hasLiveItem(id: Self.guidedOnboardingItemId)) {
                try store.saveItem(Self.makeBundledGuidedOnboardingItem())
                try store.saveListeningMap(Self.makeBundledGuidedOnboardingMap())
                UserDefaults.standard.set(1, forKey: Self.guidedOnboardingSeedVersionKey)
                diagnostics["guidedOnboardingItem"] = "bundled_fallback_seeded"
            }
            if !UITestingHooks.suppressesFirstRun,
               storedWelcomeSampleVersion < Self.welcomeSampleSeedVersion {
                UserDefaults.standard.set(
                    Self.welcomeSampleSeedVersion,
                    forKey: Self.welcomeSampleSeedVersionKey
                )
            }
            try UITestingLaunchSeedWriter.seedStallStreamIfRequested(into: store) // Debug only (#7196)
            // The engine is installed in `finishLibraryBootstrap`, after the Library read: installing it turns on the
            // Lock Screen and Live Activity command queue, whose commands must find the restored session (#3752).
            let recordingDraftNotice = reconcileRecordingDrafts(store: store)
            return LibraryBootstrapStart(store: store, recordingDraftNotice: recordingDraftNotice, activeItemIdAtStart: activeItemId)
        } catch {
            failLibraryBootstrap(error)
            return nil
        }
    }

    /// The rest, from the Library read on. `read` is that read made off the main thread; nil reads it here.
    func finishLibraryBootstrap(_ start: LibraryBootstrapStart, read: LaunchLibraryRead.Result?) {
        let store = start.store, recordingDraftNotice = start.recordingDraftNotice
        do {
            if engine == nil {
                installEngine(try makeEngine(store: store))
            }
            sweepMarginEndTailBackups() // an Undo the app was killed before finishing: the removal stands (#5593)
            // Installing the Supertonic client establishes the current render
            // signature. Re-project rows so startup readiness never reuses a
            // manifest from an obsolete voice or model identity.
            // The Recently Deleted rows come from this same read: the snapshot already holds deleted items, so a
            // second `listDeletedItemSummaries` pass would read the whole item table again (#2508).
            let libraryRead = try read?.snapshot.get() ?? LibraryReadSnapshot.read(store: store, hiddenSenders: hiddenSenders.current)
            let launchData = settleCollectionImports(libraryRead, store: store) // an import ended mid-way is settled before the first draw (#3769)
            if !libraryRead.unreadParts.isEmpty { diagnostics["libraryReadUnread"] = libraryRead.unreadParts.joined(separator: ",") }
            let rows = LibraryRowBuilder.rows(from: launchData, context: startupAudioContext)
            let deletedRows = Self.recentlyDeletedRows(from: launchData)
            let hadMargin = try reconcileOnboardingEvidence(items: launchData.liveItems, store: store)
            settleFirstSessionAtLaunch(ownMarginAtLaunch: hadMargin) // #5873
            WatchReturnToAppTipNotice.shared.noteLibraryLoaded(hadMargin: hadMargin)
            try recoverInterruptedAIJobs(store: store); settleOrphanedTranscriptions(store: store)
            placePendingStopsInBackground() // stop sets still waiting for their text, off the main thread (#5475)
            libraryItems = rows
            if let stored = launchData.collections { libraryCollections.publish(stored, folders: launchData.libraryFolders, entryWhys: launchData.collectionEntryWhys) }
            recentlyDeletedItems = deletedRows
            let availableItemIDs = Set(rows.map(\.id))
            var writtenMarginNotice: String?
            // A launch read that came back after a link, a Shortcut or a tap opened or started an item (the main thread
            // was free while it ran, #3752) leaves that item and its session alone instead of restoring over them.
            let somethingStartedMeanwhile = read != nil
                && (snapshot.sessionId != nil || activeItemId != start.activeItemIdAtStart)
            if somethingStartedMeanwhile {
                diagnostics["restoredSessionMode"] = "skipped_newer_start"
            } else if let restoredSession = launchData.sessions.first(where: {
                Self.isResumableSession($0) && availableItemIDs.contains($0.itemId)
            }), let engine {
                activeItemId = restoredSession.itemId
                snapshot = try engine.inspectSession(sessionId: restoredSession.id)
                try prepareSourceMediaPlayback(itemId: restoredSession.itemId, protection: read?.protection)
                selectedItem = try loadItemDetail(id: restoredSession.itemId, store: store)
                diagnostics["restoredSession"] = restoredSession.id
                diagnostics["restoredSessionMode"] = "paused_without_autoplay"
            } else if let first = rows.first {
                activeItemId = first.id
                selectedItem = try loadItemDetail(id: first.id, store: store)
            } else {
                selectedItem = ItemDetailState()
            }
            settleReviewPlacesAtLaunch()
            refreshMarginRows() // first: a restored reply finds the Margin it answers in these rows (#473)
            writtenMarginNotice = restoreUnfinishedWrittenMargin(store: store, availableItemIDs: availableItemIDs)
            tryRefreshOfflineStorageUsage()
            diagnostics["libraryBootstrap"] = "loaded:\(rows.count)"
            LaunchRecorder.shared?.markLibraryReady(items: rows.count) // time to the first usable screen (#3752)
            reportSuccess(rows.isEmpty ? "Add a source to begin." : "Library ready.")
            // One status line holds one message, so a spoken-draft notice (#951) and this one share it.
            if let notice = [recordingDraftNotice, writtenMarginNotice].compactMap({ $0 }).joined(separator: " ").nilIfEmpty {
                reportWarning(notice)
            }
            // Read again, not from `launchData`: restoring the session above can re-prepare a manifest or finish a session.
            Task { @MainActor [weak self] in await self?.refreshAudioPreparationPresentation(announceNewCompletions: true) }
            scheduleAutomaticAudioPreparationIfNeeded()
            // Recover missing opening windows as well as durable jobs. Yield
            // between items so a populated Library remains interactive.
            let startupCandidates = Self.startupPreparationCandidates(rows)
            Task { @MainActor [weak self] in
                for itemId in startupCandidates {
                    guard !Task.isCancelled, let self else { return }
                    self.scheduleStartupAudioPreparationIfNeeded(itemId: itemId)
                    await Task.yield()
                }
            }
            startForegroundAudioPreparationIfNeeded()
        } catch {
            failLibraryBootstrap(error)
        }
    }

    private func failLibraryBootstrap(_ error: Error) {
            libraryAccessError = LibraryOpenFailureText.message(for: error) // a read error is not an incompatible build (#6386)
            diagnostics["libraryBootstrap"] = "failed_without_reset:\(SafeErrorText.describe(error))"
            LaunchRecorder.shared?.markLibraryFailed()
            reportFailure(error, context: "Library bootstrap failed")
    }

    /// Finishes a UI-test launch whose seed writer has reset the store and added `item`.
    private func seedUITesting(store: SQLiteSessionStore, item: Item) throws {
        self.store = store
        try configurePodcastDownloads(store: store)
        installEngine(try makeEngine(store: store))
        activeItemId = item.id
        if item.mediaType == "text" { liveSpeechFallbackItemIds.insert(item.id) }
        snapshot = SessionSnapshot()
        libraryItems = try loadLibraryRows(store: store)
        recentlyDeletedItems = []; dismissTrashUndo()
        selectedItem = try loadItemDetail(id: item.id, store: store)
        diagnostics = ["runtimeProfile": selectedProfileId, "uiTestFixture": item.id, "speechRate": String(format: "%.2f", speechRate)]
        reportSuccess("Loaded UI test item \(item.title).")
    }

    static func shouldSeedWelcomeSample(
        libraryIsEmpty: Bool,
        storedVersion: Int,
        isUITesting: Bool
    ) -> Bool {
        libraryIsEmpty && storedVersion < welcomeSampleSeedVersion && !isUITesting
    }

    func resetAndSeed() {
        do {
            if Self.isRunningUnitTests, databaseURLOverride == nil {
                databaseURLOverride = FileManager.default.temporaryDirectory
                    .appending(path: "spoken-margins-tests-\(UUID().uuidString).sqlite")
            }
            let databaseURL = try databaseURL()
            let store = try SQLiteSessionStore(path: databaseURL.path)
            try store.reset()
            let item = try loadFixtureItem(name: "text-with-listening-map")
            let map = try loadFixtureMap(name: "valid-listening-map")
            let fillers = UITestingLaunchSeed.libraryFillerItems(
                count: UITestingHooks.libraryFillerCount, fixtureAddedAt: item.createdAt ?? Date()
            )
            for seeded in [item] + fillers { try store.seed(item: seeded) }
            try store.seed(map: map)
            self.store = store
            try configurePodcastDownloads(store: store)
            installEngine(try makeEngine(store: store))
            activeItemId = item.id
            snapshot = SessionSnapshot()
            libraryItems = try loadLibraryRows(store: store)
            recentlyDeletedItems = []
            dismissTrashUndo()
            selectedItem = try loadItemDetail(id: item.id, store: store)
            diagnostics = [
                "runtimeProfile": selectedProfileId,
                "seededItems": String(1 + fillers.count),
                "database": databaseURL.lastPathComponent
            ]
            exportPreview = ""
            exportSpokenNoteFootnote = nil
            refreshMarginRowsInBackground()
            tryRefreshOfflineStorageUsage()
            reportSuccess("Listening queue ready.")
        } catch {
            reportFailure(error, context: "Reset and seed failed")
        }
    }

    func addSampleItem() {
        do {
            let store = try requireStore()
            let (item, map) = try makeAppOverviewSample()
            try store.saveItem(item)
            try store.saveListeningMap(map)
            if engine == nil {
                installEngine(try makeEngine(store: store))
            }
            activeItemId = item.id
            try refreshLibraryRows(store: store)
            selectedItem = try loadItemDetail(id: item.id, store: store)
            screen = .item
            reportSuccess("Sample added.")
        } catch {
            reportFailure(error, context: "Add sample failed")
        }
    }

    func startGuidedOnboarding() {
        do {
            let store = try requireStore()
            if !(try store.hasLiveItem(id: Self.guidedOnboardingItemId)) {
                try store.saveItem(Self.makeBundledGuidedOnboardingItem())
                try store.saveListeningMap(Self.makeBundledGuidedOnboardingMap())
                UserDefaults.standard.set(1, forKey: Self.guidedOnboardingSeedVersionKey)
                UserDefaults.standard.removeObject(forKey: Self.guidedOnboardingTombstoneKey)
                try refreshLibraryRows(store: store)
            } else if try store.listeningMapId(itemId: Self.guidedOnboardingItemId) == nil { // whether there is one (#2506)
                try store.saveListeningMap(Self.makeBundledGuidedOnboardingMap())
            }
            if engine == nil {
                installEngine(try makeEngine(store: store))
            }
            restoreOnboardingCard()
            isHelpPresented = false
            setGuidedOnboardingStage(onboardingProgress.tourResumeStage)
            startItem(id: Self.guidedOnboardingItemId)
        } catch {
            reportFailure(error, context: "Guided tour setup failed")
        }
    }
}
