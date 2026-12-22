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
/// Nothing here navigates. Two or more documents saved from one share offer "Keep these together?" (#6007).
extension Gate1AppModel {
    func resolvedSharedFileBatchFolder() throws -> SharedFileBatchFolder {
        SharedFileBatchFolder(baseDirectory: try resolvedSourceLinkHandoffStore().rootDirectory)
    }

    /// Starts the import of the oldest batch waiting, when no other import runs and the Library is open.
    func importSharedFileBatches() async {
        let imports = SharedFileBatchImports.shared
        guard imports.inFlight == nil else { return }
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
            // The import has read every file by now and said what it added or refused, so the batch is done either way.
            Task { @MainActor in
                _ = try? await Self.offMain { folder.delete(batch) }
                guard let self else { imports.inFlight = nil; return }
                self.hangTelemetry.labels.scoped("sharedFileBatch.finished") {
                    self.diagnostics["lastSharedFileBatch"] = "\(batch.fileURLs.count):\(outcome.itemIds.count)"
                    imports.inFlight = nil
                }
                // Files shared together may be an assignment and its readings, as a several-file pick may: the same
                // "Keep these together?" offer (#6007). It reads only the file names, which outlive the batch's bytes,
                // and plays nothing, as the Library's pick plays nothing.
                if batch.fileURLs.count >= 2 {
                    AssignmentKeepTogetherState.shared.offer(itemIds: outcome.itemIds, urls: batch.fileURLs, model: self)
                }
            }
        }
        importFilesWithTranscriptRule(urls: batch.fileURLs, route: route)
    }
}

/// Which batch is importing, so a drain that starts meanwhile doesn't import it twice.
@MainActor
final class SharedFileBatchImports {
    static let shared = SharedFileBatchImports()
    var inFlight: String?
}
