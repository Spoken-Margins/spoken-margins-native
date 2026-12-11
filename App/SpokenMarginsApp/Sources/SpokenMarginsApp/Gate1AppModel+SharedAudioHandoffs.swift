import Foundation
import SessionKit

/// MP3, M4A and M4B files the share extension left for the app (#5683). The extension copies a shared audio file, unread,
/// into the App Group's `SharedAudioHandoffs` folder (`SharedAudioHandoffFolder`, host-tested in SessionKit); this drains
/// it through `LocalSourceImporter.importAudiobook`, the same import a pick from Files uses, so a shared file and a picked
/// one are never judged two ways. Nothing here navigates: the drain runs at launch and foreground with the other share
/// hand-offs, and a live session or a recording in progress is not disturbed.
extension Gate1AppModel {
    /// The folder the share extension writes, beside the other hand-offs in the same App Group (tests inject theirs
    /// through the source link handoff store).
    func resolvedSharedAudioHandoffFolder() throws -> SharedAudioHandoffFolder {
        SharedAudioHandoffFolder(baseDirectory: try resolvedSourceLinkHandoffStore().rootDirectory)
    }

    /// What one drain added and refused.
    struct SharedAudioHandoffResult {
        var addedItemIds: [String] = []
        /// Each refused file's name and the import's reason, in share order.
        var refusals: [(fileName: String, error: Error)] = []
    }

    /// Imports every audio file waiting in the folder, oldest share first, through `SharedAudioHandoffDrain`: a file leaves
    /// the folder once it is added or refused for good (`isSharedAudioRefusal`). A failure of the moment (the store, the
    /// disk, an interrupted copy) keeps the file for the next drain and shows nothing, so the share is never lost. When the
    /// importer itself isn't available yet (the store is still opening), every file stays.
    func drainSharedAudioHandoffs() async -> SharedAudioHandoffResult {
        var result = SharedAudioHandoffResult()
        do {
            let folder = try resolvedSharedAudioHandoffFolder()
            let waiting = try await Self.offMain { folder.sweepOrphans(); return try folder.pending().count }
            diagnostics["pendingSharedAudioHandoffs"] = "\(waiting)"
            guard waiting > 0 else { return result }
            let importer: LocalSourceImporter
            do { importer = try requireLocalSourceImporter() } catch {
                diagnostics["pendingSharedAudioHandoffsKept"] = "\(waiting):\(SafeErrorText.describe(error))"
                return result
            }
            let report = try await Task.detached(priority: .userInitiated) {
                try await SharedAudioHandoffDrain.run(
                    folder: folder,
                    importFile: { try await importer.importAudiobook(from: $0).id },
                    isRefusal: Self.isSharedAudioRefusal)
            }.value
            result.addedItemIds = report.added
            result.refusals = report.refusals.map { ($0.fileName, $0.error) }
            if let kept = report.kept.first {
                diagnostics["pendingSharedAudioHandoffsKept"] = "\(report.kept.count):\(SafeErrorText.describe(kept.error))"
            }
            if let refused = report.refusals.last {
                diagnostics["lastSharedAudioHandoff"] = "refused:\(SafeErrorText.describe(refused.error))"
            } else if !report.added.isEmpty {
                diagnostics["lastSharedAudioHandoff"] = "added"
            }
            if !result.addedItemIds.isEmpty, let store {
                do { try await reloadLibraryRowsOffMain(store: store) } catch {
                    diagnostics["sharedAudioReload"] = "failed:\(SafeErrorText.describe(error))"
                }
                // The same steps as an audio file picked from Files (`importAudiobookFile`).
                markOnboardingSteps([.addedOwnSource, .addedFromFiles])
                refreshSpokenMarginsPackageImportAfterAddingSource()
            }
        } catch {
            diagnostics["pendingSharedAudioHandoffsKept"] = "unavailable:\(SafeErrorText.describe(error))"
        }
        return result
    }

    /// Whether an import error is an answer about the file itself, so its shared copy can go: a type the import never
    /// takes, protected or zero-length audio, a file already in the Library, no room to keep it, or audio AVFoundation can't read. An
    /// interrupted copy, a full disk, a store or file-system error is a failure of the moment, and the file is kept.
    nonisolated static func isSharedAudioRefusal(_ error: Error) -> Bool {
        if let importError = error as? LocalSourceImportError {
            switch importError {
            case .unsupportedType, .unsupportedURL, .protectedContent, .zeroDuration, .duplicate: return true
            case .interruptedCopy: return false
            }
        }
        // No room in the Library's storage budget or on the phone: Add from Files says so at once, and the shared copy would
        // only hold the space that was missing while it waited (audit on #5684, f532b69).
        if case .insufficientSpace = error as? OfflineStorageLedgerError { return true }
        return (error as NSError).domain == "AVFoundationErrorDomain"
    }

    /// The banner for audio files that couldn't be added: the import's own sentence, naming the file. It goes after the
    /// other banners of a drain, so a success for another share can't cover it.
    func reportSharedAudioRefusals(_ refusals: [(fileName: String, error: Error)]) {
        guard let words = Self.sharedAudioRefusalText(refusals) else { return }
        reportFailure(words)
    }

    /// The banner's words; the first-run arrival's card shows them for one refusal (#5626).
    static func sharedAudioRefusalText(_ refusals: [(fileName: String, error: Error)]) -> String? {
        guard let first = refusals.first else { return nil }
        let more = refusals.count > 1 ? " \(refusals.count - 1) more shared audio \(refusals.count == 2 ? "file" : "files") couldn't be added either." : ""
        return "\(first.fileName) couldn't be added: \(ListenerErrorText.message(for: first.error))\(more)"
    }
}
