import Foundation
import SessionKit

/// The first session and the Library's Getting started rows (#5873, #5836). The rules are `FirstSession` and
/// `GettingStarted` in SessionKit; this reads and writes the UserDefaults facts they take.
extension Gate1AppModel {
    // MARK: First session

    /// This install started on this build or later with an empty Library and no earlier run. Never under unit tests.
    var isFirstSessionEligible: Bool {
        !Self.isRunningUnitTests && UserDefaults.standard.bool(forKey: FirstSession.eligibleKey)
    }

    /// Expert tools wait while this is on: the Add sheet's extra ways in, Listening options' chatbot panel.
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
            ownMarginCount: marginRows.count,
            followCount: feedSubscriptions.count,
            savedFromShareSheet: onboardingProgress.isComplete(.savedFromShareSheet))
    }

    var gettingStartedOpenRows: [GettingStarted.Row] {
        GettingStarted.openRows(order: gettingStartedOrder, ticks: gettingStartedTicks)
    }

    var isGettingStartedDismissed: Bool {
        UserDefaults.standard.bool(forKey: GettingStarted.dismissedKey)
    }

    /// The rows one Library appearance draws, and stores what it showed ticked so those are gone from the next.
    func gettingStartedRowsForAppearance() -> [GettingStarted.Row] {
        let defaults = UserDefaults.standard
        let shown = GettingStarted.rows(stored: defaults.stringArray(forKey: GettingStarted.shownTickedKey))
        let ticks = gettingStartedTicks
        let rows = GettingStarted.visibleRows(order: gettingStartedOrder, ticks: ticks, shownTickedOnce: shown)
        let next = GettingStarted.shownTickedAfterAppearance(previous: shown, ticks: ticks)
        if next != shown { defaults.set(next.map(\.rawValue).sorted(), forKey: GettingStarted.shownTickedKey) }
        return rows
    }

    func dismissGettingStarted() {
        objectWillChange.send()
        UserDefaults.standard.set(true, forKey: GettingStarted.dismissedKey)
    }

    /// The pick screen's tile, so the matching row comes second.
    func recordFirstRunPickedTile(_ tile: FirstRunGuide.Tile) {
        UserDefaults.standard.set(tile.rawValue, forKey: GettingStarted.pickedTileKey)
    }

    /// "Try it" and Help's How it works: the welcome from 0:00, re-seeded first if it was deleted.
    func playWelcomeFromStart() {
        do {
            let store = try requireStore()
            if !(try store.hasLiveItem(id: Self.welcomeSampleItemId)) {
                let (item, map) = try makeAppOverviewSample()
                try store.saveItem(item)
                try store.saveListeningMap(map)
                try refreshLibraryRows(store: store)
            }
            if engine == nil { installEngine(try makeEngine(store: store)) }
            isHelpPresented = false
            startItem(id: Self.welcomeSampleItemId)
            // From 0:00 even when it was left part-way: this is a fresh try, not a resume.
            if snapshot.itemId == Self.welcomeSampleItemId, snapshot.currentPlaybackProgressPercent > 0 {
                playSourceFromBeginning()
            }
        } catch {
            reportFailure(error, context: "Welcome setup failed")
        }
    }
}
