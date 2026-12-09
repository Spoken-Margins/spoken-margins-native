import Foundation
import SessionKit
import SessionKitPersistence

/// The startup work each store configuration runs: save the storage budget, adopt and trim offline files, then
/// refresh Following and the guided tour. Moved out of the central model for #2195.
extension Gate1AppModel {
    /// Saves the picked budget off the main actor. The save takes its place in line before this returns, so two quick
    /// changes save in the order they were made and the later one wins (#3335); an `async` call per change took its place
    /// only after a hop, and the two could swap. The task it returns finishes the change (the save, then trimming to
    /// the new budget); the pickers drop it, a test awaits it.
    @discardableResult
    func offlineStorageBudgetChanged() -> Task<Void, Never> {
        guard OfflineStorageBudget.allowedGigabytes.contains(offlineStorageLimitGB) else {
            offlineStorageLimitGB = 5
            return Task {}
        }
        UserDefaults.standard.set(offlineStorageLimitGB, forKey: "offlineStorageLimitGB")
        podcastCacheLimitGB = offlineStorageLimitGB
        let save: Task<Void, Error>
        do {
            let store = try requireStore()
            let budget = OfflineStorageBudget(limitBytes: Int64(offlineStorageLimitGB) * OfflineStorageBudget.bytesPerGigabyte)
            // Off the main actor, in line behind an earlier change's save (#2509).
            save = StoreReader(store).enqueueInOrder(OfflineStorageBudget.saveOrderKey) { try $0.saveOfflineStorageBudget(budget) }
        } catch {
            reportFailure(error, context: "Offline storage budget update failed")
            return Task {}
        }
        return Task { [weak self] in
            do {
                try await save.value
                _ = try await self?.offlineStorageLedger?.enforceBudget()
                self?.tryRefreshOfflineStorageUsage()
            } catch {
                self?.reportFailure(error, context: "Offline storage budget update failed")
            }
        }
    }

    /// Holds the model weakly and stops when the model goes away. It used to hold the model strongly, so a dropped
    /// model lived on until the tour download ended, and its SQLite calls then ran on the main thread during
    /// whatever came next. Against another connection to the same file each one could wait out the store's 1 s
    /// busy timeout (#2195).
    func startOfflineServices(store: SQLiteSessionStore, ledger: OfflineStorageLedger) {
        recoverSpokenNotes(store: store) // a take cut off by a force-quit (#3108)
        // The startup save takes its place in line now, ahead of any change the listener makes after this returns, so a
        // picker change can't be overwritten by the launch value (#3335).
        let budget = OfflineStorageBudget(limitBytes: Int64(offlineStorageLimitGB) * OfflineStorageBudget.bytesPerGigabyte)
        let budgetSave = StoreReader(store).enqueueInOrder(OfflineStorageBudget.saveOrderKey) { try $0.saveOfflineStorageBudget(budget) }
        offlineServicesStartupTasks.append(Task { [weak self] in
            guard !Task.isCancelled else { return }
            // The saved Following items go on screen first and on their own; the audit and the feed refresh no longer
            // stand in front of them (#4387). The refresh starts once they are out, so it can't be overwritten, and
            // doesn't wait for the audit (#4388). In Low Power Mode it covers only the first screen of Following.
            await FollowingLaunchSequence.run(
                publishSaved: { await self?.reloadFollowedSourceEntries() },
                audit: {
                    _ = try? await budgetSave.value
                    try? await ledger.adoptExistingAssets()
                    guard !Task.isCancelled else { return }
                    let residualOverage = try? await ledger.enforceBudget()
                    let reconciled = await ledger.lastReconciliation?.summary ?? "failed"
                    let ledgerBytes = try? await ledger.inventoryBytes()
                    let filesystemBytes = await ledger.directFilesystemBytes()
                    // `self` is taken afresh after every await; the scoped `model` ends with its block.
                    guard !Task.isCancelled, let model = self else { return }
                    model.diagnostics["offlineLedgerReconciled"] = reconciled
                    model.diagnostics["offlineLedgerBytes"] = "\(ledgerBytes ?? 0)"
                    model.diagnostics["offlineFilesystemBytes"] = "\(filesystemBytes)"
                    model.diagnostics["offlineResidualOverageBytes"] = "\(residualOverage ?? 0)"
                    model.tryRefreshOfflineStorageUsage()
                },
                refresh: {
                    guard !Task.isCancelled else { return }
                    let scope = FeedRefreshScope.atLaunch(lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled)
                    // Marked only for a pass that ran, and as wide as it really was: a request that landed during the pass
                    // widens it to every feed (#4388).
                    guard let covered = await self?.performFollowedSourceRefresh(force: false, scope: scope, trigger: .startup),
                          !Task.isCancelled else { return }
                    LaunchRecorder.shared?.markFollowingFresh(firstScreenOnly: covered == .firstScreen)
                }
            )
            // A model built by a test must not ask the production server for the tour: on a runner with a network
            // the answer landed mid-test and put a `guided-onboarding` row into a library the test had counted (#2772).
            // A UI-test launch doesn't either, unless its script covers the tour (#4071).
            guard !Task.isCancelled,
                  !Gate1AppModel.isRunningUnitTests,
                  UITestingHooks.fetchesGuidedTour,
                  self?.isFirstSessionEligible == false, // a new install never fetches the tour (#5873)
                  !UserDefaults.standard.bool(forKey: Gate1AppModel.guidedOnboardingTombstoneKey),
                  let coordinator = self?.guidedOnboardingCoordinator,
                  self?.store != nil else { return }
            let refreshed: Result<GuidedOnboardingPayload, Error>
            do { refreshed = .success(try await coordinator.refresh()) } catch { refreshed = .failure(error) }
            guard !Task.isCancelled else { return }
            await self?.applyGuidedOnboardingRefresh(refreshed)
        })
    }
}
