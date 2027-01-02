import Foundation
import SessionKit
import SessionKitPersistence

/// The first session and the Library's Getting started rows (#5873, #5836). The rules are `FirstSession` and
/// `GettingStarted` in SessionKit; this reads and writes the UserDefaults facts they take.
extension Gate1AppModel {
    // MARK: First session

    /// This install started on this build or later with an empty Library and no earlier run. Never under unit tests.
    var isFirstSessionEligible: Bool {
        !Self.isRunningUnitTests && DefaultsCache.standard(FirstSession.eligibleKey).bool
    }

    /// Expert tools wait while this is on: the Add sheet's extra ways in, Listening options' chatbot panel.
    /// `@_optimize(none)`: in Release, Xcode 27.2's SimplifyCFG pass crashes on this getter ("cannot get borrow
    /// introducers for unknown guaranteed value", #5996). It runs on view updates only, so skipping the optimizer costs nothing.
    @_optimize(none)
    var isFirstSessionOn: Bool {
        let defaults = UserDefaults.standard
        return FirstSession.isOn(
            eligible: isFirstSessionEligible,
            ended: defaults.bool(forKey: FirstSession.endedKey),
            heardFirstMargin: onboardingProgress.isComplete(.heardFirstMargin),
            ownMarginSavedBeforeThisLaunch: false, // settled into `endedKey` at launch
            firstLaunchDay: defaults.string(forKey: FirstSession.firstLaunchDayKey),
            today: FirstSession.dayStamp(Date()),
            storeOpened: store != nil)
    }

    /// Called from the heard-first-Margin migration's fresh-install branch, the one launch that knows this install is new.
    func markFirstSessionEligible(libraryWasEmptyAtLaunch: Bool, hasRunBefore: Bool) {
        guard !Self.isRunningUnitTests,
              FirstSession.isEligible(libraryWasEmptyAtLaunch: libraryWasEmptyAtLaunch, hasRunBefore: hasRunBefore)
        else { return }
        let defaults = UserDefaults.standard
        defaults.set(true, forKey: FirstSession.eligibleKey)
        defaults.set(FirstSession.dayStamp(Date()), forKey: FirstSession.firstLaunchDayKey)
        diagnostics["firstSession"] = "eligible"
    }

    /// Each launch: a launch after a Margin of the listener's own was saved, or on a later day, ends the session for good.
    func settleFirstSessionAtLaunch(ownMarginAtLaunch: Bool) {
        let defaults = UserDefaults.standard
        guard isFirstSessionEligible, !defaults.bool(forKey: FirstSession.endedKey) else { return }
        let on = FirstSession.isOn(
            eligible: true,
            heardFirstMargin: onboardingProgress.isComplete(.heardFirstMargin),
            ownMarginSavedBeforeThisLaunch: ownMarginAtLaunch,
            firstLaunchDay: defaults.string(forKey: FirstSession.firstLaunchDayKey),
            today: FirstSession.dayStamp(Date()),
            storeOpened: true)
        if !on {
            defaults.set(true, forKey: FirstSession.endedKey)
            diagnostics["firstSession"] = "ended"
        }
    }

    /// Whether a held-back tool shows now. The Export menu reads the own-Margin rows on every install.
    func firstSessionShows(_ tool: FirstSession.RevealedTool) -> Bool {
        FirstSession.shows(tool, isOn: isFirstSessionOn, ownMarginCount: marginRows.count)
    }

    // MARK: Getting started

    var gettingStartedOrder: [GettingStarted.Row] {
        GettingStarted.rows(pickedTile: UserDefaults.standard.string(forKey: GettingStarted.pickedTileKey)
            .flatMap(FirstRunGuide.Tile.init(rawValue:)))
    }

    var gettingStartedTicks: Set<GettingStarted.Row> {
        GettingStarted.ticks(
            heardFirstMargin: onboardingProgress.isComplete(.heardFirstMargin),
            // The stored `firstInterjection` step (marked at the save and from the store at launch) holds before the
            // Margin rows' first read lands; the live count covers the moment between.
            ownMarginCount: onboardingProgress.isComplete(.firstInterjection) ? max(1, marginRows.count) : marginRows.count,
            followCount: feedSubscriptions.count,
            savedFromShareSheet: onboardingProgress.isComplete(.savedFromShareSheet),
            heardPausesGone: hasHeardPausesGo)
    }

    var gettingStartedOpenRows: [GettingStarted.Row] {
        GettingStarted.openRows(
            order: gettingStartedOrder, ticks: gettingStartedTicks,
            shownTickedOnce: GettingStarted.rows(stored: UserDefaults.standard.stringArray(forKey: GettingStarted.shownTickedKey)))
    }

    var isGettingStartedDismissed: Bool {
        UserDefaults.standard.bool(forKey: GettingStarted.dismissedKey)
    }

    /// The rows one Library appearance draws, and stores what it showed ticked so those are gone from the next. None,
    /// and nothing stored, when the section isn't drawn; the Library then places no section at all.
    func gettingStartedRowsForAppearance(allowsAddingContent: Bool) -> [GettingStarted.Row] {
        let defaults = UserDefaults.standard
        let shown = GettingStarted.rows(stored: defaults.stringArray(forKey: GettingStarted.shownTickedKey))
        let appearance = GettingStarted.appearance(
            eligible: isFirstSessionEligible && allowsAddingContent, dismissed: isGettingStartedDismissed,
            order: gettingStartedOrder, ticks: gettingStartedTicks, shownTickedOnce: shown)
        if appearance.shownTicked != shown {
            defaults.set(appearance.shownTicked.map(\.rawValue).sorted(), forKey: GettingStarted.shownTickedKey)
        }
        return appearance.rows
    }

    /// A row ticked while the Library shows `drawnRows` (#5966): store it as shown, since it is drawn ticked now. The
    /// rows the Library draws stay as they are until its next appearance.
    func recordGettingStartedTicksShown(drawnRows: [GettingStarted.Row]) {
        guard !drawnRows.isEmpty, !isGettingStartedDismissed else { return }
        let defaults = UserDefaults.standard
        let shown = GettingStarted.rows(stored: defaults.stringArray(forKey: GettingStarted.shownTickedKey))
        let after = GettingStarted.shownTickedDuringAppearance(drawnRows: drawnRows, previous: shown, ticks: gettingStartedTicks)
        if after != shown { defaults.set(after.map(\.rawValue).sorted(), forKey: GettingStarted.shownTickedKey) }
    }

    func dismissGettingStarted() {
        objectWillChange.send()
        UserDefaults.standard.set(true, forKey: GettingStarted.dismissedKey)
    }

    /// The pick screen's tile, so the matching row comes second.
    func recordFirstRunPickedTile(_ tile: FirstRunGuide.Tile) {
        UserDefaults.standard.set(tile.rawValue, forKey: GettingStarted.pickedTileKey)
    }

    /// "Try it" and Help's How it works: the welcome from 0:00, re-seeded first if it was deleted. The store check and
    /// the seed run off the main thread (`StoreReader`); the play comes back here.
    func playWelcomeFromStart() {
        isHelpPresented = false
        let store: SQLiteSessionStore
        let item: Item
        let map: ListeningMap
        do {
            store = try requireStore()
            (item, map) = try makeAppOverviewSample()
        } catch {
            reportFailure(error, context: "Welcome setup failed")
            return
        }
        let itemId = Self.welcomeSampleItemId
        Task { [weak self] in
            do {
                let seeded = try await StoreReader(store).read(priority: .userInitiated) { reader -> Bool in
                    guard !(try reader.hasLiveItem(id: itemId)) else { return false }
                    try reader.saveItem(item)
                    try reader.saveListeningMap(map)
                    return true
                }
                guard let self else { return }
                try self.hangTelemetry.labels.scoped("welcomeFromStart") {
                    if seeded { try self.refreshLibraryRows(store: store) }
                    if self.engine == nil { self.installEngine(try self.makeEngine(store: store)) }
                    // From 0:00 even when it was left part-way: this is a fresh try, not a resume. Behind the Terms
                    // sheet, once it is answered (#6762).
                    let fromStart: @MainActor (Gate1AppModel) -> Void = { model in
                        if model.snapshot.itemId == itemId, model.snapshot.currentPlaybackProgressPercent > 0 { model.playSourceFromBeginning() }
                    }
                    if !self.startItemOrHoldForTerms(id: itemId, thenAtPlace: { model, _ in fromStart(model) }).heldForTerms { fromStart(self) }
                }
            } catch {
                self?.reportFailure(error, context: "Welcome setup failed")
            }
        }
    }
}
