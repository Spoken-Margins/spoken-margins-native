import Foundation
import SessionKit
import SessionKitSharing

/// The web listener's "Back up all Margins" `.zip` opened in the app from Files, the share sheet or an AirDrop (#4719):
/// every packet in it is imported in one step, with one summary. Taking the packets out is SessionKit's
/// (`MarginsBackupArchive`), each packet's import is the packet coordinator's (`stageFromBackup`), and the words are
/// `MarginsBackupImportSummary`'s; this is the model's thin call. Nothing navigates and nothing plays: the Library rows
/// update, and a packet that needs the listener to choose its source comes up in the usual sheet after the summary.
extension Gate1AppModel {
    /// Backups opened one after another wait for the one before, so two never import at once.
    private static var marginsBackupChain: Task<Void, Never>?

    /// True when `url` is a `.zip` this took. Any `.zip` is taken: one with no Margins in it says so.
    func handleOpenedMarginsBackup(_ url: URL) -> Bool {
        guard url.isFileURL, MarginsBackupArchive.isCandidate(url) else { return false }
        let previous = Self.marginsBackupChain
        Self.marginsBackupChain = Task { @MainActor [weak self] in
            await previous?.value
            await self?.importMarginsBackup(url)
        }
        return true
    }

    private func importMarginsBackup(_ url: URL) async {
        let opening = "Opening your Margins backup…"
        let showsProgress = sourceImportProgressMessage == nil
        if showsProgress { sourceImportProgressMessage = opening }
        defer { if showsProgress, sourceImportProgressMessage == opening { sourceImportProgressMessage = nil } }
        // The coordinated copy downloads a file still in iCloud Drive; the packets go in a folder beside it.
        let extracted = await Task.detached(priority: .userInitiated) { () -> Result<(folder: URL, packets: [MarginsBackupArchive.Packet]), Error> in
            Result {
                let copy = try Self.stageOpenedDocument(url)
                let folder = copy.deletingLastPathComponent()
                do {
                    return (folder, try MarginsBackupArchive.extractPackets(from: copy, into: folder.appending(path: "packets")))
                } catch {
                    try? FileManager.default.removeItem(at: folder)
                    throw error
                }
            }
        }.value
        switch extracted {
        case .failure(let error):
            hangTelemetry.labels.scoped("marginsBackup.unreadable") {
                diagnostics["lastMarginsBackup"] = "unreadable:\(SafeErrorText.describe(error))"
                reportFailure(MarginsBackupArchive.listenerMessage(for: error))
            }
        case .success(let backup):
            var outcomes: [MarginsBackupImportOutcome] = []
            var forReview: [URL] = []
            var owner: MarginsBackupOwner? // asked once for the whole backup, and only if a packet names nobody
            for packet in backup.packets {
                let outcome = await packageImport.stageFromBackup(from: packet.url, name: packet.name) {
                    if let owner { return owner }
                    let answer = await MarginsBackupOwnerAsk.ask()
                    owner = answer
                    return answer
                }
                if case .needsReview = outcome { forReview.append(packet.url) }
                outcomes.append(outcome)
            }
            // The packets that need the listener are queued for the usual sheet first, so the queue's own "another packet
            // is waiting" banner can't replace the summary, which names every failure (#5865 audit). Each is copied into
            // its own folder as it is staged, so the backup's folder can go once they are queued.
            for url in forReview {
                _ = await stageSpokenMarginsPackage(from: url, announcesRejection: false) // a restore of an audiobook's audio included
            }
            // An open Margins tab reads its own rows, which the Library refresh leaves alone (#3263).
            if outcomes.contains(where: { if case .added = $0 { true } else { false } }) { refreshMarginRowsInBackground() }
            hangTelemetry.labels.scoped("marginsBackup.summary") {
                diagnostics["lastMarginsBackup"] = "packets:\(backup.packets.count)"
                let summary = MarginsBackupImportSummary.text(for: outcomes)
                let addedOrPending = outcomes.contains {
                    switch $0 {
                    case .added, .alreadyIn, .needsReview, .leftOut: true
                    case .failed: false
                    }
                }
                if addedOrPending { reportConfirmation(summary) } else { reportFailure(summary) }
            }
            Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: backup.folder) }
        }
    }
}
