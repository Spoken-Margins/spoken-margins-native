import Foundation
import SessionKit

/// What Paste & go is waiting on while a link list arrives, and the Quick Folder's retry bookkeeping (#4683, Design
/// sections 2d and 2g). The model holds one, like `libraryCollections`, so `Gate1AppModel.swift` has only the
/// stored-property line.
@MainActor
final class LinkListArrivalState: ObservableObject {
    typealias Phase = LinkListPasteRead.Phase

    /// The latest read of a pasted or chosen reply, and the surface that started it. Paste & go, the Library card and Your
    /// AI each watch this and take only their own read's outcome (#5472).
    @Published private(set) var read: LinkListPasteRead?
    private var lastReadID = 0

    /// The latest read's phase, `.idle` before the first.
    var phase: Phase { read?.phase ?? .idle }

    /// Starts a read for `surface` and returns its number, which `finishRead` needs.
    func beginRead(_ surface: LinkListPasteRead.Surface) -> Int {
        lastReadID += 1
        read = LinkListPasteRead(id: lastReadID, surface: surface)
        return lastReadID
    }

    /// Ends read `id`. A read a newer one replaced is dropped.
    /// - Parameter aiListKey: the named collection an added list left waiting (#5474), for the surface to open.
    /// - Parameter collectionID: the Library collection an added list made or added to (#5604).
    func finishRead(_ id: Int, _ outcome: Phase, aiListKey: String? = nil, collectionID: String? = nil) {
        guard read?.id == id else { return }
        read?.finish(outcome, aiListKey: aiListKey, collectionID: collectionID)
    }

    /// Failed tries of Quick Folder lists, over `UserDefaults`, so a count survives a relaunch.
    let quickFolderRetry: LinkListRetryLedger

    /// Failed tries of saved handoff files (the Shortcuts action's lists), over `UserDefaults`, so a count survives a relaunch.
    let handoffRetry: LinkListRetryLedger

    /// True while `drainLinkListHandoffs()` runs, so two foregrounds at once can't read the same file twice.
    var isDrainingHandoffs = false

    /// Quick Folder files not to try again on their own until the app comes forward again: they waited offline or
    /// failed this time. Without it, the refresh that ends an import would start the next try at once and spend all
    /// three tries in a few seconds. Kept in memory, so a relaunch tries them again.
    private(set) var heldQuickFolderFiles: Set<String> = []

    init(
        quickFolderRetry: LinkListRetryLedger = LinkListRetryLedger(key: LinkListRetryLedger.quickFolderKey),
        handoffRetry: LinkListRetryLedger = LinkListRetryLedger(key: LinkListRetryLedger.handoffKey)
    ) {
        self.quickFolderRetry = quickFolderRetry
        self.handoffRetry = handoffRetry
    }

    /// Saved handoff files (the Shortcuts action's lists) that failed online this time: not tried again until the app
    /// next comes forward. The drain also runs for a share, a Retry and the network's return, and without this a list with
    /// one dead link would spend all three tries in a few seconds. In memory, so a relaunch tries them again.
    private(set) var heldHandoffFiles: Set<String> = []

    func holdHandoff(_ fileName: String) { heldHandoffFiles.insert(fileName) }
    func isHandoffHeld(_ fileName: String) -> Bool { heldHandoffFiles.contains(fileName) }
    func releaseHeldHandoffFiles() { heldHandoffFiles.removeAll() }

    func hold(_ fileID: String) { heldQuickFolderFiles.insert(fileID) }
    func isHeld(_ fileID: String) -> Bool { heldQuickFolderFiles.contains(fileID) }
    func releaseHeldFiles() { heldQuickFolderFiles.removeAll() }
}
