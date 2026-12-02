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

    /// Imports every audio file waiting in the folder, oldest share first. A file leaves the folder once it has an answer:
    /// added, or refused with the import's sentence (already in the Library, protected, no playable length, no space).
    /// When the importer itself isn't available yet (the store is still opening), every file stays for the next drain.
    func drainSharedAudioHandoffs() async -> SharedAudioHandoffResult {
        var result = SharedAudioHandoffResult()
        do {
            let folder = try resolvedSharedAudioHandoffFolder()
            // Also clears what a killed share left behind, so it goes even when nothing is waiting.
            let entries = try await Self.offMain { folder.sweepOrphans(); return try folder.pending() }
            diagnostics["pendingSharedAudioHandoffs"] = "\(entries.count)"
            guard !entries.isEmpty else { return result }
            let importer: LocalSourceImporter
            do { importer = try requireLocalSourceImporter() } catch {
                diagnostics["pendingSharedAudioHandoffsKept"] = "\(entries.count):\(SafeErrorText.describe(error))"
                return result
            }
            for entry in entries {
                do {
                    let item = try await importer.importAudiobook(from: entry.fileURL)
                    result.addedItemIds.append(item.id)
                    diagnostics["lastSharedAudioHandoff"] = "added"
                } catch {
                    result.refusals.append((entry.fileName, error))
                    diagnostics["lastSharedAudioHandoff"] = "refused:\(SafeErrorText.describe(error))"
                }
                try? await Self.offMain { folder.delete(entry) }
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

    /// The banner for audio files that couldn't be added: the import's own sentence, naming the file. It goes after the
    /// other banners of a drain, so a success for another share can't cover it.
    func reportSharedAudioRefusals(_ refusals: [(fileName: String, error: Error)]) {
        guard let first = refusals.first else { return }
        let more = refusals.count > 1 ? " \(refusals.count - 1) more shared audio \(refusals.count == 2 ? "file" : "files") couldn't be added either." : ""
        reportFailure("\(first.fileName) couldn't be added: \(ListenerErrorText.message(for: first.error))\(more)")
    }
}
