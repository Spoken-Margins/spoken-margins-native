import Foundation
import SessionKit

/// Several files shared at once (#6406). The share extension copies each document of the share, unread, into one batch in
/// the App Group (`SharedFileBatchFolder`, host-tested in SessionKit); this imports a batch through
/// `importFilesWithTranscriptRule`, the same import a several-file pick from Files uses, so a shared file and a picked one
/// are never judged two ways and the batch lands in the Library as the pick would. Audio files and packets in the same
/// share went to their own folders and drain with them.
///
/// It runs after the share drain at launch and foreground. One batch at a time: the pick import holds `sourceImportTask`,
/// so a batch waits while another import runs, and a second batch shared meanwhile, at the next drain.
/// Nothing here navigates.
extension Gate1AppModel {
    func resolvedSharedFileBatchFolder() throws -> SharedFileBatchFolder {
        SharedFileBatchFolder(baseDirectory: try resolvedSourceLinkHandoffStore().rootDirectory)
    }

    /// Starts the import of the oldest batch waiting, when no other import runs and the Library is open.
    func importSharedFileBatches() async {
        let imports = SharedFileBatchImports.shared
        guard imports.inFlight == nil else { return }
        // Until the launch decides whether the first-run pick is owed, its claim is provisional and would hide Keep
        // together on every launch; wait for the decision (at once when made), as a toolbar share does (#5626).
        await firstRunArrivalSink?.launchDecided(ceiling: .seconds(10))
        let batch: SharedFileBatchFolder.Batch
        let folder: SharedFileBatchFolder
        do {
            folder = try resolvedSharedFileBatchFolder()
            let pending = try await Self.offMain { folder.sweepOrphans(); return try folder.pending() }
            diagnostics["pendingSharedFileBatches"] = "\(pending.count)"
            guard let oldest = pending.first else { return }
            batch = oldest
        } catch {
            diagnostics["pendingSharedFileBatches"] = "unavailable:\(SafeErrorText.describe(error))"
            return
        }
        // Checked after the read, on the main actor, with nothing awaited before the import starts.
        guard imports.inFlight == nil, sourceImportTask == nil else {
            diagnostics["pendingSharedFileBatchesKept"] = "busy"
            return
        }
        // A Library that isn't open yet keeps the batch for the next drain; the import would only say it failed.
        guard (try? requireStore()) != nil else {
            diagnostics["pendingSharedFileBatchesKept"] = "store"
            return
        }
        imports.inFlight = batch.id
        var route = TranscriptPickRoute(securityScopedURLs: [])
        route.navigatesWhenFinished = false
        route.onFinished = { [weak self] outcome in
            // Here, with the import's banner just posted and not yet drawn, Keep together joins it (#6406).
            self?.offerKeepingSharedFilesTogether(
                itemIds: outcome.itemIds, newlyAdded: outcome.newlyAdded, urls: batch.fileURLs)
            // The import has read every file by now and said what it added or refused, so the batch is done either way.
            Task { @MainActor in
                _ = try? await Self.offMain { folder.delete(batch) }
                guard let self else { imports.inFlight = nil; return }
                self.hangTelemetry.labels.scoped("sharedFileBatch.finished") {
                    self.diagnostics["lastSharedFileBatch"] = "\(batch.fileURLs.count):\(outcome.itemIds.count)"
                    imports.inFlight = nil
                }
            }
        }
        importFilesWithTranscriptRule(urls: batch.fileURLs, route: route)
    }
}

extension Gate1AppModel {
    /// The import's own banner for a shared batch says "Added N files you shared." and keeps what it said about files
    /// already here or not added (`SharedFileShare.bannerWords`). Two or more added: it gains Keep together, which opens
    /// #6007's sheet for them (Design update on #6406). The share happened outside the app, so the sheet never opens by itself; a listener who lets the banner go keeps separate items. While the first-run pick
    /// may still show (the launch decided it is owed), a sheet would stack on it, so no button is offered then.
    /// Called in the route's `onFinished`, the same main-actor stretch as the banner.
    func offerKeepingSharedFilesTogether(itemIds: [String], newlyAdded: Int, urls: [URL]) {
        let offers = SharedFileShare.offersKeepTogether(addedCount: newlyAdded) && firstRunArrivalSink?.isClaiming != true
        let action = offers ? UserFeedbackEvent.Action(
            title: "Keep together",
            accessibilityLabel: "Keep the \(itemIds.count) files you shared together",
            identifier: "feedback.sharedFiles.keepTogether",
            perform: { [weak self] in
                guard let self else { return }
                AssignmentKeepTogetherState.shared.offer(itemIds: itemIds, urls: urls, model: self)
            },
            // Gone once the sheet is up, so the button never offers what is on screen (#6208).
            isDone: { AssignmentKeepTogetherState.shared.request != nil }) : nil
        // The Design's words ("Added 3 files you shared."), with the import's news of what was already here or failed.
        let shown = reworkBannerJustPosted(
            reword: { SharedFileShare.bannerWords(importWords: $0, addedCount: newlyAdded) }, action: action)
        diagnostics["lastSharedFileBatchKeepTogether"] = !shown ? "banner_not_shown" : offers ? "offered" : "not_offered"
    }
}

/// Which batch is importing, so a drain that starts meanwhile doesn't import it twice.
@MainActor
final class SharedFileBatchImports {
    static let shared = SharedFileBatchImports()
    var inFlight: String?
}
